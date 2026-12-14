"""Structural checks for the hand-written Swift tree. No compiler required.

Covers the failure modes a generator cannot catch on Windows: unbalanced brackets
or conditional-compilation blocks inside code (strings and comments are skipped),
duplicated top-level declarations, and references to endpoints that
Generated.swift does not declare.
"""
import collections
import re
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[1]
ios = root / "iOS"
generated = ios / "Generated.swift"
pairs = {")": "(", "]": "[", "}": "{"}
openers = set("([{")
directive = re.compile(r"^\s*#(if|elseif|else|endif)\b")
problems = []


def scan(text):
    """Return code-only text with strings and comments blanked out."""
    out = []
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if c == "/" and i + 1 < n and text[i + 1] == "/":
            while i < n and text[i] != "\n":
                out.append(" ")
                i += 1
            continue
        if c == "/" and i + 1 < n and text[i + 1] == "*":
            depth, i = 1, i + 2
            out.append("  ")
            while i < n and depth:
                if text.startswith("/*", i):
                    depth, i = depth + 1, i + 2
                    out.append("  ")
                elif text.startswith("*/", i):
                    depth, i = depth - 1, i + 2
                    out.append("  ")
                else:
                    out.append("\n" if text[i] == "\n" else " ")
                    i += 1
            continue
        if c == "#":
            hashes = 0
            while i + hashes < n and text[i + hashes] == "#":
                hashes += 1
            j = i + hashes
            if j < n and text[j] == '"':
                fence = '"""' if text.startswith('"""', j) else '"'
                start = j + len(fence)
                end = text.find(fence + "#" * hashes, start)
                end = n if end < 0 else end + len(fence) + hashes
                out.append("".join("\n" if ch == "\n" else " " for ch in text[i:end]))
                i = end
                continue
        if c == '"':
            fence = '"""' if text.startswith('"""', i) else '"'
            j = i + len(fence)
            while j < n:
                if text[j] == "\\" and fence == '"':
                    j += 2
                    continue
                if text.startswith(fence, j):
                    j += len(fence)
                    break
                j += 1
            out.append("".join("\n" if ch == "\n" else " " for ch in text[i:j]))
            i = j
            continue
        out.append(c)
        i += 1
    return "".join(out)


def check_balance(path, code):
    stack = []
    for number, line in enumerate(code.splitlines(), 1):
        for char in line:
            if char in openers:
                stack.append((char, number))
            elif char in pairs:
                if not stack or stack[-1][0] != pairs[char]:
                    problems.append(f"{path.name}:{number}: unexpected {char!r}")
                    return
                stack.pop()
    if stack:
        char, number = stack[-1]
        problems.append(f"{path.name}:{number}: unclosed {char!r}")


def check_directives(path, code):
    depth = 0
    for number, line in enumerate(code.splitlines(), 1):
        match = directive.match(line)
        if not match:
            continue
        kind = match.group(1)
        if kind == "if":
            depth += 1
        elif kind == "endif":
            depth -= 1
            if depth < 0:
                problems.append(f"{path.name}:{number}: #endif without #if")
                return
        elif depth == 0:
            problems.append(f"{path.name}:{number}: #{kind} without #if")
            return
    if depth:
        problems.append(f"{path.name}: missing #endif ({depth} open)")


declaration = re.compile(r"^(?:public |internal |private |fileprivate )?(?:final )?(struct|enum|class|actor|protocol) (\w+)", re.M)
seen = collections.defaultdict(list)
files = sorted(ios.glob("*.swift"))
if not files:
    sys.exit("No Swift sources found")

for path in files:
    code = scan(path.read_text(encoding="utf-8"))
    check_balance(path, code)
    check_directives(path, code)
    if path.name == "Generated.swift":
        continue
    for match in declaration.finditer(code):
        seen[match.group(2)].append(path.name)

for name, owners in sorted(seen.items()):
    if len(owners) > 1:
        problems.append(f"duplicate declaration {name}: {', '.join(sorted(set(owners)))}")

declared = set(re.findall(r"static let (\w+) = Endpoint\(", scan(generated.read_text(encoding="utf-8"))))
for path in files:
    if path.name == "Generated.swift":
        continue
    for name in set(re.findall(r"Endpoint\.(\w+)", scan(path.read_text(encoding="utf-8")))):
        if name not in declared:
            problems.append(f"{path.name}: unknown endpoint {name}")

if problems:
    print("\n".join(problems))
    sys.exit(f"Swift structure check failed: {len(problems)} problem(s)")
print(f"Checked {len(files)} Swift files, {len(declared)} endpoints. No structural problems.")
