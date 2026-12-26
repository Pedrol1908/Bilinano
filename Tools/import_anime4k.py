"""Generate the native Kazumi Anime4K kernels and their Swift pass descriptions.

Run python3 Tools/import_anime4k.py [path/to/BiliPai]. Only the pinned Git
objects below are read. Neither GLSL nor a runtime shader compiler is shipped.
"""
import json
import re
import subprocess
import sys
from pathlib import Path


PIN = "55c583e2806c815fc9c4e72f2dceb0dbca7de20b"
ASSETS = "app/src/main/assets/anime4k/"
REPOSITORY = ("app/src/main/java/com/android/purebilibili/feature/anime4k/gl/"
              "Anime4KShaderRepository.kt")
HOOKS = ("MAIN", "PREKERNEL")
TEXTURE = re.compile(r"\b([A-Za-z_][A-Za-z0-9_]*)_(?:pos|size|pt|texOff|tex)\b")
FLOAT = re.compile(r"(?<![\w.])(?:\d+\.\d*|\.\d+)(?:[eE][+-]?\d+)?\b")
CONDITIONS = {
    "": "always",
    "OUTPUT.w MAIN.w / 1.200 > OUTPUT.h MAIN.h / 1.200 > *": "upscale",
    ("OUTPUT.w NATIVE.w / 2.0 < OUTPUT.h NATIVE.h / 2.0 < * "
     "OUTPUT.w NATIVE.w / 1.2 > OUTPUT.h NATIVE.h / 1.2 > * *"): "down2",
    ("OUTPUT.w NATIVE.w / 4.0 < OUTPUT.h NATIVE.h / 4.0 < * "
     "OUTPUT.w NATIVE.w / 2.4 > OUTPUT.h NATIVE.h / 2.4 > * *"): "down4",
}

SWIFT = """struct PlayerAnimePass: Sendable {
    enum Size: Sendable { case same, double, output, halfOutput }
    enum Condition: Sendable { case always, upscale, down2, down4 }

    let function: String
    let inputs: [String]
    let output: String
    let components: Int
    let size: Size
    let condition: Condition

    // MAIN changes after each pass that writes it. NATIVE stays at the CNN input size.
    func dimensions(width: Int, height: Int, nativeWidth: Int, nativeHeight: Int,
                    outputWidth: Int, outputHeight: Int) -> (width: Int, height: Int)? {
        guard width > 0, height > 0, nativeWidth > 0, nativeHeight > 0,
              outputWidth > 0, outputHeight > 0 else { return nil }
        let x = Double(outputWidth) / Double(nativeWidth)
        let y = Double(outputHeight) / Double(nativeHeight)
        switch condition {
        case .always:
            break
        case .upscale:
            guard Double(outputWidth) / Double(width) > 1.2,
                  Double(outputHeight) / Double(height) > 1.2 else { return nil }
        case .down2:
            guard x > 1.2, x < 2, y > 1.2, y < 2 else { return nil }
        case .down4:
            guard x > 2.4, x < 4, y > 2.4, y < 4 else { return nil }
        }
        switch size {
        case .same:
            return (width, height)
        case .double:
            guard width <= Int.max / 2, height <= Int.max / 2 else { return nil }
            return (width * 2, height * 2)
        case .output:
            return (outputWidth, outputHeight)
        case .halfOutput:
            // mpv rounds positive half-pixels up, including odd viewport dimensions.
            return (outputWidth / 2 + outputWidth % 2, outputHeight / 2 + outputHeight % 2)
        }
    }
"""

METAL = """#include <metal_stdlib>
using namespace metal;

// The original fragment shaders operate in lower-left-origin FBO coordinates.
// Keep convolution offsets and depth-to-space channel selection in that convention.
static inline float2 paiAnimeTextureUV(float2 p) {
    return float2(p.x, 1.0f - p.y);
}
"""


