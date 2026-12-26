"""Check an extracted device artifact and the matching simulator results, Python 3.9+.

The module is importable for isolated tests. Running it as a script performs the
delivery check; importing it has no command-line or filesystem side effects.
"""
import argparse
from dataclasses import dataclass
import hashlib
import os
from pathlib import Path
import plistlib
import re
import struct
import subprocess
import sys
import zipfile
import zlib

ROOT = Path(__file__).resolve().parents[1]
PAGES = (
    "home fixture recovery loopback branch subtitles sms password discovery settings "
    "aicu authors notices push welcome plugins playback offline"
).split()
CHECKS = "plugin fixture recovery loopback branch subtitles playback offline".split()
CASES = ["testBilingualFullScreen", "testPlayerSurface", "testSMSInput", "testWebSMSSubmit"]
CONTROLS = ("player-inline", "player-expanded", "player-drawer")
ASSETS = ("low.mp4", "high.mp4", "sound.m4a")
CURRENT_FIXTURE_MARKER = "local sponsor two-track mute, volume restore and undo skip"
LEGACY_FIXTURE_MARKER = "local sponsor two-track mute and volume restore"


class PNGError(ValueError):
    """The PNG container or its eXIf orientation metadata is not trustworthy."""


@dataclass(frozen=True)
class PNGInfo:
    width: int
    height: int
    orientation: object = None
    exif_chunks: int = 0

    @property
    def display_width(self):
        return self.height if self.orientation in (5, 6, 7, 8) else self.width

    @property
    def display_height(self):
        return self.width if self.orientation in (5, 6, 7, 8) else self.height


def exif_orientation(block):
    """Read TIFF Orientation (tag 274) from a PNG eXIf chunk.

    Both little-endian (II) and big-endian (MM) TIFF headers are accepted.
    Missing Orientation is equivalent to 1. Corrupt metadata, duplicate
    Orientation entries, wrong field types and invalid values raise PNGError.
    """
    if len(block) < 8:
        raise PNGError("truncated eXIf header")
    byte_order = block[:2]
    if byte_order == b"II":
        order = "<"
    elif byte_order == b"MM":
        order = ">"
    else:
        raise PNGError("invalid TIFF byte order")
    magic, offset = struct.unpack_from(order + "HI", block, 2)
    if magic != 42 or offset < 8 or offset + 2 > len(block):
        raise PNGError("invalid TIFF header")
    count = struct.unpack_from(order + "H", block, offset)[0]
    directory_end = offset + 2 + count * 12
    if directory_end + 4 > len(block):
        raise PNGError("truncated TIFF directory")
    orientation = None
    for index in range(count):
        entry = offset + 2 + index * 12
        tag, kind, number = struct.unpack_from(order + "HHI", block, entry)
        if tag != 274:
            continue
        if orientation is not None:
            raise PNGError("duplicate TIFF Orientation")
        if kind != 3 or number != 1:
            raise PNGError("invalid TIFF Orientation field")
        value = struct.unpack_from(order + "H", block, entry + 8)[0]
        if not 1 <= value <= 8:
            raise PNGError("invalid TIFF Orientation value")
        orientation = value
    return orientation


def inspect_png(data):
    """Validate PNG CRCs and structure, returning pixel size and orientation."""
    if not isinstance(data, (bytes, bytearray)):
        raise PNGError("not bytes")
    data = bytes(data)
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        raise PNGError("not a PNG")
    position = 8
    image = False
    header = False
    orientation = None
    exif_chunks = 0
    while position + 12 <= len(data):
        length, kind = struct.unpack_from(">I4s", data, position)
        end = position + 8 + length
        if end + 4 > len(data):
            raise PNGError("truncated PNG chunk")
        crc = struct.unpack_from(">I", data, end)[0]
        if (zlib.crc32(data[position + 4:end]) & 0xFFFFFFFF) != crc:
            raise PNGError("PNG CRC mismatch")
        payload = data[position + 8:end]
        if position == 8:
            if kind != b"IHDR" or length != 13:
                raise PNGError("missing IHDR")
            width, height = struct.unpack_from(">II", payload)
            if min(width, height) < 640:
                raise PNGError("unexpected screenshot dimensions")
            header = True
        elif kind == b"IHDR":
            raise PNGError("duplicate IHDR")
        if kind == b"IDAT" and length:
            image = True
        if kind == b"eXIf":
            exif_chunks += 1
            if exif_chunks > 1:
                raise PNGError("duplicate eXIf chunk")
            orientation = exif_orientation(payload)
        position = end + 4
        if kind == b"IEND":
            if length != 0 or not image or not header or position != len(data):
                raise PNGError("invalid IEND")
            return PNGInfo(width, height, orientation, exif_chunks)
    raise PNGError("incomplete PNG")


def fixture_audio_problem(text, build):
    """Return an explanation when the build's required fixture actions are absent."""
    if build < 131:
        return None
    required = CURRENT_FIXTURE_MARKER if build >= 133 else LEGACY_FIXTURE_MARKER
    pattern = re.compile(r"(?:^|[\s:])" + re.escape(required) + r"(?=,|\.|;|$)")
    if pattern.search(text):
        return None
    return "Local segment audio check is missing required actions for build %d: %s" % (build, required)


