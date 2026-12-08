# Unit tests

One folder per part of the system. Each test checks **one** part on its own, so when the whole system fails we can
find the broken part by elimination. Every folder has a README with the same sections: what it tests, hardware and
wiring, how to run, expected result (pass), and a results table with dates.

The course report built from these tests: `UNIT_TESTS_REPORT_Home_NAS_KVM_group14.docx` (and `.md`).
"HW n" / "Net n" below are the row numbers in its hardware and communication tables.

## Tests on the board (Freenove ESP32-S3 WROOM CAM)

| Folder | What it proves | Wiring | Status | Report |
|---|---|---|---|---|
| `S3_camera/` | The camera starts, is an OV2640, and how many FPS it gives per resolution; MJPEG stream over Wi-Fi | none | camera works (27/11); new sketch not run yet | HW 1, Net 1 |
| `S3_hid/` | Native USB works as keyboard + mouse, also in the BIOS | USB cable to the PC | works (27/11) | HW 2 |
| `S3_abs_mouse/` | Mouse with absolute position (a tap on the image = the same point on the screen) | USB cable to the PC | works (27/11) | HW 3 |
| `S3_sd/` | The microSD slot (for the cache): read/write and speed | microSD card | works (27/11) | HW 4 |
| `S3_oled/` | The OLED display on IO41/IO42 | 4 wires | works (8/12) | HW 5 |
| `S3_led_button/` | Blue LED (IO2), RGB LED (IO48), BOOT button | none | works (8/12) | HW 6 |
| `S3_wol/` | The board wakes the NAS (magic packet) and detects that it is up (port 445/22) | none | works in the firmware (wake from the app); sketch not run yet | Net 2, Net 3 |
| `S3_firebase/` | Sign-in, write/read, database rules, command from the app arrives | none | works in the firmware (power-on from the app); sketch not run yet | Net 4 |

Board settings for all of them: board **ESP32S3 Dev Module**, PSRAM **OPI**, Partition Scheme **Huge APP**,
USB Mode **Hardware CDC and JTAG**, except `S3_hid` and `S3_abs_mouse`, which need **USB-OTG (TinyUSB)**.
Tests that use the network read `SECRETS.h` from their own folder: copy `ESP32/SECRETS.example.h` there
(it is in `.gitignore`, never commit it).

## Tests on the NAS (Lenovo M93p, Ubuntu)

| Folder | What it proves | Status | Report |
|---|---|---|---|
| `NAS_wol/` | The NAS powers on from a magic packet sent by a laptop (BIOS + Linux settings) | works (1/12) | Net 2 |
| `NAS_samba/` | The Samba share: sign-in, file integrity, speed, audit log | share opens from a Mac; rest not run yet | Net 6 |

## Software tests that run on a PC and on GitHub (no hardware)

| Where | What it proves | How to run |
|---|---|---|
| `kvm_homography/` | The calibration math: a tap on the camera image → the right point on the screen | `g++ -std=c++17 -O2 -I../../ESP32/nas_controller test_homography.cpp -o t && ./t` |
| `flutter_app/test/` | The app's logic: keyboard/mouse protocol and the one-controller lock (`kvm_client_test`), HID key codes (`hid_test`), the MJPEG parser (`mjpeg_test`), NAS status (`nas_status_test`), the magic packet (`wol_test`) | `cd flutter_app && flutter test` |

GitHub runs these on every push that changes them: `kvm_homography` and a compile check of every sketch above in
the "Unit tests" workflow, and `flutter test` in the "Android APK" workflow.

## Not unit-tested here (on purpose)
- The full firmware (`ESP32/nas_controller/`) and the app's screens: they put the tested parts together, so they are
  checked end to end (the checklist in `ESP32/nas_controller/README.md`), not here.
- The NAS agent and Tailscale: not built yet. Each gets a folder here when it is.
