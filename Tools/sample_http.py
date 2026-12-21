"""Local simulator transport for the pinned BiliPai playback test assets only."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from socketserver import TCPServer
import re
import sys
from threading import Lock

# ThreadingHTTPServer may finish a video failure and an audio range together.
# One complete record per line is required by both independent verifiers.
_trace_lock = Lock()

def trace(record):
    with _trace_lock:
        sys.stdout.write(record + "\n")
        sys.stdout.flush()


ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / "Android/app/src/debug/assets"
ROUTES = {
    "/low.mp4": (ASSETS / "player_speed_video.mp4", "video/mp4"),
    "/high.mp4": (ROOT / "build/player_speed_scaled.mp4", "video/mp4"),
    "/sound.m4a": (ASSETS / "player_speed_standard.m4a", "audio/mp4"),
}

def bounds(header, total):
    if not header:
        return 0, total - 1
    match = re.fullmatch(r"bytes=(\d{0,16})-(\d{0,16})", header.strip())
    if not match or not any(match.groups()):
        return None
    start, end = match.groups()
    if not start:
        return (max(0, total - int(end)), total - 1) if int(end) else None
    start, end = int(start), min(int(end), total-1) if end else total-1
    return (start, end) if start <= end else None

class LoopbackServer(ThreadingHTTPServer):
    # Only a numeric loopback address is ever used. HTTPServer.server_bind
    # would additionally wait for getfqdn() before publishing the port.
    def server_bind(self):
        TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]


def publish_port(path, port):
    temporary = path.with_suffix(".tmp")
    temporary.write_text(str(port), encoding="ascii")
    temporary.replace(path)


class Samples(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_HEAD(self):
        self.send_asset(False)

    def do_GET(self):
        self.send_asset(True)

    def send_asset(self, body):
        route = ROUTES.get(self.path)
        if not route:
            if self.path == "/missing.mp4":
                trace("missing 404")
            self.send_error(404)
            return
        path, kind = route
        size = path.stat().st_size
        header = self.headers.get("Range")
        interval = bounds(header,size)
        if interval is None:
            self.send_response(416)
            self.send_header("Content-Range",f"bytes */{size}")
            self.end_headers()
            return
        start, end = interval
        length = end-start+1
        status = 206 if header else 200
        self.send_response(status)
        self.send_header("Content-Type",kind)
        self.send_header("Accept-Ranges","bytes")
        self.send_header("Cache-Control","no-store")
        self.send_header("Content-Length",str(length))
        if header:
            self.send_header("Content-Range",f"bytes {start}-{end}/{size}")
        self.end_headers()
        if body:
            try:
                with path.open("rb") as stream:
                    stream.seek(start)
                    self.wfile.write(stream.read(length))
                trace(f"{self.path} {status} {start} {end}")
            except (BrokenPipeError,ConnectionResetError):
                pass

if __name__ == "__main__":
    for file, _ in ROUTES.values():
        if not file.is_file() or not 0 < file.stat().st_size < 10*1024*1024:
            sys.exit("Missing or unexpected playback fixture")
    with LoopbackServer(("127.0.0.1",0),Samples) as server:
        publish_port(ROOT / "build/http-port.txt",server.server_port)
        server.serve_forever()
