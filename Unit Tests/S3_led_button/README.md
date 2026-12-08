# Unit test – Freenove ESP32-S3 CAM: on-board LEDs and the BOOT button

**What it tests:** the physical UI on the board itself: the blue status LED (IO2), the RGB LED (WS2812, IO48) and
the BOOT button (IO0), which the firmware uses as a "wake the NAS" button. The button logic (falling edge + 1 s
lockout) is the same as the firmware's, so one press must count exactly once.
**Status:** works (8/12/2026).

## Hardware and wiring
Nothing to wire. Only the board and a USB cable on the COM port.

## How to run
1. Tools: board **ESP32S3 Dev Module**, USB Mode = **Hardware CDC and JTAG**.
2. Upload `S3_led_button.ino`, open the Serial Monitor at 115200, press RST.
3. Press BOOT a few times, short and long.

## Expected result (pass)
1. The blue LED blinks 3 times.
2. The RGB LED shows red, green, blue for one second each.
3. `Button (IO0 = BOOT) reads HIGH now`.
4. Each press prints `Press #n -> ...` **once** (also a long press), the RGB LED changes to the next NAS-state
   color (off / yellow / green / red), and the blue LED is lit while the button is held.

If the RGB LED stays dark, check the Freenove pinout for this board revision: some boards have no WS2812 or put it
on another pin. Write what you found below.

## Results
| Date | Result | Notes |
|---|---|---|
| 8/12/2026 | works | uploaded from a Windows PC |
