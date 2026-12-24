#!/usr/bin/env python3
"""NAS agent: file API for the app (Home NAS + KVM, group 14).

Runs on the NAS. Python 3 standard library only.

Every request (except /api/health) carries the user's Firebase ID token:
    Authorization: Bearer <token>        (or ?token=<token>, handy for download links)
The agent checks it by reading /users/<uid> from the Realtime Database WITH that token: Firebase itself rejects
a bad or expired token, and the answer gives the role. Only 'homeowner' and 'family' get in.

Folders (under --root, default ~/Desktop/NAS):
    users/<name>/     one per approved user, created on their first request
    users.json        uid -> folder name
A family member sees only their own folder. The homeowner sees users/ (everyone's folders, their own included).

API (all paths are relative to what the user sees; "" = the top):
    GET    /api/health                      {"ok", "active_transfers"}   no token needed
    GET    /api/me                          {"uid", "name", "role", "folder"}
    GET    /api/files?path=DIR              {"path", "entries": [{"name", "dir", "size", "mtime"}]}
    GET    /api/download?path=FILE          the file (supports Range, so video players can seek)
    PUT    /api/upload?path=FILE[&overwrite=1]   body = the file's bytes (Content-Length required)
    POST   /api/mkdir?path=DIR
    DELETE /api/files?path=FILE_OR_EMPTY_DIR
    GET    /api/activity                    {"busy", "reasons": [...], "shutdown": null | {"in_s", "by"}}
    POST   /api/shutdown[?force=1]          shut down in --shutdown-delay seconds (60). Refused with 409 and the
                                            reasons if someone is using the NAS; force=1 = homeowner only.
    POST   /api/shutdown/cancel             cancel a scheduled shutdown (any approved user)
    GET    /api/cache                       the last sync with the board's file cache (any approved user)
    POST   /api/cache/sync                  sync now (homeowner)

File cache (the board's microSD card, ESP32/nas_controller/nas_cache.h): while the NAS is off, the app browses the
folder tree and opens recent files from the board. The agent keeps it filled: every --cache-interval seconds, a few
seconds after a change, and before every shutdown it sends the board the whole folder tree and copies of the files
opened or uploaded most recently in the app (--cache-recent, up to --cache-max-file-mb each), and removes copies of
files that changed or were deleted on the NAS. --cache-url "" turns it off.
Errors: {"error": "..."} with 400 / 401 / 403 / 404 / 409 / 411 / 413 / 502.
"""

import argparse
import base64
import http.client
import json
import mimetypes
import os
import re
import shlex
import shutil
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

DEFAULT_DB_URL = "https://nas-kvm-default-rtdb.europe-west1.firebasedatabase.app"
APPROVED_ROLES = ("homeowner", "family")
TOKEN_CACHE_S = 300          # re-check a token with Firebase at most every 5 minutes
CHUNK = 256 * 1024

args = None
users_lock = threading.Lock()
token_cache = {}             # token -> (checked_at, user dict)
token_lock = threading.Lock()
active_transfers = 0
transfers_lock = threading.Lock()


class ApiError(Exception):
    def __init__(self, status, message):
        super().__init__(message)
        self.status = status
        self.message = message


# ---------- users and folders ----------
def users_file():
    return os.path.join(args.root, "users.json")


def users_dir():
    return os.path.join(args.root, "users")


def load_users():
    try:
        with open(users_file(), encoding="utf-8") as f:
            return json.load(f)
    except FileNotFoundError:
        return {}


def slug(name):
    s = re.sub(r"[^A-Za-z0-9._-]+", "_", name or "").strip("._-")
    return s[:40] or "user"


def folder_for(uid, name):
    """The user's folder name, created (and remembered) on first use."""
    with users_lock:
        users = load_users()
        if uid not in users:
            base = slug(name)
            taken = set(users.values())
            folder, n = base, 2
            while folder in taken or os.path.exists(os.path.join(users_dir(), folder)):
                folder, n = f"{base}_{n}", n + 1
            users[uid] = folder
            os.makedirs(args.root, exist_ok=True)
            tmp = users_file() + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(users, f, indent=2, ensure_ascii=False)
            os.replace(tmp, users_file())
        folder = users[uid]
    os.makedirs(os.path.join(users_dir(), folder), exist_ok=True)
    return folder