class Report:
    def __init__(self):
        self.problems = []
        self.lines = []

    def fail(self, message):
        self.problems.append(message)
        return False

    def expect(self, condition, message):
        if not condition:
            return self.fail(message)
        return True

    def note(self, message):
        self.lines.append(message)
        print(message)

    def read(self, path):
        if not path.is_file():
            self.fail("Missing verification file: %s" % path)
            return None
        try:
            return path.read_text(encoding="utf-8").strip()
        except (OSError, UnicodeError) as error:
            self.fail("Unreadable verification file: %s (%s)" % (path, error))
            return None

    def png(self, path):
        if not path.is_file():
            self.fail("Missing screenshot: %s" % path)
            return None, None
        try:
            data = path.read_bytes()
            return data, inspect_png(data)
        except (OSError, PNGError) as error:
            self.fail("Invalid PNG %s: %s" % (path, error))
            return None, None


def _player_png(report, preview, name, hashes):
    data, info = report.png(preview / (name + ".png"))
    if info is None:
        return
    digest = hashlib.sha256(data).hexdigest()
    if digest in hashes:
        report.fail("Duplicate screenshot content: %s matches %s" % (name + ".png", hashes[digest]))
    else:
        hashes[digest] = name + ".png"
    report.note("  [显示尺寸] %s %d × %d" % (name + ".png", info.display_width, info.display_height))
    if name in ("player-inline", "player-actions", "player-actions-large", "player-comments", "player-introduction", "season-preview", "comment-reply", "queue-resume", "player-folded", "player-mini", "player-restored", "picture-restored", "portrait-large", "portrait-inline", "story-paused", "story-next"):
        report.expect(info.orientation in (None, 1), "Unexpected inline screenshot orientation: %s" % name)
        report.expect(info.display_width < info.display_height, "Player screenshot direction mismatch: " + name)
    else:
        # Native landscape pixels (no rotation) or XCUIScreen's portrait buffer
        # with Orientation 8 are both valid. Orientation 6 would turn the picture
        # the wrong way even though its raw width and height are also swapped.
        report.expect(info.orientation in (None, 1, 8), "Unexpected fullscreen screenshot orientation: %s" % name)
        report.expect(info.display_width > info.display_height, "Player screenshot direction mismatch: " + name)


def verify_cold(preview, report, jobs, hashes):
    _, info = report.png(preview / "fixture-cold.png")
    if info is not None:
        digest = hashlib.sha256((preview / "fixture-cold.png").read_bytes()).hexdigest()
        report.expect(digest not in hashes, "Duplicate screenshot content: fixture-cold.png")
        hashes[digest] = "fixture-cold.png"

    sample = report.read(preview / "fixture-cold-job.txt")
    match = re.fullmatch(r"\s*(\d+)\s+.+/BiliPai\.app/BiliPai\s*", sample or "")
    pids = [line.split()[0] for line in jobs if line.strip()]
    local_pid = match[1] if match else None
    report.expect(bool(local_pid) and local_pid not in pids, "Fixture cold process evidence mismatch")

    def check_replay(result, source, prefix, pid):
        pattern = (re.escape(prefix + " passed: cold source=" + source) +
                   r" pid=(\d+) bytes=([1-9]\d*) advances=(\d+) stage=offline api=0 video=0 audio=0 [^\n]*\bclock=(\d+)\b[^\n]*")
        m = re.fullmatch(pattern, result)
        report.expect(m is not None and m[1] == pid and int(m[3]) >= 3 and int(m[4]) >= 4 and
                      re.findall(r"\b(api|audio|video|clock|pid|advances|bytes|source|stage)=", result) ==
                      ["source","pid","bytes","advances","stage","api","video","audio","clock"],
                      prefix + " cold replay evidence mismatch")

    local = report.read(preview / "fixture-cold-check.txt")
    if local is not None:
        check_replay(local, "upstream", "Fixture cold", local_pid)
        report.note(local)
    # The primary checker reports a missing public replay, even after HTTP 412.
    if (preview / "offline-check.txt").is_file():
        public = report.read(preview / "offline-check.txt")
        check_replay(public or "", "public", "Offline", pids[-1] if len(pids) >= len(PAGES) else None)
    if (preview / "offline-check.txt").is_file() or (preview / "offline-warm-check.txt").is_file():
        warm = report.read(preview / "offline-warm-check.txt")
        if warm is not None:
            report.expect(re.fullmatch(r"Warm replay passed: bytes=[1-9]\d* danmakuSegments=\d+ captions=(?:true|false) stage=offline api=0 video=0 audio=0 [^\n]*\bclock=(?:[4-9]|\d{2,})\b[^\n]*", warm) is not None,
                          "Public warm cache replay evidence mismatch")


def verify_listen(preview, report, jobs, hashes):
    data, info = report.png(preview / "listen-resume.png")
    if info is not None:
        report.expect(hashlib.sha256(data).hexdigest() not in hashes, "Duplicate screenshot content: listen-resume.png")
        report.expect(info.display_width < info.display_height, "Listen screenshot must be portrait")
    lines = (report.read(preview / "listen-jobs.txt") or "").splitlines()
    samples = [re.fullmatch(r"\s*([1-9]\d*)\s+.+/BiliPai\.app/BiliPai\s*", line) for line in lines]
    pids = [s[1] for s in samples if s]
    cold = report.read(preview / "fixture-cold-job.txt") or ""
    used = {line.split()[0] for line in [*jobs, cold] if line.strip()}
    report.expect(len(lines) == len(pids) == len(set(pids)) == 2 and used.isdisjoint(pids),
                  "Listen requires two independent simulator processes")
    expected = 8
    for index, name in enumerate(["listen-seed", "listen-resume"]):
        result = report.read(preview / (name + "-check.txt")) or ""
        pattern = (name + r" passed: pid=([1-9]\d*) start=(\d+) position=(\d+) jump=(\d+) file=m4a "
                   r"stage=offline api=0 video=0 audio=0 separate=false quality=\d+ duration=\d+ clock=(\d+)\b[^\n]*")
        match = re.fullmatch(pattern, result)
        fields = re.findall(r"\b(pid|start|position|jump|file|stage|api|video|audio|separate|clock)=", result)
        valid = (match is not None and len(pids) == 2 and pids[index] == match[1] and
                 int(match[2]) == expected and expected <= int(match[3]) <= expected + 6 and
                 (index == 0 or int(match[4]) == expected) and match[3] == match[5] and
                 fields == "pid start position jump file stage api video audio separate clock".split())
        report.expect(valid, name + " playback evidence mismatch")
        if valid:
            expected = int(match[3])
            report.note(result)


