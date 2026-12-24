#!/usr/bin/env python3
"""Tests for nas_agent.py against a fake Firebase (no network, no real accounts).

    python3 test_nas_agent.py
"""
import base64
import json
import os
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import nas_agent  # noqa: E402


def make_token(uid):
    enc = lambda d: base64.urlsafe_b64encode(json.dumps(d).encode()).decode().rstrip("=")
    return f"{enc({'alg': 'none'})}.{enc({'user_id': uid})}.sig"


# uid -> record; a token is "valid" when it is the one make_token gives for that uid
FAKE_USERS = {
    "owner1": {"name": "Alice", "role": "homeowner"},
    "fam1": {"name": "Bob K", "role": "family"},
    "fam2": {"name": "Alice F", "role": "family"},
    "pend1": {"name": "New", "role": "pending"},
}


class FakeFirebase(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):
        u = urllib.parse.urlsplit(self.path)
        uid = u.path.split("/")[-1].removesuffix(".json")
        auth = urllib.parse.parse_qs(u.query).get("auth", [""])[0]
        if auth != make_token(uid):
            self.send_response(401)
            self.end_headers()
            return
        body = json.dumps(FAKE_USERS.get(uid)).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


class FakeBoard(BaseHTTPRequestHandler):
    """The board's /cache API (ESP32/nas_controller/nas_cache.h), in memory."""
    protocol_version = "HTTP/1.1"
    files = {}            # path -> (bytes, mtime)
    tree = None
    token = "board-secret"
    max_file_mb = 1

    def log_message(self, *a):
        pass

    def reply(self, status, obj):
        body = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def path_param(self):
        return urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)

    def route(self):
        return urllib.parse.urlsplit(self.path).path

    def do_GET(self):
        r = self.route()
        if r == "/cache/stats":
            return self.reply(200, {"mounted": True, "budget_mb": 2048, "max_file_mb": self.max_file_mb,
                                    "files": len(self.files)})
        if r == "/cache/list":
            return self.reply(200, [{"path": p, "size": len(b), "mtime": m} for p, (b, m) in self.files.items()])
        self.reply(404, {"error": "no"})

    def body(self):
        return self.rfile.read(int(self.headers["Content-Length"]))

    def authorized(self):
        if self.headers.get("X-Cache-Token") == self.token:
            return True
        self.body()
        self.reply(401, {"error": "token"})
        return False

    def do_PUT(self):
        if not self.authorized():
            return
        r, q = self.route(), self.path_param()
        if r == "/cache/tree":
            type(self).tree = json.loads(self.body())
            return self.reply(200, {"ok": True})
        data = self.body()
        if len(data) > self.max_file_mb * 1024 ** 2:
            return self.reply(413, {"error": "big"})
        self.files[q["path"][0]] = (data, int(q["mtime"][0]))
        self.reply(201, {"ok": True})

    def do_DELETE(self):
        if not self.authorized():
            return
        self.files.pop(self.path_param()["path"][0], None)
        self.reply(200, {"ok": True})


def serve(handler):
    s = ThreadingHTTPServer(("127.0.0.1", 0), handler)
    threading.Thread(target=s.serve_forever, daemon=True).start()
    return s


class AgentTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp()
        cls.fb = serve(FakeFirebase)
        cls.board = serve(FakeBoard)
        parser_args = ["--root", cls.tmp, "--db-url", f"http://127.0.0.1:{cls.fb.server_port}",
                       "--cache-url", f"http://127.0.0.1:{cls.board.server_port}", "--cache-token", "board-secret",
                       "--cache-recent", "2", "--cache-interval", "3600",
                       "--max-upload-mb", "1", "--keep-free-mb", "0", "--quiet",
                       "--shutdown-delay", "1", "--shutdown-cmd", f"touch {os.path.join(cls.tmp, 'SHUTDOWN')}"]
        # main() binds the port itself; pick a free one first
        import socket
        sock = socket.socket()
        sock.bind(("127.0.0.1", 0))
        cls.port = sock.getsockname()[1]
        sock.close()
        parser_args += ["--port", str(cls.port), "--bind", "127.0.0.1"]
        t = threading.Thread(target=nas_agent.main, args=(parser_args,), daemon=True)
        t.start()
        import time
        for _ in range(50):
            try:
                urllib.request.urlopen(f"http://127.0.0.1:{cls.port}/api/health", timeout=1)
                break
            except Exception:
                time.sleep(0.05)

    def req(self, method, path, uid=None, data=None, headers=None, token=None):
        h = dict(headers or {})
        if uid:
            h["Authorization"] = "Bearer " + (token or make_token(uid))
        r = urllib.request.Request(f"http://127.0.0.1:{self.port}{path}", data=data, method=method, headers=h)
        try:
            with urllib.request.urlopen(r, timeout=5) as resp:
                return resp.status, resp.read(), dict(resp.headers)
        except urllib.error.HTTPError as e:
            return e.code, e.read(), dict(e.headers)

    def users(self):
        with open(os.path.join(self.tmp, "users.json"), encoding="utf-8") as f:
            return json.load(f)

    def j(self, *a, **k):
        st, body, _ = self.req(*a, **k)
        return st, json.loads(body)

    def test_health_without_token(self):
        st, body = self.j("GET", "/api/health")
        self.assertEqual(st, 200)
        self.assertTrue(body["ok"])

    def test_auth(self):
        self.assertEqual(self.j("GET", "/api/files")[0], 401)                              # no token
        self.assertEqual(self.j("GET", "/api/files", uid="fam1", token="x.y.z")[0], 401)  # garbage
        self.assertEqual(self.j("GET", "/api/files", uid="fam1", token=make_token("fam1") + "x")[0], 401)  # forged
        self.assertEqual(self.j("GET", "/api/files", uid="pend1")[0], 403)               # not approved
        self.assertEqual(self.j("GET", "/api/files", uid="nobody")[0], 403)              # no record

    def test_upload_list_download_delete(self):
        data = b"hello nas\n" * 1000
        st, body = self.j("PUT", "/api/upload?path=notes.txt", uid="fam1", data=data)
        self.assertEqual(st, 201, body)
        st, body = self.j("GET", "/api/files?path=", uid="fam1")
        self.assertEqual([e["name"] for e in body["entries"]], ["notes.txt"])
        self.assertEqual(body["entries"][0]["size"], len(data))
        st, got, _ = self.req("GET", "/api/download?path=notes.txt", uid="fam1")
        self.assertEqual((st, got), (200, data))
        # token in the query string works for downloads too
        st, got, _ = self.req("GET", "/api/download?path=notes.txt&token=" + make_token("fam1"))
        self.assertEqual((st, got), (200, data))
        # Range
        st, got, hdr = self.req("GET", "/api/download?path=notes.txt", uid="fam1", headers={"Range": "bytes=0-4"})
        self.assertEqual((st, got), (206, b"hello"))
        self.assertEqual(hdr["Content-Range"], f"bytes 0-4/{len(data)}")
        # no silent overwrite
        self.assertEqual(self.j("PUT", "/api/upload?path=notes.txt", uid="fam1", data=b"x")[0], 409)
        self.assertEqual(self.j("PUT", "/api/upload?path=notes.txt&overwrite=1", uid="fam1", data=b"x")[0], 201)
        self.assertEqual(self.j("DELETE", "/api/files?path=notes.txt", uid="fam1")[0], 200)
        self.assertEqual(self.j("GET", "/api/files", uid="fam1")[1]["entries"], [])

    def test_folders(self):
        self.assertEqual(self.j("POST", "/api/mkdir?path=photos", uid="fam2")[0], 201)
        self.assertEqual(self.j("PUT", "/api/upload?path=photos/a.jpg", uid="fam2", data=b"jpg")[0], 201)
        self.assertEqual(self.j("PUT", "/api/upload?path=nofolder/a.jpg", uid="fam2", data=b"x")[0], 404)
        self.assertEqual(self.j("DELETE", "/api/files?path=photos", uid="fam2")[0], 409)   # not empty
        self.assertEqual(self.j("DELETE", "/api/files?path=photos/a.jpg", uid="fam2")[0], 200)
        self.assertEqual(self.j("DELETE", "/api/files?path=photos", uid="fam2")[0], 200)
        self.assertEqual(self.j("DELETE", "/api/files?path=", uid="fam2")[0], 400)        # own top folder

    def test_cannot_escape(self):
        for p in ["../x", "a/../../x", "..%2F..%2Fetc%2Fpasswd", "/etc/passwd"]:
            st, _ = self.j("GET", "/api/download?path=" + p, uid="fam1")
            self.assertIn(st, (400, 403, 404), p)
        # a symlink pointing outside is refused
        self.j("GET", "/api/me", uid="fam1")
        folder = self.users()["fam1"]
        os.symlink("/etc", os.path.join(self.tmp, "users", folder, "link"))
        self.assertEqual(self.j("GET", "/api/files?path=link", uid="fam1")[0], 403)
        os.remove(os.path.join(self.tmp, "users", folder, "link"))

    def test_family_sees_only_own_homeowner_sees_all(self):
        self.j("PUT", "/api/upload?path=mine.txt", uid="fam2", data=b"secret")
        self.j("GET", "/api/me", uid="fam1")
        self.j("GET", "/api/me", uid="owner1")
        names = [e["name"] for e in self.j("GET", "/api/files", uid="fam1")[1]["entries"]]
        self.assertNotIn("mine.txt", names)
        users = self.users()
        st, body = self.j("GET", "/api/files", uid="owner1")
        top = [e["name"] for e in body["entries"]]
        self.assertIn(users["fam1"], top)
        self.assertIn(users["fam2"], top)
        self.assertIn(users["owner1"], top)
        st, got, _ = self.req("GET", f"/api/download?path={users['fam2']}/mine.txt", uid="owner1")
        self.assertEqual((st, got), (200, b"secret"))
        # the homeowner can't upload loose files at the top, or delete a user's folder
        self.assertEqual(self.j("PUT", "/api/upload?path=loose.txt", uid="owner1", data=b"x")[0], 400)
        self.assertEqual(self.j("DELETE", f"/api/files?path={users['fam1']}", uid="owner1")[0], 403)

    def test_folder_names(self):
        self.j("GET", "/api/me", uid="fam1")
        users = self.users()
        self.assertEqual(users["fam1"], "Bob_K")

    def test_too_large(self):
        # the agent answers 413 without reading the body, so the client may see the connection close instead
        try:
            st = self.j("PUT", "/api/upload?path=big.bin", uid="fam1", data=b"0" * (1024 ** 2 + 1))[0]
        except urllib.error.URLError:
            st = 413
        self.assertEqual(st, 413)
        self.assertFalse(os.path.exists(os.path.join(self.tmp, "users", "Bob_K", "big.bin")))


    def test_shutdown(self):
        import time
        marker = os.path.join(self.tmp, "SHUTDOWN")
        real = nas_agent.activity_reasons
        try:
            # busy: refused, with the reasons; family can't force; homeowner can
            nas_agent.activity_reasons = lambda: ["SSH session from 10.0.0.2"]
            st, body = self.j("GET", "/api/activity", uid="fam1")
            self.assertEqual((st, body["busy"], body["reasons"]), (200, True, ["SSH session from 10.0.0.2"]))
            st, body = self.j("POST", "/api/shutdown", uid="fam1")
            self.assertEqual((st, body["reasons"]), (409, ["SSH session from 10.0.0.2"]))
            self.assertEqual(self.j("POST", "/api/shutdown?force=1", uid="fam1")[0], 403)
            self.assertEqual(self.j("POST", "/api/shutdown", uid="pend1")[0], 403)
            st, body = self.j("POST", "/api/shutdown?force=1", uid="owner1")
            self.assertEqual(st, 202)
            self.assertEqual(body["shutdown"]["by"], "Alice")
            # cancel in time: nothing happens
            self.assertTrue(self.j("POST", "/api/shutdown/cancel", uid="fam1")[1]["cancelled"])
            time.sleep(1.5)
            self.assertFalse(os.path.exists(marker))
            self.assertIsNone(self.j("GET", "/api/activity", uid="fam1")[1]["shutdown"])
            # idle: anyone approved can shut down; the command runs after the delay
            nas_agent.activity_reasons = lambda: []
            st, body = self.j("POST", "/api/shutdown", uid="fam1")
            self.assertEqual(st, 202)
            self.assertIsNotNone(self.j("GET", "/api/activity", uid="fam1")[1]["shutdown"])
            for _ in range(40):
                if os.path.exists(marker):
                    break
                time.sleep(0.1)
            self.assertTrue(os.path.exists(marker))
            self.assertIsNone(self.j("GET", "/api/activity", uid="fam1")[1]["shutdown"])
        finally:
            nas_agent.activity_reasons = real

    def test_cache_sync(self):
        import time
        users_dir = os.path.join(self.tmp, "users")
        self.j("GET", "/api/me", uid="fam2")
        folder = self.users()["fam2"]
        for name, data in [("c1.txt", b"one"), ("c2.txt", b"two"), ("c3.txt", b"three")]:
            self.assertEqual(self.j("PUT", f"/api/upload?path={name}", uid="fam2", data=data)[0], 201)
            time.sleep(1.1)                                  # recent.json keeps whole seconds
        self.req("GET", "/api/download?path=c1.txt", uid="fam2")   # c1 is now the most recent
        # family can read the state, only the homeowner can sync on demand
        self.assertEqual(self.j("POST", "/api/cache/sync", uid="fam2")[0], 403)
        st, body = self.j("POST", "/api/cache/sync", uid="owner1")
        self.assertEqual(st, 200, body)
        self.assertTrue(body["ok"], body)
        # --cache-recent 2: the two most recently used files, under users/<folder>/
        self.assertIn(f"{folder}/c1.txt", FakeBoard.files)
        self.assertIn(f"{folder}/c3.txt", FakeBoard.files)
        self.assertNotIn(f"{folder}/c2.txt", FakeBoard.files)
        self.assertEqual(FakeBoard.files[f"{folder}/c1.txt"][0], b"one")
        paths = {e["path"] for e in FakeBoard.tree["entries"]}
        self.assertIn(f"{folder}/c2.txt", paths)             # the tree has everything, cached or not
        self.assertIn(folder, paths)
        self.assertEqual(FakeBoard.tree["folders"]["fam2"], folder)   # uid -> folder, for family users offline
        # a file changed on the NAS is uploaded again; a deleted one is removed from the board
        with open(os.path.join(users_dir, folder, "c1.txt"), "wb") as f:
            f.write(b"one, edited")
        os.utime(os.path.join(users_dir, folder, "c1.txt"), (time.time() + 5, time.time() + 5))
        self.assertEqual(self.j("DELETE", "/api/files?path=c3.txt", uid="fam2")[0], 200)
        self.assertTrue(self.j("POST", "/api/cache/sync", uid="owner1")[1]["ok"])
        self.assertEqual(FakeBoard.files[f"{folder}/c1.txt"][0], b"one, edited")
        self.assertNotIn(f"{folder}/c3.txt", FakeBoard.files)
        st, body = self.j("GET", "/api/cache", uid="fam2")
        self.assertEqual((st, body["enabled"], body["ok"]), (200, True, True))
        # a wrong token: the sync reports the error instead of failing silently
        FakeBoard.token = "other"
        try:
            body = self.j("POST", "/api/cache/sync", uid="owner1")[1]
            self.assertFalse(body["ok"])
            self.assertIn("401", body["error"])
        finally:
            FakeBoard.token = "board-secret"

    def test_activity_reasons_run_without_errors(self):
        self.assertIsInstance(nas_agent.activity_reasons(), list)   # real ss/loginctl, if this machine has them


if __name__ == "__main__":
    unittest.main(verbosity=2)
