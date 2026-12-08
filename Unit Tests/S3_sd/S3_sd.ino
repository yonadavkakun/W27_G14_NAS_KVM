// Unit test – Freenove ESP32-S3-WROOM CAM: built-in microSD slot (SD_MMC, 1-bit mode).
// Tools: board "ESP32S3 Dev Module", USB Mode = "Hardware CDC and JTAG". Cable on the COM port.
// Card formatted as FAT32. Writes and reads a small file, then measures 1 MB write/read speed.

#include "FS.h"
#include "SD_MMC.h"

// Freenove ESP32-S3-WROOM CAM microSD pins (verified 27/11/2026)
#define SD_MMC_CLK 39
#define SD_MMC_CMD 38
#define SD_MMC_D0  40

void setup() {
  Serial.begin(115200);
  delay(1500);

  SD_MMC.setPins(SD_MMC_CLK, SD_MMC_CMD, SD_MMC_D0);
  if (!SD_MMC.begin("/sdcard", true)) {        // true = 1-bit mode
    Serial.println("Card mount failed");
    return;
  }
  Serial.printf("Card size: %llu MB\n", SD_MMC.cardSize() / (1024 * 1024));

  // write and read a small file
  File f = SD_MMC.open("/test.txt", FILE_WRITE);
  f.println("hello from ESP32-S3");
  f.close();
  f = SD_MMC.open("/test.txt");
  Serial.print("Read back: ");
  while (f.available()) Serial.write(f.read());
  f.close();

  // speed test: 1 MB in 4 KB blocks
  static uint8_t buf[4096];
  memset(buf, 'A', sizeof(buf));
  unsigned long t = millis();
  f = SD_MMC.open("/speed.bin", FILE_WRITE);
  for (int i = 0; i < 256; i++) f.write(buf, sizeof(buf));
  f.close();
  Serial.printf("Write 1MB: %lu ms\n", millis() - t);

  t = millis();
  f = SD_MMC.open("/speed.bin");
  while (f.available()) f.read(buf, sizeof(buf));
  f.close();
  Serial.printf("Read 1MB: %lu ms\n", millis() - t);
}

void loop() {}
