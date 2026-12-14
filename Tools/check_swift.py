"""Structural checks for the hand-written Swift tree. No compiler required.

Covers the failure modes a generator cannot catch on Windows: unbalanced brackets
inside code (strings and comments are skipped), duplicated top-level declarations,
and references to endpoints that Generated.swift does not declare.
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
problems = []


def code_mask(text):
    """Return (chars, lines) for code only, plus the line count."""
    chars, lines = [], []
    i, n, line = 0, len(text), 1
    while i < n:
        c = text[i]
        if c == "\n":
            line += 1
            i += 1
            continue
        if c == "/" and i + 1 < n and text[i + 1] == "/":
            while i < n and text[i] != "\n":
                i += 1
            continue
        if c == "/" and i + 1 < n and text[i + 1] == "*":
            depth, i = 1, i + 2
            while i < n and depth:
                if text.startswith("/*", i):
                    depth, i = depth + 1, i + 2
                elif text.startswith("*/", i):
                    depth, i = depth - 1, i + 2
                else:
                    if text[i] == "\n":
                        line += 1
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
                line += text.count("\n", i, end)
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
            line += text.count("\n", i, j)
            i = j
            continue
        chars.append(c)
        lines.append(line)
        i += 1
    return chars, lines


def check_balance(path):
    text = path.read_text(encoding="utf-8")
    chars, lines = code_mask(text)
    stack = []
    for char, line in zip(chars, lines):
        if char in openers:
            stack.append((char, line))
        elif char in pairs:
            if not stack or stack[-1][0] != pairs[char]:
                problems.append(f"{path.name}:{line}: unexpected {char!r}")
                return
            stack.pop()
    if stack:
        char, line = stack[-1]
        problems.append(f"{path.name}:{line}: unclosed {char!r}")


declaration = re.compile(r"^(?:public |internal |private |fileprivate )?(?:final )?(struct|enum|class|actor|protocol) (\w+)", re.M)
seen = collections.defaultdict(list)
files = sorted(ios.glob("*.swift"))
if not files:
    sys.exit("No Swift sources found")

for path in files:
    check_balance(path)
    if path.name == "Generated.swift":
        continue
    for match in declaration.finditer(path.read_text(encoding="utf-8")):
        seen[match.group(2)].append(path.name)

for name, owners in sorted(seen.items()):
    if len(owners) > 1:
        problems.append(f"duplicate declaration {name}: {', '.join(sorted(set(owners)))}")

declared = set(re.findall(r"static let (\w+) = Endpoint\(", generated.read_text(encoding="utf-8")))
for path in files:
    if path.name == "Generated.swift":
        continue
    for name in set(re.findall(r"Endpoint\.(\w+)", path.read_text(encoding="utf-8"))):
        if name not in declared:
            problems.append(f"{path.name}: unknown endpoint {name}")

if problems:
    print("\n".join(problems))
    sys.exit(f"Swift structure check failed: {len(problems)} problem(s)")
print(f"Checked {len(files)} Swift files, {len(declared)} endpoints. No structural problems.")
