# Unit test – Freenove ESP32-S3 CAM: camera (OV2640)

**What it tests:** the camera starts, the sensor is an OV2640, every resolution returns valid JPEG frames, and how
many frames per second the camera gives at each resolution (alone, then over Wi-Fi as a MJPEG stream, the format
the app reads from the firmware).
**Status:** works. The camera and the MJPEG stream were tested with the Espressif CameraWebServer example and in
the firmware's KVM video (results below).

## Hardware and wiring
Nothing to wire: the camera is on the board. For the Wi-Fi part, point it at a screen (that is what the KVM films).

## How to run
1. Tools: board **ESP32S3 Dev Module**, **PSRAM = OPI PSRAM**, **Partition Scheme = Huge APP (3MB No OTA/1MB SPIFFS)**,
   USB Mode = Hardware CDC and JTAG. Cable on the COM port.
2. Copy `ESP32/SECRETS.example.h` into this folder as `SECRETS.h` and fill in `WIFI_SSID` / `WIFI_PASSWORD`
   (2.4GHz). Leave them empty to run only the camera part.
3. Upload `S3_camera.ino`, open the Serial Monitor at 115200, press RST.
4. Open `http://<ip>:81/stream` on a laptop or phone on the same network. In the Serial Monitor, keys
   1-4 switch the resolution (VGA, SVGA, XGA, HD) while streaming; the FPS over Wi-Fi is printed every 5 s.

## Expected result (pass)
- `[PASS] PSRAM found`, `[PASS] camera starts`, `[PASS] sensor is an OV2640`,
  `[PASS] every resolution returns valid JPEG frames`, `[PASS] SVGA reaches 15 fps`, then `ALL PASSED`.
- The sensor runs SVGA and below in a faster mode than XGA/HD/UXGA, so expect about 25 fps at SVGA and about
  12-15 fps at HD. The FPS over Wi-Fi is lower and depends on the network.
- The stream shows the screen, and its text is readable at HD.

## Results (27/11/2026, CameraWebServer example, filming a laptop screen)
| Resolution | Quality | FPS | Text readable |
|---|---|---|---|
| HD (1280×720) | ~50 | ~12 | yes |

## Lessons
- **The laptop and the board must be on the same network.** On a large network (10.x address, e.g. campus) devices can't reach each other: Chrome shows ERR_CONNECTION_TIMED_OUT. A home router or phone hotspot works.
- **The stream slows down over time** if several tabs / Start Stream clicks open several streams, or the Serial Monitor fills up. Keep one tab, clear the Serial Monitor, press EN/RST to recover. Our firmware should allow a single viewer and always send the latest frame.
- H-Mirror was turned on to get the right orientation. The app must know this when mapping a tap on the image to a mouse position.
- 5–10 FPS is enough for a KVM; readability matters more than FPS.
