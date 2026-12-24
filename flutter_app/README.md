# Home NAS – Flutter app (group 14)

One app for the whole project. Each part is a tab, and new parts are added as new tabs:

| Tab | What it does | Needs |
|---|---|---|
| **Home** | NAS state + shortcuts to the other tabs | – |
| **KVM** | Full remote control of the NAS computer: live picture, mouse, keyboard (also in the BIOS). **Homeowner only** (hidden from family accounts) | the KVM board (`ESP32/nas_controller`, firmware API 6); for the sharp picture also `NAS/screen_stream` on the NAS |
| **Power** | Turn the NAS on: through Firebase (from anywhere), through the controller (home network / Tailscale), or from the phone itself. **Turn it off safely** through the NAS agent (see below). Shows only the action that fits the state: no "on" while it is on, no "off" while it is off (both while the controller isn't reporting) | the controller (`ESP32/nas_controller`) + Firebase; the NAS agent for turning off |
| **Files** | Browse, upload, download and open, new folder, delete. Each user has a folder on the NAS; the homeowner sees all of them. While the NAS is off or can't be reached: the controller's copy (recent files open at once, others open once the NAS answers). The network button at the top: the Samba address for computers, and whether it is up | the NAS agent (`NAS/agent`, port 8095): first at the NAS's address the controller reports, then at the address in Settings (Tailscale), whichever answers a 2 s check first |
| Settings (⚙ on Home) | Board / NAS addresses, "Files address" (optional), KVM access token, account, family members (homeowner) | – |

Without Firebase configured the app runs in **local mode** (KVM + local Wake-on-LAN). With Firebase, everyone signs in;
the first account becomes the homeowner, later accounts wait for the homeowner's approval.

## KVM controls

**Several people at once (for now).** There is no lock yet: two phones on the KVM screen both control the computer.
"One person at a time" is planned. Leaving the KVM tab closes the connection, and
the board releases anything that phone held.

**Picture: the NAS screen or the camera** (KVM settings → Video):
- **Auto** (default): while Linux runs and `NAS/screen_stream` is installed, the picture is the NAS's own screen –
  sharp, ~20 FPS, and a tap lands exactly where you tap (no calibration). Otherwise (NAS off, BIOS, booting, frozen)
  the board's camera. The status chip says which one: `NAS screen · … fps` or `camera · … fps`.
- **Camera** / **NAS screen**: always that one. The 4-corner calibration always uses the camera.

**Two mouse modes** (switch in the bar under the video or in the KVM settings):
- **Tap to click** (default): the board's *absolute* mouse – the pointer goes where you touch the camera picture
  (uses the 4-corner calibration).
- **Trackpad**: the board's *relative* mouse, like a laptop trackpad or a USB mouse – the whole area (also around the
  picture) is the pad, the picture is only for looking. Doesn't depend on the camera angle or the calibration, the
  pointer never jumps, and the computer's pointer acceleration applies. Speed in the KVM settings.

| Gesture / control | Tap-to-click mode (default) | Trackpad mode |
|---|---|---|
| Tap | click there (Left / Right / Mid chosen below the video) | click at the pointer |
| Two quick taps | double click | double click |
| Long press | right click | – |
| Long press + drag | drag (select, move windows) | drag |
| One-finger swipe | move the pointer without clicking (hover) | move the pointer |
| Two fingers | scroll (vertical + horizontal) | scroll |
| Two-finger tap | – | right click |

