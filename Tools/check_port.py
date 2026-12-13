"""Check the human-maintained parity table against the pinned upstream and local Swift tree."""
import collections
import hashlib
import json
from pathlib import Path
import re
import subprocess

root = Path(__file__).resolve().parents[1]
def read(name):
    return (root / name).read_text(encoding="utf-8")

def require(value, message):
    if not value:
        raise SystemExit(message)

def git(*args):
    return subprocess.check_output(["git", "-C", str(root), *args])

source = json.loads(read("Tools/upstream.json"))
routes = json.loads(read("Tools/routes.json"))
ports = json.loads(read("Tools/ports.json"))
sha = source["commit"]
require(git("ls-files", "--stage", "Android").decode().split()[1] == sha,
        "Stage the intended submodule pin before checking")
require(sha in read("iOS/Generated.swift") and sha in read("NOTICE.md"), "Source attribution mismatch")
blue = "app/src/main/res/mipmap-xxxhdpi/ic_launcher_bilipai_foreground.png"
require([p.name for p in (root / "iOS").glob("*.icon")] == ["AppIcon.icon"], "Expected a single app icon")
require(hashlib.sha256((root / "iOS/AppIcon.icon/Assets/mark.png").read_bytes()).hexdigest() == source["sha256"][blue],
        "BiliPai blue foreground differs from pinned source")
require("ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES" not in read("BiliPai.xcconfig"), "Unexpected alternate icons")
swift = {p.name for p in (root / "iOS").glob("*.swift")}
mapped = {file for group in ports for file in group.split()}
require(mapped | {"Generated.swift"} == swift, f"Swift source map mismatch: {mapped ^ (swift - {'Generated.swift'})}")
for group, paths in ports.items():
    require(bool(paths) and set(paths).issubset(source["sha256"]), "Missing upstream entry for " + group)
if (root / "Android" / ".git").exists():
    require(git("-C", "Android", "rev-parse", "HEAD").decode().strip() == sha, "Android submodule not at pin")
    # Hash Git blobs, so the result is independent of checkout line endings on Windows.
    paths = list(source["sha256"])
    payload = "".join(f"{sha}:{p}\n" for p in paths).encode()
    stream = subprocess.check_output(["git", "-C", str(root/"Android"), "cat-file", "--batch"], input=payload)
    cursor = 0
    for path in paths:
        end = stream.index(b"\n", cursor)
        fields = stream[cursor:end].split()
        require(len(fields) == 3 and fields[1] == b"blob", "Invalid Git object " + path)
        start = end + 1
        size = int(fields[2])
        blob = stream[start:start+size]
        require(hashlib.sha256(blob).hexdigest() == source["sha256"][path], "Hash mismatch " + path)
        cursor = start + size + 1
    print("Verified", len(paths), "upstream Git blobs at", sha)
else:
    print("Android submodule not checked out, skipped blob verification")
rows = [line.strip("|").split("|") for line in read("PORT.md").splitlines() if line.startswith("| ")][2:]
seen = set()
statuses = collections.Counter()
for columns in rows:
    require(len(columns) == 4, "Invalid PORT.md row " + str(columns))
    name, state, detail, file = [cell.strip() for cell in columns]
    require(name in routes and name not in seen, "Unknown or repeated route " + name)
    require(state in {"有实现", "部分", "系统", "未移植", "按要求移除"} and detail, "Missing scope for " + name)
    require(file in swift if state not in {"未移植","按要求移除"} else file == "—", "Unexpected implementation reference for " + name)
    seen.add(name)
    statuses[state] += 1
require(seen == set(routes), f"Missing PORT.md routes: {set(routes) - seen}")
summary = f"{len(seen)} 个上游导航入口中，{statuses['有实现']} 个有对应实现、{statuses['部分']} 个部分实现、{statuses['系统']} 个交给系统处理"
require(summary in read("README.md"), "Update the README route totals from PORT.md")
print("Checked", len(seen), "ScreenRoutes entries:", dict(statuses))
endpoints = re.findall(r"static let (\w+) = Endpoint\(", read("iOS/Generated.swift"))
require(len(set(endpoints)) == len(endpoints), "Duplicate generated endpoint")
ui = "\n".join(read("iOS/" + name) for name in swift if name != "Generated.swift")
unused = [k for k in endpoints if not re.search(r"\." + re.escape(k) + r"\b", ui)]
print(len(endpoints), "endpoint declarations. No direct call site:", ", ".join(unused) or "none")
print("Checks traceability and inventory only. Exercise the running app separately.")