def check_pause_sync(recovery):
    if not recovery or recovery.count("PauseSync ") != 1:
        return False
    match = re.search(r"\bPauseSync lag=(\d{3}) residual=(\d{1,2}) plays=0\. ", recovery)
    return bool(match and 130 <= int(match[1]) <= 170 and int(match[2]) <= 35)


def check_paused_output(recovery):
    if not recovery or recovery.count("Output ") != 1:
        return False
    found = re.search(r"\bOutput ms=([1-9]\d{1,4}) play=0 v=(\d{4,5})/(\d{4,5}) a=(\d{4,5})/(\d{4,5})\. ", recovery)
    if not found:
        return False
    elapsed, v1, v2, a1, a2 = map(int, found.groups())
    return (elapsed >= 80 and all(0 < value < 30000 for value in (v1, v2, a1, a2))
            and abs(v1 - v2) <= 100 and abs(a1 - a2) <= 100 and abs(v1 - a1) <= 650)


def check_pending_start(recovery, samples):
    if not recovery or recovery.count("Startup ") != 1:
        return False
    index = PAGES.index("recovery")
    if len(samples) <= index or not samples[index]:
        return False
    match = re.search(r"\bStartup pid=([1-9]\d*) ([^.]+)\. ", recovery)
    if not match or match[1] != samples[index][1]:
        return False
    names = ("pause", "unplug", "interruptedUnplug", "denied", "expired", "early", "late")
    signals = match[2].split()
    if len(signals) != len(names):
        return False
    for name, text in zip(names, signals):
        evidence = re.fullmatch(name + r"=([01])@([1-9]\d{3,4})", text)
        if not evidence:
            return False
        plays, position = map(int, evidence.groups())
        if name in ("early", "late"):
            if plays != 1 or not 2500 <= position < 30000:
                return False
        elif plays != 0 or not 1650 <= position <= 2350:
            return False
    return True


def check_portrait_output(trace, process, used):
    if not trace or not process:
        return False
    job = re.fullmatch(r"\s*([1-9]\d*)\s+.+/BiliPai\.app/BiliPai\s*", process)
    header = re.fullmatch(r"Portrait passed: pid=([1-9]\d*) size=90x160 paused=2 playing=5 plays=1 (.+)", trace.strip())
    if not job or not header or header[1] != job[1] or header[1] in used:
        return False
    entries = header[2].split()
    if len(entries) != 7:
        return False
    sizes = []
    for index, entry in enumerate(entries):
        record = re.fullmatch(str(index) + r"=(\d{2,4})/(\d{2,4})@(-?\d{1,5})", entry)
        if not record:
            return False
        wide, small, delta = map(int, record.groups())
        if small < 100 or wide <= small or (abs(delta) >= 50 if index < 2 else not 100 < delta < 30000):
            return False
        sizes.append((wide, small))
    return (all(abs(small - sizes[0][1]) <= 1 for _, small in sizes) and
            all(abs(sizes[index][0] - sizes[0][0]) <= 1 for index in (1, 2, 4, 6)) and
            abs(sizes[3][0] - sizes[5][0]) <= 1 and sizes[3][0] < sizes[0][0])


def check_caption_retry(text, samples):
    if not text or text.count("Caption retry=") != 1 or len(samples) < 6 or not samples[5]:
        return False
    hits = re.findall(r" full screen\. pid=([1-9]\d*) Caption retry=1/1/2 cid=2>3>2 offset=625 isolated=1 mixed=2\. "
                      r"Native selection=2 refreshed=2 off=0\.(?=\s|$)", text)
    return hits == [samples[5][1]] and text.count("Native selection=") == 1


def check_sponsor_snapshot(fixture, samples):
    if not fixture or fixture.count("Snapshot pid=") != 1 or len(samples) < 2 or not samples[1]:
        return False
    if fixture.count("Supplement saved=") != 1:
        return False
    row = re.search(r"\bSnapshot pid=([1-9]\d*) bytes=(\d{3,7}) rows=1 changed=0 corrupt=0 muted=2 restored=2\. "
                    r"Supplement saved=1 rollback=1 repeat=0\.(?=\s|$)", fixture)
    return bool(row and row[1] == samples[1][1] and 100 <= int(row[2]) <= 1_048_576)


def check_ambient(fixture, samples):
    """Two frames from the pinned item, then continued playback with the tap removed."""
    if not fixture or fixture.count("Ambient pid=") != 1 or len(samples) < 2 or not samples[1]:
        return False
    row = re.search(r"\bAmbient pid=([1-9]\d*) frames=(\d{1,5})/(\d{1,5}) "
                    r"blur=96x54 visible=2 released=1 dual=1 advance=(\d{1,5})\.(?=\s|$)", fixture)
    if not row or row[1] != samples[1][1]:
        return False
    first, second, advance = map(int, row.groups()[1:])
    return 14_000 <= first < second < 30_000 and 100 <= advance < 30_000 - second + 100


