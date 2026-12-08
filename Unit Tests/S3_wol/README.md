# Unit test – Freenove ESP32-S3 CAM: Wake-on-LAN and "is the NAS up?"

**What it tests:** the board on its own powers the NAS on: it sends the magic packet (to the subnet broadcast and
to 255.255.255.255, 3 times, as in the firmware), then finds the NAS by mDNS and checks it is up (Samba port 445
or SSH port 22 answers), and prints how long the NAS took to boot.
**Status:** works. Tested through the firmware, which has the same code (`ESP32/nas_controller/nas_power.h`):
the board wakes the NAS and reports it up.

The NAS side (BIOS, `ethtool`, NetworkManager) is described in `../NAS_wol/README.md`.

## Hardware and wiring
Nothing to wire. The trigger is the **BOOT** button (IO0). The NAS must be on the same network, connected by cable.

## How to run
1. Copy `ESP32/SECRETS.example.h` into this folder as `SECRETS.h` and fill in `WIFI_SSID` / `WIFI_PASSWORD`
   (the NAS's network, 2.4GHz). `SECRETS.h` is in `.gitignore`.
2. If the NAS hostname is not `icst-ThinkCentre-M93p`, change `NAS_HOSTNAME` at the top of the sketch.
3. Tools: board **ESP32S3 Dev Module**, USB Mode = **Hardware CDC and JTAG**. Upload, Serial Monitor at 115200.
4. **Test A, NAS on:** type `c`. Expected: `NAS 10.x.x.x: UP (Samba 445)`.
   On the NAS run `sudo tcpdump -i eno1 udp port 9`, press BOOT: 6 lines of `UDP, length 102`.
5. **Test B, the real one:** `sudo poweroff` (or `systemctl suspend`) on the NAS, wait until it is off, press BOOT.

## Expected result (pass)
- `[PASS] Wi-Fi: IP ..., broadcast ...`
- `[PASS] magic packet -> D8:CB:8A:06:5E:EE via ... (6/6 sent)`
- Test B: the NAS powers on within a few seconds, and after it boots: `[PASS] NAS up after N s (port 445 answered)`.

## Results
| Date | Result | Notes |
|---|---|---|
| 8/12/2026 | works with both broadcasts (from a laptop) | the subnet broadcast alone did not wake it on this network, so the firmware and this test send to both |
