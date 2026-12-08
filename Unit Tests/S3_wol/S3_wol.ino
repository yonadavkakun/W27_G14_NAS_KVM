// Unit test – Freenove ESP32-S3-WROOM CAM: Wake-on-LAN to the NAS, and "is the NAS up?".
// What it tests:
//   1. The board joins the Wi-Fi of the NAS's router and computes the subnet broadcast address.
//   2. It sends the magic packet (6 x 0xFF + the NAS MAC 16 times = 102 bytes, UDP port 9) to the subnet broadcast
//      and to 255.255.255.255, 3 times, exactly like the firmware (ESP32/nas_controller/nas_power.h).
//   3. It finds the NAS IP by mDNS (its hostname) and checks whether the NAS is up: port 445 (Samba) or 22 (SSH)
//      accepts a TCP connection. After a wake it prints how many seconds the NAS took to come up.
// Trigger: press BOOT (IO0), or type w in the Serial Monitor. Type c to only check whether the NAS is up.
// Tools: board "ESP32S3 Dev Module", USB Mode = "Hardware CDC and JTAG". Cable on the COM port. Nothing to wire.
// SECRETS.h: copy ESP32/SECRETS.example.h into this folder and fill in WIFI_SSID / WIFI_PASSWORD
//            (the network the NAS is on, 2.4GHz).

#include <WiFi.h>
#include <WiFiUdp.h>
#include <ESPmDNS.h>
#include "SECRETS.h"

static const uint8_t  NAS_MAC[6]    = {0xD8, 0xCB, 0x8A, 0x06, 0x5E, 0xEE};   // eno1 of the M93p (2/12/2026)
static const char    *NAS_HOSTNAME  = "icst-ThinkCentre-M93p";                // `hostname` on the NAS, no ".local"
static const IPAddress NAS_STATIC_IP(0, 0, 0, 0);                             // fallback if mDNS fails; 0 = none
static const uint16_t NAS_PORTS[]   = {445, 22};
static const int      BUTTON_PIN    = 0;      // BOOT
static const int      LED_PIN       = 2;      // blue on-board LED
static const uint16_t WOL_PORT      = 9;
static const int      WOL_REPEATS   = 3;
static const unsigned long WAKE_TIMEOUT_MS = 180000;

static WiFiUDP udp;
static IPAddress nasIp(0, 0, 0, 0);
static unsigned long wakeSentAt = 0;          // 0 = not waiting for the NAS

static IPAddress broadcastAddress() {
  IPAddress ip = WiFi.localIP(), mask = WiFi.subnetMask();
  return IPAddress(ip[0] | (uint8_t)~mask[0], ip[1] | (uint8_t)~mask[1],
                   ip[2] | (uint8_t)~mask[2], ip[3] | (uint8_t)~mask[3]);
}

static void sendMagicPacket() {
  uint8_t packet[102];
  memset(packet, 0xFF, 6);
  for (int i = 0; i < 16; i++) memcpy(packet + 6 + i * 6, NAS_MAC, 6);
  const IPAddress targets[2] = {broadcastAddress(), IPAddress(255, 255, 255, 255)};
  int sent = 0;
  for (int r = 0; r < WOL_REPEATS; r++) {
    for (const IPAddress &bc : targets)
      if (udp.beginPacket(bc, WOL_PORT) && udp.write(packet, sizeof(packet)) == sizeof(packet) && udp.endPacket())
        sent++;
    delay(100);
  }
  Serial.printf("[%s] magic packet -> %02X:%02X:%02X:%02X:%02X:%02X via %s and 255.255.255.255:%u (%d/%d sent)\n",
                sent == 2 * WOL_REPEATS ? "PASS" : "FAIL", NAS_MAC[0], NAS_MAC[1], NAS_MAC[2], NAS_MAC[3],
                NAS_MAC[4], NAS_MAC[5], targets[0].toString().c_str(), WOL_PORT, sent, 2 * WOL_REPEATS);
  digitalWrite(LED_PIN, LOW); delay(150); digitalWrite(LED_PIN, HIGH);
  wakeSentAt = millis();
}

