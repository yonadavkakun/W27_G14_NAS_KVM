# NAS agent – file API for the app

A small service on the NAS (Ubuntu) that lets the app list, download, upload and delete files, and **turn the NAS off
without cutting off someone who is using it**. Python 3 standard library only (`nas_agent.py`), port **8095**.

## How it works
- **Who you are:** every request carries the user's Firebase ID token (`Authorization: Bearer <token>`, or
  `?token=` on a download link). The agent reads `/users/<uid>` from the Realtime Database **with that token**:
  Firebase itself rejects a bad or expired token, and the answer gives the role. Only `homeowner` and `family` get
  in (`pending`, `blocked` and `device` get 403). A token is re-checked at most every 5 minutes.
- **Where the files are:** `~/Desktop/NAS/` of the desktop user, so they show on the NAS's Desktop:
  ```
  ~/Desktop/NAS/
    users.json          uid -> folder name
    users/Alice/        one folder per approved user, made on their first request (name from /users/<uid>/name)
    users/Bob_K/
  ```
- **Who sees what:** a family member sees only their own folder. The homeowner sees `users/`, i.e. everyone's folders
  (their own included), and can read and write inside all of them, but can't delete a user's folder from the app.
- **Safety:** `..`, absolute paths and symlinks that lead outside your folder are refused. Uploads go to
  `<name>.part` and are renamed when complete, never overwrite unless `overwrite=1`, max 2 GB, and are refused if
  less than 2 GB would stay free on the disk.
- **Files are streamed** (256 KB at a time), never held in memory. Downloads support `Range` (video players can seek,
  interrupted downloads can resume).

## API
Paths are relative to what the user sees (`""` = the top).

| Request | What |
|---|---|
| `GET /api/health` | `{"ok": true, "active_transfers": N}`. No token needed |
| `GET /api/me` | `{"uid", "name", "role", "folder"}` |
| `GET /api/files?path=DIR` | `{"path", "entries": [{"name", "dir", "size", "mtime"}]}`, folders first |
| `GET /api/download?path=FILE` | the file |
| `PUT /api/upload?path=FILE[&overwrite=1]` | body = the file's bytes, `Content-Length` required |
| `POST /api/mkdir?path=DIR` | new folder |
| `DELETE /api/files?path=X` | a file, or an empty folder |
| `GET /api/activity` | `{"busy", "reasons": [...], "shutdown": null \| {"in_s", "by"}, "last_error"}` |
| `POST /api/shutdown[?force=1]` | shut down in 60 s. 409 + `reasons` if the NAS is in use; `force=1` = homeowner only |
| `POST /api/shutdown/cancel` | cancel it (any approved user) |

Errors come back as `{"error": "..."}` with 400 / 401 (no or bad token) / 403 (not approved, or outside your folder) /
404 / 409 (exists, or folder not empty) / 411 / 413 (too large, or disk full) / 502 (Firebase unreachable).

## Safe shutdown
The app's Power tab → **Turn the NAS off**:
1. The agent lists what keeps the NAS busy: file transfers in the app, Samba connections (port 445) and SSH sessions
   (both from `ss`, no root needed), and someone at the NAS's own screen who is not idle (`loginctl`, GNOME's
   IdleHint). The login screen (`gdm-greeter`) doesn't count: nobody is logged in.
2. Not busy: any approved user can turn it off. Busy: a family member can't; the homeowner sees the reasons and can
   choose **Turn the NAS off anyway**.
3. The shutdown comes **60 s** later (`--shutdown-delay`), with a notification on the NAS's screen (`notify-send`).
   Anyone can cancel it from the app until then. The notification shows only to a user logged in to the desktop.
4. Then `sudo -n /usr/bin/systemctl poweroff -i`. `install.sh` allows exactly this one command for the agent's user,
   without a password, in `/etc/sudoers.d/nas-agent`. (`-i` because GNOME blocks a plain poweroff while someone is
   logged in.) The `bootnext-ubuntu` service then makes the next boot (also by Wake-on-LAN) go straight to Ubuntu.

Planned: counting the KVM being in use (the board's `/status`), and an automatic shutdown after a long idle time.

## Tests
`python3 test_nas_agent.py` runs the self test (with a fake Firebase). `install.sh` runs it before installing.

## Install (on the NAS)
```bash
cd <repo>/NAS/agent
sudo ./install.sh
```
It runs the self test, installs `/opt/nas-agent/nas_agent.py` and the `nas-agent` service (as the user who ran sudo),
writes the options to `/etc/default/nas-agent`, allows the shutdown command in `/etc/sudoers.d/nas-agent`, opens
port 8095 if `ufw` is on, and (re)starts the service. Run it again after every update.
Logs: `journalctl -u nas-agent -f`.

## Test from a computer on the same network
1. `curl http://<NAS>:8095/api/health` → `{"ok": true, ...}`.
2. Get an ID token for an approved account (Windows PowerShell; the API key is the **web** `apiKey` in
   `flutter_app/lib/firebase_options.dart`):
   ```powershell
   $key = "<web apiKey>"
   $body = @{ email = "<email>"; password = "<password>"; returnSecureToken = $true } | ConvertTo-Json
   $t = (Invoke-RestMethod -Method Post -ContentType "application/json" -Body $body `
         "https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=$key").idToken
   ```
   The token is valid for one hour.
3. Try the API:
   ```powershell
   $nas = "http://<NAS>:8095"
   curl.exe -H "Authorization: Bearer $t" "$nas/api/me"
   curl.exe -H "Authorization: Bearer $t" -T .\test.bin "$nas/api/upload?path=test.bin"
   curl.exe -H "Authorization: Bearer $t" "$nas/api/files"
   curl.exe -H "Authorization: Bearer $t" -o back.bin "$nas/api/download?path=test.bin"
   Get-FileHash .\test.bin, .\back.bin
   curl.exe -X DELETE -H "Authorization: Bearer $t" "$nas/api/files?path=test.bin"
   ```
   The file also appears on the NAS's Desktop, in `NAS/users/<your name>/`.
4. Without a token, or with a `pending` account: 401 / 403.

## From outside the home network (planned)
`sudo tailscale funnel --bg 8095` gives the agent a public HTTPS address (`https://<nas>.<tailnet>.ts.net/`), with
no port open on the router; the app then uses that address instead of `http://<NAS>:8095`. Measured with a
test file: Funnel works but is slow (about 0.2 MB/s, vs 4.2 MB/s on the local network), fine for documents and photos.