def check_exit_behavior(recovery, samples):
    if not recovery or recovery.count("Exit pid=") != 1 or len(samples) < 3 or not samples[2]:
        return False
    row = re.search(r"\bExit pid=([1-9]\d*) simulated=1 modes=5 keep=4 paused=(\d{4,5})/(\d{4,5}) "
                    r"plays=0 resumed=1\.(?=\s|$)", recovery)
    if not row or row[1] != samples[2][1]:
        return False
    video, audio = int(row[2]), int(row[3])
    return min(video, audio) > 1000 and max(video, audio) < 30000 and abs(video-audio) <= 50


def check_vibration(recovery, samples):
    if not recovery or recovery.count("Vibration pid=") != 1 or len(samples) < 3 or not samples[2]:
        return False
    row = re.search(r"\bVibration pid=([1-9]\d*) simulated=1 cid=1>2 reads=2 stale=0 "
                    r"times=(\d{4,5})/(\d{4,5})/(\d{4,5}) hits=1 stops=1 notices=1\.(?=\s|$)", recovery)
    if not row or row[1] != samples[2][1]:
        return False
    expected, actual, resumed = map(int, row.groups()[1:])
    return 6500 <= expected <= actual <= expected+250 and actual+150 < resumed < 30000


def check_hardware_keys(recovery, samples):
    rows = re.findall(r"\bKeyboard pid=([1-9]\d*) injected=1 paused=(\d{5})/(\d{4,5})/(\d{5}) "
                      r"twoTrackMute=1 volume=1 rate=2>1 frame=160x90 cid=1>2>1 edge=stop plays=3\.(?=\s|$)", recovery or "")
    if (len(rows) != 1 or recovery.count("Keyboard pid=") != 1 or len(samples) < 3 or
            not samples[2] or samples[2][1] != rows[0][0]):
        return False
    return all(abs(int(value)-target) <= 150 for value,target in zip(rows[0][1:], (15000,10000,20000)))


def check_media_faults(recovery, samples):
    if not recovery or recovery.count("Faults pid=") != 1 or len(samples) < 3 or not samples[2]:
        return False
    rows = re.findall(r"\bFaults pid=([1-9]\d*) injected=1 route=3>2>2 retry=1>stop "
                      r"paused=(\d{4})/(\d{4}) denied=401/412/-1013/-1012 paired=2 stale=0 "
                      r"manual=1@(\d{4,5}) cache=(\d{4}) offlineRetry=1 audioTimeout=1 removed=stop\.(?=\s|$)", recovery)
    if len(rows) != 1 or rows[0][0] != samples[2][1]:
        return False
    hi_res = re.findall(r"\bFlac pid=([1-9]\d*) injected=1 mirrors=2 selected=30251 actual=30232 "
                        r"video=kept advanced=(\d{3,5})\.(?=\s|$)", recovery)
    if (recovery.count("Flac pid=") != 1 or len(hi_res) != 1 or hi_res[0][0] != rows[0][0] or
            not 600 <= int(hi_res[0][1]) < 20000):
        return False
    video, audio, resumed, cached = map(int, rows[0][1:])
    return (abs(video - 7000) <= 150 and abs(audio - 7000) <= 200 and
            7550 <= resumed < 20000 and abs(cached - 9000) <= 150)


def check_media_keys(recovery, samples):
    found = re.findall(r"\bRemote pid=([1-9]\d*) simulated=1 bindings=9 pip=1 paused=(\d{4})/(\d{5})/(\d{4}) "
                       r"cid=1>2 next=(\d{3,5}) plays=2 stale=0 released=1\.", recovery)
    if len(found) != 1 or recovery.count("Remote pid=") != 1 or len(samples) < 3 or samples[2] is None:
        return False
    pid, a, b, c, advance = found[0]
    return (samples[2][1] == pid and 750 <= int(advance) < 30000 and
            all(abs(int(value) - target) <= 150 for value, target in zip((a, b, c), (3000, 18000, 3000))))


def check_quality_discovery(recovery, samples):
    rows = re.findall(r"\bTiers pid=(\d+) async=80 wait=80 variants=3 sound_id=30232 "
                      r"timeout_ms=(\d{4}) preserved=1 cancel=1\.", recovery)
    return (len(rows) == 1 and recovery.count("Tiers pid=") == 1 and len(samples) > 2 and
            samples[2] is not None and rows[0][0] == samples[2][1] and 1490 <= int(rows[0][1]) < 4000)


def check_picture_return(trace, process, used):
    if not trace or not process:
        return False
    info = re.fullmatch(r"\s*(\d+)\s+.+/BiliPai\.app/BiliPai\s*", process)
    sample = re.fullmatch(r"Picture passed: callbacks simulated pid=(\d+) replies=10100 "
                          r"clocks=(\d{4})/(\d{4})/(\d{4})/(\d{4}) plays=0 cid=1>2 next=(\d{4,5}) plays=1 released=1", trace.strip())
    if not info or not sample or sample[1] != info[1] or info[1] in used or int(info[1]) < 1:
        return False
    v, a, vv, aa, next_ms = map(int, sample.groups()[1:])
    return (max(abs(v-vv), abs(a-aa)) <= 50 and max(abs(v-6000), abs(vv-6000)) <= 160 and
            max(abs(a-6000), abs(aa-6000)) <= 210 and 2800 <= next_ms < 30000)


