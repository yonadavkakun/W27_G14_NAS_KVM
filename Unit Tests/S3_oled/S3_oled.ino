// Unit test – Freenove ESP32-S3-WROOM CAM + 2.42" 128x64 OLED with an SSD1309 controller (I2C).
// What it tests: the display answers on I2C at 0x3C on the S3 pins chosen in ESP32/parameters.h (SDA 41, SCL 42),
//   and U8g2 can draw on it: a status page like the firmware's (inverted header, text, progress bar), then a
//   counter that changes every second (shows the display keeps updating).
// Tools: board "ESP32S3 Dev Module", USB Mode = "Hardware CDC and JTAG". Library: U8g2 (by oliver).
// Wiring: OLED VDD -> 3V3, GND -> GND, SDA -> IO41, SCL -> IO42.

#include <Wire.h>
#include <U8g2lib.h>

#define OLED_SDA     41
#define OLED_SCL     42
#define OLED_ADDRESS 0x3C

// 2.42" 128x64 OLED with an SSD1309 controller, hardware I2C
U8G2_SSD1309_128X64_NONAME0_F_HW_I2C oledDisplay(U8G2_R0, U8X8_PIN_NONE, OLED_SCL, OLED_SDA);

static bool scanI2c() {
  bool found = false;
  Wire.begin(OLED_SDA, OLED_SCL);
  for (uint8_t addr = 1; addr < 127; addr++) {
    Wire.beginTransmission(addr);
    if (Wire.endTransmission() == 0) {
      Serial.printf("I2C device found at 0x%02X\n", addr);
      if (addr == OLED_ADDRESS) found = true;
    }
  }
  Wire.end();                             // U8g2 starts the bus again with its own settings
  return found;
}

static void drawPage(unsigned long seconds) {
  char line[24];
  oledDisplay.clearBuffer();
  oledDisplay.setFont(u8g2_font_6x10_tr);
  oledDisplay.drawBox(0, 0, 128, 12);     // inverted header: white box, text drawn in XOR
  oledDisplay.setFontMode(1);
  oledDisplay.setDrawColor(2);
  oledDisplay.drawStr(2, 10, "Home NAS + KVM");
  oledDisplay.setDrawColor(1);
  oledDisplay.setFontMode(0);
  oledDisplay.drawStr(0, 26, "NAS: off");
  oledDisplay.drawStr(0, 38, "Cache: 1.2/30 GB");
  snprintf(line, sizeof(line), "Uptime: %lus", seconds);
  oledDisplay.drawStr(0, 50, line);
  oledDisplay.drawFrame(0, 54, 128, 10);
  oledDisplay.drawBox(2, 56, (seconds * 4) % 125, 6);   // moving progress bar
  oledDisplay.sendBuffer();
}

void setup() {
  Serial.begin(115200);
  delay(1500);
  Serial.println("\n=== S3 OLED test ===");
  const bool found = scanI2c();
  Serial.printf("[%s] display answers at 0x%02X\n", found ? "PASS" : "FAIL", OLED_ADDRESS);
  if (!found) Serial.println("No answer: check wiring (SDA/SCL swapped?), 3V3, and the D2 pad bridge on the module");
  oledDisplay.begin();
  drawPage(0);
  Serial.println("Drawing: look at the display (header, 3 lines, a bar that grows every second)");
}

void loop() {
  static unsigned long last = 0;
  if (millis() - last >= 1000) {
    last = millis();
    drawPage(millis() / 1000);
  }
}
