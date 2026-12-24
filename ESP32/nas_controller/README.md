# Controller firmware – Freenove ESP32-S3-WROOM CAM (`nas_controller`)

The one sketch that runs on the board:
- **NAS power:** Wake-on-LAN, an up/down check of the NAS, and commands and state through Firebase (`nas_power.h`).
- **KVM:** a web page and a WebSocket API that show the NAS screen (the board's camera filming the monitor) and control
  it as a USB keyboard and mouse, including in the BIOS.
- **Cache:** recently used files on the microSD card, served on port 81 while the NAS is off (`nas_cache.h`).

Power: a USB charger on the COM (USB-UART) port. The native USB (OTG) port goes to the NAS (keyboard + mouse).

## Setup
1. Copy `ESP32/SECRETS.example.h` into this folder as `SECRETS.h` (git-ignored) and fill in WIFI_SSID / WIFI_PASSWORD
   (2.4 GHz).
2. Arduino IDE → Tools: ESP32S3 Dev Module, PSRAM = OPI PSRAM, Partition Scheme = Huge APP,
   **USB Mode = USB-OTG (TinyUSB)**, Upload Mode = UART0 / Hardware CDC.
3. Library Manager: **FirebaseClient** by Mobizt (2.x).
4. Upload via the COM port, open the Serial Monitor (115200), press EN/RST and note the printed address.
5. Connect the board's native USB port to the computer it controls.
6. Open `http://<address>/` from a phone or laptop on the same Wi-Fi (or `http://nas-kvm.local/`).

### Firebase (optional)
In `SECRETS.h`:
- `FIREBASE_API_KEY`: the **web** `apiKey` from `flutter_app/lib/firebase_options.dart`.
- `FIREBASE_DATABASE_URL`: the project's Realtime Database URL.
- `FIREBASE_USER_EMAIL` / `FIREBASE_USER_PASSWORD`: an account for the board. Sign it up in the app, then as the
  homeowner: Settings → Family members → role **device**.
- Leave the Firebase values empty to run without Firebase (local network only).

### NAS address
In `nas_power.h`: `NAS_MDNS_NAME` = the NAS hostname (`hostname` on the NAS), or `NAS_STATIC_IP`. Without it the board
still wakes the NAS, but can't tell whether it came up (it checks Samba, port 445, or SSH, port 22).

## KVM features
- **Video + click:** live video of the screen; a tap on the image is an absolute mouse click at that point.
- **Keyboard:** text, special keys (Ctrl+Alt+Del, Esc, Enter, arrows, F1–F12, Del), live keyboard mode.
- **Calibration:** tap the 4 screen corners once; the board computes a perspective transform (`homography.h`) and maps
  every tap from image to screen coordinates. Saved on the board.
- **Trackpad:** the board is also a normal (relative) USB mouse. Commands `R DX DY` (move like a mouse) and
  `T a|r` (buttons / wheel go to the absolute or the relative mouse).
- **App input over WebSocket** (`/ws`): keys held and released separately (modifiers, auto-repeat, Ctrl+click), mouse
  buttons held (drag), vertical and horizontal wheel, in-order delivery. The absolute mouse has 5 buttons + wheel +
  horizontal wheel.
- **Several apps at once (for now):** there is no lock on who controls the computer yet; "one controller at a time"
  is planned. When the app that sent input last disconnects, its held keys and
  buttons are released.
- **Access token (homeowner only):** with `#define KVM_TOKEN "..."` in `SECRETS.h`, everything that controls the
  computer or shows its screen needs the token: on `/ws` the first message `a <token>` (ESP-IDF 5.5 never shows the firmware the handshake URL, so `?k=` counts only on older cores), and `auth=` on `/input`, `/key`, `/type`, `/capture`,
  `/takeover`, `/connections/close`, `/video`, `/calibrate`, `:81/stream`, `:81/frame` (otherwise 401). `/status` and `/nas/*` stay open.
  The web page: `http://<board>/?auth=<token>` (it passes the token on). In the app, the homeowner enters the token
  once in Settings; it is saved in Firebase at `/admin/kvm_token` (homeowner-only), so their other devices load it.
  Family members have no KVM tab and can't read the token.

## Endpoints
| URL | What |
|---|---|
| `/` | KVM page |
| `/input?t=click\|dbl\|move&x=0..32767&y=0..32767&b=1\|2\|4` | mouse command |
| `/type?s=<url-encoded text>` | type text (ASCII, US layout) |
| `/key?k=enter\|esc\|tab\|backspace\|delete\|up\|down\|left\|right\|home\|end\|pgup\|pgdn\|f1..f12\|win\|alttab\|altf4\|ctrlaltdel` | special key or combination |
| `/capture` | one JPEG frame |
| `/video?res=qvga\|vga\|svga\|xga\|hd\|sxga\|uxga&q=4..63&mirror=0\|1&flip=0\|1` | change resolution / JPEG quality / mirror / flip (saved in flash, kept after restart) |
| `/status` | JSON status: FPS, resolution, quality, Wi-Fi signal, API version |
| `/calibrate?c=x0,y0,...,x3,y3` / `?clear=1` | save the screen corners TL,TR,BR,BL in image coordinates (0..32767) / remove |
| `/takeover` | disconnect the current video viewer (the page calls it on load) |
| `/connections/close` | close every other connection on ports 80 and 81 (apps, tabs, video viewers). The homeowner's app sends the same through Firebase (`/nas/command` = `close_connections`), and can also send `restart` |
| `/nas/status`, `POST /nas/wake` | NAS power state (JSON) / send Wake-on-LAN – see `nas_power.h` |
| `ws://<address>/ws` | ordered input stream used by the Flutter app: key down/up (USB HID usages), mouse move / hold buttons / click / wheel, text, ping. Releases everything if the app disconnects or goes silent for 5 s with something held. Protocol in `nas_controller.ino`, "Input over WebSocket" |
| `:81/frame` | one fresh JPEG frame (low-latency mode: the page pulls the next frame after showing this one) |
| `:81/stream` | MJPEG video, one viewer at a time |

## How to check
- Serial Monitor (COM port): `Ready. Open http://<ip>/`, `NAS power: broadcast ...`, and `[firebase] signed in` if
  Firebase is set up.
- KVM: `http://<ip>/` shows the NAS screen; clicks and keys work (also from the app).
- Calibration: put the camera at an angle to the screen, press Calibrate, tap the 4 corners in order: the blue outline
  matches the screen, and a tap on a small target (e.g. a window's X) hits it.
- Wake-on-LAN from the board's page: **Wake NAS** → the NAS turns on; the page shows Waking… → On.
- Wake-on-LAN from the app: Power → **Turn the NAS on** → the NAS turns on, `/nas/command` disappears,
  `/nas/last_command/result` = `sent`.
- NAS reachable: Samba (445) or SSH (22) answers → state **On**.
- Input: phone on the KVM screen → the serial log shows `ws: app connected (first input)`, the dot is green, a tap
  clicks on the computer.
- Access token: without it `http://<board>/` shows no video and clicks fail; `http://<board>/?auth=<token>` works.

The calibration math is tested without the board in `Unit Tests/kvm_homography/`.

## Notes
- **Video modes.** *Low latency* (default): the page fetches `:81/frame`, shows it, then fetches the next one, so frames
  can't pile up in the network and the picture never falls behind the clicks. *Smooth stream*: MJPEG from
  `:81/stream`; smoother, but on a slow network frames can queue up and the picture lags behind the clicks.
- **When the video drops** (stream error, board restarted, Wi-Fi lost) the page hides the last frame, shows
  "Video disconnected, reconnecting..." and reconnects by itself. A silent drop is detected from `/status` (two failed
  or not-streaming answers in a row, polled every 2 s).
- **Video settings:** resolution, JPEG quality (lower = sharper but fewer FPS), Mirror and Flip (both off by default)
  and a live FPS readout. The camera buffers are allocated for the largest size (UXGA), so any resolution can be
  chosen at run time.
- **One video viewer at a time.** The page calls `/takeover` once on load, then shows a plain MJPEG stream and
  reconnects only if the stream drops. To check the video server alone: `http://<ip>:81/stream`.
- Only English (ASCII) text can be typed: the board sends US-layout key codes.
- Finding the board's address while the native USB port is in use: `http://nas-kvm.local/`, the router's device list,
  or the Serial Monitor on the COM port (the address is printed every 30 s).
- Remote access from other networks: Tailscale, with the NAS as a subnet router, so a phone on cellular reaches the
  board's page. Configuration only, no firmware change.
