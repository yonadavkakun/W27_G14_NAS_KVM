// Unit test – Freenove ESP32-S3-WROOM CAM: on-board LEDs and the BOOT button (the physical UI of the board).
// What it tests:
//   1. The blue status LED on IO2 (the firmware lights it while Wi-Fi is connected).
//   2. The RGB LED (WS2812) on IO48: red, green, blue, then the colors the firmware will use for NAS states.
//   3. The BOOT button on IO0 (the firmware sends Wake-on-LAN when it is pressed): every press is counted,
//      with the same falling-edge + 1 s lockout logic as the firmware, so one press = exactly one count.
// Tools: board "ESP32S3 Dev Module", USB Mode = "Hardware CDC and JTAG". Cable on the COM port. Nothing to wire.

#define STATUS_LED_PIN 2
#define RGB_LED_PIN    48
#define BUTTON_PIN     0

struct Color { uint8_t r, g, b; const char *meaning; };
static const Color STATES[] = {
  {0, 0, 0, "off: NAS off"},          {40, 25, 0, "yellow: NAS waking"},
  {0, 40, 0, "green: NAS on"},        {40, 0, 0, "red: no response / error"},
};

void setup() {
  Serial.begin(115200);
  delay(1500);
  Serial.println("\n=== S3 LED + button test ===");
  pinMode(STATUS_LED_PIN, OUTPUT);
  pinMode(BUTTON_PIN, INPUT_PULLUP);

  Serial.println("1. Blue LED (IO2) blinks 3 times");
  for (int i = 0; i < 3; i++) {
    digitalWrite(STATUS_LED_PIN, HIGH); delay(300);
    digitalWrite(STATUS_LED_PIN, LOW);  delay(300);
  }
  Serial.println("2. RGB LED (IO48): red, green, blue, 1 s each");
  rgbLedWrite(RGB_LED_PIN, 40, 0, 0); delay(1000);
  rgbLedWrite(RGB_LED_PIN, 0, 40, 0); delay(1000);
  rgbLedWrite(RGB_LED_PIN, 0, 0, 40); delay(1000);
  rgbLedWrite(RGB_LED_PIN, 0, 0, 0);
  Serial.printf("3. Button (IO0 = BOOT) reads %s now (expected HIGH = not pressed)\n",
                digitalRead(BUTTON_PIN) ? "HIGH" : "LOW");
  Serial.println("   Press BOOT: each press advances the RGB LED to the next NAS state and is counted once.");
}

void loop() {
  static bool lastPressed = false;
  static unsigned long lastPress = 0;
  static int presses = 0;
  const bool pressed = digitalRead(BUTTON_PIN) == LOW;
  digitalWrite(STATUS_LED_PIN, pressed);   // blue LED follows the button
  if (pressed && !lastPressed && millis() - lastPress > 1000) {
    lastPress = millis();
    presses++;
    const Color &c = STATES[presses % 4];
    rgbLedWrite(RGB_LED_PIN, c.r, c.g, c.b);
    Serial.printf("Press #%d -> %s\n", presses, c.meaning);
  }
  lastPressed = pressed;
  delay(10);
}