# ---------- authentication ----------
def token_uid(token):
    """The uid inside the token (not trusted on its own: Firebase checks the token in check_token)."""
    try:
        payload = token.split(".")[1]
        payload += "=" * (-len(payload) % 4)
        data = json.loads(base64.urlsafe_b64decode(payload))
        uid = data.get("user_id") or data.get("sub")
    except Exception:
        uid = None
    if not uid or not re.fullmatch(r"[A-Za-z0-9_-]{1,128}", uid):
        raise ApiError(401, "bad token")
    return uid


def fetch_user_record(uid, token):
    """Reads /users/<uid> with the user's own token. Firebase answers 401 if the token is bad or expired."""
    url = f"{args.db_url}/users/{uid}.json?auth={urllib.parse.quote(token)}"
    try:
        with urllib.request.urlopen(url, timeout=10) as r:
            return json.loads(r.read() or b"null")
    except urllib.error.HTTPError as e:
        if e.code in (401, 403):
            raise ApiError(401, "token rejected by Firebase (expired? sign in again)")
        raise ApiError(502, f"Firebase error {e.code}")
    except (urllib.error.URLError, TimeoutError) as e:
        raise ApiError(502, f"cannot reach Firebase: {e}")


def check_token(token):
    now = time.time()
    with token_lock:
        hit = token_cache.get(token)
        if hit and now - hit[0] < TOKEN_CACHE_S:
            return hit[1]
    uid = token_uid(token)
    record = fetch_user_record(uid, token) or {}
    role = record.get("role")
    if role not in APPROVED_ROLES:
        raise ApiError(403, f"not approved (role: {role or 'none'})")
    name = str(record.get("name") or record.get("email") or uid)
    user = {"uid": uid, "name": name, "role": role, "folder": folder_for(uid, name)}
    with token_lock:
        for t in [t for t, (at, _) in token_cache.items() if now - at >= TOKEN_CACHE_S]:
            del token_cache[t]
        token_cache[token] = (now, user)
    return user


# ---------- paths ----------
def user_root(user):
    if user["role"] == "homeowner":
        return users_dir()
    return os.path.join(users_dir(), user["folder"])


def resolve(user, rel):
    """Maps the path the user sent to a real path inside their root. Refuses anything that leads outside."""
    rel = (rel or "").replace("\\", "/").strip("/")
    parts = [p for p in rel.split("/") if p not in ("", ".")]
    if any(p == ".." for p in parts):
        raise ApiError(400, "'..' is not allowed")
    root = os.path.realpath(user_root(user))
    full = os.path.realpath(os.path.join(root, *parts))
    if full != root and not full.startswith(root + os.sep):
        raise ApiError(403, "outside your folder")
    return root, full, "/".join(parts)


