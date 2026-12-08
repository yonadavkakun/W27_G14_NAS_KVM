#!/usr/bin/env python3
"""NAS screen stream for the KVM app (Home NAS, group 14).

While Linux runs, the app shows the NAS's own screen instead of the camera picture: full resolution, sharp text,
~20 FPS. The camera stays for what happens before Linux (BIOS, boot menu, a frozen computer).

The screen is captured with ffmpeg's kmsgrab: it reads the picture the graphics card sends to the monitor, so it
works for whatever is on the screen (the GDM login screen, a Wayland or X11 desktop, a text console) and needs no
user to be logged in. kmsgrab needs root (CAP_SYS_ADMIN), so the service runs as root (nas-screen.service).

Capture runs only while someone asks for it: every request (also /status, which the app polls every 2 s while the
KVM screen is open) keeps it running for IDLE_STOP_S more seconds. Otherwise ffmpeg is not running at all, so the
NAS's idle detection doesn't see a busy CPU.

    GET /status   JSON: ok (frames are fresh), width, height, fps, viewers, pipeline, error
    GET /frame    one JPEG
    GET /stream   MJPEG (multipart/x-mixed-replace, every part has Content-Length), any number of viewers

Optional token: --token X (or NAS_SCREEN_OPTS="--token X" in /etc/default/nas-screen); then every request needs
?k=X. The app sends its KVM token setting.

    sudo python3 screen_stream.py --snapshot /tmp/screen.jpg   # one frame to a file, then exit (self test)
    sudo python3 screen_stream.py                              # serve on port 8090
    python3 screen_stream.py --test-image some.jpg             # no ffmpeg: serve a still image (app development)
"""

import argparse
import collections
import glob
import json
import os
import socket
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

IDLE_STOP_S = 10  # stop capturing this long after the last request
FRESH_S = 3.0  # a frame older than this means "not capturing"
BOUNDARY = "nasscreen"
SEND_BUFFER = 192 * 1024  # bytes queued per viewer (a 1280x720 frame is ~60-150 KB)


def jpeg_size(jpeg):
    """(width, height) from a JPEG's SOF header, or (0, 0)."""
    i = 2
    n = len(jpeg)
    while i + 9 < n:
        if jpeg[i] != 0xFF:
            i += 1
            continue
        marker = jpeg[i + 1]
        if marker == 0xFF:  # fill byte
            i += 1
            continue
        if marker in (0xC0, 0xC1, 0xC2):
            return (jpeg[i + 7] << 8) | jpeg[i + 8], (jpeg[i + 5] << 8) | jpeg[i + 6]
        if marker in (0xD8, 0x01) or 0xD0 <= marker <= 0xD7:
            i += 2
            continue
        i += 2 + ((jpeg[i + 2] << 8) | jpeg[i + 3])
    return 0, 0


def drm_cards():
    """/dev/dri/card* with a real GPU driver first (Ubuntu may also have simpledrm as card0)."""
    cards = sorted(glob.glob("/dev/dri/card*"))

    def rank(card):
        driver = os.path.basename(os.path.realpath("/sys/class/drm/%s/device/driver" % os.path.basename(card)))
        return 1 if "simple" in driver or driver in ("", "driver") else 0

    return sorted(cards, key=rank)