def check_mini_handoff(trace, log):
    """Match the two physical item clocks and the only explicit play across four hosts."""
    if not trace or not log:
        return False
    names = "detail float forward back playing paused restored again closed".split()
    lines = trace.splitlines()
    if len(lines) != len(names) or lines != [row for row in log.splitlines() if row.startswith("Mini ") and " plays=" in row]:
        return False
    session = None
    samples = []
    for index, (line, name) in enumerate(zip(lines, names)):
        row = re.fullmatch(r"Mini ([A-F0-9]{8}-(?:[A-F0-9]{4}-){3}[A-F0-9]{12}) (\w+) v=(\d{1,5}) a=(\d{1,5}) plays=(\d{1,3})", line)
        if not row or row[2] != name or int(row[5]) != (0 if index < 4 else 1):
            return False
        if session is not None and row[1] != session:
            return False
        session = row[1]
        v, a = int(row[3]), int(row[4])
        if max(v, a) > 30000 or abs(v - a) > (650 if name == "playing" else 240):
            return False
        samples.append((v, a))
    for (v, a), target in zip(samples[:4], (3000, 3000, 13000, 3000)):
        if abs(v - target) > 160 or abs(a - target) > 210:
            return False
    moving, paused = samples[4:6]
    if min(moving) < 3500 or moving[0] < 4100 or paused[0] + 50 < moving[0]:
        return False
    for restored in samples[6:8]:
        if any(abs(x - y) > 50 for x, y in zip(restored, paused)):
            return False
    return samples[-1] == (0, 0) and log.count("Mini handoff paused seek play pause restore auto close passed") == 1


def check_bullet_host(log):
    # Match both traces to the same processes that ran the existing gestures.
    sessions = {}
    for name in ("testPlayerSurface", "testInlinePlayerCollapse"):
        blocks = re.findall(r"^Bullet trace " + name + r"\n((?:Bullet host .*\n)+)Bullet trace end$", log, re.M)
        if len(blocks) != 1:
            return False
        rows = re.findall(r"^Bullet host pid ([1-9]\d*) (hidden|still|running) covered ([01]) return ([01]) frame ([01]) top (\d{1,4}) bottom (\d{1,4})$", blocks[0], re.M)
        if not rows or len(rows) != len(blocks[0].splitlines()) or len({r[0] for r in rows}) != 1:
            return False
        sessions[name] = rows
    surface, inline = sessions.values()
    if surface[0][0] == inline[0][0]:
        return False
    if not any(r[1:5] == ("still", "0", "1", "1") for r in surface):
        return False
    if not any(r[1] == "still" and int(r[5]) >= 40 and int(r[6]) >= 40 for r in surface):
        return False
    if any(r[2] == "1" and r[1] != "hidden" for r in inline):
        return False
    expected = iter([("running", "0"), ("hidden", "1"), ("running", "0"), ("hidden", "1"), ("still", "0")])
    required = next(expected)
    for row in inline:
        if row[1:3] == required:
            required = next(expected, None)
            if required is None:
                return True
    return False


def check_mini_gesture(log):
    marker = re.findall(r"^Mini gesture x=(\d{1,4})/(\d{1,4})/(\d{1,4}) width=(\d{1,4})/(\d{1,4})/(\d{1,4}) screen=(\d{1,4}) held$", log, re.M)
    if len(marker) != 1 or log.count("Mini gesture x=") != 1:
        return False
    right, left, resized, before, docked, after, screen = map(int, marker[0])
    return (right > left + 60 and 10 <= left <= 14 and abs(resized - left) <= 2
            and abs(before - docked) <= 1 and 168 <= before and after > docked + 8
            and right + before <= screen and resized + after <= screen)


def check_inline_pause(log):
    """Match the two genuine pauses to the fold test's process and both sample clocks."""
    pid = re.findall(r"^Bullet trace testInlinePlayerCollapse\nBullet host pid ([1-9]\d*) ", log, re.M)
    lines = [line for line in log.splitlines() if line.startswith("Inline tracks ")]
    if len(pid) != 1 or len(lines) != 2:
        return False
    samples = []
    for step, line in zip(("manual", "reopened"), lines):
        match = re.fullmatch(r"Inline tracks inline-ms " + step + " " + pid[0] + r" (\d{1,5}(?:/\d{1,5}){4})", line)
        if not match:
            return False
        sample = tuple(map(int, match[1].split("/")))
        fold, resume, manual, video, audio = sample
        if not 3000 < min(sample) <= max(sample) <= 29800:
            return False
        if abs(fold - resume) > 50 or manual - resume <= 100:
            return False
        if abs(manual - video) > 50 or abs(manual - audio) > 150:
            return False
        samples.append(sample)
    first, second = samples
    return first[:3] == second[:3] and all(abs(a - b) <= 50 for a, b in zip(first[3:], second[3:]))


def valid_viewport_swipe(log):
    """Match XCTest's paused clock to the recognizer's new, single contact."""
    summary = re.findall(r"^Viewport pinch percent (\d{1,3}) seek 8 -> (\d{2}) paused reset$", log, re.M)
    clock = re.findall(r"^Viewport clock after drag 00:(\d{2}) / 00:30$", log, re.M)
    if len(summary) != 1 or len(clock) != 1:
        return False
    zoom, reached = map(int, summary[0])
    if not (101 < zoom <= 500 and 10 <= reached <= 20 and reached == int(clock[0])):
        return False
    events = [line for line in log.splitlines() if line.startswith("Viewport input ")]
    seeks = [i for i, line in enumerate(events) if line.startswith("Viewport input seek ")]
    if len(seeks) != 1 or seeks[0] < 3:
        return False
    i = seeks[0]
    pair, release, single, seek = events[i-3:i+1]
    if not (pair.startswith("Viewport input down 2 at ") and release == "Viewport input pair released"
            and single.startswith("Viewport input down 1 at ")):
        return False
    match = re.fullmatch(r"Viewport input seek (\d+(?:\.\d+)?) -> (\d+(?:\.\d+)?) dx (\d+(?:\.\d+)?)", seek)
    if not match:
        return False
    start, end, dx = map(float, match.groups())
    return 8 <= start < 9 and reached <= end < reached + 1 and 0 < dx <= 200


