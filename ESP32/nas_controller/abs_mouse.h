// USB mouse with ABSOLUTE position (0..32767 on each axis), as a custom HID device.
// The library's USBHIDMouse only moves relative to the current position, which is useless for
// "click where the user tapped on the camera image". Tested in Unit Tests/S3_abs_mouse/.
//
// Report (7 bytes): buttons (5 bits + 3 padding), X (16 bit), Y (16 bit), wheel (-127..127), horizontal pan (-127..127).
// The mouse keeps its current position and buttons, so buttons can be held (drag) and the wheel used at the
// current position.
//
// Its top-level usage is Pointer, not Mouse. Linux makes ONE input device per top-level usage of a USB device, so
// with Mouse it shared one with the relative mouse (USBHIDRelativeMouse, trackpad mode) - and Linux drops usages
// that are already mapped, so this mouse's buttons and wheel were silently ignored: the pointer moved but taps
// never clicked (seen on Ubuntu; Windows keeps the two apart). Windows also takes Pointer as a mouse.
#pragma once
#include "USBHID.h"

extern USBHID HID;   // defined in nas_controller.ino

#define ABS_MOUSE_REPORT_ID 0x10   // not used by the library's built-in devices

// Mouse button masks
#define MOUSE_BTN_LEFT    0x01
#define MOUSE_BTN_RIGHT   0x02
#define MOUSE_BTN_MIDDLE  0x04
#define MOUSE_BTN_BACK    0x08
#define MOUSE_BTN_FORWARD 0x10
#define MOUSE_BTN_ALL     0x1F

static const uint8_t absMouseDescriptor[] = {
  0x05, 0x01,        // Usage Page (Generic Desktop)
  0x09, 0x01,        // Usage (Pointer) - not Mouse, see above
  0xA1, 0x01,        // Collection (Application)
  0x85, ABS_MOUSE_REPORT_ID,
  0x09, 0x01,        //   Usage (Pointer)
  0xA1, 0x00,        //   Collection (Physical)
  0x05, 0x09,        //     Usage Page (Buttons)
  0x19, 0x01, 0x29, 0x05,
  0x15, 0x00, 0x25, 0x01,
  0x95, 0x05, 0x75, 0x01,
  0x81, 0x02,        //     Input: 5 button bits
  0x95, 0x01, 0x75, 0x03,
  0x81, 0x03,        //     Input: 3 padding bits
  0x05, 0x01,        //     Usage Page (Generic Desktop)
  0x09, 0x30, 0x09, 0x31,             // Usage X, Y
  0x16, 0x00, 0x00, 0x26, 0xFF, 0x7F, // Logical 0..32767
  0x75, 0x10, 0x95, 0x02,
  0x81, 0x02,        //     Input: absolute X, Y (16 bit each)
  0x09, 0x38,        //     Usage (Wheel)
  0x15, 0x81, 0x25, 0x7F,             // Logical -127..127
  0x75, 0x08, 0x95, 0x01,
  0x81, 0x06,        //     Input: relative wheel
  0x05, 0x0C,        //     Usage Page (Consumer)
  0x0A, 0x38, 0x02,  //     Usage (AC Pan) = horizontal wheel
  0x15, 0x81, 0x25, 0x7F,
  0x75, 0x08, 0x95, 0x01,
  0x81, 0x06,        //     Input: relative horizontal wheel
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

  uint8_t buttons() const { return _buttons; }

  // x, y: 0..32767 across the whole screen. Keeps the buttons that are currently held (so this also drags).
  bool moveTo(uint16_t x, uint16_t y) { _x = x; _y = y; return send(0, 0); }
  // Hold exactly these buttons (0 = release all) at the current position.
  bool setButtons(uint8_t buttons) { _buttons = buttons & MOUSE_BTN_ALL; return send(0, 0); }
  // Wheel: vertical > 0 scrolls up, horizontal > 0 scrolls right. Large values go out in several reports.
  void scroll(int vertical, int horizontal) {
    while (vertical || horizontal) {
      const int v = constrain(vertical, -127, 127), h = constrain(horizontal, -127, 127);
      send((int8_t)v, (int8_t)h);
      vertical -= v; horizontal -= h;
    }
  }
  // Click (press + release) the given buttons at the current position, `count` times (2 = double click).
  void click(uint8_t button, int count) {
    const uint8_t held = _buttons;
    for (int i = 0; i < count; i++) {
      setButtons(held | button); delay(30);
      setButtons(held & ~button);
      if (i + 1 < count) delay(60);
    }
  }
  void clickAt(uint16_t x, uint16_t y, uint8_t button = MOUSE_BTN_LEFT) {
    moveTo(x, y); delay(20);
    click(button, 1);
  }
  void doubleClickAt(uint16_t x, uint16_t y) {
    moveTo(x, y); delay(20);
    click(MOUSE_BTN_LEFT, 2);
  }

private:
  uint16_t _x = 16383, _y = 16383;
  uint8_t _buttons = 0;
  bool send(int8_t wheel, int8_t pan) {
    uint8_t report[7] = { _buttons, (uint8_t)(_x & 0xFF), (uint8_t)(_x >> 8),
                          (uint8_t)(_y & 0xFF), (uint8_t)(_y >> 8), (uint8_t)wheel, (uint8_t)pan };
    return HID.SendReport(ABS_MOUSE_REPORT_ID, report, sizeof(report));
  }
};