class Capture:
    """Runs ffmpeg while frames are wanted and keeps the latest JPEG."""

    def __init__(self, args):
        self.args = args
        self.cond = threading.Condition()
        self.frame = None
        self.frame_id = 0
        self.frame_time = 0.0
        self.width = self.height = 0
        self.fps = 0.0
        self.viewers = 0
        self.error = ""
        self.pipeline = None  # the (name, card) that worked last time
        self.wanted_until = 0.0
        threading.Thread(target=self._run, daemon=True).start()

    # ---------- for the HTTP handlers ----------
    def want(self):
        self.wanted_until = time.monotonic() + IDLE_STOP_S

    def fresh(self):
        return self.frame is not None and time.monotonic() - self.frame_time < FRESH_S

    def wait_frame(self, after_id, timeout):
        """The newest frame with id > after_id, or None after timeout."""
        deadline = time.monotonic() + timeout
        with self.cond:
            while self.frame_id <= after_id:
                left = deadline - time.monotonic()
                if left <= 0:
                    return None, after_id
                self.cond.wait(left)
            return self.frame, self.frame_id

    def status(self):
        return {
            "ok": self.fresh(),
            "width": self.width,
            "height": self.height,
            "fps": round(self.fps, 1),
            "viewers": self.viewers,
            "pipeline": self.pipeline[0] if self.pipeline else "",
            "error": "" if self.fresh() else self.error,
            "frame_age_ms": int((time.monotonic() - self.frame_time) * 1000) if self.frame else None,
        }

    # ---------- capture thread ----------
    def _wanted(self):
        return time.monotonic() < self.wanted_until

    def _publish(self, jpeg):
        w, h = jpeg_size(jpeg)
        with self.cond:
            self.frame = jpeg
            self.frame_id += 1
            self.frame_time = time.monotonic()
            if w:
                self.width, self.height = w, h
            self.cond.notify_all()

    def _run(self):
        while True:
            if not self._wanted():
                time.sleep(0.2)
                continue
            if self.args.test_image:
                self._run_test_image()
                continue
            if not self._run_ffmpeg_pipelines():
                time.sleep(3)  # e.g. monitor off, mode change, no GPU access: try again

    def _run_test_image(self):
        with open(self.args.test_image, "rb") as f:
            jpeg = f.read()
        self.pipeline = ("test-image", "")
        while self._wanted():
            self._publish(jpeg)
            self.fps = self.args.fps
            time.sleep(1.0 / self.args.fps)

    def _commands(self):
        a = self.args
        # scale down to at most --width (keeps the aspect ratio), full-range YUV for the JPEG encoder
        scale = "scale=w=min(%d\\,iw):h=-2:out_range=full,format=yuvj420p" % a.width
        tail = ["-c:v", "mjpeg", "-q:v", str(a.quality), "-f", "mjpeg", "-"]
        base = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-nostdin"]
        if a.source == "test":
            yield ("testsrc", ""), base + ["-re", "-f", "lavfi", "-i", "testsrc2=size=1920x1080:rate=%d" % a.fps,
                                          "-vf", scale] + tail
            return
        cards = [a.device] if a.device else drm_cards()
        if self.pipeline and self.pipeline[1] in cards:  # the one that worked, first
            cards.remove(self.pipeline[1])
            cards.insert(0, self.pipeline[1])
        for card in cards:
            grab = base + ["-device", card, "-f", "kmsgrab", "-framerate", str(a.fps), "-i", "-"]
            # Intel/AMD: the scanout buffer is tiled; VA-API maps it to a normal picture
            vaapi = ("vaapi", card), grab + ["-vf", "hwmap=derive_device=vaapi,scale_vaapi=format=nv12,"
                                                   "hwdownload,format=nv12," + scale] + tail
            # A linear buffer (some drivers, virtual machines) can be downloaded directly
            linear = ("linear", card), grab + ["-vf", "hwdownload,format=bgr0," + scale] + tail
            if self.pipeline and self.pipeline[0] == "linear":
                yield linear
                yield vaapi
            else:
                yield vaapi
                yield linear

    def _run_ffmpeg_pipelines(self):
        errors = []
        for name, cmd in self._commands():
            if not self._wanted():
                return True
            frames, err = self._run_ffmpeg(cmd)
            if frames > 0:
                self.pipeline = name
                self.error = err  # why it stopped (monitor off, mode change...)
                return True
            errors.append("%s %s: %s" % (name[0], name[1], err or "no frames"))
        self.pipeline = None
        self.error = " | ".join(errors)[-400:]
        print("capture failed: " + self.error, file=sys.stderr, flush=True)
        return False

    def _run_ffmpeg(self, cmd):
        """Run one ffmpeg pipeline until it ends or frames are no longer wanted. Returns (frames, last error)."""
        try:
            proc = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        except FileNotFoundError:
            return 0, "ffmpeg is not installed (sudo apt install ffmpeg)"
        err_lines = collections.deque(maxlen=5)

        def read_errors():
            for line in proc.stderr:
                err_lines.append(line.decode(errors="replace").strip())

        threading.Thread(target=read_errors, daemon=True).start()
        frames = 0
        window_start, window_frames = time.monotonic(), 0
        buf = bytearray()
        try:
            while self._wanted():
                chunk = proc.stdout.read1(256 * 1024) if hasattr(proc.stdout, "read1") else proc.stdout.read(65536)
                if not chunk:
                    break
                buf += chunk
                # ffmpeg writes one JPEG after another: FFD8 ... FFD9
                while True:
                    start = buf.find(b"\xff\xd8")
                    if start < 0:
                        buf.clear()
                        break
                    end = buf.find(b"\xff\xd9", start + 2)
                    if end < 0:
                        if start:
                            del buf[:start]
                        break
                    self._publish(bytes(buf[start:end + 2]))
                    del buf[:end + 2]
                    frames += 1
                    window_frames += 1
                now = time.monotonic()
                if now - window_start >= 2:
                    self.fps = window_frames / (now - window_start)
                    window_start, window_frames = now, 0
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                proc.kill()
            self.fps = 0.0
        return frames, " / ".join(err_lines)


