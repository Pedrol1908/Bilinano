#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
stage="${1:-all}"
if [[ "$stage" == "all" || "$stage" == "select" ]]; then
xcrun simctl list devices available -j > build/devices.json
udid=$(python3 - <<'PY'
import json, os, re
requested = os.environ.get("BILIPAI_SIMULATOR_RUNTIME", "")
devices = json.load(open("build/devices.json"))["devices"]
choices = []
for key, items in devices.items():
    version = re.search(r"iOS-(\d+)-(\d+)", key)
    if not version or int(version[1]) < 27:
        continue
    if requested and requested != ".".join(version.groups()):
        continue
    for item in items:
        if item["name"].startswith("iPhone") and item.get("isAvailable", True):
            choices.append((item["name"] != "iPhone 17", int(version[2]), item["name"], item["udid"]))
if not choices:
    raise SystemExit("No available iPhone simulator for iOS " + (requested or "27+"))
print(sorted(choices)[0][-1])
PY
)
echo "$udid" > build/udid
echo "Simulator $udid (requested runtime: ${BILIPAI_SIMULATOR_RUNTIME:-27+})"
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
# Bound each simulator launch separately so a stalled CoreSimulator
# command cannot consume the time required for all of the UI checks.
sim_launch() {
  python3 - "$@" <<'PY'
import subprocess, sys
try:
    result = subprocess.run(["xcrun", "simctl", "launch", *sys.argv[1:]], timeout=150)
except subprocess.TimeoutExpired:
    sys.exit("CoreSimulator launch timed out after 150 seconds")
sys.exit(result.returncode)
PY
}
case "$stage" in
  verify-samples) pages=(fixture recovery loopback branch) ;;
  verify-player|verify-actions) pages=(subtitles) ;;
  verify-playback) pages=(sms password discovery settings aicu authors notices push welcome plugins playback) ;;
  verify|all) pages=(fixture recovery loopback branch subtitles sms password discovery settings aicu authors notices push welcome plugins playback) ;;
  *) echo "Unknown simulator stage: $stage" >&2; exit 2 ;;
esac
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
if [[ "$stage" == "all" || "$stage" == "verify" || "$stage" == "verify-samples" ]]; then
  sleep 15
  capture_screen build/home.png
  pid=$(awk -F': ' '/io.github.pedrol1908.bilipai/ {print $2}' build/launch.txt | tail -1)
  [[ "$pid" =~ ^[0-9]+$ ]]
  ps -p "$pid" -o pid=,comm= | tee build/jobs.txt
  grep -F 'BiliPai' build/jobs.txt
fi