def check_danmaku_frames(log):
    """Device-independent glyph coverage and motion measured by the UI test."""
    records = [line for line in (log or "").splitlines() if line.startswith("Danmaku screen ")]
    if len(records) != 4 or records[-1] != "Danmaku screen verified ordinary expiry, mode 7 seek and pause":
        return False
    number = r"([0-9]{1,6}(?:\.[0-9]{1,23})?(?:[eE][+-]?[0-9]{1,3})?)"
    samples = []
    for row, name, seconds in zip(records, ("opening", "chapter", "held"), ("0[23]", "08", "08")):
        match = re.fullmatch("Danmaku screen " + name + " 00:" + seconds + " / 00:30 white " + number +
                             " cyan " + number + " x " + number, row)
        if not match:
            return False
        white, cyan, position = map(float, match.groups())
        if not (0 <= white <= 0.15 and 0.001 <= cyan <= 0.15 and 0 <= position <= 1):
            return False
        samples.append((white, cyan, position))
    a, b, c = samples
    return (a[0] >= 0.001 and max(b[0], c[0]) < a[0] * 0.15 and 0.2 <= a[2] <= 0.5
            and 0.55 <= b[2] <= 0.8 and b[2] > a[2] + 0.16 and abs(b[2] - c[2]) <= 0.01
            and abs(c[1] - b[1]) <= b[1] * 0.20)


def check_story_pager(log):
    """Real Discovery navigation, a cancelled drag, background pause and two commits."""
    lines = [line for line in (log or "").splitlines() if line.startswith("Story pager ")]
    if len(lines) != 1:
        return False
    match = re.fullmatch(
        r"Story pager paused=([0-9]{1,5}) cancel=([0-9]{1,5}) foreground=([0-9]{1,5}) "
        r"resumed=([0-9]{1,5}) next=([0-9]{1,5}) back=([0-9]{1,5}) "
        r"loads=1,1,1,1,2,3 drags=0,1,1,1,2,3 rows=1,1,1,1,2,1", lines[0])
    if not match:
        return False
    paused, cancelled, foreground, resumed, next_page, returned = map(int, match.groups())
    return (500 <= paused < 30000 and 0 <= cancelled < 30000 and 0 <= foreground < 30000
            and abs(paused - cancelled) <= 100 and abs(paused - foreground) <= 100
            and foreground + 400 <= resumed < 30000 and 400 <= next_page < 30000 and 400 <= returned < 30000)


