# Unit test – NAS: Samba file share

**What it tests:** the NAS shares its files over the home network with Samba: the share is visible, a user can
sign in, upload and download a file without changing it, and how fast. Also that `full_audit` logs file opens,
because the file cache will use that log to know which files are "recent".
**Status:** works. The share opens over the local network, and the app's Files tab and a computer on the network
read and write the same files.

## Hardware
The NAS (Lenovo M93p, Ubuntu) on a cable to the router, and a laptop on the same network.

## How to run
On the NAS:
```bash
systemctl status smbd          # active (running)
testparm -s                    # no errors; shows the shares
sudo smbstatus                 # who is connected right now
```
From a laptop (macOS / Linux; replace the share and user names with yours):
```bash
smbclient -L //<nas-ip> -U <user>                     # lists the shares
head -c 100000000 /dev/urandom > test.bin             # a 100 MB test file
time smbclient //<nas-ip>/<share> -U <user> -c 'put test.bin'
time smbclient //<nas-ip>/<share> -U <user> -c 'get test.bin back.bin'
shasum test.bin back.bin                              # both hashes must be the same
```
Audit log (after opening a file from the laptop):
```bash
sudo journalctl -t smbd_audit --since "5 min ago"     # or: grep smbd_audit /var/log/syslog
```
Outside the home (safety): the router must have **no** port forward for 445. Samba is reached from outside only
through Tailscale (not set up yet).

## Expected result (pass)
- The share is listed, sign-in works with the user's password, and a wrong password is refused.
- The two hashes are identical.
- Upload / download over cable + Wi-Fi: write down the MB/s (100 MB ÷ seconds).
- The audit log shows a line with the user and the file that was opened.

## Results
| Date | Result | Upload / download (MB/s) | Notes |
|---|---|---|---|
| 8/12/2026 | works | | share opens from a Mac; a file uploaded in the app's Files tab appears on the NAS |