# ---------- HTTP ----------
class Handler(BaseHTTPRequestHandler):
    server_version = "nas-agent/1"
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *a):
        if not args.quiet:
            sys.stderr.write("%s %s\n" % (self.address_string(), fmt % a))

    # --- helpers ---
    def send_json(self, status, obj):
        body = json.dumps(obj, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        if self.close_connection:
            self.send_header("Connection", "close")
        self.cors()
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def cors(self):
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Headers", "Authorization, Content-Type")
        self.send_header("Access-Control-Allow-Methods", "GET, PUT, POST, DELETE, OPTIONS")

    def query(self):
        return urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)

    def param(self, name, default=""):
        return self.query().get(name, [default])[0]

    def user(self):
        auth = self.headers.get("Authorization", "")
        token = auth[7:].strip() if auth.startswith("Bearer ") else self.param("token")
        if not token:
            raise ApiError(401, "missing token")
        return check_token(token)

    def route(self):
        return urllib.parse.urlsplit(self.path).path.rstrip("/")

    def handle_api(self, fn):
        try:
            fn()
        except ApiError as e:
            if self.command in ("PUT", "POST"):
                self.close_connection = True      # the body may not have been read: don't reuse the connection
            self.send_json(e.status, {"error": e.message})
        except (BrokenPipeError, ConnectionResetError):
            pass
        except Exception as e:  # keep the server alive, report the problem
            sys.stderr.write(f"error: {e!r}\n")
            try:
                self.send_json(500, {"error": str(e)})
            except Exception:
                pass

    # --- methods ---
    def do_OPTIONS(self):
        self.send_response(204)
        self.cors()
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_GET(self):
        self.handle_api(self._get)

    def do_PUT(self):
        self.handle_api(self._put)

    def do_POST(self):
        self.handle_api(self._post)

    def do_DELETE(self):
        self.handle_api(self._delete)

    def _get(self):
        r = self.route()
        if r == "/api/health":
            return self.send_json(200, {"ok": True, "active_transfers": active_transfers})
        if r == "/api/me":
            u = self.user()
            return self.send_json(200, u)
        if r == "/api/activity":
            self.user()
            reasons = activity_reasons()
            return self.send_json(200, {"busy": bool(reasons), "reasons": reasons, "shutdown": shutdown_info(),
                                        "last_error": shutdown_state["error"]})
        if r == "/api/cache":
            self.user()
            return self.send_json(200, {"enabled": bool(args.cache_url), "url": args.cache_url, **cache_state})
        if r == "/api/files":
            return self.list_dir(self.user())
        if r == "/api/download":
            return self.download(self.user())
        raise ApiError(404, "no such endpoint")

    def _put(self):
        if self.route() != "/api/upload":
            raise ApiError(404, "no such endpoint")
        self.upload(self.user())

    def _post(self):
        r = self.route()
        if r == "/api/shutdown":
            return self.shutdown(self.user())
        if r == "/api/cache/sync":
            if self.user()["role"] != "homeowner":
                raise ApiError(403, "homeowner only")
            return self.send_json(200, {"enabled": bool(args.cache_url), **cache_sync(reason="app")})
        if r == "/api/shutdown/cancel":
            user = self.user()
            return self.send_json(200, {"ok": True, "cancelled": cancel_shutdown(), "by": user["name"]})
        if r != "/api/mkdir":
            raise ApiError(404, "no such endpoint")
        user = self.user()
        _, full, rel = resolve(user, self.param("path"))
        if not rel:
            raise ApiError(400, "path required")
        if user["role"] == "homeowner" and "/" not in rel:
            raise ApiError(403, "the top level holds one folder per user; create folders inside them")
        if os.path.exists(full):
            raise ApiError(409, "already exists")
        os.makedirs(full)
        cache_wake.set()                          # the tree changed
        self.send_json(201, {"ok": True, "path": rel})

    def _delete(self):
        if self.route() != "/api/files":
            raise ApiError(404, "no such endpoint")
        user = self.user()
        root, full, rel = resolve(user, self.param("path"))
        if not rel or full == root:
            raise ApiError(400, "cannot delete your top folder")
        if user["role"] == "homeowner" and "/" not in rel:
            raise ApiError(403, "user folders are not deleted from the app")
        if not os.path.lexists(full):
            raise ApiError(404, "not found")
        if os.path.isdir(full) and not os.path.islink(full):
            if os.listdir(full):
                raise ApiError(409, "folder is not empty")
            os.rmdir(full)
        else:
            os.remove(full)
            touch_recent(full, removed=True)
        self.send_json(200, {"ok": True})

    def shutdown(self, user):
        if shutdown_info():
            return self.send_json(200, {"ok": True, "shutdown": shutdown_info()})
        force = self.param("force") == "1"
        reasons = activity_reasons()
        if reasons and not force:
            return self.send_json(409, {"error": "the NAS is in use", "reasons": reasons})
        if reasons and force and user["role"] != "homeowner":
            raise ApiError(403, "only the homeowner can shut down while the NAS is in use")
        schedule_shutdown(user["name"])
        self.send_json(202, {"ok": True, "shutdown": shutdown_info()})

    def list_dir(self, user):
        _, full, rel = resolve(user, self.param("path"))
        if not os.path.isdir(full):
            raise ApiError(404, "no such folder")
        entries = []
        with os.scandir(full) as it:
            for e in it:
                if e.name.startswith(".") or e.name.endswith(".part"):
                    continue
                try:
                    st = e.stat()
                except OSError:
                    continue
                is_dir = e.is_dir()
                entries.append({"name": e.name, "dir": is_dir, "size": 0 if is_dir else st.st_size,
                                "mtime": int(st.st_mtime)})
        entries.sort(key=lambda x: (not x["dir"], x["name"].lower()))
        self.send_json(200, {"path": rel, "entries": entries})

    def download(self, user):
        _, full, rel = resolve(user, self.param("path"))
        if not os.path.isfile(full):
            raise ApiError(404, "no such file")
        size = os.path.getsize(full)
        start, end, status = 0, size - 1, 200
        rng = self.headers.get("Range", "")
        m = re.fullmatch(r"bytes=(\d*)-(\d*)", rng.strip())
        if m and size > 0 and (m.group(1) or m.group(2)):
            if m.group(1):
                start = int(m.group(1))
                end = min(int(m.group(2)), size - 1) if m.group(2) else size - 1
            else:                                   # bytes=-N: the last N bytes
                start = max(0, size - int(m.group(2)))
            if start > end or start >= size:
                self.send_response(416)
                self.send_header("Content-Range", f"bytes */{size}")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            status = 206
        length = end - start + 1 if size else 0
        ctype = mimetypes.guess_type(full)[0] or "application/octet-stream"
        name = os.path.basename(full)
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(length))
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Disposition", "attachment; filename*=UTF-8''" + urllib.parse.quote(name))
        if status == 206:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.cors()
        self.end_headers()
        if start == 0:
            touch_recent(full)
        with Transfer(), open(full, "rb") as f:
            f.seek(start)
            left = length
            while left > 0:
                chunk = f.read(min(CHUNK, left))
                if not chunk:
                    break
                self.wfile.write(chunk)
                left -= len(chunk)

    def upload(self, user):
        root, full, rel = resolve(user, self.param("path"))
        if not rel or "/" not in rel and user["role"] == "homeowner":
            raise ApiError(400, "give a file path inside a user folder" if user["role"] == "homeowner"
                           else "path required")
        length = self.headers.get("Content-Length")
        if length is None:
            raise ApiError(411, "Content-Length required")
        length = int(length)
        if length > args.max_upload:
            raise ApiError(413, f"file too large (max {args.max_upload // 1024 ** 2} MB)")
        parent = os.path.dirname(full)
        if not os.path.isdir(parent):
            raise ApiError(404, "folder does not exist")
        if os.path.isdir(full):
            raise ApiError(409, "a folder with this name exists")
        if os.path.exists(full) and self.param("overwrite") != "1":
            raise ApiError(409, "file exists (add overwrite=1 to replace it)")
        if shutil.disk_usage(parent).free - length < args.keep_free:
            raise ApiError(413, "not enough free disk space on the NAS")
        tmp = full + ".part"
        try:
            with Transfer(), open(tmp, "wb") as f:
                left = length
                while left > 0:
                    chunk = self.rfile.read(min(CHUNK, left))
                    if not chunk:
                        raise ApiError(400, "upload cut off")
                    f.write(chunk)
                    left -= len(chunk)
            os.replace(tmp, full)
            touch_recent(full)
        finally:
            if os.path.exists(tmp):
                os.remove(tmp)
        self.send_json(201, {"ok": True, "path": rel, "size": length})


