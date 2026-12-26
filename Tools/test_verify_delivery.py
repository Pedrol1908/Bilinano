"""Isolated standard-library tests for Tools/verify_delivery.py.

The fixtures are synthetic PNGs and labelled result text only. No simulator,
network, account, or existing screenshot is touched.
"""
import contextlib
import io
import importlib.util
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
import zlib

ROOT = Path(__file__).resolve().parents[1]
MODULE_PATH = ROOT / "Tools" / "verify_delivery.py"


def load_verifier():
    spec = importlib.util.spec_from_file_location("verify_delivery_under_test", MODULE_PATH)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


V = load_verifier()


def chunk(kind, payload):
    return (struct.pack(">I", len(payload)) + kind + payload +
            struct.pack(">I", zlib.crc32(kind + payload) & 0xFFFFFFFF))


def exif_payload(orientation=8, order="<", duplicate=False, kind=3, count=1):
    entries = [(274, kind, count, orientation)]
    if duplicate:
        entries.append((274, kind, count, orientation))
    data = (b"II" if order == "<" else b"MM") + struct.pack(order + "HI", 42, 8)
    data += struct.pack(order + "H", len(entries))
    for tag, field_type, number, value in entries:
        data += struct.pack(order + "HHI", tag, field_type, number)
        if field_type == 3:
            data += struct.pack(order + "H", value) + b"\x00\x00"
        else:
            data += struct.pack(order + "I", value)
    return data + struct.pack(order + "I", 0)


def png_bytes(width=640, height=640, color=(10, 20, 30), orientation=None,
              order="<", duplicate_orientation=False, duplicate_chunk=False,
              corrupt_crc=False, raw_exif=None):
    signature = b"\x89PNG\r\n\x1a\n"
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    row = b"\x00" + bytes(color) * width
    compressed = zlib.compress(row * height, 6)
    output = signature + chunk(b"IHDR", ihdr)
    if raw_exif is not None:
        output += chunk(b"eXIf", raw_exif)
    elif orientation is not None:
        output += chunk(b"eXIf", exif_payload(orientation, order, duplicate_orientation))
    if duplicate_chunk:
        output += chunk(b"eXIf", exif_payload(1, order))
    idat = chunk(b"IDAT", compressed)
    if corrupt_crc:
        idat = idat[:-1] + bytes([idat[-1] ^ 0xFF])
    return output + idat + chunk(b"IEND", b"")


