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
            choices.append((item["name"] != "iPhone 17", int(version[2]), item["name"], item["udid"]))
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
  xcrun simctl bootstatus "$udid" -b
  xcrun simctl install "$udid" "$app"
  if [[ "$stage" == "install" ]]; then exit 0; fi
fi
id=$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")
if [[ "$stage" == "launch" || "$stage" == "all" ]]; then
  xcrun simctl ui "$udid" appearance dark
  xcrun simctl launch "$udid" "$id" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN --ci-preview | tee build/launch.txt
  if [[ "$stage" == "launch" ]]; then exit 0; fi
fi
# Retry only CoreSimulator's screen-surface timeout; other errors remain fatal.
capture_screen() {
  local target="$1" status=0 attempt
  for attempt in 1 2 3; do
    if xcrun simctl io "$udid" screenshot "$target"; then
      test -s "$target"
      return
    else
      status=$?
      if [[ "$status" != 60 || "$attempt" == 3 ]]; then return "$status"; fi
      echo "::warning::Simulator screen timed out for $target, retrying"
      sleep 8
    fi
  done
}
sleep 15
capture_screen build/home.png
pid=$(awk -F': ' '/io.github.pedrol1908.bilipai/ {print $2}' build/launch.txt | tail -1)
[[ "$pid" =~ ^[0-9]+$ ]]
ps -p "$pid" -o pid=,comm= | tee build/jobs.txt
grep -F 'BiliPai' build/jobs.txt

# Debug-only launch arguments select real views without requesting QR tickets or sending messages.
for page in fixture subtitles branch sms password discovery settings aicu push welcome plugins playback; do
  if [[ "$page" == "fixture" ]]; then
    temp="$(xcrun simctl get_app_container "$udid" "$id" data)/tmp"
    mkdir -p "$temp"
    cp Android/app/src/debug/assets/player_speed_{video.mp4,standard.m4a} "$temp/"
  fi
  xcrun simctl launch --terminate-running-process "$udid" "$id" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN --ci-preview "--$page" | tee "build/$page-pid.txt"
  sleep 9
  if [[ "$page" == "plugins" ]]; then
    result="$(xcrun simctl get_app_container "$udid" "$id" data)/tmp/plugin-check.txt"
    for n in {1..90}; do
      [[ -s "$result" ]] && break
      sleep 1
    done
    cat "$result" | tee build/plugin-check.txt
    grep -Fx 'BPX and BiliPaiPlugin checks passed' build/plugin-check.txt
  fi
  if [[ "$page" == "fixture" || "$page" == "subtitles" ]]; then
    result="$(xcrun simctl get_app_container "$udid" "$id" data)/tmp/$page-check.txt"
    for n in {1..130}; do
      [[ -s "$result" ]] && break
      sleep 1
    done
    cat "$result" | tee "build/$page-check.txt"
  fi
  if [[ "$page" == "playback" ]]; then
    result="$(xcrun simctl get_app_container "$udid" "$id" data)/tmp/playback-check.txt"
    for n in {1..105}; do
      [[ -s "$result" ]] && break
      sleep 1
    done
    cat "$result" | tee build/playback-check.txt
  fi
  capture_screen "build/$page.png"
  if [[ "$page" == "branch" ]]; then
    result="$(xcrun simctl get_app_container "$udid" "$id" data)/tmp/branch-check.txt"
    for n in {1..55}; do
      [[ -s "$result" ]] && break
      sleep 1
    done
    cat "$result" | tee build/branch-check.txt
  fi
  next_pid=$(awk -F': ' '/io.github.pedrol1908.bilipai/ {print $2}' "build/$page-pid.txt" | tail -1)
  [[ "$next_pid" =~ ^[0-9]+$ ]]
  ps -p "$next_pid" -o pid=,comm= | tee -a build/jobs.txt | grep -F BiliPai
done
local_status=0
grep -F 'Branch passed:' build/branch-check.txt || local_status=1
grep -F 'Fixture passed:' build/fixture-check.txt || local_status=1
grep -F 'Subtitles passed:' build/subtitles-check.txt || local_status=1
if [[ "$local_status" != 0 ]]; then echo "::error::Local simulator playback checks failed"; fi
grep -F 'Playback passed:' build/playback-check.txt
result="$(xcrun simctl get_app_container "$udid" "$id" data)/tmp/offline-check.txt"
for n in {1..165}; do
  [[ -s "$result" ]] && break
  sleep 1
done
cat "$result" | tee build/offline-check.txt
capture_screen build/offline.png
ps -p "$next_pid" -o pid=,comm= | tee -a build/jobs.txt | grep -F BiliPai
grep -F 'Offline passed:' build/offline-check.txt
exit "$local_status"