# ---------- file cache on the board (see the docstring) ----------
cache_lock = threading.Lock()                 # one sync at a time
cache_wake = threading.Event()                # set after a change: sync soon
cache_state = {"last_sync": 0, "ok": None, "error": "", "uploaded": 0, "deleted": 0, "cached": 0, "tree_entries": 0}
recent_lock = threading.Lock()
CACHE_RECENT_KEEP = 500                       # how many recently used files recent.json remembers


def recent_file():
    return os.path.join(args.root, "recent.json")


def users_rel(full):
    """The path relative to users/ ("bob/photos/a.jpg"): the same for every user, and what the board stores."""
    return os.path.relpath(full, os.path.realpath(users_dir())).replace(os.sep, "/")


def load_recent():
    try:
        with open(recent_file(), encoding="utf-8") as f:
            return json.load(f)
    except (FileNotFoundError, ValueError):
        return {}


def touch_recent(full, removed=False):
    """Remember that a file was opened or uploaded in the app (or forget it), and sync the cache soon."""
    rel = users_rel(full)
    with recent_lock:
        recent = load_recent()
        if removed:
            recent.pop(rel, None)
        else:
            recent[rel] = int(time.time())
        if len(recent) > CACHE_RECENT_KEEP:
            recent = dict(sorted(recent.items(), key=lambda kv: kv[1], reverse=True)[:CACHE_RECENT_KEEP])
        tmp = recent_file() + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(recent, f, ensure_ascii=False)
        os.replace(tmp, recent_file())
    cache_wake.set()