def write_preview(folder, build=133):
    folder = Path(folder)
    folder.mkdir(parents=True, exist_ok=True)
    for index, name in enumerate(V.PAGES):
        (folder / (name + ".png")).write_bytes(
            png_bytes(640, 640, color=(index + 1, 40 + index, 90 + index)))
    (folder / "player-inline.png").write_bytes(
        png_bytes(1206, 2622, color=(201, 11, 21), orientation=1, order="<"))
    (folder / "player-expanded.png").write_bytes(
        png_bytes(1206, 2622, color=(202, 12, 22), orientation=8, order="<"))
    (folder / "player-drawer.png").write_bytes(
        png_bytes(1206, 2622, color=(203, 13, 23), orientation=8, order=">"))
    current = ("Fixture passed: local sponsor two-track mute, volume restore and undo skip, "
               "BiliPai 30s MP4, M4A, two SRT exports, local video, audio, resume, chapter jump "
               "and 1.25x seek, projection and local restore. api=0 video=0 audio=0 clock=1")
    if build >= 162:
        current += " Ambient pid=1001 frames=14500/14700 blur=96x54 visible=2 released=1 dual=1 advance=127."
    if build >= 165:
        current += " Snapshot pid=1001 bytes=217 rows=1 changed=0 corrupt=0 muted=2 restored=2. Supplement saved=1 rollback=1 repeat=0."
    if build < 133:
        current = current.replace(V.CURRENT_FIXTURE_MARKER, V.LEGACY_FIXTURE_MARKER)
    (folder / "fixture-check.txt").write_text(current + "\n", encoding="utf-8")
    startup = ("Startup pid=1002 pause=0@2000 unplug=0@2000 interruptedUnplug=0@2000 "
               "denied=0@2000 expired=0@2000 early=1@2900 late=1@2730. "
               "Output ms=262 play=0 v=17330/17330 a=17328/17328. " if build >= 149 else "")
    if build >= 151:
        startup += "PauseSync lag=151 residual=1 plays=0. "
    if build >= 153:
        startup += "Remote pid=1002 simulated=1 bindings=9 pip=1 paused=3000/18000/3000 cid=1>2 next=875 plays=2 stale=0 released=1. "
    if build >= 152:
        startup += "Tiers pid=1002 async=80 wait=80 variants=3 sound_id=30232 timeout_ms=1510 preserved=1 cancel=1. "
    if build >= 155:
        startup += ("Faults pid=1002 injected=1 route=3>2>2 retry=1>stop paused=7000/7000 "
                    "denied=401/412/-1013/-1012 paired=2 stale=0 manual=1@7984 cache=9000 offlineRetry=1 audioTimeout=1 removed=stop. "
                    "Flac pid=1002 injected=1 mirrors=2 selected=30251 actual=30232 video=kept advanced=850. ")
    if build >= 156:
        startup += ("Keyboard pid=1002 injected=1 paused=15000/10000/20000 twoTrackMute=1 "
                    "volume=1 rate=2>1 frame=160x90 cid=1>2>1 edge=stop plays=3. ")
    if build >= 167:
        startup += ("Vibration pid=1002 simulated=1 cid=1>2 reads=2 stale=0 "
                    "times=8450/8465/8733 hits=1 stops=1 notices=1. ")
    if build >= 168:
        startup += "Exit pid=1002 simulated=1 modes=5 keep=4 paused=9035/9034 plays=0 resumed=1. "
    (folder / "recovery-check.txt").write_text(
        "Recovery passed: manual override with three synchronized advances. manual pause and denied resumption. " + startup + "api=0 video=0 audio=0 clock=42\n",
        encoding="utf-8")
    for key in ("loopback", "branch", "subtitles", "playback", "offline"):
        (folder / (key + "-check.txt")).write_text(
            key.capitalize() + " passed: labelled fixture. api=0 video=0 audio=0 clock=12\n",
            encoding="utf-8")
    if build >= 164:
        (folder / "subtitles-check.txt").write_text(
            "Subtitles passed: full screen. pid=1005 Caption retry=1/1/2 cid=2>3>2 offset=625 isolated=1 mixed=2. Native selection=2 refreshed=2 off=0. api=0 video=0 audio=0 clock=5\n",
            encoding="utf-8")
    (folder / "plugin-check.txt").write_text("BPX and BiliPaiPlugin checks passed\n", encoding="utf-8")
    (folder / "jobs.txt").write_text(
        "".join("%d /private/var/mobile/BiliPai.app/BiliPai\n" % (1000 + index)
                for index in range(len(V.PAGES))), encoding="utf-8")
    (folder / "launch.txt").write_text(
        "io.github.pedrol1908.bilipai: 1000\n", encoding="utf-8")
    lines = []
    if build >= 134:
        for i, name in enumerate(["player-actions", "player-actions-large"]):
            (folder / (name + ".png")).write_bytes(png_bytes(800, 1500, color=(48+i, 193, 127)))
    if build >= 139:
        (folder / "player-comments.png").write_bytes(png_bytes(800, 1500, color=(72, 182, 106)))
    if build >= 140:
        (folder / "player-introduction.png").write_bytes(png_bytes(800, 1500, color=(73, 182, 106)))
    cases = V.CASES + (["testPlayerActions"] if build >= 134 else [])
    if build >= 142:
        (folder / "season-preview.png").write_bytes(png_bytes(800, 1500, color=(84, 196, 107)))
        cases.append("testSeasonSections")
    if build >= 143:
        (folder / "comment-reply.png").write_bytes(png_bytes(800, 1500, color=(85, 197, 111)))
        lines.append("comment-reply-field comment-compose 取消回复")
    if build >= 144:
        (folder / "queue-resume.png").write_bytes(png_bytes(800, 1500, color=(97, 204, 114)))
        lines.extend(["queue-current-102 drawer-play-101 queue-shuffle queue-loop"] * 2)
        lines.append("Video queue processes 9001 -> 9002")
        cases.append("testVideoQueueRestart")
    if build >= 145:
        (folder / "player-zoom.png").write_bytes(png_bytes(1500, 800, color=(28, 105, 214)))
        lines.extend(["pai-reset-zoom", "Viewport pinch percent 204 seek 8 -> 14 paused reset"])
    if build >= 146:
        (folder / "player-folded.png").write_bytes(png_bytes(800, 1500, color=(37, 105, 217)))
        cases.append("testInlinePlayerCollapse")
        lines.extend(["Viewport clock after drag 00:14 / 00:30",
                      "Viewport input down 2 at (162.0, 203.0) inside (750.0, 382.0)",
                      "Viewport input pair released",
                      "Viewport input down 1 at (305.0, 259.0) inside (750.0, 382.0)",
                      "Viewport input seek 8.0 -> 14.1 dx 145.0"])
        lines.extend(["pai-unfold pai-fold-play pai-tab-2 pai-tab-0",
                      "Inline player collapsed, retained tabs, resumed own pause and preserved manual pause"])
    if build >= 147:
        for n, side in enumerate(("right", "left")):
            (folder / f"comments-{side}.png").write_bytes(png_bytes(1500, 800, color=(76, 152, 224+n)))
        cases.append("testLandscapeComments")
        lines.extend(["pai-chapter-card-8 pai-chapter-next", "Inline chapter gap points 8"])
        lines.extend(["pai-comments-side pai-comments-close 精选评论 最新一条 comment-sort",
                      "Landscape comments right 780 left 337 width 874 reopened latest paused"])
    if build >= 148:
        lines.extend(["Bullet trace testPlayerSurface",
                      "Bullet host pid 2001 still covered 0 return 1 frame 1 top 40 bottom 64",
                      "Bullet trace end", "Bullet trace testInlinePlayerCollapse"])
        for state, covered in [("running", 0), ("hidden", 1), ("running", 0), ("hidden", 1), ("still", 0)]:
            lines.append(f"Bullet host pid 2002 {state} covered {covered} return 0 frame 1 top 40 bottom 64")
        lines.append("Bullet trace end")
    if build >= 150:
        cases.append("testMiniPlayback")
        (folder / "player-mini.png").write_bytes(png_bytes(800, 1500, color=(83, 158, 119)))
        (folder / "player-restored.png").write_bytes(png_bytes(800, 1500, color=(103, 153, 121)))
        lines.append("Mini handoff paused seek play pause restore auto close passed")
        states = "detail float forward back playing paused restored again closed".split()
        trace = []
        for i, (label, v) in enumerate(zip(states, (3000, 3000, 13000, 3000, 4600, 5250, 5250, 5250, 0))):
            trace.append(f"Mini 01234567-89AB-CDEF-0123-456789ABCDEF {label} v={v} a={v} plays={int(i >= 4)}")
        (folder / "mini-check.txt").write_text("\n".join(trace) + "\n", encoding="utf-8")
        lines.extend(trace)
    if build >= 162:
        lines.extend(["Inline tracks inline-ms manual 2002 7350/7350/8520/8521/8519",
                      "Inline tracks inline-ms reopened 2002 7350/7350/8520/8520/8520"])
    if build >= 166:
        lines.append("Mini gesture x=170/12/12 width=220/220/284 screen=402 held")
    if build >= 157:
        cases.append("testStoryPager")
        (folder / "story-paused.png").write_bytes(png_bytes(800, 1500, color=(89, 158, 119)))
        (folder / "story-next.png").write_bytes(png_bytes(800, 1500, color=(109, 153, 121)))
        lines.append("Story pager paused=2311 cancel=2311 foreground=2311 resumed=3800 next=820 back=910 "
                     "loads=1,1,1,1,2,3 drags=0,1,1,1,2,3 rows=1,1,1,1,2,1")
    if build >= 158:
        for name, color in [("opening", (101, 92, 164)), ("chapter", (105, 94, 166)), ("held", (105, 94, 166))]:
            (folder / ("player-dm-" + name + ".png")).write_bytes(png_bytes(1500, 800, color=color))
        lines.extend([
            "Danmaku screen opening 00:03 / 00:30 white 0.0105 cyan 0.012 x 0.35",
            "Danmaku screen chapter 00:08 / 00:30 white 0.0 cyan 0.011 x 0.625",
            "Danmaku screen held 00:08 / 00:30 white 3.2e-05 cyan 0.011 x 0.627",
            "Danmaku screen verified ordinary expiry, mode 7 seek and pause",
        ])
    for case in cases:
        lines.append("Test Case '-[BiliPaiUITests.PlayerTests %s]' passed (1.0 seconds)." % case)
        lines.append("** TEST EXECUTE SUCCEEDED **")
    (folder / "player-tests.log").write_text("\n".join(lines) + "\n", encoding="utf-8")
    trace = ["missing 404"] + ["/%s 206 range" % asset for asset in V.ASSETS]
    (folder / "http-trace.txt").write_text("\n".join(trace) + "\n", encoding="utf-8")
    if build >= 154:
        (folder / "portrait-large.png").write_bytes(png_bytes(800, 1500, color=(203, 118, 75)))
        (folder / "portrait-inline.png").write_bytes(png_bytes(800, 1500, color=(206, 119, 75)))
        (folder / "portrait-job.txt").write_text("3141 /Applications/BiliPai.app/BiliPai\n", encoding="utf-8")
        (folder / "portrait-output-check.txt").write_text(
            "Portrait passed: pid=3141 size=90x160 paused=2 playing=5 plays=1 0=402/220@0 1=402/220@0 "
            "2=402/220@474 3=313/220@462 4=402/220@476 5=313/220@411 6=402/220@465\n", encoding="utf-8")
    if build >= 151:
        (folder / "picture-restored.png").write_bytes(png_bytes(800, 1500, color=(87, 101, 113)))
        (folder / "picture-job.txt").write_text("3120 /Applications/BiliPai.app/BiliPai\n", encoding="utf-8")
        (folder / "picture-check.txt").write_text(
            "Picture passed: callbacks simulated pid=3120 replies=10100 clocks=6000/6001/6000/6001 "
            "plays=0 cid=1>2 next=3250 plays=1 released=1\n", encoding="utf-8")
    if build >= 135:
        (folder / "fixture-cold.png").write_bytes(png_bytes(800, 1500, color=(66, 193, 127)))
        (folder / "fixture-cold-job.txt").write_text("2000 /private/var/mobile/BiliPai.app/BiliPai\n", encoding="utf-8")
        diagnostics = " stage=offline api=0 video=0 audio=0 separate=true quality=0 duration=30 clock=5\n"
        for key, data in [
            ("fixture-cold", "Fixture cold passed: cold source=upstream pid=2000 bytes=1000 advances=3"),
            ("offline-warm", "Warm replay passed: bytes=1234 danmakuSegments=0 captions=false"),
            ("offline", "Offline passed: cold source=public pid=1017 bytes=1234 advances=5")]:
            (folder / (key + "-check.txt")).write_text(data + diagnostics, encoding="utf-8")
    if build >= 136:
        (folder / "listen-resume.png").write_bytes(png_bytes(800, 1500, color=(68, 193, 127)))
        (folder / "listen-jobs.txt").write_text(
            "".join("%d /private/var/mobile/BiliPai.app/BiliPai\n" % pid for pid in (2001, 2002)), encoding="utf-8")
        for name, pid, start, jump in [("listen-seed", 2001, 8, 0), ("listen-resume", 2002, 9, 9)]:
            (folder / (name + "-check.txt")).write_text(
                f"{name} passed: pid={pid} start={start} position={start+1} jump={jump} file=m4a "
                f"stage=offline api=0 video=0 audio=0 separate=false quality=0 duration=30 clock={start+1}\n",
                encoding="utf-8")
    return folder


