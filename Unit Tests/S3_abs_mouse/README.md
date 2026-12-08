# Unit test – Freenove ESP32-S3 CAM: mouse with absolute position

**What it tests:** a custom HID mouse that sends absolute positions (0..32767) next to the keyboard, so a tap on the
camera image puts the pointer exactly there, wherever it was before.

**Result: works** on a Windows laptop. Tested 27/11/2026.

## Why
In the KVM the user taps a point on the camera image of the screen, and the pointer must jump exactly there.
The library's `USBHIDMouse` only moves relative to the current position, so the board can't know where the pointer ends up.
An absolute mouse sends a position on a 0..32767 scale on each axis; the computer maps it to its own screen size
(the same way tablets and virtual machines work).

## How it works
A custom `USBHIDDevice` with its own HID report descriptor (3 buttons + 16-bit absolute X/Y, report ID 0x10),
next to the standard `USBHIDKeyboard`. The board enumerates as keyboard + absolute mouse.

## How to run
1. Tools: board **ESP32S3 Dev Module**, **USB Mode = USB-OTG (TinyUSB)**. Upload `S3_abs_mouse.ino` through the COM port.
2. Move the cable to the native USB port.
3. Press BOOT five times: the pointer jumps to top-left, top-right, bottom-right, bottom-left, then clicks in the center.
   It reaches the same spots wherever the laptop's own mouse was before.

## For the app
To click where the user tapped: `x = tap_x / image_width * 32767`, `y = tap_y / image_height * 32767`,
after correcting the camera perspective with the 4-corner calibration (and the H-Mirror setting of the camera).

## Not tested yet
- The absolute mouse in the BIOS/UEFI (keyboard works there; some BIOSes only support a relative mouse).
- On the NAS itself (Lenovo M93p).
