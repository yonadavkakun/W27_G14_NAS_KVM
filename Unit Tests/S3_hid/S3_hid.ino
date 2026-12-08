// Unit test – Freenove ESP32-S3-WROOM CAM: USB keyboard + mouse (HID), also in the BIOS.
// Tools: board "ESP32S3 Dev Module", USB Mode = "USB-OTG (TinyUSB)", Upload Mode = "UART0 / Hardware CDC".
// Upload through the COM port, then move the cable to the board's native USB port.
// Each press of the BOOT button sends one Down-arrow key (moves one line in a BIOS menu)
// and moves the mouse a little to the right.

#include "USB.h"
#include "USBHIDKeyboard.h"
#include "USBHIDMouse.h"

USBHIDKeyboard Keyboard;
USBHIDMouse Mouse;

void setup() {
  pinMode(0, INPUT_PULLUP);   // the BOOT button
  Keyboard.begin();
  Mouse.begin();
  USB.begin();
}

void loop() {
  if (digitalRead(0) == LOW) {        // BOOT pressed
    Keyboard.write(KEY_DOWN_ARROW);
    Mouse.move(50, 0);
    delay(400);                       // one action per press
  }
}
