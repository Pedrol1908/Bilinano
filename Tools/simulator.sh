#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
stage="${1:-all}"
# Export the second resolution before booting the simulator, without a
# competing video decoder. Record both inputs to the local HTTP test.
if [[ "$stage" == "rendition" || "$stage" == "all" ]]; then
  source_path=app/src/debug/assets/player_speed_video.mp4
  pin=$(python3 -c 'import json; print(json.load(open("Tools/upstream.json"))["commit"])')
  [[ "$(git -C Android rev-parse HEAD)" == "$pin" ]]
  [[ "$(git hash-object --no-filters "Android/$source_path")" == "$(git -C Android rev-parse "$pin:$source_path")" ]]
  xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx15.0" \
    Tools/rendition.swift -o build/rendition
  build/rendition
  shasum -a 256 "Android/$source_path" build/player_speed_scaled.mp4 | tee build/rendition.sha256
  if [[ "$stage" == "rendition" ]]; then exit 0; fi
fi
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
  verify-player|verify-surface|verify-handoff|verify-actions) pages=(subtitles) ;;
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
  rm -f build/http-port.txt "$temp/http-port.txt" "$temp/loopback-check.txt" || return 1
  # Both the original and the larger rendition must belong to this run.
  shasum -a 256 -c build/rendition.sha256 || return 1
  python3 -u Tools/sample_http.py > build/http-trace.txt 2>&1 &
  sample_pid=$!
  for n in {1..90}; do
    if ! kill -0 "$sample_pid" 2>/dev/null; then
      echo "Loopback server exited before port publication"
      tail -n 12 build/http-trace.txt
      return 1
    fi
    if [[ -s build/http-port.txt ]]; then
      if ! grep -Eq '^[1-9][0-9]{0,4}$' build/http-port.txt || (( $(<build/http-port.txt) > 65535 )); then
        echo "Loopback server published an invalid port"
        return 1
      fi
      cp build/http-port.txt "$temp/http-port.txt" || return 1
      echo "Loopback server ready on poll $n"
      return 0
    fi
    sleep 1
  done
  echo "Loopback port missing after 90 polls"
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
# Exercise real push/pop and two cached parts. Only AVKit delegate events are simulated.
check_portrait_output() {
  local root pid tag n
  root="$(xcrun simctl get_app_container "$udid" "$id" data)/tmp" || return 1
  [[ -s "$root/player_portrait.mp4" && ! -e "$root/portrait-output-check.txt" ]] || return 1
  for tag in large inline; do
    [[ ! -e "$root/portrait-$tag-ready-check.txt" && ! -e "$root/portrait-$tag-captured.txt" ]] || return 1
  done
  sim_launch --terminate-running-process "$udid" "$id" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN \
    --ci-preview --portrait-output | tee build/portrait-pid.txt || return 1
  pid=$(awk -F': ' '/io.github.pedrol1908.bilipai/ {print $2}' build/portrait-pid.txt | tail -1)
  [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 1
  for tag in large inline; do
    for n in {1..60}; do
      [[ -s "$root/portrait-$tag-ready-check.txt" || -s "$root/portrait-output-check.txt" ]] && break
      sleep 1
    done
    if ! grep -Fx "Visible $pid" "$root/portrait-$tag-ready-check.txt"; then
      capture_screen build/portrait-diagnostic.png || true
      break
    fi
    capture_screen "build/portrait-$tag.png" || return 1
    ps -ww -p "$pid" -o comm= | grep -F "/$udid/" | grep -F 'BiliPai.app/BiliPai' || return 1
    printf "%s" "$pid" > "$root/portrait-$tag-captured.txt"
  done
  for n in {1..55}; do
    [[ -s "$root/portrait-output-check.txt" ]] && break
    sleep 1
  done
  cat "$root/portrait-output-check.txt" | tee build/portrait-output-check.txt || return 1
  ps -ww -p "$pid" -o pid=,comm= | tee build/portrait-job.txt | grep -F 'BiliPai.app/BiliPai' || return 1
  grep -F "Portrait passed: pid=$pid size=90x160 paused=2 playing=5 plays=1 " build/portrait-output-check.txt
}
picture_process_matches() {
  ps -ww -p "$1" -o comm= | grep -F "/$udid/" | grep -Fq 'BiliPai.app/BiliPai'
}
capture_returned_picture() {
  local root="$1" pid="$2" n
  # Simulator launches can be slow. Wait for the app's atomic ready record,
  # never substitute the diagnostic image or acknowledge an expired process.
  for n in {1..180}; do
    [[ ! -s "$root/picture-check.txt" ]] || return 1
    if [[ -s "$root/picture-ready-check.txt" ]]; then
      [[ "$(<"$root/picture-ready-check.txt")" == "Visible $pid" ]] || return 1
      picture_process_matches "$pid" || return 1
      capture_screen build/picture-restored.png || return 1
      [[ -s build/picture-restored.png && ! -s "$root/picture-check.txt" ]] || return 1
      picture_process_matches "$pid" || return 1
      printf "%s" "$pid" > "$root/picture-captured.txt" || return 1
      echo "Picture captured: pid=$pid poll=$n"
      return 0
    fi
    kill -0 "$pid" 2>/dev/null || return 1
    sleep 1
  done
  echo "::error::No picture-ready record for pid=$pid"
  return 1
}
check_picture_return() {
  local root pid n
  root="$(xcrun simctl get_app_container "$udid" "$id" data)/tmp" || return 1
  for file in picture-ready-check picture-captured picture-check; do
    [[ ! -e "$root/$file.txt" ]] || return 1
  done
  sim_launch --terminate-running-process "$udid" "$id" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN \
    --ci-preview --picture-check | tee build/picture-pid.txt || return 1
  pid=$(awk -F': ' '/io.github.pedrol1908.bilipai/ {print $2}' build/picture-pid.txt | tail -1)
  [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 1
  local captured=0
  if capture_returned_picture "$root" "$pid"; then
    captured=1
  else
    capture_screen build/picture-diagnostic.png || true
  fi
  for n in {1..65}; do
    [[ -s "$root/picture-check.txt" ]] && break
    kill -0 "$pid" 2>/dev/null || break
    sleep 1
  done
  cat "$root/picture-check.txt" | tee build/picture-check.txt || return 1
  ps -p "$pid" -o pid=,comm= | tee build/picture-job.txt | grep -F BiliPai || return 1
  [[ "$captured" == 1 ]] || return 1
  grep -F "Picture passed: callbacks simulated pid=$pid replies=10100 " build/picture-check.txt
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
    # The previous AVKit scene and its test runner can still be exiting after
    # xcodebuild returns. Never overlap two launches or reuse a failed run.
    wait_for_player_exit() {
      local name="$1" pending pass=0 n
      xcrun simctl terminate "$udid" "$id" >/dev/null 2>&1 || true
      xcrun simctl terminate "$udid" "$id.tests.xctrunner" >/dev/null 2>&1 || true
      xcrun simctl bootstatus "$udid" -b || return 1
      for n in {1..20}; do
        pending="$(ps -axww -o pid=,comm= | awk -v device="/$udid/" '
          index($0,device) && /\/(BiliPai\.app\/BiliPai|BiliPaiUITests-Runner\.app\/BiliPaiUITests-Runner)[[:space:]]*$/ { print $1 }')" || return 1
        if [[ -z "$pending" ]]; then
          pass=$((pass+1))
          if [[ "$pass" -eq 2 ]]; then
            echo "Previous app and runner exited before $name" >> build/player-tests.log
            return 0
          fi
        else
          pass=0
        fi
        sleep 1
      done
      echo "Simulator player still exiting before $name: $pending" | tee -a build/player-tests.log
      return 1
    }
    run_player_test() {
      local name="$1"
      wait_for_player_exit "$name" || return 1
      echo "Starting $name"
      touch "build/launch-$name.start" || return 1
      local status=0
      xcodebuild test-without-building -project BiliPai.xcodeproj -scheme PlayerChecks \
        -destination "platform=iOS Simulator,id=$udid" -derivedDataPath build/sim \
        -parallel-testing-enabled NO "-only-testing:BiliPaiUITests/PlayerTests/$name" \
        >> build/player-tests.log 2>&1 || status=$?
      echo "Finished $name with status $status"
      tail -16 build/player-tests.log
      if [[ "$status" != 0 ]]; then
        # Preserve the evidence immediately, before any other launch.
        capture_screen "build/launch-$name.png" || true
        xcrun simctl spawn "$udid" log show --last 4m --style compact \
          --predicate '(process == "BiliPai" OR process == "BiliPaiUITests-Runner" OR eventMessage CONTAINS "io.github.pedrol1908.bilipai") AND (messageType == error OR messageType == fault OR eventMessage CONTAINS[c] "launch")' \
          > "build/launch-$name.log" 2>&1 || true
        for report in "$HOME"/Library/Logs/DiagnosticReports/BiliPai-*.ips; do
          if [[ -f "$report" && "$report" -nt "build/launch-$name.start" ]]; then cp "$report" "build/launch-$name.ips"; fi
        done
      fi
      return "$status"
    }
    run_screen_test() {
      local case_name="$1" diagnostic="$2" runner image
      shift 2
      run_player_test "$case_name" || local_status=1
      runner="$(xcrun simctl get_app_container "$udid" "$id.tests.xctrunner" data 2>/dev/null || true)"
      if [[ -n "$runner" && -n "$diagnostic" && -s "$runner/tmp/$diagnostic-diagnostic.png" ]]; then
        cp "$runner/tmp/$diagnostic-diagnostic.png" build/
      fi
      for image in "$@"; do
        if [[ -n "$runner" && -s "$runner/tmp/$image.png" ]]; then
          cp "$runner/tmp/$image.png" build/
        else
          echo "Missing $image.png from $case_name"
          local_status=1
        fi
      done
    }
    collect_bullet_trace() {
      local target
      target="$(xcrun simctl get_app_container "$udid" "$id" data 2>/dev/null || true)"
      if [[ -n "$target" && -s "$target/tmp/bullet-host.txt" ]]; then
        {
          echo "Bullet trace $1"
          cat "$target/tmp/bullet-host.txt"
          echo "Bullet trace end"
        } | tee -a build/player-tests.log
      else
        echo "Missing bullet overlay state for $1"
        local_status=1
      fi
    }
    if [[ "$stage" != "verify-actions" && "$stage" != "verify-handoff" ]]; then
      : > build/player-tests.log
      run_player_test testBilingualFullScreen &
      test_pid=$!
      captured=0
      for n in {1..160}; do
        if ! kill -0 "$test_pid" 2>/dev/null; then break; fi
        result="$(xcrun simctl get_app_container "$udid" "$id" data 2>/dev/null || true)/tmp/subtitles-check.txt"
        if [[ -s "$result" ]]; then
          cat "$result" | tee build/subtitles-check.txt
          # Scope the sample to the app that reported this subtitle run. A
          # system-wide ps scan may omit the full path on a loaded runner.
          subtitle_pid="$(sed -nE 's/^Subtitles passed: .* full screen\. pid=([1-9][0-9]*) .*/\1/p' "$result")"
          if [[ ! "$subtitle_pid" =~ ^[1-9][0-9]*$ ]]; then
            echo "Missing subtitle process identifier"
            local_status=1
            break
          fi
          subtitle_process() {
            ps -ww -p "$subtitle_pid" -o pid=,comm= | grep -F "/$udid/" | grep -E '/BiliPai\.app/BiliPai[[:space:]]*$'
          }
          if ! before="$(subtitle_process)"; then
            echo "Subtitle app $subtitle_pid missing before screenshot"
            local_status=1
            break
          fi
          capture_screen build/subtitles.png
          if after="$(subtitle_process)" && [[ "$before" == "$after" && -s build/subtitles.png ]]; then
            runner="$(xcrun simctl get_app_container "$udid" "$id.tests.xctrunner" data 2>/dev/null || true)"
            if [[ -n "$runner" && -d "$runner/tmp" ]]; then
              printf '%s\n' "$after" | tee -a build/jobs.txt
              touch "$runner/tmp/bilipai-subtitles-captured"
              captured=1
            fi
          else
            echo "Subtitle app $subtitle_pid changed during screenshot"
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
      run_screen_test testPlayerSurface surface player-inline player-expanded player-drawer player-zoom player-dm-opening player-dm-chapter player-dm-held
      grep -Fx 'Danmaku screen verified ordinary expiry, mode 7 seek and pause' build/player-tests.log || local_status=1
      collect_bullet_trace testPlayerSurface
      viewport_data="$(xcrun simctl get_app_container "$udid" "$id" data 2>/dev/null || true)"
      if [[ -n "$viewport_data" && -s "$viewport_data/tmp/viewport-input.txt" ]]; then
        cat "$viewport_data/tmp/viewport-input.txt" | tee -a build/player-tests.log
      fi
      if [[ "$captured" != 1 ]]; then
        local_status=1
        capture_screen build/subtitles-diagnostic.png
      fi
      grep -F 'Subtitles passed:' build/subtitles-check.txt || local_status=1
      if [[ "$stage" == "verify-surface" ]]; then
        for test in testBilingualFullScreen testPlayerSurface; do
          grep -F "$test]' passed" build/player-tests.log || local_status=1
        done
        exit "$local_status"
      fi
    fi
    if [[ "$stage" != "verify-actions" ]]; then
      run_screen_test testInlinePlayerCollapse inline player-folded
      collect_bullet_trace testInlinePlayerCollapse
      run_screen_test testLandscapeComments panel comments-right comments-left
      touch build/mini-started
      run_screen_test testMiniPlayback mini player-mini player-restored
      if ! grep -Fq "testMiniPlayback]' passed" build/player-tests.log; then
        for report in "$HOME"/Library/Logs/DiagnosticReports/BiliPai-*.ips; do
          if [[ -f "$report" && "$report" -nt build/mini-started ]]; then cp "$report" build/mini-crash.ips; fi
        done
        xcrun simctl spawn "$udid" log show --last 6m --style compact \
          --predicate 'process == "BiliPai" AND (messageType == error OR messageType == fault OR eventMessage CONTAINS[c] "exception")' \
          > build/mini-failure.log 2>&1 || true
        if [[ ! -s build/mini-diagnostic.png ]]; then capture_screen build/mini-launch-diagnostic.png || true; fi
      fi
      mini_root="$(xcrun simctl get_app_container "$udid" "$id" data 2>/dev/null || true)"
      if [[ -n "$mini_root" && -s "$mini_root/tmp/mini-check.txt" ]]; then
        cat "$mini_root/tmp/mini-check.txt" | tee build/mini-check.txt | tee -a build/player-tests.log
        grep -Eq '^Mini [A-F0-9-]+ closed v=0 a=0 plays=1$' build/mini-check.txt || local_status=1
      else
        echo "Missing mini playback trace"
        local_status=1
      fi
      if [[ "$stage" == "verify-player" || "$stage" == "verify-handoff" ]]; then
        for test in testBilingualFullScreen testPlayerSurface testInlinePlayerCollapse testLandscapeComments testMiniPlayback; do
          grep -F "$test]' passed" build/player-tests.log || local_status=1
        done
        exit "$local_status"
      fi
    fi
    for test in testSMSInput testWebSMSSubmit; do
      if ! run_player_test "$test"; then local_status=1; fi
    done
    run_screen_test testPlayerActions "" player-actions player-actions-large player-comments player-introduction comment-reply
    run_screen_test testSeasonSections "" season-preview
    run_screen_test testVideoQueueRestart "" queue-resume
    # A later XCTest launch can follow several terminations. Never assume the
    # temporary media files survived or accept changed bytes from an older run.
    prepare_story_samples() {
      local root file original
      root="$(xcrun simctl get_app_container "$udid" "$id" data)" || return 1
      [[ -n "$root" && -d "$root/tmp" ]] || return 1
      for file in player_portrait.mp4 player_speed_standard.m4a; do
        original="Android/app/src/debug/assets/$file"
        [[ -s "$original" ]] || return 1
        if [[ ! -e "$root/tmp/$file" ]]; then cp "$original" "$root/tmp/$file" || return 1; fi
        cmp -s "$original" "$root/tmp/$file" || return 1
      done
    }
    if prepare_story_samples; then
      run_screen_test testStoryPager story story-paused story-next
    else
      echo "Missing or inconsistent local story samples"
      local_status=1
    fi
    for test in testBilingualFullScreen testPlayerSurface testInlinePlayerCollapse testLandscapeComments testMiniPlayback testSMSInput testWebSMSSubmit testPlayerActions testSeasonSections testVideoQueueRestart testStoryPager; do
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
    cp Android/app/src/debug/assets/player_portrait.mp4 "$temp/"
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
  if [[ "$page" == "branch" ]]; then
    if ! check_portrait_output; then
      echo "::error::Portrait output resize or return failed"
      local_status=1
    fi
    if ! check_picture_return; then
      echo "::error::Picture restore delegate check failed"
      local_status=1
    fi
  fi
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