def resolve_size(fields):
    width = fields.get("WIDTH", "MAIN.w")
    height = fields.get("HEIGHT", "MAIN.h")
    if height != width.replace(".w", ".h"):
        raise ValueError("Unsupported asymmetric Anime4K pass: " + width)
    if width == "OUTPUT.w":
        return "output"
    if width == "OUTPUT.w 2 /":
        return "halfOutput"
    if width == "conv2d_last_tf.w 2 *":
        return "double"
    # Every feature map in one CNN file has the same extent as its initial MAIN.
    if re.fullmatch(r"(?:MAIN|HOOKED|conv2d(?:_\d+|_last)?_tf\d*)\.w", width):
        return "same"
    raise ValueError("Unsupported Anime4K size: " + width)


def parse_pass(chunk):
    description, source = chunk.split("\n", 1)
    binds, fields, code = [], {}, []
    for line in source.splitlines():
        if not line.startswith("//!"):
            code.append(line.rstrip())
            continue
        key, value = line[3:].split(None, 1)
        if key == "BIND":
            binds.append(value.strip())
        elif key in ("HOOK", "SAVE", "COMPONENTS", "WIDTH", "HEIGHT", "WHEN"):
            fields[key] = " ".join(value.split())
        else:
            raise ValueError("Unknown mpv directive: " + key)
    body = "\n".join(code).strip()
    references = TEXTURE.findall(body)
    # HOOKED aliases MAIN. AutoDownscale uses NATIVE in WHEN, never in a sample.
    # Keep even a declared-but-unused HOOKED slot in the second statistics pass.
    bindings = {}
    inputs = []
    for name in binds + references:
        if name == "NATIVE" and name not in references:
            continue
        logical = "MAIN" if name == "HOOKED" else name
        if logical not in inputs:
            inputs.append(logical)
        bindings[name] = inputs.index(logical)
    hook = fields.get("HOOK", "MAIN")
    components = int(fields.get("COMPONENTS", "4"))
    if not inputs or hook not in HOOKS or components not in (1, 4):
        raise ValueError("Unsupported Anime4K pass: " + description)
    return (description.strip(), hook, inputs, fields.get("SAVE", "MAIN"),
            components, resolve_size(fields), CONDITIONS[fields.get("WHEN", "")],
            bindings, body)


def matrix(match):
    # Both constructors use column-major order. Never round-trip weights via Python float.
    values = [item.strip() for item in match[1].split(",")]
    if len(values) != 16:
        raise ValueError("Expected 4x4 convolution weights")
    columns = ["float4(" + ", ".join(values[i:i + 4]) + ")" for i in range(0, 16, 4)]
    return "float4x4(" + ", ".join(columns) + ")"


def translate(body, function):
    body = re.sub(r"\bmat4\(([^()]*)\)", matrix, body)
    body = re.sub(r"\bivec2\b", "int2", body)
    body = re.sub(r"\bvec([234])\b", r"float\1", body)
    body = FLOAT.sub(lambda m: m[0] + "f", body)
    body = body.replace("get_luma", function + "_luma")
    body = body.replace("float " + function + "_luma(", "static inline float " + function + "_luma(")
    # Make the ReLU vector overload unambiguous in the go_N and g_N macros.
    body = "\n".join(line.replace(", 0.0f))", ", float4(0.0f)))")
                     if line.startswith("#define g") else line for line in body.splitlines())
    helpers, main = body.split("float4 hook()", 1)
    match = re.fullmatch(r"\s*\{(.*)\breturn\s+([^;]+);\s*\}\s*", main, re.S)
    if not match:
        raise ValueError("Unsupported hook body: " + function)
    return helpers.strip(), match[1].strip("\n").rstrip(), match[2].strip()