def folder_tree():
    """Every folder and file under users/ (hidden and .part files left out), for browsing while the NAS is off."""
    entries = []
    base = users_dir()
    for dirpath, dirnames, filenames in os.walk(base):
        dirnames[:] = sorted(d for d in dirnames if not d.startswith("."))
        rel_dir = os.path.relpath(dirpath, base).replace(os.sep, "/")
        for d in dirnames:
            p = d if rel_dir == "." else f"{rel_dir}/{d}"
            try:
                entries.append({"path": p, "dir": True, "size": 0, "mtime": int(os.stat(os.path.join(dirpath, d)).st_mtime)})
            except OSError:
                pass
        for n in sorted(filenames):
            if n.startswith(".") or n.endswith(".part"):
                continue
            try:
                st = os.stat(os.path.join(dirpath, n))
            except OSError:
                continue
            p = n if rel_dir == "." else f"{rel_dir}/{n}"
            entries.append({"path": p, "dir": False, "size": st.st_size, "mtime": int(st.st_mtime)})
    return entries


class Board:
    """The board's /cache API (port 81)."""

    def __init__(self, url, token, timeout=20):
        u = urllib.parse.urlsplit(url)
        self.host, self.port = u.hostname, u.port or 80
        self.token, self.timeout = token, timeout

    def request(self, method, path, query=None, body=None, length=None):
        url = path + ("?" + urllib.parse.urlencode(query) if query else "")
        c = http.client.HTTPConnection(self.host, self.port, timeout=self.timeout)
        try:
            c.putrequest(method, url)
            if self.token:
                c.putheader("X-Cache-Token", self.token)
            if body is not None:
                c.putheader("Content-Length", str(length if length is not None else len(body)))
            c.endheaders()
            if isinstance(body, bytes):
                c.send(body)
            elif body is not None:                       # a file: stream it
                while True:
                    chunk = body.read(CHUNK)
                    if not chunk:
                        break
                    c.send(chunk)
            r = c.getresponse()
            data = r.read()
            if r.status >= 300:
                raise ApiError(502, f"board: {method} {path} -> {r.status} {data[:200].decode(errors='replace')}")
            return json.loads(data) if data else None
        finally:
            c.close()


def cache_sync(deadline=None, reason=""):
    """One sync. Returns cache_state. deadline (time.time()) stops it early, e.g. before a shutdown."""
    if not args.cache_url:
        return cache_state
    if not cache_lock.acquire(timeout=max(0.0, (deadline or time.time() + 600) - time.time())):
        return cache_state
    uploaded = deleted = 0
    try:
        board = Board(args.cache_url, args.cache_token)
        stats = board.request("GET", "/cache/stats")
        if not stats.get("mounted"):
            raise ApiError(502, "board: no microSD card")
        tree = folder_tree()
        board.request("PUT", "/cache/tree",
                      body=json.dumps({"generated": int(time.time()), "folders": load_users(), "entries": tree},
                                      ensure_ascii=False).encode())
        on_nas = {e["path"]: e for e in tree if not e["dir"]}
        cached = {e["path"]: e for e in board.request("GET", "/cache/list")}
        # what should be cached: the most recently used files that still exist and fit
        max_file = min(args.cache_max_file_mb, stats.get("max_file_mb", args.cache_max_file_mb)) * 1024 ** 2
        budget = stats.get("budget_mb", 0) * 1024 ** 2 or 1 << 62
        wanted, total = [], 0
        for path, _ in sorted(load_recent().items(), key=lambda kv: kv[1], reverse=True):
            e = on_nas.get(path)
            if not e or e["size"] > max_file or total + e["size"] > budget:
                continue
            wanted.append(e)
            total += e["size"]
            if len(wanted) >= args.cache_recent:
                break
        wanted_paths = {e["path"] for e in wanted}
        # remove copies that are gone or out of date on the NAS (an up-to-date copy stays even if no longer recent;
        # the board drops the least recently used when it needs room)
        for path, c in cached.items():
            e = on_nas.get(path)
            if not e or (path not in wanted_paths and (e["size"], e["mtime"]) != (c["size"], c["mtime"])):
                board.request("DELETE", "/cache/file", {"path": path})
                deleted += 1
        # upload the missing / changed ones, least recent first, so the most recent ends up newest on the board
        for e in reversed(wanted):
            if deadline and time.time() > deadline:
                break
            c = cached.get(e["path"])
            if c and (c["size"], c["mtime"]) == (e["size"], e["mtime"]):
                continue
            with open(os.path.join(users_dir(), *e["path"].split("/")), "rb") as f:
                board.request("PUT", "/cache/file", {"path": e["path"], "mtime": e["mtime"]}, body=f, length=e["size"])
            uploaded += 1
        final = board.request("GET", "/cache/stats")
        cache_state.update(ok=True, error="", cached=final.get("files", 0), tree_entries=len(tree))
    except Exception as e:  # the board is off / unreachable / full: try again next time
        cache_state.update(ok=False, error=getattr(e, "message", None) or str(e) or e.__class__.__name__)
    finally:
        cache_state.update(last_sync=int(time.time()), uploaded=uploaded, deleted=deleted, reason=reason)
        cache_lock.release()
    if not args.quiet or not cache_state["ok"]:
        print(f"cache sync ({reason}): " + ("ok" if cache_state["ok"] else cache_state["error"]) +
              f", uploaded {uploaded}, deleted {deleted}", flush=True)
    return cache_state