# Debug-only launch arguments select real views without requesting QR tickets or sending messages.
local_status=0
sample_pid=""
stop_samples() {
  if [[ -n "$sample_pid" ]]; then
    kill "$sample_pid" 2>/dev/null || true
    wait "$sample_pid" || true
    sample_pid=""
  fi
}
trap stop_samples EXIT
prepare_samples() {
  local temp
  temp="$(xcrun simctl get_app_container "$udid" "$id" data)/tmp" || return 1
  mkdir -p "$temp" || return 1
  rm -f build/http-port.txt "$temp/loopback-check.txt" || return 1
  xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx15.0" \
    Tools/rendition.swift -o build/rendition || return 1
  build/rendition || return 1
  python3 -u Tools/sample_http.py > build/http-trace.txt 2>&1 &
  sample_pid=$!
  for n in {1..15}; do
    kill -0 "$sample_pid" 2>/dev/null || return 1
    if [[ -s build/http-port.txt ]]; then
      cp build/http-port.txt "$temp/http-port.txt" || return 1
      return 0
    fi
    sleep 1
  done
  return 1
}
check_samples() {
  local result next_pid
  prepare_samples || return 1
  sim_launch --terminate-running-process "$udid" "$id" -AppleLanguages '(zh-Hans)' \
    -AppleLocale zh_CN --ci-preview --loopback | tee build/loopback-pid.txt || return 1
  result="$(xcrun simctl get_app_container "$udid" "$id" data)/tmp/loopback-check.txt" || return 1
  for n in {1..105}; do
    [[ -s "$result" ]] && break
    sleep 1
  done
  capture_screen build/loopback.png || return 1
  cat "$result" | tee build/loopback-check.txt || return 1
  next_pid=$(awk -F': ' '/io.github.pedrol1908.bilipai/ {print $2}' build/loopback-pid.txt | tail -1)
  [[ "$next_pid" =~ ^[0-9]+$ ]] || return 1
  ps -p "$next_pid" -o pid=,comm= | tee -a build/jobs.txt | grep -F BiliPai || return 1
  grep -F 'Loopback passed:' build/loopback-check.txt || return 1
  grep -Fx 'missing 404' build/http-trace.txt || return 1
  for asset in low.mp4 high.mp4 sound.m4a; do
    grep -F "/$asset 206 " build/http-trace.txt || return 1
  done
}
# This is separate evidence, never counted among the public playback processes.
cold_replay() {
  local flag="$1" name="$2" record="$3" old="$4"
  local root result pid process
  root="$(xcrun simctl get_app_container "$udid" "$id" data)/tmp" || return 1
  result="$root/$name-check.txt"
  [[ ! -e "$result" ]] || { echo "Stale $name result"; return 1; }
  sim_launch --terminate-running-process "$udid" "$id" -AppleLanguages '(zh-Hans)' \
    -AppleLocale zh_CN --ci-preview "$flag" | tee "build/$name-pid.txt" || return 1
  pid=$(awk -F': ' '/io.github.pedrol1908.bilipai/ {print $2}' "build/$name-pid.txt" | tail -1)
  [[ "$pid" =~ ^[0-9]+$ && "$pid" != "$old" ]] || return 1
  for n in {1..65}; do
    [[ -s "$result" ]] && break
    sleep 1
  done
  capture_screen "build/$name.png" || return 1
  ps -p "$pid" -o pid=,comm= | tee -a "build/$record" | grep -F BiliPai || return 1
  cat "$result" | tee "build/$name-check.txt" || return 1
  grep -F " pid=$pid " "build/$name-check.txt" || return 1
  if [[ "$flag" == "--fixture-cold" ]]; then
    grep -F 'Fixture cold passed: cold source=upstream ' "build/$name-check.txt" || return 1
  else
    grep -F 'Offline passed: cold source=public ' "build/$name-check.txt" || return 1
  fi
}
check_listen_resume() {
  local name enabled pid previous="" result
  : > build/listen-jobs.txt
  for name in listen-seed listen-resume; do
    enabled=NO
    if [[ "$name" == "listen-resume" ]]; then enabled=YES; fi
    result="$(xcrun simctl get_app_container "$udid" "$id" data)/tmp/$name-check.txt" || return 1
    [[ ! -e "$result" ]] || return 1
    sim_launch --terminate-running-process "$udid" "$id" -AppleLanguages '(zh-Hans)' \
      -AppleLocale zh_CN -listenVideoAutoResume "$enabled" --ci-preview "--$name" | tee "build/$name-pid.txt" || return 1
    pid=$(awk -F': ' '/io.github.pedrol1908.bilipai/ {print $2}' "build/$name-pid.txt" | tail -1)
    [[ "$pid" =~ ^[0-9]+$ && "$pid" != "$previous" ]] || return 1
    for n in {1..64}; do
      [[ -s "$result" ]] && break
      sleep 1
    done
    if [[ "$name" == "listen-resume" ]]; then capture_screen build/listen-resume.png || return 1; fi
    ps -p "$pid" -o pid=,comm= | tee -a build/listen-jobs.txt | grep -F BiliPai || return 1
    cat "$result" | tee "build/$name-check.txt" || return 1
    grep -F "$name passed: pid=$pid " "build/$name-check.txt" || return 1
    previous="$pid"
  done
}
for page in "${pages[@]}"; do
  echo "Checking $stage / $page"
  if [[ "$page" == "playback" ]] && ! check_listen_resume; then
    echo "::error::Listen queue cold replay failed"
    local_status=1
  fi
  if [[ "$page" == "loopback" ]]; then
    : > build/loopback-check.txt
    if ! check_samples; then
      echo "Loopback failed: check simulator report, rendition build and HTTP trace" | tee -a build/loopback-check.txt
      local_status=1
    fi
    stop_samples
    continue
  fi
  if [[ "$page" == "subtitles" ]]; then
    # The XCUITest starts the same app on the same device so the previous queue
    # and the bilingual files are retained across launches.
    # A previous AVKit fullscreen process can outlive XCTest teardown.
    # Separate launches keep SMS assertions independent of AVKit shutdown.
    run_player_test() {
      local name="$1"
      xcrun simctl terminate "$udid" "$id" >/dev/null 2>&1 || true
      echo "Starting $name"
      local status=0
      xcodebuild test-without-building -project BiliPai.xcodeproj -scheme PlayerChecks \
        -destination "platform=iOS Simulator,id=$udid" -derivedDataPath build/sim \
        -parallel-testing-enabled NO "-only-testing:BiliPaiUITests/PlayerTests/$name" \
        >> build/player-tests.log 2>&1 || status=$?
      echo "Finished $name with status $status"
      tail -16 build/player-tests.log
      return "$status"
    }
    if [[ "$stage" != "verify-actions" ]]; then
      : > build/player-tests.log
      run_player_test testBilingualFullScreen &
      test_pid=$!
      captured=0
      for n in {1..160}; do
        if ! kill -0 "$test_pid" 2>/dev/null; then break; fi
        result="$(xcrun simctl get_app_container "$udid" "$id" data 2>/dev/null || true)/tmp/subtitles-check.txt"
        if [[ -s "$result" ]]; then
          cat "$result" | tee build/subtitles-check.txt
          capture_screen build/subtitles.png
          if ps -axo pid=,comm= | grep -F "/$udid/" | grep 'BiliPai.app/BiliPai$' | tee -a build/jobs.txt; then
            captured=1
            runner="$(xcrun simctl get_app_container "$udid" "$id.tests.xctrunner" data 2>/dev/null || true)"
            if [[ -n "$runner" && -d "$runner/tmp" ]]; then
              touch "$runner/tmp/bilipai-subtitles-captured"
            fi
          fi
          break
        fi
        sleep 1
      done
      if ! wait "$test_pid"; then
        local_status=1
        # Preserve the app exception and stack if the simulator terminated it.
        for report in "$HOME"/Library/Logs/DiagnosticReports/BiliPai-*.ips; do
          if [[ -f "$report" ]]; then cp "$report" build/player-crash.ips; fi
        done
        xcrun simctl spawn "$udid" log show --last 6m --style compact \
          --predicate 'process == "BiliPai" AND (messageType == error OR messageType == fault OR eventMessage CONTAINS[c] "exception")' \
          > build/player-failure.log 2>&1 || true
      fi
      if ! run_player_test testPlayerSurface; then local_status=1; fi
      viewport_data="$(xcrun simctl get_app_container "$udid" "$id" data 2>/dev/null || true)"
      if [[ -n "$viewport_data" && -s "$viewport_data/tmp/viewport-input.txt" ]]; then
        cat "$viewport_data/tmp/viewport-input.txt" | tee -a build/player-tests.log
      fi
      runner="$(xcrun simctl get_app_container "$udid" "$id.tests.xctrunner" data 2>/dev/null || true)"
      if [[ -n "$runner" && -s "$runner/tmp/surface-diagnostic.png" ]]; then
        cp "$runner/tmp/surface-diagnostic.png" "build/surface-diagnostic.png"
      fi
      for image in player-inline player-expanded player-drawer player-zoom; do
        if [[ -n "$runner" && -s "$runner/tmp/$image.png" ]]; then
          cp "$runner/tmp/$image.png" "build/$image.png"
        else
          echo "Missing $image.png screenshot from PlayerTests"
          local_status=1
        fi
      done
      if ! run_player_test testInlinePlayerCollapse; then local_status=1; fi
      runner="$(xcrun simctl get_app_container "$udid" "$id.tests.xctrunner" data 2>/dev/null || true)"
      if [[ -n "$runner" && -s "$runner/tmp/inline-diagnostic.png" ]]; then
        cp "$runner/tmp/inline-diagnostic.png" "build/inline-diagnostic.png"
      fi
      if [[ -n "$runner" && -s "$runner/tmp/player-folded.png" ]]; then
        cp "$runner/tmp/player-folded.png" "build/player-folded.png"
      else
        echo "Missing player-folded.png from testInlinePlayerCollapse"
        local_status=1
      fi
      if ! run_player_test testLandscapeComments; then local_status=1; fi
      runner="$(xcrun simctl get_app_container "$udid" "$id.tests.xctrunner" data 2>/dev/null || true)"
      if [[ -n "$runner" && -s "$runner/tmp/panel-diagnostic.png" ]]; then
        cp "$runner/tmp/panel-diagnostic.png" "build/panel-diagnostic.png"
      fi
      for image in comments-right comments-left; do
        if [[ -n "$runner" && -s "$runner/tmp/$image.png" ]]; then
          cp "$runner/tmp/$image.png" "build/$image.png"
        else
          echo "Missing $image.png screenshot from testLandscapeComments"
          local_status=1
        fi
      done
      if [[ "$captured" != 1 ]]; then
        local_status=1
        capture_screen build/subtitles-diagnostic.png
      fi
      grep -F 'Subtitles passed:' build/subtitles-check.txt || local_status=1
      if [[ "$stage" == "verify-player" ]]; then
        for test in testBilingualFullScreen testPlayerSurface testInlinePlayerCollapse testLandscapeComments; do
          grep -F "$test]' passed" build/player-tests.log || local_status=1
        done
        exit "$local_status"
      fi
    fi
    for test in testSMSInput testWebSMSSubmit; do
      if ! run_player_test "$test"; then local_status=1; fi
    done
    if ! run_player_test testPlayerActions; then local_status=1; fi
    runner="$(xcrun simctl get_app_container "$udid" "$id.tests.xctrunner" data 2>/dev/null || true)"
    for image in player-actions player-actions-large player-comments player-introduction comment-reply; do
      if [[ -n "$runner" && -s "$runner/tmp/$image.png" ]]; then
        cp "$runner/tmp/$image.png" "build/$image.png"
      else
        echo "Missing $image.png from testPlayerActions"
        local_status=1
      fi
    done
    if ! run_player_test testSeasonSections; then local_status=1; fi
    runner="$(xcrun simctl get_app_container "$udid" "$id.tests.xctrunner" data 2>/dev/null || true)"
    if [[ -n "$runner" && -s "$runner/tmp/season-preview.png" ]]; then
      cp "$runner/tmp/season-preview.png" "build/season-preview.png"
    else
      echo "Missing season-preview.png from testSeasonSections"
      local_status=1
    fi
    if ! run_player_test testVideoQueueRestart; then local_status=1; fi
    runner="$(xcrun simctl get_app_container "$udid" "$id.tests.xctrunner" data 2>/dev/null || true)"
    if [[ -n "$runner" && -s "$runner/tmp/queue-resume.png" ]]; then
      cp "$runner/tmp/queue-resume.png" "build/queue-resume.png"
    else
      echo "Missing queue-resume.png from testVideoQueueRestart"
      local_status=1
    fi
    for test in testBilingualFullScreen testPlayerSurface testInlinePlayerCollapse testLandscapeComments testSMSInput testWebSMSSubmit testPlayerActions testSeasonSections testVideoQueueRestart; do
      grep -F "$test]' passed" build/player-tests.log || local_status=1
    done
    tail -40 build/player-tests.log
    if [[ "$stage" == "verify-actions" ]]; then exit "$local_status"; fi
    continue
  fi
  if [[ "$page" == "fixture" ]]; then
    temp="$(xcrun simctl get_app_container "$udid" "$id" data)/tmp"
    mkdir -p "$temp"
    cp Android/app/src/debug/assets/player_speed_{video.mp4,standard.m4a,hires.flac} "$temp/"
    cp Android/app/src/debug/assets/player_parity_en.mp4 "$temp/"
  fi
  sim_launch --terminate-running-process "$udid" "$id" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN --ci-preview "--$page" | tee "build/$page-pid.txt"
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
  if [[ "$page" == "fixture" || "$page" == "recovery" ]]; then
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
  if [[ "$page" == "fixture" ]]; then
    : > build/fixture-cold-job.txt
    if ! cold_replay --fixture-cold fixture-cold fixture-cold-job.txt "$next_pid"; then
      echo "::error::Pinned local cold replay failed"
      local_status=1
    fi
  fi
done
grep -F 'Recovery passed:' build/recovery-check.txt || local_status=1
grep -F 'Branch passed:' build/branch-check.txt || local_status=1
grep -F 'Fixture passed:' build/fixture-check.txt || local_status=1
if [[ "$stage" == "verify-samples" ]]; then exit "$local_status"; fi
grep -F 'Subtitles passed:' build/subtitles-check.txt || local_status=1
if [[ "$local_status" != 0 ]]; then echo "::error::Local simulator playback checks failed"; fi
grep -F 'Playback passed:' build/playback-check.txt
result="$(xcrun simctl get_app_container "$udid" "$id" data)/tmp/offline-warm-check.txt"
for n in {1..165}; do
  [[ -s "$result" ]] && break
  sleep 1
done
cat "$result" | tee build/offline-warm-check.txt
grep -F 'Warm replay passed:' build/offline-warm-check.txt
cold_replay --public-cold offline jobs.txt "$next_pid"
grep -F 'Offline passed:' build/offline-check.txt
exit "$local_status"