def kernel(function, bindings, body, count):
    helpers, code, result = translate(body, function)
    lines = []
    for name, index in bindings.items():
        tex = "src" + str(index)
        lines += [
            f"#define {name}_pos uv",
            f"#define {name}_size float2(float({tex}.get_width()), float({tex}.get_height()))",
            f"#define {name}_pt (float2(1.0f) / {name}_size)",
            f"#define {name}_tex(p) {tex}.sample(linearSampler, paiAnimeTextureUV((p)), level(0.0f))",
            f"#define {name}_texOff(d) {name}_tex(uv + {name}_pt * (d))",
        ]
    if helpers:
        lines.append(helpers)
    lines.append(f"kernel void {function}(")
    for i in range(count):
        lines.append(f"    texture2d<float, access::sample> src{i} [[texture({i})]],")
    lines += [
        f"    texture2d<float, access::write> dst [[texture({count})]],",
        "    uint2 gid [[thread_position_in_grid]]) {",
        "    const uint2 extent = uint2(dst.get_width(), dst.get_height());",
        "    if (any(gid >= extent)) return;",
        "    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);",
        "    const float2 uv = (float2(gid.x, extent.y - 1u - gid.y) + 0.5f) / float2(extent);",
    ]
    if code:
        lines.append(code.expandtabs(4))
    lines += [f"    dst.write({result}, gid);", "}"]
    for macro in re.findall(r"^#define\s+(\w+)", "\n".join(lines), re.M):
        lines.append("#undef " + macro)
    return "\n".join(lines)


def generate(android):
    def blob(path):
        data = subprocess.check_output(["git", "-C", str(android), "cat-file", "blob", PIN + ":" + path])
        return data.decode("utf-8-sig").replace("\r\n", "\n")

    repository = blob(REPOSITORY)
    chains = {}
    for mode in ("efficiency", "quality"):
        match = re.search(r"KAZUMI_" + mode.upper() + r"\s*->\s*listOf\((.*?)\)", repository, re.S)
        if not match:
            raise ValueError("Unknown Anime4K chain: " + mode)
        chains[mode] = re.findall(r'"(Anime4K_\w+\.glsl)"', match[1])
    header = "// Generated by Tools/import_anime4k.py from BiliPai " + PIN + "."
    metal = [header, "/*\n" + blob(ASSETS + "LICENSE").strip() + "\n*/", METAL.rstrip()]
    swift = [header, SWIFT.rstrip()]
    plans = {}
    for name in dict.fromkeys(chains["efficiency"] + chains["quality"]):
        source = blob(ASSETS + name)
        notice, *chunks = source.split("//!DESC ")
        if not chunks:
            raise ValueError("Missing passes in " + name)
        metal += ["// " + ASSETS + name, notice.strip()]
        plans[name] = []
        for index, chunk in enumerate(chunks):
            desc, hook, inputs, output, components, size, condition, bindings, body = parse_pass(chunk)
            function = "pai_" + Path(name).stem + "_" + str(index)
            metal.append("// " + desc + "\n" + kernel(function, bindings, body, len(inputs)))
            entry = (f'        .init(function: "{function}", inputs: {json.dumps(inputs)},\n'
                     f'              output: "{output}", components: {components}, '
                     f'size: .{size}, condition: .{condition}),')
            plans[name].append((hook, entry))
    for mode, files in chains.items():
        swift.append(f"    static let {mode}: [PlayerAnimePass] = [")
        for active in HOOKS:
            for name in files:
                entries = [entry for hook, entry in plans[name] if hook == active]
                if entries:
                    swift.append("        // " + active + " · " + name + "\n" + "\n".join(entries))
        swift.append("    ]")
    return "\n\n".join(metal) + "\n", swift[0] + "\n" + swift[1] + "\n\n" + "\n".join(swift[2:]) + "\n}\n"


if __name__ == "__main__":
    root = Path(__file__).resolve().parents[1]
    android = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else root / "Android"
    metal, swift = generate(android)
    (root / "iOS/PlayerAnime4K.metal").write_bytes(metal.encode("utf-8"))
    (root / "iOS/PlayerAnimePasses.swift").write_bytes(swift.encode("utf-8"))