static void resolveNas() {
  const IPAddress ip = MDNS.queryHost(NAS_HOSTNAME, 1500);
  if (ip != IPAddress(0, 0, 0, 0)) nasIp = ip;
  else if (nasIp == IPAddress(0, 0, 0, 0)) nasIp = NAS_STATIC_IP;
}

// Returns the port that answered, or 0 if the NAS is not up.
static uint16_t nasUp() {
  if (nasIp == IPAddress(0, 0, 0, 0)) resolveNas();
  if (nasIp == IPAddress(0, 0, 0, 0)) return 0;
  for (uint16_t port : NAS_PORTS) {
    WiFiClient c;
    if (c.connect(nasIp, port, 400)) { c.stop(); return port; }
  }
  return 0;
}

static void printNasState() {
  resolveNas();
  const uint16_t port = nasUp();
  if (nasIp == IPAddress(0, 0, 0, 0))
    Serial.printf("NAS: IP unknown (%s.local did not answer; the NAS is off, or set NAS_STATIC_IP)\n", NAS_HOSTNAME);
  else
    Serial.printf("NAS %s: %s\n", nasIp.toString().c_str(), port ? (port == 445 ? "UP (Samba 445)" : "UP (SSH 22)") : "down");
}

void setup() {
  Serial.begin(115200);
  delay(1500);
  Serial.println("\n=== S3 Wake-on-LAN test ===");
  pinMode(BUTTON_PIN, INPUT_PULLUP);
  pinMode(LED_PIN, OUTPUT);
  WiFi.begin(WIFI_SSID, WIFI_PASSWORD);
  Serial.printf("Connecting to %s", WIFI_SSID);
  for (int i = 0; i < 40 && WiFi.status() != WL_CONNECTED; i++) { delay(500); Serial.print('.'); }
  if (WiFi.status() != WL_CONNECTED) {
    Serial.println("\n[FAIL] Wi-Fi: check SECRETS.h and that the network is 2.4GHz");
    return;
  }
  digitalWrite(LED_PIN, HIGH);
  Serial.printf("\n[PASS] Wi-Fi: IP %s, mask %s, broadcast %s, RSSI %d dBm\n", WiFi.localIP().toString().c_str(),
                WiFi.subnetMask().toString().c_str(), broadcastAddress().toString().c_str(), WiFi.RSSI());
  MDNS.begin("nas-wol-test");
  printNasState();
  Serial.println("Press BOOT or type w = send the packet, c = check the NAS");
}

void loop() {
  if (WiFi.status() != WL_CONNECTED) return;

  static bool lastPressed = false;
  static unsigned long lastPress = 0;
  const bool pressed = digitalRead(BUTTON_PIN) == LOW;
  if (pressed && !lastPressed && millis() - lastPress > 1000) { lastPress = millis(); sendMagicPacket(); }
  lastPressed = pressed;

  while (Serial.available()) {
    const char c = Serial.read();
    if (c == 'w' || c == 'W') sendMagicPacket();
    if (c == 'c' || c == 'C') printNasState();
  }

  // After a wake: check every 2 s until the NAS answers or 3 minutes pass
  static unsigned long lastCheck = 0;
  if (wakeSentAt && millis() - lastCheck > 2000) {
    lastCheck = millis();
    if (nasIp == IPAddress(0, 0, 0, 0) || millis() - wakeSentAt > 20000) resolveNas();   // DHCP may change it
    const uint16_t port = nasUp();
    const unsigned long secs = (millis() - wakeSentAt) / 1000;
    if (port) {
      Serial.printf("[PASS] NAS up after %lu s (port %u answered)\n", secs, port);
      wakeSentAt = 0;
    } else if (millis() - wakeSentAt > WAKE_TIMEOUT_MS) {
      Serial.println("[FAIL] NAS did not come up within 3 minutes (see NAS_wol/README.md: BIOS / ethtool settings)");
      wakeSentAt = 0;
    }
  }
}