def verify_preview(preview, build, report=None):
    """Verify the simulator preview directory for a given project build number."""
    report = report or Report()
    preview = Path(preview)
    hashes = {}
    png_count = 0
    for name in PAGES:
        data, info = report.png(preview / (name + ".png"))
        if info is None:
            continue
        png_count += 1
        digest = hashlib.sha256(data).hexdigest()
        if digest in hashes:
            report.fail("Duplicate screenshot content: %s matches %s" % (name + ".png", hashes[digest]))
        else:
            hashes[digest] = name + ".png"
    controls = []
    if build >= 130:
        controls = ["player-inline", "player-expanded"]
    if build >= 133:
        controls.append("player-drawer")
    if build >= 134:
        controls.extend(["player-actions", "player-actions-large"])
    if build >= 139:
        controls.append("player-comments")
    if build >= 140:
        controls.append("player-introduction")
    if build >= 142:
        controls.append("season-preview")
    if build >= 143:
        controls.append("comment-reply")
    if build >= 144:
        controls.append("queue-resume")
    if build >= 145:
        controls.append("player-zoom")
    if build >= 146:
        controls.append("player-folded")
    if build >= 147:
        controls.extend(("comments-right", "comments-left"))
    if build >= 150:
        controls.extend(("player-mini", "player-restored"))
    if build >= 157:
        controls.extend(("story-paused", "story-next"))
    for name in controls:
        _player_png(report, preview, name, hashes)
    if build >= 158:
        _player_png(report, preview, "player-dm-opening", hashes)
        # A paused repeat may match the chapter image but not any other screen.
        prior = hashes.copy()
        _player_png(report, preview, "player-dm-chapter", hashes)
        _player_png(report, preview, "player-dm-held", prior)
    if build >= 131:
        fixture = report.read(preview / "fixture-check.txt")
        if fixture is not None:
            problem = fixture_audio_problem(fixture, build)
            if problem:
                report.fail(problem)
    recovery = report.read(preview / "recovery-check.txt")
    if recovery is not None and build >= 133:
        report.expect("three synchronized advances" in recovery,
                      "Missing three synchronized track advances after manual speed change")
    if recovery is not None and build >= 140:
        report.expect("manual pause and denied resumption" in recovery,
                      "Missing pause and denied resumption checks")
    jobs_text = report.read(preview / "jobs.txt")
    jobs = jobs_text.splitlines() if jobs_text is not None else []
    if jobs_text is not None:
        samples = [re.fullmatch(r"\s*(\d+)\s+.+/BiliPai\.app/BiliPai\s*", line) for line in jobs]
        pids = {s[1] for s in samples if s}
        if build >= 164:
            subtitle = report.read(preview / "subtitles-check.txt")
            report.expect(check_caption_retry(subtitle, samples), "Missing or inconsistent subtitle retry and part change")
        if build >= 165:
            report.expect(check_sponsor_snapshot(fixture, samples), "Missing or inconsistent offline sponsor attachment")
        if build >= 162:
            report.expect(check_ambient(fixture, samples), "Missing or inconsistent video frame and ambient output check")
        if build >= 149:
            if build >= 151:
                report.expect(check_pause_sync(recovery), "Missing or inconsistent paused sound correction")
            report.expect(check_paused_output(recovery),
                          "Missing or inconsistent paused output evidence")
            report.expect(check_pending_start(recovery, samples),
                          "Missing or inconsistent startup commands, timing or recovery process")
        if build >= 168:
            report.expect(check_exit_behavior(recovery, samples), "Missing or inconsistent exit behavior evidence")
        if build >= 167:
            report.expect(check_vibration(recovery, samples), "Missing or inconsistent vibration playback evidence")
        if build >= 156:
            report.expect(check_hardware_keys(recovery, samples), "Missing or inconsistent keyboard playback evidence")
        if build >= 155:
            report.expect(check_media_faults(recovery, samples), "Missing or inconsistent media timeout evidence")
        if build >= 153:
            report.expect(check_media_keys(recovery, samples), "Missing or inconsistent remote command evidence")
        if build >= 152:
            report.expect(check_quality_discovery(recovery, samples), "Missing or inconsistent quality discovery evidence")
        report.expect(len(pids) >= len(PAGES) and all(samples),
                      "Process evidence: %d distinct processes, expected at least %d BiliPai samples" % (len(pids), len(PAGES)))
    if build >= 135:
        verify_cold(preview, report, jobs, hashes)
    if build >= 136:
        verify_listen(preview, report, jobs, hashes)
    if build >= 151:
        _player_png(report, preview, "picture-restored", hashes)
        previous = [*jobs]
        for filename in ("listen-jobs.txt", "fixture-cold-job.txt"):
            previous.extend((report.read(preview / filename) or "").splitlines())
        used = {line.split()[0] for line in previous if line.strip()}
        report.expect(check_picture_return(report.read(preview / "picture-check.txt"),
                                           report.read(preview / "picture-job.txt"), used),
                      "Missing or inconsistent simulated picture restore evidence")
        if build >= 154:
            for tag in ("large", "inline"):
                _player_png(report, preview, "portrait-" + tag, hashes)
            used.update(line.split()[0] for line in (report.read(preview / "picture-job.txt") or "").splitlines() if line.strip())
            report.expect(check_portrait_output(report.read(preview / "portrait-output-check.txt"),
                                               report.read(preview / "portrait-job.txt"), used),
                          "Missing or inconsistent portrait resize evidence")
    launch = report.read(preview / "launch.txt")
    if launch is not None:
        report.expect("io.github.pedrol1908.bilipai" in launch, "Launch record mismatch")
    log = report.read(preview / "player-tests.log")
    if log is not None:
        required_cases = CASES + (["testPlayerActions"] if build >= 134 else [])
        if build >= 142:
            required_cases.append("testSeasonSections")
        if build >= 144:
            required_cases.append("testVideoQueueRestart")
            restarted = re.search(r"Video queue processes ([1-9][0-9]*) -> ([1-9][0-9]*)", log)
            report.expect(restarted is not None and restarted[1] != restarted[2],
                          "Video queue restore must run in a new process")
            report.expect(all(log.count(k) >= 2 for k in ("queue-current-102", "drawer-play-101", "queue-shuffle", "queue-loop")),
                          "Missing video queue selection and restart evidence")
        if build >= 145:
            gesture = re.search(r"^Viewport pinch percent (\d+) seek 8 -> (\d+) paused reset\s*$", log, re.M)
            report.expect(gesture is not None and 101 < int(gesture[1]) <= 500 and 10 <= int(gesture[2]) <= 20
                          and "pai-reset-zoom" in log, "Missing player pinch, paused seek or reset evidence")
        if build >= 143:
            report.expect(all(k in log for k in ("comment-reply-field", "comment-compose", "取消回复")),
                          "Missing direct reply and composer evidence")
        if build >= 146:
            report.expect(valid_viewport_swipe(log), "Missing or inconsistent contact and paused clock evidence")
            required_cases.append("testInlinePlayerCollapse")
            report.expect(all(k in log for k in ("pai-unfold", "pai-fold-play", "pai-tab-2", "pai-tab-0",
                          "Inline player collapsed, retained tabs, resumed own pause and preserved manual pause")),
                          "Missing collapsed player or pause ownership evidence")
        if build >= 147:
            required_cases.append("testLandscapeComments")
            gap = re.search(r"^Inline chapter gap points (-?\d{1,5})$", log, re.M)
            report.expect(gap is not None and -1 <= int(gap[1]) <= 24 and
                          "pai-chapter-card-8" in log and "pai-chapter-next" in log,
                          "Invalid collapsed chapter gap")
            panels = re.findall(r"^Landscape comments right (\d{1,5}) left (\d{1,5}) width (\d{1,5}) reopened latest paused$", log, re.M)
            positions = False
            if len(panels) == 1:
                right, left, width = map(int, panels[0])
                positions = 0 < left < width / 2 < right < width and right - left > 100
            report.expect(positions and all(k in log for k in ("pai-comments-side", "pai-comments-close",
                          "精选评论", "最新一条", "comment-sort")), "Missing fullscreen comment positions, sort or paused restore")
        if build >= 148:
            report.expect(check_bullet_host(log), "Missing or inconsistent bullet overlay transition evidence")
        if build >= 162:
            report.expect(check_inline_pause(log), "Missing or inconsistent inline dual-track pause clocks")
        if build >= 150:
            required_cases.append("testMiniPlayback")
            trace = report.read(preview / "mini-check.txt")
            report.expect(check_mini_handoff(trace, log), "Missing or inconsistent mini playback handoff evidence")
            if build >= 166:
                report.expect(check_mini_gesture(log), "Missing or inconsistent mini drag and pinch geometry")
        if build >= 157:
            required_cases.append("testStoryPager")
            report.expect(check_story_pager(log), "Missing or inconsistent story pager evidence")
        if build >= 158:
            report.expect(check_danmaku_frames(log), "Missing or inconsistent danmaku frame evidence")
        for case in required_cases:
            report.expect(case + "]' passed" in log and case + "]' failed" not in log,
                          "UI test missing or failed: " + case)
        successes = len(re.findall(r"\*\* TEST (?:EXECUTE )?SUCCEEDED \*\*", log))
        failures = re.search(r"\*\* TEST (?:EXECUTE )?FAILED \*\*", log)
        report.expect(successes >= len(required_cases) and failures is None,
                      "Independent UI test results incomplete or contain a failure")
        executions = log.count("** TEST EXECUTE SUCCEEDED **") + log.count("** TEST SUCCEEDED **")
        if build >= 37:
            report.expect(executions >= 3 and "** TEST EXECUTE FAILED **" not in log and "** TEST FAILED **" not in log,
                          "One or more independent UI tests did not finish successfully")
        if build >= 130:
            report.expect(executions >= 4 and "testPlayerSurface]' passed" in log,
                          "BiliPai player UI test did not pass")
    passed_checks = 0
    for key in CHECKS:
        result = report.read(preview / (key + "-check.txt"))
        if result is None:
            continue
        if key == "plugin":
            ok = result == "BPX and BiliPaiPlugin checks passed"
        else:
            ok = (result.startswith(key.capitalize() + " passed:") and
                  len(result.splitlines()) == 1 and
                  re.findall(r"\b(api|video|audio)=(-?\d+)\b", result) == [("api","0"),("video","0"),("audio","0")] and
                  re.search(r"\bclock=\d+", result) is not None)
        if report.expect(ok, key + " check did not pass"):
            passed_checks += 1
        report.note(result)
    if build >= 130:
        loopback = report.read(preview / "loopback-check.txt")
        if loopback is not None:
            report.expect(loopback.startswith("Loopback passed:"), "Local rendition switch failed")
        trace = report.read(preview / "http-trace.txt")
        if trace is not None:
            lines = trace.splitlines()
            report.expect("missing 404" in lines, "Missing loopback fault-injection 404")
            for asset in ASSETS:
                report.expect(any(line.startswith("/" + asset + " 206 ") for line in lines),
                              "Missing loopback range response 206 for " + asset)
    report.note("[模拟器] PNG %d/%d，通过的结果文件 %d/%d" % (png_count, len(PAGES), passed_checks, len(CHECKS)))
    return report