def make_handler(capture, token):
    class Handler(BaseHTTPRequestHandler):
        server_version = "nas-screen/1"

        def log_message(self, fmt, *args):  # only errors go to the journal
            pass

        def _headers(self, code, ctype, length=None):
            self.send_response(code)
            self.send_header("Content-Type", ctype)
            self.send_header("Cache-Control", "no-store")
            self.send_header("Access-Control-Allow-Origin", "*")
            if length is not None:
                self.send_header("Content-Length", str(length))
            self.end_headers()

        def do_GET(self):
            url = urlparse(self.path)
            if token and parse_qs(url.query).get("k", [""])[0] != token:
                body = b"wrong or missing token (?k=...)"
                self._headers(403, "text/plain", len(body))
                self.wfile.write(body)
                return
            capture.want()
            if url.path == "/status":
                body = json.dumps(capture.status()).encode()
                self._headers(200, "application/json", len(body))
                self.wfile.write(body)
            elif url.path == "/frame":
                # The next new frame, so a client pulling in a loop gets at most the capture rate (not the same
                # picture over and over); the current one if nothing new comes within 1 s (a still screen)
                frame, _ = capture.wait_frame(capture.frame_id, 1.0 if capture.fresh() else 5.0)
                if frame is None and capture.fresh():
                    frame = capture.frame
                if frame is None:
                    body = ("no picture: " + (capture.error or "starting")).encode()
                    self._headers(503, "text/plain", len(body))
                    self.wfile.write(body)
                    return
                self._headers(200, "image/jpeg", len(frame))
                self.wfile.write(frame)
            elif url.path == "/stream":
                self._stream()
            else:
                self._headers(404, "text/plain", 0)

        def _stream(self):
            # A small send buffer: on a slow link (hotspot, Tailscale) at most ~2 frames wait in the network, and
            # the viewer gets the newest frame next, instead of a growing delay behind the clicks
            self.connection.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, SEND_BUFFER)
            self._headers(200, "multipart/x-mixed-replace; boundary=" + BOUNDARY)
            with capture.cond:
                capture.viewers += 1
            last_id, last_sent = 0, 0.0
            try:
                while True:
                    capture.want()
                    frame, fid = capture.wait_frame(last_id, 1.0)
                    if frame is None:
                        # nothing new: repeat the last picture every 2 s, so the viewer knows we're alive
                        if capture.frame is None or time.monotonic() - last_sent < 2:
                            continue
                        frame = capture.frame
                    else:
                        last_id = fid
                    head = ("--%s\r\nContent-Type: image/jpeg\r\nContent-Length: %d\r\n\r\n"
                            % (BOUNDARY, len(frame))).encode()
                    self.wfile.write(head + frame + b"\r\n")
                    self.wfile.flush()
                    last_sent = time.monotonic()
            except (BrokenPipeError, ConnectionResetError, TimeoutError, OSError):
                pass
            finally:
                with capture.cond:
                    capture.viewers -= 1

    return Handler


def main():
    p = argparse.ArgumentParser(description="NAS screen stream (MJPEG) for the KVM app")
    p.add_argument("--port", type=int, default=8090)
    p.add_argument("--fps", type=int, default=20, help="capture rate (default 20)")
    p.add_argument("--width", type=int, default=1280, help="scale down to at most this width (default 1280)")
    p.add_argument("--quality", type=int, default=6, help="JPEG quality, 2 (best) .. 31 (smallest); default 6")
    p.add_argument("--device", default="", help="DRM device, e.g. /dev/dri/card1 (default: find it)")
    p.add_argument("--token", default="", help="require ?k=TOKEN on every request")
    p.add_argument("--source", choices=["screen", "test"], default="screen",
                   help="test = ffmpeg test picture instead of the screen")
    p.add_argument("--test-image", default="", help="serve this JPEG instead of capturing (no ffmpeg needed)")
    p.add_argument("--snapshot", default="", help="save one frame to this file and exit (self test)")
    args = p.parse_args()

    capture = Capture(args)
    if args.snapshot:
        capture.want()
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline and capture.frame is None:
            capture.want()
            time.sleep(0.2)
        if capture.frame is None:
            print("FAILED: " + (capture.error or "no frame within 20 s"))
            sys.exit(1)
        with open(args.snapshot, "wb") as f:
            f.write(capture.frame)
        print("OK: %dx%d, pipeline %s %s, saved to %s"
              % (capture.width, capture.height, capture.pipeline[0], capture.pipeline[1], args.snapshot))
        return

    server = ThreadingHTTPServer(("0.0.0.0", args.port), make_handler(capture, args.token))
    server.daemon_threads = True
    print("NAS screen stream on port %d (/status, /frame, /stream)" % args.port, flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
