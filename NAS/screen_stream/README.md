# NAS screen stream

While Linux runs, the KVM screen in the app shows the **NAS's own screen** instead of the camera picture. It has the
full resolution, sharp text, and about 20 FPS (the camera gives about 12 FPS at 1280×720, and the text is hard to read).
The camera is still used for everything before Linux: the BIOS, the boot menu, and a frozen computer.

Keyboard and mouse still go through the ESP32-S3 (USB HID), so nothing changes there. On the NAS screen picture, a
tap maps straight to screen coordinates, so the 4-corner calibration is not needed.

| | Camera (ESP32-S3) | NAS screen (this service) |
|---|---|---|
| Works in BIOS / boot / frozen Linux | yes | no |
| Picture | photo of the monitor | the screen itself |
| FPS | ~12 at 1280×720 | ~20 (setting) |
| Tap-to-click | needs the 4-corner calibration | exact |

## How it works
- `ffmpeg -f kmsgrab` reads the picture that the graphics card sends to the monitor. So it captures whatever is on
  the screen (the GDM login screen, the desktop, a text console), with nobody logged in, on Wayland too.
  It needs root, so the service runs as root.
- On the M93p (Intel HD 4600) the buffer is tiled, so VA-API converts it (`i965-va-driver`). If that fails, the
  service also tries a direct download (works with linear buffers).
- `screen_stream.py` (Python 3 standard library only) cuts ffmpeg's output into JPEG frames and serves them:
  - `GET /status`: JSON with `ok` (frames are fresh), `width`, `height`, `fps`, `viewers`, `error`.
  - `GET /frame`: one JPEG.
  - `GET /stream`: MJPEG (`multipart/x-mixed-replace`, with Content-Length on every part). Any number of viewers.
- **It captures only while someone is looking.** Any request keeps capture running for 10 more seconds; the app
  polls `/status` every 2 s while its KVM screen is open. Otherwise ffmpeg isn't running, so it doesn't count as
  NAS activity for the idle shutdown.

## Install (on the NAS)
```bash
cd <repo>/NAS/screen_stream
sudo ./install.sh
sudo reboot          # once, so the mouse pointer shows in the picture (see below)
```
What the script does:
1. Installs `ffmpeg`, `vainfo` and `i965-va-driver`.
2. Adds `MUTTER_DEBUG_DISABLE_HW_CURSORS=1` to `/etc/environment`. GNOME normally draws the pointer on a separate
   hardware layer that kmsgrab doesn't capture. Without this, the picture has no pointer.
3. Copies the service to `/opt/nas-screen/`, the unit to `/etc/systemd/system/nas-screen.service`, and creates the
   options file `/etc/default/nas-screen`. Opens port 8090 if `ufw` is on.
4. Self test: captures one frame to `/tmp/nas-screen-test.jpg`.
5. Enables and starts the service (also at every boot).

**Check:** `http://<NAS IP>:8090/stream` in a browser on the same network shows the screen live.

**In the app:**
1. Settings → **NAS IP address**.
2. KVM → sliders icon → Video = **Auto**.

The status chip says `NAS screen · … fps`. It says `camera` while the NAS is off, in the BIOS, or booting.

## Options
In `/etc/default/nas-screen` (then `sudo systemctl restart nas-screen`):

| Option | Default | |
|---|---|---|
| `--fps` | 20 | capture rate |
| `--width` | 1280 | scale down to at most this width (a 1920×1080 screen becomes 1280×720) |
| `--quality` | 6 | JPEG quality, 2 = best / biggest, 31 = smallest |
| `--token` | none | require `?k=TOKEN`; put the same value in the app as the KVM token |
| `--device` | auto | DRM device, e.g. `/dev/dri/card1` |

The traffic at 1280×720, quality 6 and 20 FPS is about 1.5–3 MB/s. That is fine at home. Over Tailscale from
outside, lower it with `--fps 10 --quality 10`.

## Troubleshooting
- `sudo journalctl -u nas-screen -f`: errors from the capture.
- `sudo python3 /opt/nas-screen/screen_stream.py --snapshot /tmp/s.jpg`: one frame, and the pipeline that worked.
- `vainfo` should list the `i965` driver. If it fails: `sudo apt install i965-va-driver`, or
  `LIBVA_DRIVER_NAME=i965` in `/etc/default/nas-screen`.
- `ls /dev/dri`: on Ubuntu 24.04, `card0` may be `simpledrm` and `card1` the Intel GPU. The service tries all cards;
  `--device` forces one.
- **No mouse pointer in the picture:** reboot after the install (`/etc/environment` is read at login). On an Xorg
  session (not Wayland), add `Option "SWcursor" "true"` to the Device section of an `xorg.conf.d` file instead.
- **Black or no picture while the monitor sleeps:** move the mouse. The app falls back to the camera when there are
  no fresh frames.

## Development without the NAS
```bash
python3 screen_stream.py --test-image some.jpg --port 8090   # serves a still image, no ffmpeg needed
python3 screen_stream.py --source test                       # ffmpeg's moving test picture
```
`flutter_app/tool/mock_board.dart` also serves a fake NAS screen on port 8090.