- **Zoom** button: pinch/pan the picture to read small text; taps still click the right spot.
- **Hold**: keeps the left button pressed (drag with separate taps). **✋**: release every key and button.
- **Keyboard ("Keys")**:
  - Modifier bar Ctrl / Shift / Alt / Win / AltGr: *tap* = for the next key or click only, *long press* = held down
    (lock icon) until tapped again – e.g. Shift+click, Ctrl+click, Alt held while pressing Tab several times.
  - Live typing field: every letter typed on the phone keyboard goes out immediately, Backspace and Enter included.
    Only English/US-layout characters (Hebrew can't be typed – the board sends US key codes).
  - "Paste" button: type a longer text or the clipboard (new lines = Enter).
  - Every key on the panel is a real key: down while the finger is on it, so the computer auto-repeats it.
  - Tabs: Keys (Esc, Tab, arrows, Home/End, PgUp/PgDn, Ins/Del, PrtSc, Menu, Caps...), F1–F12, BIOS (F1 setup /
    F12 boot menu on the M93p, arrows, +/−), Shortcuts (Ctrl+C/V/X/Z/A/S/F/L, Alt+Tab, Alt+F4, Win+L/D/E/R,
    Ctrl+Shift+Esc, Ctrl+Alt+T), System (Ctrl+Alt+Del, Linux consoles Ctrl+Alt+F1…F7, **Magic SysRq** including a
    safe "REISUB" reboot of a frozen Linux).
- A laptop / tablet / Bluetooth keyboard is passed through key by key (toggle in the KVM settings).
- KVM settings (sliders icon): 4-corner calibration, tap-to-click vs trackpad, trackpad speed, pause video,
  resolution, JPEG quality, mirror, flip, board stats.

## How the app talks to the board
- **Video:** MJPEG `GET http://<board>:81/stream` (the board captures the next frame while it sends this one), after
  `GET /takeover` so a stale viewer lets go of the board's single video slot. "Continuous stream" off in the KVM
  settings, or the web version: `GET :81/frame` in a loop (the next frame only after the previous one arrived).
  From the NAS screen service: the same, on `http://<NAS IP>:8090/stream` / `/frame`.
- **Token on the input connection:** the first message is `a <token>` (only with a token). ESP-IDF 5.5 answers the
  WebSocket handshake by itself, so the board never sees `?k=` in the URL.
- **Input:** one WebSocket `ws://<board>/ws`, so keys and clicks arrive in order (separate HTTP requests could
  arrive out of order). Protocol in `ESP32/nas_controller/nas_controller.ino` ("Input over WebSocket"). Key codes are USB HID usages.
  If the app disconnects, or goes silent for 5 s while something is held, the board releases every key and button.
- **Settings:** `/status`, `/video`, `/calibrate` over HTTP (same as the board's own web page).
- Optional access token: `#define KVM_TOKEN "..."` in `SECRETS.h`, and the same value in the app's settings. The app
  sends it as `auth=` on HTTP and as the first message on the WebSocket. When the homeowner saves it in Settings it is also stored in
  Firebase at `/admin/kvm_token` (homeowner-only), and the homeowner's other phones pick it up from there.

## Files and safe shutdown (the NAS agent)
- **Files:** the app talks to the NAS agent (`NAS/agent/README.md`) at `http://<NAS>:8095/api/...`, with the user's
  Firebase ID token. The app asks all of these at once and uses the best one that answers within
  2 s: the NAS IP the controller reports in `/nas/status`, the "Files address" in Settings, the NAS IP in Settings. Downloads go to the app's `Download` folder and open with the default app.
- **While the NAS is off:** the tab shows the controller's copy (`GET http://<board>:81/cache/...`), read only. Files
  marked ⚡ open from the controller; for any other file the app offers to turn the NAS on, and opens it when it is up.
- **Outside the NAS's network:** through Tailscale. With Tailscale on the phone, set "Files address" to
  `http://<NAS Tailscale address>:8095`.
- **Safe shutdown (Power tab):** the app asks the agent what keeps the NAS busy (transfers, Samba, SSH, someone at
  the NAS screen) every 3 s. Free: "Turn the NAS off". Busy: family can't, the homeowner gets "Turn the NAS off
  anyway…". The NAS shuts down after 60 s, with a countdown and **Cancel**. The ON/OFF state afterwards comes from the
  controller, so it updates only while the controller is connected.

## Run it

```bash
cd flutter_app
flutter pub get
flutter test                        # unit tests (keys, protocol, Wake-on-LAN packet)
dart run tool/mock_board.dart       # fake KVM board on :8080 / :8081 – prints every command the app sends
flutter run -d chrome               # or an Android phone (needs Android Studio / the Android SDK)
```

With the mock board: Settings → KVM address `localhost`, control port `8080`, video port `8081`; NAS IP address
`localhost` for the fake NAS screen (port 8090). Two browser tabs = two users, to try several apps at once.
To skip the Firebase sign-in while developing: `flutter run -d chrome --dart-define=LOCAL_ONLY=true`.
With the real board: its IP (reserve a fixed IP in the router), ports 80 / 81.

**Web version online:** https://nas-kvm.web.app (Firebase Hosting). To publish a new version:
```bash
flutter build web && firebase deploy --only hosting --project nas-kvm
```

**Android app (APK) – built on GitHub, nothing to install:** every push that changes `flutter_app/` runs the
workflow `.github/workflows/android-apk.yml` (tests, then `flutter build apk --release`). Download: GitHub → **Actions**
→ **Android APK** → the latest green run → **Artifacts** → `home-nas-apk` (a zip with `app-release.apk`). Or from the
terminal: `gh run download --name home-nas-apk`. On the phone, open the APK and allow installing from this source.
To build without a push: Actions → Android APK → **Run workflow**.
- **Signing:** with the repo secrets `ANDROID_KEYSTORE_BASE64` (a PKCS12 key, base64), `ANDROID_KEYSTORE_PASSWORD`
  and `ANDROID_KEY_ALIAS`, every APK is signed with the same key and installs over the previous one (settings kept).
  Without them, each build gets a temporary key: uninstall the old app before installing a new one.

The **phone app** (Android / iOS) is the real target. The web version is for development: a browser can't send
Wake-on-LAN or test port 445, and a page served over HTTPS can't reach the board's plain-HTTP address.

## Firebase setup (once, by whoever owns the Firebase project)
The project's app is connected for Android and web. iOS needs `flutterfire configure` again on a Mac with Xcode.

1. Log in to the Firebase CLI with the account that will own the project:
   `firebase login:add` (then `firebase login:use <email>`).
2. In the [Firebase console](https://console.firebase.google.com) with that account: **Add project**
   (Analytics not needed). Then:
   - **Authentication → Sign-in method → Email/Password → Enable**.
   - **Realtime Database → Create database**, location `europe-west1`, start in **locked mode**.
3. Connect the app (writes `lib/firebase_options.dart` and the Android/iOS config files):
   ```bash
   dart pub global activate flutterfire_cli
   flutterfire configure --project=<project-id> --platforms=android,ios,web
   ```
4. Deploy the database rules from `firebase/database.rules.json`:
   ```bash
   firebase deploy --only database --project <project-id>
   ```
5. Open the app and **create an account – the first one becomes the homeowner**. Family members create their own
   accounts; the homeowner approves them in Settings → Family members.
6. For the controller: create a user for it in Authentication (email + password → `SECRETS.h`), and give it the
   role `device` (add `/users/<uid>` = `{name: "Controller", role: "device"}` in the console, or via Settings →
   Family members once it has a record).

The generated Firebase config (API key, project id) is not a secret – access is controlled by the sign-in and the
database rules – so it is committed like in any Flutter + Firebase project.

### Database layout
```
/owner                 uid of the first homeowner
/users/<uid>           {name, email, role: homeowner|family|pending|blocked|device}
/nas/command           {action: wake, by, byName, at}   ← app; the controller (S3) wakes the NAS and deletes it
/nas/last_command      {action, result: sent|already_on|error, at}   ← controller
/nas/status            {state: off|waking|on|no_response, nas_ip, since_wake_s, last_boot_s, brain_ip, rssi,
                        updated}   ← controller, on every change and every 60 s
/admin/kvm_token       the KVM access token (read and written by the homeowner only)
```
After changing `firebase/database.rules.json`: `firebase deploy --only database --project nas-kvm`.

## Code map
```
lib/main.dart, app.dart                 start-up, sign-in gate, the tab shell
lib/core/app_settings.dart              addresses and preferences stored on the phone
lib/core/firebase_service.dart          sign-in, roles, NAS status / commands / log, users, KVM token
lib/core/files_api.dart                 the NAS agent's API (files, activity, shutdown)
lib/core/cache_api.dart                 the controller's file cache (used while the NAS is off)
lib/core/net/                           Wake-on-LAN packet, UDP / TCP (stubbed on the web)
lib/features/kvm/                       KVM: client (protocol), video + gestures, keyboard panel, settings sheet
lib/features/files/                     the Files tab (browse, upload, download + open)
lib/features/power/                     turn on (Firebase / controller / phone) and the safe-shutdown card
lib/features/home/, auth/, settings/
tool/mock_board.dart                    fake KVM board for development
firebase/database.rules.json            Realtime Database security rules
```
To add a new part of the project: a new folder under `lib/features/`, and a tab in `lib/app.dart`.

## Tests
`flutter test` runs the unit tests (keys, protocol, Wake-on-LAN packet, KVM client). They also run on every push in
GitHub Actions.