class VerifyDeliveryTests(unittest.TestCase):
    def test_loopback_port_publication_is_numeric_and_atomic(self):
        from unittest.mock import patch
        spec = importlib.util.spec_from_file_location("sample_http", ROOT / "Tools" / "sample_http.py")
        sample = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(sample)
        # No socket is opened by this test. Simulate the bound endpoint.
        class Bound:
            server_address = ("127.0.0.1", 54321)
        server = Bound()
        with patch.object(sample.TCPServer, "server_bind") as bind, patch("socket.getfqdn", side_effect=AssertionError):
            sample.LoopbackServer.server_bind(server)
            bind.assert_called_once_with(server)
        self.assertEqual((server.server_name,server.server_port),server.server_address)
        with tempfile.TemporaryDirectory() as directory:
            port = Path(directory) / "http-port.txt"
            port.write_text("2",encoding="ascii")
            sample.publish_port(port,server.server_port)
            self.assertEqual(port.read_bytes(),b"54321")
            self.assertFalse(port.with_suffix(".tmp").exists())

    def setUp(self):
        # Synthetic reports are assertions, never real simulator logs.
        quiet = contextlib.redirect_stdout(io.StringIO())
        quiet.__enter__()
        self.addCleanup(quiet.__exit__, None, None, None)

    def test_comment_and_intro_screens_are_distinct(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=140)
            self.assertEqual(V.verify_preview(preview, 140).problems, [])
            audio = preview / "recovery-check.txt"
            original = audio.read_text(encoding="utf-8")
            audio.write_text(original.replace("denied resumption", ""), encoding="utf-8")
            self.assertTrue(any("denied resumption" in s for s in V.verify_preview(preview, 140).problems))
            audio.write_text(original, encoding="utf-8")
            intro = preview / "player-introduction.png"
            comments = preview / "player-comments.png"
            intro.write_bytes(comments.read_bytes())
            self.assertTrue(any("Duplicate screenshot" in s for s in V.verify_preview(preview, 140).problems))
            intro.unlink()
            self.assertEqual(V.verify_preview(preview, 139).problems, [])
            self.assertTrue(any(intro.name in s for s in V.verify_preview(preview, 140).problems))
            comments.unlink()
            self.assertTrue(any(comments.name in s for s in V.verify_preview(preview, 139).problems))

    def test_listen_cold_resume_136(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=136)
            self.assertEqual(V.verify_preview(preview, 136).problems, [])
            for name, old, new in [
                    ("jobs", "2002", "2001"), ("jobs", "2002", "2000"), ("jobs", "2002", "1000"),
                    ("seed-check", "pid=2001", "pid=2002"), ("seed-check", "start=8", "start=6"),
                    ("resume-check", "start=9", "start=8"), ("resume-check", "jump=9", "jump=0"),
                    ("resume-check", "clock=10", "clock=8"), ("resume-check", "api=0", "api=412"),
                    ("resume-check", "file=m4a", "file=mp4"), ("resume-check", "clock=10", "clock=10\npid=9")]:
                path = preview / ("listen-" + name + ".txt")
                text = path.read_text(encoding="utf-8")
                path.write_text(text.replace(old, new), encoding="utf-8")
                self.assertTrue(V.verify_preview(preview, 136).problems, (name, old))
                path.write_text(text, encoding="utf-8")
            image = preview / "listen-resume.png"
            image.write_bytes((preview / "fixture-cold.png").read_bytes())
            self.assertTrue(V.verify_preview(preview, 136).problems)
            image.unlink()
            self.assertTrue(V.verify_preview(preview, 136).problems)

    def test_actions_mandatory_for_134(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=134)
            self.assertEqual(V.verify_preview(preview, 134).problems, [])
            (preview / "player-actions.png").unlink()
            log = preview / "player-tests.log"
            log.write_text(log.read_text(encoding="utf-8").replace("testPlayerActions", "testSomethingElse"), encoding="utf-8")
            problems = V.verify_preview(preview, 134).problems
            self.assertTrue(any("testPlayerActions" in p for p in problems))
            self.assertTrue(any("player-actions.png" in p for p in problems))

    def test_cold_replay_requires_its_own_files_and_process(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=135)
            self.assertEqual(V.verify_preview(preview, 135).problems, [])
            for path, before, after in [
                 ("fixture-cold-job.txt","2000","1001"), ("fixture-cold-check.txt","advances=3","advances=1"),
                 ("offline-check.txt","pid=1017","pid=1016"), ("offline-check.txt","public","upstream"),
                 ("offline-check.txt","clock=5","clock=0"), ("offline-check.txt","stage=offline","stage=media"),
                 ("offline-warm-check.txt","bytes=1234","bytes=0")]:
                file = preview / path
                original = file.read_text(encoding="utf-8")
                file.write_text(original.replace(before,after), encoding="utf-8")
                self.assertTrue(V.verify_preview(preview, 135).problems, (path, before))
                file.write_text(original, encoding="utf-8")
            (preview / "fixture-cold.png").unlink()
            (preview / "offline-warm-check.txt").unlink()
            problems = V.verify_preview(preview, 135).problems
            self.assertTrue(any("fixture-cold.png" in p for p in problems))
            self.assertTrue(any("offline-warm-check" in p for p in problems))

    def test_duplicates_and_mixed_results_fail(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=134)
            jobs = preview / "jobs.txt"
            rows = jobs.read_text(encoding="utf-8").splitlines()
            rows[-1] = rows[0]
            jobs.write_text("\n".join(rows), encoding="utf-8")
            with (preview / "playback-check.txt").open("a", encoding="utf-8") as stream:
                stream.write("Playback failed: stage=view api=412 video=0 audio=0 clock=0\n")
            problems = V.verify_preview(preview, 134).problems
            self.assertTrue(any("Process evidence" in p for p in problems))
            self.assertTrue(any("playback check did not pass" in p for p in problems))

    def test_import_does_not_run_cli(self):
        code = ("import importlib.util; "
                "s=importlib.util.spec_from_file_location('v',%r); "
                "m=importlib.util.module_from_spec(s); s.loader.exec_module(m); print('imported')" %
                str(MODULE_PATH))
        result = subprocess.run([sys.executable, "-c", code], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("imported", result.stdout)

    def test_caption_recovery_requires_real_subtitle_process_and_both_retries(self):
        samples = [None]*5 + [re.match(r"(\d+)", "1005")]
        line = "Subtitles passed: full screen. pid=1005 Caption retry=1/1/2 cid=2>3>2 offset=625 isolated=1 mixed=2. Native selection=2 refreshed=2 off=0."
        self.assertTrue(V.check_caption_retry(line, samples))
        self.assertFalse(V.check_caption_retry(line, []))
        self.assertFalse(V.check_caption_retry(line + line, samples))
        self.assertFalse(V.check_caption_retry(None, samples))
        for old, new in [("1005", "1004"), ("1/1/2", "2/1/2"), ("1/1/2", "1/1/1"),
                         ("2>3>2", "2>3>3"), ("625", "0"), ("isolated=1", "isolated=0"), ("mixed=2", "mixed=1"),
                         ("selection=2", "selection=1"), ("refreshed=2", "refreshed=3"), ("off=0", "off=1")]:
            self.assertFalse(V.check_caption_retry(line.replace(old, new), samples), old)

    def test_sponsor_snapshot_uses_guest_cache_and_both_tracks(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=165)
            self.assertEqual(V.verify_preview(preview, 165).problems, [])
            path = preview / "fixture-check.txt"
            trace = path.read_text(encoding="utf-8")
            samples = [None, re.match(r"(\d+)", "1001")]
            self.assertTrue(V.check_sponsor_snapshot(trace, samples))
            for old, new in [("Snapshot pid=1001", "Snapshot pid=1002"), ("bytes=217", "bytes=1048577"),
                             ("rows=1", "rows=0"), ("changed=0", "changed=1"), ("corrupt=0", "corrupt=1"),
                             ("muted=2", "muted=1"), ("restored=2", "restored=0"),
                             ("saved=1", "saved=0"), ("rollback=1", "rollback=0"), ("repeat=0", "repeat=1")]:
                with self.subTest(change=new):
                    self.assertFalse(V.check_sponsor_snapshot(trace.replace(old,new), samples))
            self.assertFalse(V.check_sponsor_snapshot(trace+trace, samples))
            path.write_text(trace.replace("Snapshot pid=", ""), encoding="utf-8")
            self.assertTrue(any("offline sponsor attachment" in x for x in V.verify_preview(preview, 165).problems))
            self.assertEqual(V.verify_preview(preview, 164).problems, [])

    def test_ambient_requires_visible_frames_release_and_playback(self):
        samples = [None, re.match(r"(\d+)", "1001")]
        line = "Ambient pid=1001 frames=14500/14700 blur=96x54 visible=2 released=1 dual=1 advance=127."
        self.assertTrue(V.check_ambient(line, samples))
        for old, new in [("pid=1001", "pid=1002"), ("14500", "14700"), ("14500", "250"),
                         ("14700", "30000"), ("96x54", "54x96"), ("visible=2", "visible=1"),
                         ("released=1", "released=0"), ("dual=1", "dual=0"), ("127.", "99."),
                         ("127.", "127.5"), ("127.", "29999.")]:
            self.assertFalse(V.check_ambient(line.replace(old, new), samples), old)
        self.assertFalse(V.check_ambient(None, samples))
        self.assertFalse(V.check_ambient(line + " " + line, samples))
        self.assertFalse(V.check_ambient(line, [None]))
        self.assertFalse(V.check_ambient(line, [None, None]))

    def test_fixture_marker_is_build_aware_and_complete(self):
        self.assertIsNone(V.fixture_audio_problem(
            "Fixture passed: local sponsor two-track mute, volume restore and undo skip, rest", 133))
        self.assertIsNotNone(V.fixture_audio_problem(
            "Fixture passed: local sponsor two-track mute and volume restore, rest", 133))
        self.assertIsNotNone(V.fixture_audio_problem(
            "Fixture passed: local sponsor two-track mute, volume restore, rest", 133))
        self.assertIsNotNone(V.fixture_audio_problem(
            "Fixture passed: local sponsor two-track mute, volume restore and undo skip disabled, rest", 133))
        self.assertIsNotNone(V.fixture_audio_problem("Fixture passed:", 133))
        self.assertIsNone(V.fixture_audio_problem(
            "Fixture passed: local sponsor two-track mute and volume restore, rest", 132))
        self.assertIsNone(V.fixture_audio_problem("older fixture without this check", 130))

    def test_png_orientation_both_byte_orders(self):
        for order in ("<", ">"):
            info = V.inspect_png(png_bytes(1206, 2622, orientation=8, order=order))
            self.assertEqual((info.width, info.height, info.orientation), (1206, 2622, 8))
            self.assertEqual((info.display_width, info.display_height), (2622, 1206))
        inline = V.inspect_png(png_bytes(1206, 2622, orientation=1))
        self.assertEqual((inline.display_width, inline.display_height), (1206, 2622))
        native = V.inspect_png(png_bytes(2622, 1206))
        self.assertEqual((native.display_width, native.display_height), (2622, 1206))
        for orientation in (5, 6, 7, 8):
            rotated = V.inspect_png(png_bytes(1206, 2622, orientation=orientation))
            self.assertEqual((rotated.display_width, rotated.display_height), (2622, 1206))

    def test_png_rejects_corruption_duplicates_and_bad_fields(self):
        bad = [
            png_bytes(640, 640, corrupt_crc=True),
            png_bytes(1206, 2622, orientation=8, duplicate_orientation=True),
            png_bytes(1206, 2622, orientation=8, duplicate_chunk=True),
            png_bytes(1206, 2622, raw_exif=b"XX" + b"\x00" * 20),
            png_bytes(1206, 2622, raw_exif=exif_payload(8, "<", kind=4)),
            png_bytes(1206, 2622, raw_exif=exif_payload(9, "<")),
            png_bytes(1206, 2622, raw_exif=exif_payload(8, "<")[:12]),
            png_bytes(1206, 2622, raw_exif=b"II*\x00\xff\xff\xff\xff")[0:0] + b"not a png",
        ]
        for data in bad:
            with self.assertRaises(V.PNGError):
                V.inspect_png(data)

    def test_season_evidence_is_required_since_build_142(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=142)
            self.assertEqual(V.verify_preview(preview, 142).problems, [])
            image = preview / "season-preview.png"
            image.unlink()
            log = preview / "player-tests.log"
            log.write_text(log.read_text(encoding="utf-8").replace("testSeasonSections", "wrong"), encoding="utf-8")
            problems = V.verify_preview(preview, 142).problems
            self.assertTrue(any(image.name in s for s in problems))
            self.assertTrue(any("testSeasonSections" in s for s in problems))
            self.assertEqual(V.verify_preview(preview, 141).problems, [])

    def test_direct_reply_evidence_since_build_143(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=143)
            self.assertEqual(V.verify_preview(preview, 143).problems, [])
            image = preview / "comment-reply.png"
            image.write_bytes((preview / "season-preview.png").read_bytes())
            log = preview / "player-tests.log"
            log.write_text(log.read_text(encoding="utf-8").replace("comment-reply-field", ""), encoding="utf-8")
            problems = V.verify_preview(preview, 143).problems
            self.assertTrue(any("Duplicate screenshot" in s for s in problems))
            self.assertTrue(any("Missing direct reply" in s for s in problems))
            self.assertEqual(V.verify_preview(preview, 142).problems, [])

    def test_paused_output_must_keep_both_clocks_and_intent(self):
        trace = "PauseSync lag=151 residual=1 plays=0. "
        self.assertTrue(V.check_pause_sync(trace))
        for old, new in [("lag=151","lag=90"), ("lag=151","lag=260"), ("plays=0","plays=1"),
                         ("residual=1","residual=36"), ("PauseSync ", ""), ("PauseSync ", "PauseSync PauseSync ")]:
            self.assertFalse(V.check_pause_sync(trace.replace(old, new)))
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=149)
            path = preview / "recovery-check.txt"
            initial = path.read_text(encoding="utf-8")
            self.assertTrue(V.check_paused_output(initial))
            for old, new in [("play=0", "play=1"), ("ms=262", "ms=70"), ("Output ", "Output Output "),
                             ("/17328", "/17700"), ("/17330", "/18000"), ("17328", "23000")]:
                with self.subTest(field=old):
                    self.assertFalse(V.check_paused_output(initial.replace(old, new)))
            path.write_text(initial.replace("Output ", "Other "), encoding="utf-8")
            self.assertTrue(any("paused output" in p for p in V.verify_preview(preview, 149).problems))
            self.assertEqual(V.verify_preview(preview, 148).problems, [])

    def test_startup_cancellation_and_resumption(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=149)
            path = preview / "recovery-check.txt"
            initial = path.read_text(encoding="utf-8")
            self.assertEqual(V.verify_preview(preview, 149).problems, [])
            jobs = (preview / "jobs.txt").read_text(encoding="utf-8").splitlines()
            samples = [re.match(r"([0-9]+) ", s) for s in jobs]
            for before, after in [
                ("pid=1002", "pid=1001"), ("Startup ", "Startup Startup "),
                ("pause=0", "pause=1"), ("unplug=0", "unplug=1"),
                ("interruptedUnplug=0", "interruptedUnplug=1"),
                ("expired=0", "expired=1"), ("denied=0@2000", "denied=0@2400"),
                ("early=1@2900", "early=1@2000"), ("late=1", "late=0"),
                ("late=1", "late=2"), ("early=1@2900 ", ""), ("early", "late"),
            ]:
                with self.subTest(before=before, after=after):
                    self.assertFalse(V.check_pending_start(initial.replace(before, after), samples))
            path.write_text(initial.replace("unplug=0", "unplug=1"), encoding="utf-8")
            self.assertTrue(any("startup commands" in p for p in V.verify_preview(preview, 149).problems))
            self.assertEqual(V.verify_preview(preview, 148).problems, [])

    def test_exit_checks_both_players_and_no_implicit_resume(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=168)
            self.assertEqual(V.verify_preview(preview, 168).problems, [])
            report = preview / "recovery-check.txt"
            trace = report.read_text(encoding="utf-8")
            samples = [None, None, re.match(r"(\d+)", "1002")]
            self.assertTrue(V.check_exit_behavior(trace, samples))
            for old, new in [("Exit pid=1002", "Exit pid=1005"), ("simulated=1 modes=", "simulated=0 modes="),
                             ("modes=5", "modes=3"), ("keep=4", "keep=3"), ("9035/9034", "9035/8900"),
                             ("9035/9034", "30000/30000"), ("plays=0 resumed=1", "plays=1 resumed=1"),
                             ("plays=0 resumed=1", "plays=0 resumed=0")]:
                with self.subTest(change=new):
                    self.assertFalse(V.check_exit_behavior(trace.replace(old, new), samples))
            self.assertFalse(V.check_exit_behavior(trace + trace, samples))
            self.assertFalse(V.check_exit_behavior(trace, [None]))
            report.write_text(trace.replace("Exit pid=", ""), encoding="utf-8")
            self.assertTrue(any("exit behavior" in error for error in V.verify_preview(preview, 168).problems))

    def test_vibration_uses_recovery_process_and_media_clock(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=167)
            self.assertEqual(V.verify_preview(preview, 167).problems, [])
            report = preview / "recovery-check.txt"
            trace = report.read_text(encoding="utf-8")
            samples = [None, None, re.match(r"(\d+)", "1002")]
            self.assertTrue(V.check_vibration(trace, samples))
            for old, new in [("Vibration pid=1002", "Vibration pid=1001"), ("simulated=1 cid=1>2", "simulated=1 cid=1>1"),
                             ("reads=2 stale=0", "reads=3 stale=0"), ("reads=2 stale=0", "reads=2 stale=1"),
                             ("8450/8465", "8450/8400"), ("8450/8465", "8180/8465"),
                             ("8465/8733", "8465/8580"), ("8465/8733", "8465/32000"),
                             ("stops=1", "stops=0"), ("notices=1", "notices=2"), ("hits=1", "hits=3")]:
                with self.subTest(change=new):
                    self.assertFalse(V.check_vibration(trace.replace(old,new), samples))
            self.assertFalse(V.check_vibration(trace+trace, samples))
            report.write_text(trace.replace("Vibration pid=", ""), encoding="utf-8")
            self.assertTrue(any("vibration playback evidence" in x for x in V.verify_preview(preview, 167).problems))
            self.assertEqual(V.verify_preview(preview, 166).problems, [])

    def test_mini_gesture_requires_dock_and_pinch(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=166)
            log = preview / "player-tests.log"
            text = log.read_text(encoding="utf-8")
            self.assertTrue(V.check_mini_gesture(text))
            for old, new in [
                ("170/12/12", "12/12/12"), ("170/12/12", "170/34/34"),
                ("170/12/12", "170/12/135"), ("220/220/284", "220/250/284"),
                ("220/220/284", "220/220/220"), ("220/220/284", "220/220/421"),
                ("402 held", "402 playing"),
            ]:
                with self.subTest(change=new):
                    self.assertFalse(V.check_mini_gesture(text.replace(old,new,1)))
            self.assertFalse(V.check_mini_gesture(text + text))
            log.write_text(text.replace("Mini gesture x=", "unrelated x="), encoding="utf-8")
            self.assertTrue(any("mini drag" in problem for problem in V.verify_preview(preview, 166).problems))
            self.assertFalse(any("mini drag" in problem for problem in V.verify_preview(preview, 165).problems))

    def test_mini_handoff_requires_one_session_and_matching_clocks(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=150)
            self.assertEqual(V.verify_preview(preview, 150).problems, [])
            trace = (preview / "mini-check.txt").read_text(encoding="utf-8")
            log = (preview / "player-tests.log").read_text(encoding="utf-8")
            for old, new in [("01234567", "22222222"), ("plays=0", "plays=1"), ("forward", "back"),
                             ("v=13000", "v=3000"), ("playing v=4600", "playing v=3000"),
                             ("restored v=5250", "restored v=5330"), ("a=5250", "a=4130"),
                             ("again v=5250", "again v=5100"), ("closed v=0", "closed v=20")]:
                with self.subTest(old=old):
                    self.assertFalse(V.check_mini_handoff(trace.replace(old, new, 1), log.replace(old, new, 1)))
            self.assertFalse(V.check_mini_handoff(trace + trace, log + trace))
            self.assertFalse(V.check_mini_handoff(trace, log.replace("again v=5250", "again v=5251")))

    def test_portrait_layout_requires_seven_round_trips_and_matching_process(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=154)
            self.assertEqual(V.verify_preview(preview, 154).problems, [])
            report = preview / "portrait-output-check.txt"
            trace = report.read_text(encoding="utf-8")
            job = (preview / "portrait-job.txt").read_text(encoding="utf-8")
            self.assertFalse(V.check_portrait_output(trace, job, {"3141"}))
            for old, new in [("3141", "3142"), ("paused=2", "paused=3"), ("plays=1","plays=2"),
                             ("0=402/220@0","0=402/220@150"), ("1=402/220","1=402/402"),
                             ("2=402/220@474","2=402/220@0"), ("3=313","3=402"),
                             ("4=402/220","4=402/223"), ("5=313","5=309"), ("6=402/220@465","")]:
                self.assertFalse(V.check_portrait_output(trace.replace(old,new,1), job, set()))
            (preview / "portrait-large.png").unlink()
            report.write_text(trace.replace("plays=1","plays=2"), encoding="utf-8")
            issues = V.verify_preview(preview, 154).problems
            self.assertTrue(any("portrait-large.png" in x for x in issues))
            self.assertTrue(any("portrait resize evidence" in x for x in issues))

    def test_danmaku_screen_clock_motion_and_hold(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(tmp, 158)
            path = preview / "player-tests.log"
            text = path.read_text(encoding="utf-8")
            self.assertEqual(V.verify_preview(preview, 158).problems, [])
            for before, after in [
                ("opening 00:03", "opening 00:04"), ("chapter 00:08", "chapter 00:07"),
                ("white 0.0105", "white 0.0"), ("white 3.2e-05", "white 0.009"),
                ("cyan 0.012", "cyan 0.0"), ("0.35", "nan"), ("0.625", "0.350"),
                ("0.627", "0.65"), ("0.011 x 0.627", "0.008 x 0.627"),
                ("screen verified", "screen incomplete"), ("screen held", "screen chapter"),
            ]:
                with self.subTest(before=before):
                    self.assertFalse(V.check_danmaku_frames(text.replace(before, after)))
            self.assertFalse(V.check_danmaku_frames(text + text))
            path.write_text(text.replace("held 00:08", "held 00:09"), encoding="utf-8")
            self.assertTrue(any("danmaku frame" in x for x in V.verify_preview(preview, 158).problems))

    def test_danmaku_screen_requires_three_landscape_samples(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(tmp, 158)
            held = preview / "player-dm-held.png"
            # Two captures of a paused frame can be pixel-identical.
            self.assertEqual(held.read_bytes(), (preview / "player-dm-chapter.png").read_bytes())
            self.assertEqual(V.verify_preview(preview, 158).problems, [])
            held.write_bytes((preview / "player-dm-opening.png").read_bytes())
            self.assertTrue(any("Duplicate screenshot" in x for x in V.verify_preview(preview, 158).problems))
            held.write_bytes(png_bytes(800, 1500))
            self.assertTrue(any("direction mismatch" in x for x in V.verify_preview(preview, 158).problems))
            held.unlink()
            self.assertTrue(any("player-dm-held.png" in x for x in V.verify_preview(preview, 158).problems))

    def test_story_pager_retains_paused_tracks_and_loads_once_per_page(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(tmp, 157)
            log = preview / "player-tests.log"
            text = log.read_text(encoding="utf-8")
            self.assertEqual(V.verify_preview(preview, 157).problems, [])
            for before, after in [
                ("paused=2311", "paused=0"),
                ("cancel=2311", "cancel=2200"),
                ("foreground=2311", "foreground=2480"),
                ("resumed=3800", "resumed=2360"),
                ("next=820", "next=0"),
                ("back=910", "back=30000"),
                ("loads=1,1,1", "loads=1,2,3"),
                ("drags=0,1,1", "drags=0,0,0"),
                ("rows=1,1,1,1,2,1", "rows=1,1,1,1,2,2"),
            ]:
                with self.subTest(before=before):
                    self.assertFalse(V.check_story_pager(text.replace(before, after)))
            self.assertFalse(V.check_story_pager(text + text))
            log.write_text(text.replace("Story pager ", ""), encoding="utf-8")
            self.assertTrue(any("story pager" in issue for issue in V.verify_preview(preview, 157).problems))
            log.write_text(text.replace("testStoryPager]", "other]"), encoding="utf-8")
            self.assertTrue(any("testStoryPager" in issue for issue in V.verify_preview(preview, 157).problems))
            log.write_text(text, encoding="utf-8")
            first, second = preview / "story-paused.png", preview / "story-next.png"
            second.write_bytes(first.read_bytes())
            self.assertTrue(any("Duplicate screenshot" in issue for issue in V.verify_preview(preview, 157).problems))
            second.unlink()
            self.assertTrue(any("story-next.png" in issue for issue in V.verify_preview(preview, 157).problems))
            self.assertEqual(V.verify_preview(preview, 156).problems, [])

    def test_story_samples_require_exact_local_files(self):
        script = (ROOT / "Tools" / "simulator.sh").read_text(encoding="utf-8")
        start = script.index("    prepare_story_samples() {")
        shell = r"C:\Program Files\Git\bin\bash.exe" if sys.platform == "win32" else "bash"
        test = script[start:script.index("    if prepare_story_samples;", start)] + r"""
set -euo pipefail
udid=one id=app
xcrun() { echo data; }
mkdir -p data/tmp Android/app/src/debug/assets
echo video > Android/app/src/debug/assets/player_portrait.mp4
if prepare_story_samples; then exit 1; fi
echo audio > Android/app/src/debug/assets/player_speed_standard.m4a
prepare_story_samples
cmp Android/app/src/debug/assets/player_portrait.mp4 data/tmp/player_portrait.mp4
cmp Android/app/src/debug/assets/player_speed_standard.m4a data/tmp/player_speed_standard.m4a
echo changed > data/tmp/player_portrait.mp4
if prepare_story_samples; then exit 2; fi
grep -Fxq "changed" data/tmp/player_portrait.mp4
xcrun() { return 1; }
if prepare_story_samples; then exit 3; fi
"""
        with tempfile.TemporaryDirectory() as tmp:
            subprocess.run([shell, "-c", test], cwd=tmp, capture_output=True, check=True)

    def test_keyboard_playback_requires_matching_process_and_clock(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=156)
            self.assertEqual(V.verify_preview(preview, 156).problems, [])
            report = preview / "recovery-check.txt"
            trace = report.read_text(encoding="utf-8")
            samples = [None, None, re.match(r"(\d+)", "1002")]
            self.assertTrue(V.check_hardware_keys(trace, samples))
            for old,new in [("Keyboard pid=1002","Keyboard pid=1055"), ("15000/10000","15000/7000"),
                            ("frame=160x90","frame=90x160"), ("twoTrackMute=1","twoTrackMute=0"),
                            ("rate=2>1","rate=2>2"), ("edge=stop","edge=wrap"), ("plays=3.","plays=4."),
                            ("volume=1","volume=0"), ("cid=1>2>1","cid=1>1>1")]:
                self.assertFalse(V.check_hardware_keys(trace.replace(old, new), samples))
            self.assertFalse(V.check_hardware_keys(trace + trace, samples))
            self.assertFalse(V.check_hardware_keys(None, samples))
            report.write_text(trace.replace("frame=160x90","frame=90x160"), encoding="utf-8")
            self.assertTrue(any("keyboard playback evidence" in x for x in V.verify_preview(preview, 156).problems))

    def test_timeout_recovery_uses_one_route_and_stops_on_denial(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=155)
            self.assertEqual(V.verify_preview(preview, 155).problems, [])
            report = preview / "recovery-check.txt"
            trace = report.read_text(encoding="utf-8")
            samples = [None, None, re.match(r"(\d+)", "1002")]
            self.assertTrue(V.check_media_faults(trace, samples))
            for old, new in [("Faults pid=1002","Faults pid=1004"), ("injected=1","injected=0"),
                             ("3>2>2","3>2>1"), ("retry=1>stop","retry=2>stop"), ("paused=7000","paused=6800"),
                             ("/7000 denied","/7299 denied"), ("401/412","401/503"), ("-1013","0"),
                             ("paired=2","paired=1"), ("-1012","0"), ("paired=2 stale=0","paired=2 stale=1"), ("manual=1","manual=2"), ("@7984","@7200"),
                             ("cache=9000","cache=9300"), ("offlineRetry=1","offlineRetry=0"),
                             ("audioTimeout=1","audioTimeout=0"), ("removed=stop","removed=online"),
                             ("Flac pid=1002","Flac pid=1300"), ("mirrors=2","mirrors=1"), ("actual=30232","actual=30251"),
                             ("video=kept","video=reset"), ("advanced=850","advanced=350")]:
                with self.subTest(old=old):
                    self.assertFalse(V.check_media_faults(trace.replace(old, new), samples))
            self.assertFalse(V.check_media_faults(trace + trace, samples))
            self.assertFalse(V.check_media_faults(trace, []))
            report.write_text(trace.replace("3>2>2","3>2>1"), encoding="utf-8")
            self.assertTrue(any("media timeout evidence" in x for x in V.verify_preview(preview, 155).problems))

    def test_remote_media_buttons_reject_stale_commands_and_keep_two_tracks(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=153)
            self.assertEqual(V.verify_preview(preview, 153).problems, [])
            report = preview / "recovery-check.txt"
            trace = report.read_text(encoding="utf-8")
            samples = [None, None, re.match(r"(\d+)", "1002")]
            self.assertTrue(V.check_media_keys(trace, samples))
            for old, new in [("Remote pid=1002","Remote pid=1102"), ("bindings=9","bindings=4"),
                             ("simulated=1","simulated=0"), ("pip=1","pip=0"), ("3000/18000/3000","3000/3000/3000"),
                             ("cid=1>2","cid=1>1"), ("next=875","next=400"), ("plays=2","plays=3"),
                             ("stale=0","stale=1"), ("released=1","released=0")]:
                self.assertFalse(V.check_media_keys(trace.replace(old, new, 1), samples))
            self.assertFalse(V.check_media_keys(trace + trace, samples))
            report.write_text(trace.replace("stale=0","stale=1"), encoding="utf-8")
            self.assertTrue(any("remote command evidence" in x for x in V.verify_preview(preview, 153).problems))

    def test_quality_discovery_has_a_bounded_deadline_and_preserves_initial_audio(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=152)
            self.assertEqual(V.verify_preview(preview, 152).problems, [])
            report = preview / "recovery-check.txt"
            trace = report.read_text(encoding="utf-8")
            samples = [None, None, re.match(r"(\d+)", "1002")]
            for old, new in [("Tiers pid=1002", "Tiers pid=1003"), ("async=80", "async=129"),
                             ("wait=80", "wait=64"), ("variants=3", "variants=2"), ("sound_id=30232", "sound_id=0"),
                             ("1510", "1200"), ("1510", "4000"), ("preserved=1", "preserved=0"), ("cancel=1", "cancel=0")]:
                self.assertFalse(V.check_quality_discovery(trace.replace(old, new, 1), samples))
            report.write_text(trace.replace("cancel=1", "cancel=0"), encoding="utf-8")
            self.assertTrue(any("quality discovery" in p for p in V.verify_preview(preview, 152).problems))

    def test_picture_capture_waits_for_matching_process_and_checks_after_screenshot(self):
        script = (ROOT / "Tools" / "simulator.sh").read_text(encoding="utf-8")
        start = script.index("capture_returned_picture() {")
        function = script[start:script.index("\n}", start) + 2]
        shell = r"C:\Program Files\Git\bin\bash.exe" if sys.platform == "win32" else "bash"
        # Run the actual collector. Stub only simulated process state and I/O.
        command = r"""
set -eu
mkdir build
for mode in late wrong stopped failed empty expired; do
  mkdir "$mode"
  tick=0
  pid=$$
  sleep() {
    tick=$((tick+1))
    if [[ "$mode" == late && "$tick" == 92 ]]; then echo "Visible $pid" > "$mode/picture-ready-check.txt"; fi
  }
  picture_process_matches() {
    [[ "$1" == "$pid" && ! -e "$mode/ended" ]]
  }
  capture_screen() {
    : > "$1"
    if [[ "$mode" != empty ]]; then echo frame > "$1"; fi
    if [[ "$mode" == stopped ]]; then touch "$mode/ended"; fi
    if [[ "$mode" == expired ]]; then echo failed > "$mode/picture-check.txt"; fi
    return 0
  }
  case "$mode" in
    late) ;;
    wrong) echo "Visible 0" > "$mode/picture-ready-check.txt" ;;
    failed) echo failed > "$mode/picture-check.txt" ;;
    *) echo "Visible $pid" > "$mode/picture-ready-check.txt" ;;
  esac
  if capture_returned_picture "$mode" "$pid"; then
    [[ "$mode" == late && "$tick" == 92 && "$(<"$mode/picture-captured.txt")" == "$pid" ]]
  else
    [[ "$mode" != late && ! -e "$mode/picture-captured.txt" ]]
  fi
done
"""
        with tempfile.TemporaryDirectory() as tmp:
            result = subprocess.run([shell, "-c", function + "\n" + command], cwd=tmp, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("poll=93", result.stdout)

    def test_simulated_picture_restore_requires_new_process_and_exact_replies(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=151)
            self.assertEqual(V.verify_preview(preview, 151).problems, [])
            path = preview / "picture-check.txt"
            trace = path.read_text(encoding="utf-8")
            job = (preview / "picture-job.txt").read_text(encoding="utf-8")
            for old, new in [("3120", "3121"), ("10100", "11100"), ("6000", "6200"),
                             ("6001", "6100"), ("plays=0", "plays=1"), ("cid=1>2", "cid=1>1"),
                             ("3250", "2150"), ("released=1", "released=0")]:
                self.assertFalse(V.check_picture_return(trace.replace(old, new, 1), job, set()))
            self.assertFalse(V.check_picture_return(trace, job, {"3120"}))
            (preview / "picture-restored.png").unlink()
            path.write_text(trace * 2, encoding="utf-8")
            errors = V.verify_preview(preview, 151).problems
            for message in ("picture-restored.png", "simulated picture restore"):
                self.assertTrue(any(message in problem for problem in errors))

    def test_mini_handoff_artifacts_since_build_150(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=150)
            (preview / "mini-check.txt").unlink()
            (preview / "player-restored.png").unlink()
            log = preview / "player-tests.log"
            log.write_text(log.read_text(encoding="utf-8").replace("testMiniPlayback", "other"), encoding="utf-8")
            problems = V.verify_preview(preview, 150).problems
            for part in ("mini playback", "testMiniPlayback", "player-restored.png"):
                self.assertTrue(any(part in p for p in problems))

    def test_inline_pause_proves_progress_and_held_clocks(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=162)
            log = preview / "player-tests.log"
            text = log.read_text(encoding="utf-8")
            self.assertTrue(V.check_inline_pause(text))
            for old, new in [
                ("manual 2002", "manual 2001"), ("inline-ms reopened", "inline-ms manual"),
                ("7350/7350", "7350/7650"), ("7350/7350", "7350/7400"),
                ("8520/8520/8520", "8520/8520/8410"),
                ("8520/8520/8520", "8520/8850/8520"), ("8520/8520/8520", "8520/8520/9000"),
                ("8520/8520/8520", "30000/30000/30000"), ("7350/7350", "8500/8500"),
                ("inline-ms manual", "inline-ms missing"),
            ]:
                with self.subTest(change=new):
                    self.assertFalse(V.check_inline_pause(text.replace(old, new, 1)))
            self.assertFalse(V.check_inline_pause(text + "\nInline tracks invalid"))
            log.write_text(text.replace("manual 2002", "manual 2001"), encoding="utf-8")
            self.assertTrue(any("inline dual-track" in p for p in V.verify_preview(preview, 162).problems))
            self.assertFalse(any("inline dual-track" in p for p in V.verify_preview(preview, 161).problems))

    def test_bullet_overlay_return_fold_and_reopen(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=148)
            log = preview / "player-tests.log"
            text = log.read_text(encoding="utf-8")
            self.assertEqual(V.verify_preview(preview, 148).problems, [])
            for before, after in [
                ("return 1", "return 0"), ("return 1 frame 1", "return 1 frame 0"),
                ("top 40", "top 0"), ("bottom 64", "bottom 0"),
                ("pid 2002", "pid 2001"), ("running covered 0", "still covered 0"),
                ("hidden covered 1", "running covered 1"),
                ("2002 still covered 0", "2002 running covered 0"),
                ("Bullet trace testPlayerSurface", "Bullet trace testOther"),
            ]:
                with self.subTest(change=before):
                    self.assertFalse(V.check_bullet_host(text.replace(before, after)))
            log.write_text(text.replace("hidden covered 1", "running covered 1"), encoding="utf-8")
            self.assertTrue(any("bullet overlay" in s for s in V.verify_preview(preview, 148).problems))
            self.assertEqual(V.verify_preview(preview, 147).problems, [])

    def test_wait_for_player_exit_observes_both_app_and_runner(self):
        script = (ROOT / "Tools" / "simulator.sh").read_text(encoding="utf-8")
        i = script.index("    wait_for_player_exit() {")
        shell = r"C:\Program Files\Git\bin\bash.exe" if sys.platform == "win32" else "bash"
        test = script[i:script.index("    run_player_test() {", i)] + r"""
set -euo pipefail
udid=one id=app
xcrun() { return 0; }
sleep() { :; }
ps() {
  echo "7 /Devices/two/BiliPai.app/BiliPai"
  nread=$(cat count)
  echo "$((nread+1))" > count
  case "$nread" in
    0) echo "8 /Devices/one/BiliPai.app/BiliPai" ;;
    2) echo "9 /Devices/one/BiliPaiUITests-Runner.app/BiliPaiUITests-Runner" ;;
  esac
}
echo 0 > count
wait_for_player_exit first
test "$(cat count)" -eq 5
grep -q "exited before first" build/player-tests.log
ps() { echo "10 /Devices/one/BiliPai.app/BiliPai"; }
if wait_for_player_exit stuck; then exit 2; fi
grep -q "still exiting before stuck: 10" build/player-tests.log
ps() { return 1; }
if wait_for_player_exit failed; then exit 3; fi
"""
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / "build").mkdir()
            subprocess.run([shell, "-c", test], cwd=tmp, capture_output=True, check=True)

    def test_player_steps_preserve_one_log_and_all_checks(self):
        script = (ROOT / "Tools" / "simulator.sh").read_text(encoding="utf-8")
        workflow = (ROOT / ".github" / "workflows" / "ios.yml").read_text(encoding="utf-8")
        self.assertEqual(workflow.count("runs-on: xcode-27"), 1)
        order = ["python3 Tools/check_port.py", "python3 Tools/test_verify_delivery.py",
                 "xcrun swiftc -swift-version 5", "bash Tools/ipa.sh", "python3 Tools/check_ipa.py",
                 "name: BiliPai-iOS", "Select Xcode for simulator", "Compile SwiftUI for the simulator",
                 "bash Tools/simulator.sh verify-playback", "name: iPhone-preview"]
        positions = [workflow.index(step) for step in order]
        self.assertEqual(positions, sorted(positions))
        self.assertIn("if: always() && steps.simulator.outcome == 'success'", workflow)
        self.assertEqual(workflow.count("if: steps.simulator.outcome == 'success'"), 7)
        stages = re.findall(r"run: bash Tools/simulator\.sh (verify-\S+)", workflow)
        self.assertEqual(stages, ["verify-samples", "verify-surface", "verify-handoff", "verify-actions", "verify-playback"])
        start = script.index('    if [[ "$stage" != "verify-actions" && "$stage" != "verify-handoff" ]]; then')
        split = script.index('      if [[ "$stage" == "verify-surface" ]]; then', start)
        end = script.index('      if [[ "$stage" == "verify-player" || "$stage" == "verify-handoff" ]]; then', split)
        self.assertEqual(script.count(": > build/player-tests.log"), 1)
        self.assertIn(": > build/player-tests.log", script[start:split])
        self.assertIn("run_player_test testBilingualFullScreen", script[start:split])
        self.assertIn("run_screen_test testPlayerSurface", script[start:split])
        for test in ("testInlinePlayerCollapse", "testLandscapeComments", "testMiniPlayback"):
            self.assertIn("run_screen_test " + test, script[split:end])
        self.assertIn("testBilingualFullScreen testPlayerSurface testInlinePlayerCollapse testLandscapeComments testMiniPlayback", script[end:])

    def test_screenshot_collector_checks_each_output(self):
        import shlex
        script = (ROOT / "Tools" / "simulator.sh").read_text(encoding="utf-8")
        start = script.index("    run_screen_test() {")
        end = script.index("\n    }", start) + 6
        function = script[start:end]
        cases = [shlex.split(line) for line in script.splitlines() if line.lstrip().startswith("run_screen_test test")]
        expected = {
            "testPlayerSurface": ["surface", "player-inline", "player-expanded", "player-drawer", "player-zoom",
                                  "player-dm-opening", "player-dm-chapter", "player-dm-held"],
            "testInlinePlayerCollapse": ["inline", "player-folded"],
            "testLandscapeComments": ["panel", "comments-right", "comments-left"],
            "testMiniPlayback": ["mini", "player-mini", "player-restored"],
            "testPlayerActions": ["", "player-actions", "player-actions-large", "player-comments", "player-introduction", "comment-reply"],
            "testSeasonSections": ["", "season-preview"],
            "testVideoQueueRestart": ["", "queue-resume"],
            "testStoryPager": ["story", "story-paused", "story-next"],
        }
        self.assertEqual(len(cases), len(expected))
        self.assertEqual({row[1]: row[2:] for row in cases}, expected)
        # Only the two external inputs are replaced. Execute the same helper used on macOS.
        shell = r"C:\Program Files\Git\bin\bash.exe" if sys.platform == "win32" else "bash"
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            (base / "build").mkdir()
            source = base / "runner" / "tmp"
            source.mkdir(parents=True)
            for name in ["one", "two", "panel-diagnostic"]:
                (source / (name + ".png")).write_bytes(name.encode())
            (source / "empty.png").touch()
            command = """
set -eu
udid=sim id=sample local_status=0
run_player_test() { [[ "$1" == "Pass" ]]; }
xcrun() { printf '%s' runner; }
""" + function + """
run_screen_test Pass panel one two
test "$local_status" -eq 0
test -s build/panel-diagnostic.png
run_screen_test Pass "" missing
test "$local_status" -eq 1
local_status=0
run_screen_test Pass "" empty
test "$local_status" -eq 1
local_status=0
run_screen_test Fail "" one
test "$local_status" -eq 1
local_status=0
xcrun() { return 1; }
run_screen_test Pass panel one
test "$local_status" -eq 1
"""
            subprocess.run([shell, "-c", command], cwd=tmp, capture_output=True, check=True)
            self.assertEqual(sorted(p.name for p in (base / "build").iterdir()), ["one.png", "panel-diagnostic.png", "two.png"])
            self.assertEqual((base / "build" / "two.png").read_bytes(), b"two")

    def test_landscape_panel_geometry_and_retention_since_build_147(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=147)
            self.assertEqual(V.verify_preview(preview, 147).problems, [])
            log = preview / "player-tests.log"
            text = log.read_text(encoding="utf-8")
            log.write_text(text.replace("left 337", "left 780").replace("testLandscapeComments", "other"), encoding="utf-8")
            left = preview / "comments-left.png"
            left.write_bytes((preview / "comments-right.png").read_bytes())
            problems = V.verify_preview(preview, 147).problems
            for part in ("fullscreen comment positions", "testLandscapeComments", "Duplicate screenshot"):
                self.assertTrue(any(part in p for p in problems))
            self.assertEqual(V.verify_preview(preview, 146).problems, [])
            left.write_bytes(png_bytes(800, 1500, color=(88, 113, 46)))
            log.write_text(text.replace("reopened latest paused", "reopened hot playing"), encoding="utf-8")
            problems = V.verify_preview(preview, 147).problems
            log.write_text(text.replace("gap points 8", "gap points 144"), encoding="utf-8")
            self.assertTrue(any("chapter gap" in p for p in V.verify_preview(preview, 147).problems))
            self.assertTrue(any("direction mismatch: comments-left" in p for p in problems))
            self.assertTrue(any("fullscreen comment positions" in p for p in problems))

    def test_swipe_trace_matches_paused_clock_since_build_146(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=146)
            log = preview / "player-tests.log"
            text = log.read_text(encoding="utf-8")
            self.assertTrue(V.valid_viewport_swipe(text))
            for before, after in [
                ("down 2", "down 3"), ("pair released", "pair cancelled"),
                ("down 1", "down 2"), ("seek 8.0", "seek 0.0"),
                ("14.1", "8.0"), ("dx 145.0", "dx -145.0"), ("dx 145.0", "dx 0"),
                ("paused reset", "playing reset"), ("percent 204", "percent 501"),
                ("percent 204", "percent 101"), ("00:14", "00:13"),
                ("8 -> 14", "8 -> 22"), ("14.1", "15.0"),
                ("pair released", "pair released\nViewport input down 3 at (0, 0)"),
                ("dx 145.0", "dx 145.0\nViewport input seek 8.0 -> 14.1 dx 145.0"),
            ]:
                with self.subTest(before=before, after=after):
                    self.assertFalse(V.valid_viewport_swipe(text.replace(before, after)))
            log.write_text(text.replace("pair released", "pair cancelled"), encoding="utf-8")
            self.assertTrue(any("contact" in s for s in V.verify_preview(preview, 146).problems))
            self.assertEqual(V.verify_preview(preview, 145).problems, [])

    def test_collapse_and_pause_ownership_since_build_146(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=146)
            self.assertEqual(V.verify_preview(preview, 146).problems, [])
            image = preview / "player-folded.png"
            image.unlink()
            log = preview / "player-tests.log"
            text = log.read_text(encoding="utf-8").replace("testInlinePlayerCollapse", "unrelated")
            log.write_text(text.replace("pai-tab-2", "other"), encoding="utf-8")
            problems = V.verify_preview(preview, 146).problems
            self.assertTrue(any("testInlinePlayerCollapse" in s for s in problems))
            self.assertTrue(any("Missing collapsed player" in s for s in problems))
            self.assertTrue(any(image.name in s for s in problems))
            self.assertEqual(V.verify_preview(preview, 145).problems, [])

    def test_player_zoom_and_single_finger_seek_since_build_145(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=145)
            self.assertEqual(V.verify_preview(preview, 145).problems, [])
            image = preview / "player-zoom.png"
            image.write_bytes((preview / "player-expanded.png").read_bytes())
            log = preview / "player-tests.log"
            text = log.read_text(encoding="utf-8")
            for before, after in [("percent 204", "percent 100"), ("percent 204", "percent 501"),
                                  ("8 -> 14", "8 -> 8"), ("paused reset", "reset"),
                                  ("pai-reset-zoom", "other")]:
                log.write_text(text.replace(before, after), encoding="utf-8")
                problems = V.verify_preview(preview, 145).problems
                self.assertTrue(any("Duplicate screenshot content" in s for s in problems))
                self.assertTrue(any("Missing player pinch" in s for s in problems))
            self.assertEqual(V.verify_preview(preview, 144).problems, [])

    def test_video_queue_checkpoint_since_build_144(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=144)
            self.assertEqual(V.verify_preview(preview, 144).problems, [])
            image = preview / "queue-resume.png"
            image.unlink()
            log = preview / "player-tests.log"
            text = log.read_text(encoding="utf-8").replace("queue-current-102", "wrong", 1)
            log.write_text(text.replace("testVideoQueueRestart", "wrong").replace("9002", "9001"), encoding="utf-8")
            problems = V.verify_preview(preview, 144).problems
            self.assertTrue(any(image.name in s for s in problems))
            self.assertTrue(any("testVideoQueueRestart" in s for s in problems))
            self.assertTrue(any("Missing video queue" in s for s in problems))
            self.assertTrue(any("new process" in s for s in problems))
            self.assertEqual(V.verify_preview(preview, 143).problems, [])

    def test_preview_full_positive(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview")
            report = V.verify_preview(preview, 133)
            self.assertEqual(report.problems, [])
            self.assertIn("[模拟器] PNG 18/18，通过的结果文件 8/8", report.lines[-1])

    def test_legacy_fixture_build_still_passes(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview", build=132)
            report = V.verify_preview(preview, 132)
            self.assertEqual(report.problems, [])

    def test_missing_page_and_wrong_scene_fail(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview")
            (preview / "authors.png").unlink()
            report = V.verify_preview(preview, 133)
            self.assertTrue(any("Missing screenshot" in item for item in report.problems))
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview")
            shutil.copyfile(preview / "home.png", preview / "authors.png")
            report = V.verify_preview(preview, 133)
            self.assertTrue(any("Duplicate screenshot content" in item for item in report.problems))

    def test_missing_check_nonzero_code_and_mixed_retry_log_fail(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview")
            (preview / "offline-check.txt").unlink()
            report = V.verify_preview(preview, 133)
            self.assertTrue(any("Missing verification file" in item for item in report.problems))
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview")
            file = preview / "fixture-check.txt"
            file.write_text(file.read_text(encoding="utf-8").replace("api=0", "api=-412"), encoding="utf-8")
            report = V.verify_preview(preview, 133)
            self.assertTrue(any("fixture check did not pass" in item for item in report.problems))
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview")
            log = preview / "player-tests.log"
            log.write_text(log.read_text(encoding="utf-8") +
                           "Test Case '-[BiliPaiUITests.PlayerTests testSMSInput]' failed\n"
                           "** TEST EXECUTE FAILED **\n"
                           "Test Case '-[BiliPaiUITests.PlayerTests testSMSInput]' passed\n"
                           "** TEST EXECUTE SUCCEEDED **\n", encoding="utf-8")
            report = V.verify_preview(preview, 133)
            self.assertTrue(any("UI test missing or failed" in item for item in report.problems))
            self.assertTrue(any("contain a failure" in item for item in report.problems))

    def test_control_screenshots_are_not_process_samples(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview")
            jobs = (preview / "jobs.txt").read_text(encoding="utf-8").splitlines()
            jobs = jobs[:17] + ["/tmp/player-expanded.png"]
            (preview / "jobs.txt").write_text("\n".join(jobs) + "\n", encoding="utf-8")
            report = V.verify_preview(preview, 133)
            self.assertTrue(any("Process evidence" in item for item in report.problems))

    def test_missing_undo_and_prefix_only_fail_full_preview(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview")
            file = preview / "fixture-check.txt"
            file.write_text(file.read_text(encoding="utf-8").replace(
                "mute, volume restore and undo skip", "mute and volume restore"), encoding="utf-8")
            report = V.verify_preview(preview, 133)
            self.assertTrue(any("missing required actions" in item for item in report.problems))
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview")
            (preview / "fixture-check.txt").write_text(
                "Fixture passed: local sponsor two-track mute, volume restore and undo skip\n",
                encoding="utf-8")
            report = V.verify_preview(preview, 133)
            self.assertTrue(any("fixture check did not pass" in item for item in report.problems))

    def test_orientation_rules_reject_wrong_rotation_and_accept_native_landscape(self):
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview")
            (preview / "player-expanded.png").write_bytes(
                png_bytes(1206, 2622, color=(7, 77, 177), orientation=6))
            report = V.verify_preview(preview, 133)
            self.assertTrue(any("Unexpected fullscreen screenshot orientation" in item for item in report.problems))
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview")
            (preview / "player-expanded.png").write_bytes(
                png_bytes(2622, 1206, color=(7, 78, 177)))
            report = V.verify_preview(preview, 133)
            self.assertEqual(report.problems, [])
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview")
            (preview / "player-expanded.png").write_bytes(
                png_bytes(1206, 2622, color=(7, 79, 177)))
            report = V.verify_preview(preview, 133)
            self.assertTrue(any("direction mismatch" in item for item in report.problems))
        with tempfile.TemporaryDirectory() as tmp:
            preview = write_preview(Path(tmp) / "preview")
            (preview / "player-inline.png").write_bytes(
                png_bytes(1206, 2622, color=(7, 80, 177), orientation=8))
            report = V.verify_preview(preview, 133)
            self.assertTrue(any("Unexpected inline screenshot orientation" in item for item in report.problems))


if __name__ == "__main__":
    unittest.main()