def cache_loop():
    while True:
        changed = cache_wake.wait(args.cache_interval)
        if changed:
            time.sleep(5)                     # let a burst of uploads finish first
            cache_wake.clear()
        cache_sync(reason="change" if changed else "timer")


# ---------- activity and shutdown ----------
def run(cmd, timeout=5):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout).stdout
    except Exception:
        return ""


def peers_on_port(port):
    """Remote addresses with an open TCP connection to our port (ss works without root)."""
    out = run(["ss", "-Htn", "state", "established", f"( sport = :{port} )"])
    peers = set()
    for line in out.splitlines():
        cols = line.split()
        if len(cols) >= 4:
            peers.add(cols[3].rsplit(":", 1)[0].strip("[]"))
    return sorted(peers)


def local_desktop_users():
    """Users at the NAS's own screen and keyboard who are not idle (GNOME sets IdleHint after the idle delay)."""
    users = []
    for line in run(["loginctl", "list-sessions", "--no-legend"]).splitlines():
        sid = line.split()[0] if line.split() else ""
        if not sid:
            continue
        props = dict(kv.split("=", 1) for kv in run(
            ["loginctl", "show-session", sid, "-p", "Type", "-p", "Remote", "-p", "Active", "-p", "IdleHint",
             "-p", "Name", "-p", "Class"]).splitlines() if "=" in kv)
        # The login screen (class "greeter", user gdm / gdm-greeter) means nobody is logged in.
        if (props.get("Class") == "user" and not props.get("Name", "").startswith("gdm")
                and props.get("Type") in ("x11", "wayland") and props.get("Remote") == "no"
                and props.get("Active") == "yes" and props.get("IdleHint") == "no"):
            users.append(props.get("Name", "?"))
    return users


def activity_reasons():
    reasons = []
    if active_transfers:
        reasons.append(f"{active_transfers} file transfer(s) running in the app")
    smb = peers_on_port(445)
    if smb:
        reasons.append("the network drive (Samba) is open from " + ", ".join(smb))
    ssh = peers_on_port(22)
    if ssh:
        reasons.append("SSH session from " + ", ".join(ssh))
    for u in local_desktop_users():
        reasons.append(f"{u} is using the NAS's own screen")
    return reasons


shutdown_lock = threading.Lock()
shutdown_state = {"timer": None, "at": 0.0, "by": "", "error": ""}


def shutdown_info():
    with shutdown_lock:
        if not shutdown_state["timer"]:
            return None
        return {"in_s": max(0, round(shutdown_state["at"] - time.time())), "by": shutdown_state["by"]}


