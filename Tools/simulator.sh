#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
stage="${1:-all}"
if [[ "$stage" == "all" || "$stage" == "select" ]]; then
xcrun simctl list devices available -j > build/devices.json
udid=$(python3 - <<'PY'
import json, re
devices = json.load(open("build/devices.json"))["devices"]
choices = []
for key, items in devices.items():
    version = re.search(r"iOS-(\d+)-(\d+)", key)
    if not version or int(version[1]) < 27:
        continue
    for item in items:
        if item["name"].startswith("iPhone"):
            choices.append((item["name"] != "iPhone 17", -int(version[2]), item["name"], item["udid"]))
if not choices:
    raise SystemExit("No available iOS 27 iPhone simulator")
print(sorted(choices)[0][-1])
PY
)
echo "$udid" > build/udid
xcrun simctl list devices | grep -F "$udid"
fi
udid=$(cat build/udid)
if [[ "$stage" == "select" ]]; then exit 0; fi
app=build/sim/Build/Products/Debug-iphonesimulator/BiliPai.app
if [[ "$stage" == "install" || "$stage" == "all" ]]; then
  xcrun simctl boot "$udid"
  xcrun simctl install "$udid" "$app"
  if [[ "$stage" == "install" ]]; then exit 0; fi
fi
id=$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")
xcrun simctl ui "$udid" appearance dark
xcrun simctl launch "$udid" "$id" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
sleep 22
xcrun simctl io "$udid" screenshot build/home.png
xcrun simctl spawn "$udid" launchctl list > build/jobs.txt
grep -F "$id" build/jobs.txt | awk '$1 ~ /^[0-9]+$/ { print $0; alive=1 } END { exit !alive }'
