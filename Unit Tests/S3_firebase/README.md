# Unit test – Freenove ESP32-S3 CAM: Firebase Realtime Database

**What it tests:** the cloud link used for power-on from outside the home, with the same library and settings as
the firmware: the board signs in with its own account, writes and reads back a value, the database rules refuse
a write where the board is not allowed, and a command from the app reaches the board through the stream on
`/nas/command`.
**Status:** works. Tested through the firmware, which has the same Firebase code
(`ESP32/nas_controller/nas_power.h`): a power-on command from the app reaches the board, and the board's NAS state
shows in the app.

## Hardware and wiring
Nothing to wire. Any Wi-Fi with internet.

## Before running
- In the Firebase console, the board's account (Authentication → Users) must exist, and in the database
  `/users/<its uid>` must be `{"name": "...", "role": "device"}`.
- Copy `ESP32/SECRETS.example.h` into this folder as `SECRETS.h` and fill in **all** of it: Wi-Fi, `FIREBASE_API_KEY`
  (the web API key), `FIREBASE_DATABASE_URL`, and the board's email and password. `SECRETS.h` is in `.gitignore`.
- Library Manager: **FirebaseClient** by Mobizt, version 2.x.

## How to run
1. Tools: board **ESP32S3 Dev Module**, USB Mode = **Hardware CDC and JTAG**, Partition Scheme = **Huge APP**.
2. Upload `S3_firebase.ino`, open the Serial Monitor at 115200, press RST.
3. When the Serial Monitor says so, press **Power on** in the app (signed in as an approved user).
   This test does not send Wake-on-LAN, so the NAS stays as it is.

## Expected result (pass)
```
[PASS] Wi-Fi connected
[PASS] signed in as ... (≈1-3 s)
[PASS] write /nas/unit_test = 123456 (… ms)
[PASS] read back 123456 (… ms)
[PASS] write outside /nas refused (error …)
Stream /nas/command: event=put data={"action":"wake",...}
[PASS] command from the app arrived through the stream
```
Write down the round-trip times: they show how much the cloud adds to a remote power-on.

## Results
| Date | Result | Sign-in / write / read (ms) | Notes |
|---|---|---|---|
| 8/12/2026 | works | | through the firmware: power-on command from the app, NAS state back to the app |
