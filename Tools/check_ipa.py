"""Validate the unsigned device package without Xcode. Run from any directory."""
import hashlib
import plistlib
import struct
import sys
from pathlib import Path
from zipfile import ZipFile

root = Path(__file__).resolve().parents[1]
ipa = Path(sys.argv[1]) if len(sys.argv) > 1 else root / "build/BiliPai-unsigned.ipa"
base = "Payload/BiliPai.app/"

def require(test, message):
    if not test:
        raise ValueError(message)

def fmt(encoded):
    return f"{encoded >> 16}.{encoded >> 8 & 255}"

with ZipFile(ipa) as z:
    require(z.testzip() is None, "IPA checksum error")
    require(len(z.namelist()) == len(set(z.namelist())), "Duplicate paths")
    require(all(n.startswith("Payload/") and ".." not in n.split("/") for n in z.namelist()), "Unexpected path")
    meta = plistlib.loads(z.read(base + "Info.plist"))
    require(meta["CFBundleIdentifier"] == "io.github.pedrol1908.bilipai", "Bundle identifier")
    require(meta["DTPlatformName"] == "iphoneos" and meta["UIDeviceFamily"] == [1, 2], "Device platform")
    for name in ["LICENSE", "NOTICE.md"]:
        require(z.read(base + name) == (root / name).read_bytes(), "Missing or modified " + name)
    require(z.getinfo(base + "Assets.car").file_size > 0 and "CFBundleIcons" in meta, "App icon")
    if int(meta["CFBundleVersion"]) >= 3:
        if int(meta["CFBundleVersion"]) >= 4:
            for family in ("CFBundleIcons", "CFBundleIcons~ipad"):
                icons = meta.get(family, meta["CFBundleIcons"])
                require(not icons.get("CFBundleAlternateIcons"), "Unexpected alternate icons " + family)
                require(icons["CFBundlePrimaryIcon"]["CFBundleIconName"] == "AppIcon", "Missing primary icon")
            require(not any("PaiPreview-" in name for name in z.namelist()), "Unused icon previews")
            require(z.getinfo(base + "AppIcon60x60@2x.png").file_size > 0, "Missing iPhone icon")
            require(z.getinfo(base + "AppIcon76x76@2x~ipad.png").file_size > 0, "Missing iPad icon")
        require("remote-notification" in meta["UIBackgroundModes"], "Missing remote notification mode")
        require(meta["NSCameraUsageDescription"] and meta["NSFaceIDUsageDescription"], "Missing camera or Face ID usage")
    if int(meta["CFBundleVersion"]) >= 26:
        require(meta.get("NSPhotoLibraryAddUsageDescription") and not meta.get("NSPhotoLibraryUsageDescription"),
                "Expected add-only photo permission for login QR")
    require(not any(n.endswith(("player_speed_video.mp4","player_speed_standard.m4a")) for n in z.namelist()),
            "Simulator samples must stay out of Release")
    file = base + meta["CFBundleExecutable"]
    require((z.getinfo(file).external_attr >> 16) & 0o111, "Missing executable bit")
    binary = z.read(file)
    require(all(marker not in binary for marker in (b"--sms-input-check",b"--surface-check",b"--fixture-cold",b"--listen-seed",b"--listen-resume",b"--public-cold",b"public-cache-key.txt",b"--actions-check",b"--actions-large",b"actions-probe",b"offline-unit-test",b"--sms-web-error",b"offline-proof")),
            "Simulator test data must stay out of Release")
    magic, cpu, _, kind, count, size = struct.unpack_from("<6I", binary)
    require((magic, cpu, kind) == (0xfeedfacf, 0x100000c, 2), "Expected an ARM64 executable")
    offset = 32
    platform = sdk = minimum = 0
    for _ in range(count):
        cmd, length = struct.unpack_from("<II", binary, offset)
        require(length >= 8 and offset + length <= size + 32, "Malformed Mach-O load command")
        if cmd == 0x32:
            platform, minimum, sdk = struct.unpack_from("<III", binary, offset + 8)
        offset += length
    require(platform == 2 and sdk >> 16 >= 27, "Requires iPhoneOS SDK 27+")
    require(meta["DTSDKName"] == "iphoneos" + fmt(sdk), "SDK mismatch")
    require(fmt(minimum) == meta["MinimumOSVersion"], "Deployment target mismatch")
    require(base + "embedded.mobileprovision" not in z.namelist(), "Unexpected signing profile")
    print(f"{meta['CFBundleDisplayName']} {meta['CFBundleShortVersionString']} | ARM64 | SDK {fmt(sdk)} | iOS {fmt(minimum)}+")
print(hashlib.sha256(ipa.read_bytes()).hexdigest(), ipa.name)
