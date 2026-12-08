# Unit test – Freenove ESP32-S3 CAM: OLED display (2.42", SSD1309, I2C)

**What it tests:** the display answers on I2C at 0x3C on the S3 pins chosen for it (SDA 41, SCL 42 in
`ESP32/parameters.h`), and U8g2 can draw a status page on it and keep updating it.
**Status:** works (8/12/2026).

## Hardware and wiring
2.42" 128×64 OLED, module "2.42OLED-IIC VER:1.1" (4 pins: GND, VDD, SCL, SDA).

| OLED | S3 board |
|---|---|
| VDD | 3V3 (not 5V) |
| GND | GND |
| SDA | IO41 |
| SCL | IO42 |

IO41/IO42 are free on this board: the camera uses 4-13 and 15-18, the SD card 38-40, USB 19/20, PSRAM 35-37.

## How to run
1. Library Manager: install **U8g2** (by oliver).
2. Tools: board **ESP32S3 Dev Module**, USB Mode = **Hardware CDC and JTAG**. Cable on the COM port.
3. Upload `S3_oled.ino`, open the Serial Monitor at 115200, press RST.

## Expected result (pass)
- Serial Monitor: `I2C device found at 0x3C` and `[PASS] display answers at 0x3C`.
- Display: a white header "Home NAS + KVM", three text lines, an uptime counter and a bar that grows every second.

## If it fails
- No I2C address at all = wiring (a loose jumper, SDA/SCL swapped, no 3V3), not code.
- Some of these modules don't ACK on I2C until the **D2 pad** on the back is bridged. The scan then finds nothing,
  but the display may still draw.

## Results
| Date | Result | Notes |
|---|---|---|
| 8/12/2026 | works | address 0x3C, page and moving bar drawn |