def notify_desktop(title, body):
    """Best effort: a notification on the NAS's screen (the agent runs as the desktop user)."""
    env = dict(os.environ, DBUS_SESSION_BUS_ADDRESS=f"unix:path=/run/user/{os.getuid()}/bus")
    try:
        subprocess.Popen(["notify-send", "-u", "critical", "-a", "Home NAS", title, body], env=env,
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except Exception:
        pass


def do_shutdown():
    with shutdown_lock:
        shutdown_state["timer"] = None
    print(f"shutting down (requested by {shutdown_state['by']})", flush=True)
    cache_sync(deadline=time.time() + args.cache_shutdown_s, reason="shutdown")   # the last copy before it sleeps
    try:
        r = subprocess.run(shlex.split(args.shutdown_cmd), capture_output=True, text=True, timeout=30)
        err = "" if r.returncode == 0 else (r.stderr.strip() or f"exit {r.returncode}")
    except Exception as e:
        err = str(e)
    if err:
        print(f"shutdown failed: {err}", flush=True)
        notify_desktop("Shutdown failed", err)
    shutdown_state["error"] = err


def schedule_shutdown(by):
    with shutdown_lock:
        if shutdown_state["timer"]:
            return
        t = threading.Timer(args.shutdown_delay, do_shutdown)
        t.daemon = True
        shutdown_state.update(timer=t, at=time.time() + args.shutdown_delay, by=by, error="")
        t.start()
    cache_wake.set()                              # sync during the countdown; the one at shutdown is then quick
    notify_desktop("The NAS will shut down", f"In {args.shutdown_delay} seconds, requested by {by} from the app. "
                   "Save your work. It can be cancelled from the app.")


def cancel_shutdown():
    with shutdown_lock:
        t = shutdown_state["timer"]
        shutdown_state["timer"] = None
    if t:
        t.cancel()
        notify_desktop("Shutdown cancelled", "The NAS stays on.")
    return bool(t)


class Transfer:
    """Counts running downloads/uploads (the safe shutdown will ask the agent about them)."""

    def __enter__(self):
        global active_transfers
        with transfers_lock:
            active_transfers += 1

    def __exit__(self, *exc):
        global active_transfers
        with transfers_lock:
            active_transfers -= 1


def main(argv=None):
    global args
    p = argparse.ArgumentParser(description="NAS file API for the app")
    p.add_argument("--port", type=int, default=8095)
    p.add_argument("--bind", default="0.0.0.0")
    p.add_argument("--root", default=os.path.expanduser("~/Desktop/NAS"))
    p.add_argument("--db-url", default=DEFAULT_DB_URL)
    p.add_argument("--max-upload-mb", type=int, default=2048)
    p.add_argument("--keep-free-mb", type=int, default=2048, help="refuse uploads that would leave less free")
    p.add_argument("--shutdown-delay", type=int, default=60, help="seconds between the request and the shutdown")
    p.add_argument("--shutdown-cmd", default="sudo -n /usr/bin/systemctl poweroff -i",
                   help="install.sh allows exactly this command for the agent's user in /etc/sudoers.d/nas-agent")
    p.add_argument("--cache-url", default="http://nas-kvm.local:81",
                   help='the board\'s file cache ("" = off)')
    p.add_argument("--cache-token", default="", help="CACHE_TOKEN from the board's SECRETS.h")
    p.add_argument("--cache-recent", type=int, default=50, help="how many recently used files to keep on the board")
    p.add_argument("--cache-max-file-mb", type=int, default=20)
    p.add_argument("--cache-interval", type=int, default=300, help="seconds between syncs while the NAS is on")
    p.add_argument("--cache-shutdown-s", type=int, default=40, help="at most this long for the sync before shutdown")
    p.add_argument("--quiet", action="store_true")
    args = p.parse_args(argv)
    args.db_url = args.db_url.rstrip("/")
    args.max_upload = args.max_upload_mb * 1024 ** 2
    args.keep_free = args.keep_free_mb * 1024 ** 2
    os.makedirs(users_dir(), exist_ok=True)
    args.cache_url = args.cache_url.rstrip("/")
    if args.cache_url:
        cache_wake.set()                          # first sync a few seconds after start
        threading.Thread(target=cache_loop, daemon=True).start()
    server = ThreadingHTTPServer((args.bind, args.port), Handler)
    server.daemon_threads = True
    print(f"nas-agent on http://{args.bind}:{args.port}  files in {args.root}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