def verify_delivery(device, preview, root=ROOT, report=None):
    """Verify the extracted device package and matching simulator preview."""
    report = report or Report()
    device = Path(device)
    preview = Path(preview)
    root = Path(root)
    ipa = device / "BiliPai-unsigned.ipa"
    config_text = report.read(root / "BiliPai.xcconfig")
    config = dict(re.findall(r"^(\w+)\s*=\s*(\S+)\s*$", config_text or "", re.M))
    if config_text is not None:
        report.expect("MARKETING_VERSION" in config and "CURRENT_PROJECT_VERSION" in config and
                      "IPHONEOS_DEPLOYMENT_TARGET" in config, "BiliPai.xcconfig is incomplete")
    if not report.expect(ipa.is_file(), "Missing device IPA: %s" % ipa):
        return report
    try:
        sha = hashlib.sha256(ipa.read_bytes()).hexdigest()
    except OSError as error:
        report.fail("Cannot read device IPA: %s" % error)
        return report
    sums = report.read(device / "SHA256SUMS")
    if sums is not None:
        report.expect(sums.split() == [sha, ipa.name], "IPA SHA256SUMS mismatch")
    checked = subprocess.run([sys.executable, str(root / "Tools/check_ipa.py"), str(ipa)],
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                             encoding="utf-8", errors="replace",
                             env=dict(os.environ, PYTHONUTF8="1"))
    if checked.returncode:
        report.fail("check_ipa.py failed: " + (checked.stdout or "").strip())
    try:
        with zipfile.ZipFile(ipa) as bundle:
            info = plistlib.loads(bundle.read("Payload/BiliPai.app/Info.plist"))
        for key, setting in [("CFBundleShortVersionString", "MARKETING_VERSION"),
                             ("CFBundleVersion", "CURRENT_PROJECT_VERSION"),
                             ("MinimumOSVersion", "IPHONEOS_DEPLOYMENT_TARGET")]:
            if setting in config:
                report.expect(info.get(key) == config[setting], "%s does not match this checkout" % key)
    except (OSError, KeyError, ValueError, zipfile.BadZipFile, plistlib.InvalidFileException) as error:
        report.fail("Cannot inspect device IPA metadata: %s" % error)
    try:
        build = int(config.get("CURRENT_PROJECT_VERSION", "0"))
    except ValueError:
        report.fail("CURRENT_PROJECT_VERSION is not an integer")
        build = 0
    verify_preview(preview, build, report)
    if not report.problems:
        jobs_text = (preview / "jobs.txt").read_text(encoding="utf-8").strip()
        report.note("Verified %d simulator screenshots and %d process samples." %
                    (len(PAGES), len(jobs_text.splitlines())))
    report.note("Confirm the repository, branch, source commit and matching Actions run separately.")
    return report


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device", type=Path, help="folder with BiliPai-unsigned.ipa and SHA256SUMS")
    parser.add_argument("preview", type=Path, help="folder with the extracted iPhone-preview artifact")
    args = parser.parse_args(argv)
    report = verify_delivery(args.device, args.preview)
    if report.problems:
        for problem in report.problems:
            print("FAIL: " + problem, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
