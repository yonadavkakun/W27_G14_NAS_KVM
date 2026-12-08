// Unit test – Freenove ESP32-S3-WROOM CAM: USB mouse with ABSOLUTE position (custom HID descriptor) + keyboard.
// Tools: board "ESP32S3 Dev Module", USB Mode = "USB-OTG (TinyUSB)", Upload Mode = "UART0 / Hardware CDC".
// Upload through the COM port, then move the cable to the board's native USB port.
// Each BOOT press jumps the pointer to the next position: top-left, top-right, bottom-right, bottom-left,
// then clicks in the center. Coordinates are 0..32767 on each axis, scaled by the computer to its screen.

#include "USB.h"
#include "USBHID.h"
#include "USBHIDKeyboard.h"

USBHID HID;
USBHIDKeyboard Keyboard;

#define ABS_MOUSE_REPORT_ID 0x10   // not used by the library's built-in devices

// HID report descriptor: 3 buttons + absolute X/Y in the range 0..32767
static const uint8_t absMouseDescriptor[] = {
  0x05, 0x01,        // Usage Page (Generic Desktop)
  0x09, 0x02,        // Usage (Mouse)
  0xA1, 0x01,        // Collection (Application)
  0x85, ABS_MOUSE_REPORT_ID,
  0x09, 0x01,        //   Usage (Pointer)
  0xA1, 0x00,        //   Collection (Physical)
  0x05, 0x09,        //     Usage Page (Buttons)
  0x19, 0x01, 0x29, 0x03,
  0x15, 0x00, 0x25, 0x01,
  0x95, 0x03, 0x75, 0x01,
  0x81, 0x02,        //     Input: 3 button bits
  0x95, 0x01, 0x75, 0x05,
  0x81, 0x03,        //     Input: 5 padding bits
  0x05, 0x01,        //     Usage Page (Generic Desktop)
  0x09, 0x30, 0x09, 0x31,             // Usage X, Y
  0x16, 0x00, 0x00, 0x26, 0xFF, 0x7F, // Logical 0..32767
  0x75, 0x10, 0x95, 0x02,
  0x81, 0x02,        //     Input: absolute X, Y (16 bit each)
  0xC0,              //   End Collection
  0xC0               // End Collection
};

class AbsoluteMouse : public USBHIDDevice {
public:
  AbsoluteMouse() {
    static bool added = false;
    if (!added) { added = true; HID.addDevice(this, sizeof(absMouseDescriptor)); }
  }
  void begin() { HID.begin(); }
  uint16_t _onGetDescriptor(uint8_t *buffer) override {
    memcpy(buffer, absMouseDescriptor, sizeof(absMouseDescriptor));
    return sizeof(absMouseDescriptor);
  }
  // x, y: 0..32767 across the whole screen
  bool moveTo(uint16_t x, uint16_t y, uint8_t buttons = 0) {
    uint8_t report[5] = { buttons, (uint8_t)(x & 0xFF), (uint8_t)(x >> 8),
                          (uint8_t)(y & 0xFF), (uint8_t)(y >> 8) };
    return HID.SendReport(ABS_MOUSE_REPORT_ID, report, sizeof(report));
  }
  void clickAt(uint16_t x, uint16_t y) {
    moveTo(x, y, 0); delay(30);
    moveTo(x, y, 1); delay(60);   // left button down
    moveTo(x, y, 0);              // left button up
  }
};

AbsoluteMouse Mouse;

void setup() {
  pinMode(0, INPUT_PULLUP);   // the BOOT button
  Keyboard.begin();
  Mouse.begin();
  USB.begin();
}

int step = 0;
void loop() {
  if (digitalRead(0) == LOW) {          // each BOOT press = next position
    switch (step % 5) {
      case 0: Mouse.moveTo(0, 0); break;             // top-left
      case 1: Mouse.moveTo(32767, 0); break;         // top-right
      case 2: Mouse.moveTo(32767, 32767); break;     // bottom-right
      case 3: Mouse.moveTo(0, 32767); break;         // bottom-left
      case 4: Mouse.clickAt(16383, 16383); break;    // click in the center
    }
    step++;
    delay(400);
  }
}
