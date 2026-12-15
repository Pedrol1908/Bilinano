"""Check an extracted device artifact and the matching simulator results, Python 3.9+."""
import argparse
import hashlib
from pathlib import Path
import plistlib
import re
import struct
import subprocess
import sys
import zipfile
import zlib

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("device", type=Path, help="folder with BiliPai-unsigned.ipa and SHA256SUMS")
parser.add_argument("preview", type=Path, help="folder with the extracted iPhone-preview artifact")
args = parser.parse_args()
device = args.device
preview = args.preview

def check(cond, message):
    if not cond:
        raise SystemExit(message)

def read(file):
    check(file.is_file(), f"Missing verification file: {file}")
    return file.read_text(encoding="utf-8").strip()

def check_png(file):
    check(file.is_file(), f"Missing screenshot: {file}")
    data = file.read_bytes()
    check(data.startswith(b"\x89PNG\r\n\x1a\n"), f"Not a PNG: {file}")
    at = 8
    image = False
    while at + 12 <= len(data):
        count, kind = struct.unpack_from(">I4s", data, at)
        end = at + 8 + count
        check(end + 4 <= len(data), f"Truncated PNG: {file}")
        crc = struct.unpack_from(">I", data, end)[0]
        check(zlib.crc32(data[at+4:end]) == crc, f"PNG CRC mismatch: {file}")
        if at == 8:
            check(kind == b"IHDR" and count == 13, f"Missing IHDR: {file}")
            w, h = struct.unpack_from(">II", data, 16)
            check(min(w,h) >= 640, f"Unexpected screenshot dimensions: {file}")
        if kind == b"IDAT" and count:
            image = True
        at = end + 4
        if kind == b"IEND":
            check(at == len(data) and image, f"Invalid IEND: {file}")
            return
    raise SystemExit(f"Incomplete PNG: {file}")

ipa = device / "BiliPai-unsigned.ipa"
check(ipa.is_file(), f"Missing device IPA: {ipa}")
sha = hashlib.sha256(ipa.read_bytes()).hexdigest()
check(read(device / "SHA256SUMS").split() == [sha, ipa.name], "IPA SHA256SUMS mismatch")
subprocess.run([sys.executable, str(root / "Tools/check_ipa.py"), str(ipa)], check=True)
config = dict(re.findall(r"^(\w+)\s*=\s*(\S+)\s*$", read(root / "BiliPai.xcconfig"), re.M))
with zipfile.ZipFile(ipa) as bundle:
    info = plistlib.loads(bundle.read("Payload/BiliPai.app/Info.plist"))
    for key, setting in [("CFBundleShortVersionString","MARKETING_VERSION"), ("CFBundleVersion","CURRENT_PROJECT_VERSION"),
                         ("MinimumOSVersion","IPHONEOS_DEPLOYMENT_TARGET")]:
        check(info[key] == config[setting], f"{key} does not match this checkout")

pages = "home sms password discovery settings aicu notices push welcome plugins fixture recovery subtitles branch playback offline".split()
for page in pages:
    check_png(preview / (page + ".png"))
player_log = read(preview / "player-tests.log")
check(any(marker in player_log for marker in ("** TEST SUCCEEDED **", "** TEST EXECUTE SUCCEEDED **"))
      and "testBilingualFullScreen]' passed" in player_log, "AVKit UI test did not pass")
if int(config["CURRENT_PROJECT_VERSION"]) >= 37:
    executions = player_log.count("** TEST EXECUTE SUCCEEDED **") + player_log.count("** TEST SUCCEEDED **")
    check(executions >= 3 and "** TEST EXECUTE FAILED **" not in player_log and "** TEST FAILED **" not in player_log,
          "One or more independent UI tests did not finish successfully")
if int(config["CURRENT_PROJECT_VERSION"]) >= 131:
    check("local sponsor two-track mute and volume restore" in read(preview / "fixture-check.txt"),
          "Local segment audio check is missing")
if int(config["CURRENT_PROJECT_VERSION"]) >= 133:
    check_png(preview / "player-drawer.png")
    expanded = preview / "player-expanded.png"
    check_png(expanded)
    w,h = struct.unpack_from(">II",expanded.read_bytes(),16)
    check(w > h,"Fullscreen screenshot is not landscape")
if int(config["CURRENT_PROJECT_VERSION"]) >= 130:
    check(executions >= 4 and "testPlayerSurface]' passed" in player_log, "BiliPai player UI test did not pass")
    for name in ("player-inline", "player-expanded", "authors", "loopback"):
        check_png(preview / (name + ".png"))
    check(read(preview / "loopback-check.txt").startswith("Loopback passed:"), "Local rendition switch failed")
    trace = read(preview / "http-trace.txt")
    check("missing 404" in trace and all("/" + file + " 206 " in trace for file in ("low.mp4", "high.mp4", "sound.m4a")),
          "Missing local fallback or HTTP range evidence")
if int(config["CURRENT_PROJECT_VERSION"]) >= 29:
    check("testSMSInput]' passed" in player_log, "SMS UI test did not pass")
if int(config["CURRENT_PROJECT_VERSION"]) >= 30:
    check("testWebSMSSubmit]' passed" in player_log, "Web SMS submission UI test did not pass")
processes = read(preview / "jobs.txt").splitlines()
check(len(processes) >= len(pages) and all("BiliPai.app/BiliPai" in line for line in processes), "Missing process evidence")
for name, marker in [("plugin", "BPX and BiliPaiPlugin checks passed"), ("fixture", "Fixture passed:"), ("recovery","Recovery passed:"), ("branch", "Branch passed:"), ("subtitles","Subtitles passed:"),
                     ("playback", "Playback passed:"), ("offline", "Offline passed:")]:
    result = read(preview / f"{name}-check.txt")
    check(result.startswith(marker), f"{name} check did not pass")
    if name != "plugin":
        check("api=0 video=0 audio=0 " in result, f"{name} has an error")
        check("clock=" in result, f"{name} is missing its playback clock")
    print(result)
print(f"Verified {len(pages)} simulator screenshots and {len(processes)} process samples.")
print("Confirm the repository, branch, source commit and matching Actions run separately.")
