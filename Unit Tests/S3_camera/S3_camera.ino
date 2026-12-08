// Unit test – Freenove ESP32-S3-WROOM CAM: camera (OV2640).
// What it tests:
//   1. The camera starts and the sensor is an OV2640.
//   2. Frames per second from the camera alone (no Wi-Fi) at each resolution the KVM can use.
//   3. (if Wi-Fi is set in SECRETS.h) A MJPEG stream at http://<ip>:81/stream, to check the picture by eye and the
//      FPS over Wi-Fi. This is the same format the app reads from the real firmware.
// Tools: board "ESP32S3 Dev Module", PSRAM = "OPI PSRAM", Partition Scheme = "Huge APP (3MB No OTA/1MB SPIFFS)",
//        USB Mode = "Hardware CDC and JTAG". Cable on the COM port. Serial Monitor at 115200.
// SECRETS.h: copy ESP32/SECRETS.example.h into this folder (only WIFI_SSID / WIFI_PASSWORD are used).

#include "esp_camera.h"
#include <WiFi.h>
#include "SECRETS.h"

// Camera pins of the Freenove ESP32-S3-WROOM CAM (same as CAMERA_MODEL_ESP32S3_EYE)
#define PWDN_GPIO_NUM  -1
#define RESET_GPIO_NUM -1
#define XCLK_GPIO_NUM  15
#define SIOD_GPIO_NUM   4
#define SIOC_GPIO_NUM   5
#define Y2_GPIO_NUM    11
#define Y3_GPIO_NUM     9
#define Y4_GPIO_NUM     8
#define Y5_GPIO_NUM    10
#define Y6_GPIO_NUM    12
#define Y7_GPIO_NUM    18
#define Y8_GPIO_NUM    17
#define Y9_GPIO_NUM    16
#define VSYNC_GPIO_NUM  6
#define HREF_GPIO_NUM   7
#define PCLK_GPIO_NUM  13

struct Size { framesize_t size; const char *name; };
static const Size SIZES[] = {
  {FRAMESIZE_QVGA, "QVGA 320x240"}, {FRAMESIZE_VGA, "VGA 640x480"}, {FRAMESIZE_SVGA, "SVGA 800x600"},
  {FRAMESIZE_XGA, "XGA 1024x768"},  {FRAMESIZE_HD, "HD 1280x720"},  {FRAMESIZE_UXGA, "UXGA 1600x1200"},
};
static const float MIN_FPS_SVGA = 15;   // pass mark: the KVM default (SVGA) must reach this without Wi-Fi

static WiFiServer server(81);
static int failures = 0;

static void check(bool ok, const char *what) {
  Serial.printf("[%s] %s\n", ok ? "PASS" : "FAIL", what);
  if (!ok) failures++;
}

static bool startCamera() {
  camera_config_t c = {};
  c.ledc_channel = LEDC_CHANNEL_0;  c.ledc_timer = LEDC_TIMER_0;
  c.pin_d0 = Y2_GPIO_NUM; c.pin_d1 = Y3_GPIO_NUM; c.pin_d2 = Y4_GPIO_NUM; c.pin_d3 = Y5_GPIO_NUM;
  c.pin_d4 = Y6_GPIO_NUM; c.pin_d5 = Y7_GPIO_NUM; c.pin_d6 = Y8_GPIO_NUM; c.pin_d7 = Y9_GPIO_NUM;
  c.pin_xclk = XCLK_GPIO_NUM; c.pin_pclk = PCLK_GPIO_NUM; c.pin_vsync = VSYNC_GPIO_NUM; c.pin_href = HREF_GPIO_NUM;
  c.pin_sccb_sda = SIOD_GPIO_NUM; c.pin_sccb_scl = SIOC_GPIO_NUM;
  c.pin_pwdn = PWDN_GPIO_NUM; c.pin_reset = RESET_GPIO_NUM;
  c.xclk_freq_hz = 20000000;
  c.pixel_format = PIXFORMAT_JPEG;
  c.frame_size = FRAMESIZE_UXGA;          // allocate for the largest size, so every smaller one fits
  c.jpeg_quality = 12;
  c.fb_count = 2;
  c.fb_location = CAMERA_FB_IN_PSRAM;
  c.grab_mode = CAMERA_GRAB_LATEST;       // like the firmware: always the newest frame, no lag build-up
  const esp_err_t err = esp_camera_init(&c);
  if (err != ESP_OK) Serial.printf("esp_camera_init failed: 0x%x (PSRAM set to OPI? camera cable seated?)\n", err);
  return err == ESP_OK;
}

// Captures for 3 seconds at one resolution; returns frames per second.
static float measureFps(const Size &s) {
  sensor_t *sensor = esp_camera_sensor_get();
  sensor->set_framesize(sensor, s.size);
  for (int i = 0; i < 3; i++) { camera_fb_t *fb = esp_camera_fb_get(); if (fb) esp_camera_fb_return(fb); }
  int frames = 0, bad = 0;
  size_t bytes = 0;
  const unsigned long start = millis();
  while (millis() - start < 3000) {
    camera_fb_t *fb = esp_camera_fb_get();
    if (!fb) { bad++; continue; }
    if (fb->len > 2 && fb->buf[0] == 0xFF && fb->buf[1] == 0xD8) { frames++; bytes += fb->len; } else bad++;
    esp_camera_fb_return(fb);
  }
  const float fps = frames / 3.0f;
  Serial.printf("  %-15s %5.1f fps, %3u KB/frame, %d bad frames\n", s.name, fps,
                frames ? (unsigned)(bytes / frames / 1024) : 0, bad);
  return frames && !bad ? fps : 0;
}

void setup() {
  Serial.begin(115200);
  delay(1500);
  Serial.println("\n=== S3 camera test ===");
  check(psramFound(), "PSRAM found (Tools -> PSRAM = OPI PSRAM)");
  if (!startCamera()) { check(false, "camera starts"); return; }
  check(true, "camera starts");
  sensor_t *sensor = esp_camera_sensor_get();
  Serial.printf("Sensor PID 0x%02X\n", sensor->id.PID);
  check(sensor->id.PID == OV2640_PID, "sensor is an OV2640");

  Serial.println("FPS from the camera alone (3 s each):");
  float svga = 0;
  bool allSizes = true;
  for (const Size &s : SIZES) {
    const float fps = measureFps(s);
    if (fps == 0) allSizes = false;
    if (s.size == FRAMESIZE_SVGA) svga = fps;
  }
  check(allSizes, "every resolution returns valid JPEG frames");
  char msg[64];
  snprintf(msg, sizeof(msg), "SVGA reaches %.0f fps (got %.1f)", MIN_FPS_SVGA, svga);
  check(svga >= MIN_FPS_SVGA, msg);
  Serial.printf("=== %s: %d failure(s) ===\n", failures ? "FAILED" : "ALL PASSED", failures);

  sensor->set_framesize(sensor, FRAMESIZE_SVGA);
  if (!strlen(WIFI_SSID)) { Serial.println("No Wi-Fi in SECRETS.h: skipping the stream part"); return; }
  WiFi.begin(WIFI_SSID, WIFI_PASSWORD);
  WiFi.setSleep(false);                   // modem sleep halves the stream FPS
  Serial.print("Wi-Fi");
  for (int i = 0; i < 40 && WiFi.status() != WL_CONNECTED; i++) { delay(500); Serial.print('.'); }
  if (WiFi.status() != WL_CONNECTED) { Serial.println(" failed"); return; }
  server.begin();
  Serial.printf("\nStream: http://%s:81/stream  (keys in Serial Monitor: 1=VGA 2=SVGA 3=XGA 4=HD)\n",
                WiFi.localIP().toString().c_str());
}

static void readSizeKey() {
  if (!Serial.available()) return;
  const char k = Serial.read();
  const framesize_t map[] = {FRAMESIZE_VGA, FRAMESIZE_SVGA, FRAMESIZE_XGA, FRAMESIZE_HD};
  if (k >= '1' && k <= '4') {
    esp_camera_sensor_get()->set_framesize(esp_camera_sensor_get(), map[k - '1']);
    Serial.printf("Resolution -> key %c\n", k);
  }
}

static void streamTo(WiFiClient &client) {
  client.print("HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace; boundary=frame\r\n"
               "Access-Control-Allow-Origin: *\r\n\r\n");
  int frames = 0;
  unsigned long since = millis();
  while (client.connected()) {
    readSizeKey();
    camera_fb_t *fb = esp_camera_fb_get();
    if (!fb) continue;
    client.printf("--frame\r\nContent-Type: image/jpeg\r\nContent-Length: %u\r\n\r\n", (unsigned)fb->len);
    const size_t sent = client.write(fb->buf, fb->len);
    esp_camera_fb_return(fb);
    client.print("\r\n");
    if (sent == 0) break;
    frames++;
    if (millis() - since >= 5000) {
      Serial.printf("Over Wi-Fi: %.1f fps, RSSI %d dBm\n", frames * 1000.0f / (millis() - since), WiFi.RSSI());
      frames = 0;
      since = millis();
    }
  }
  Serial.println("Viewer disconnected");
}

void loop() {
  readSizeKey();
  WiFiClient client = server.available();
  if (!client) return;
  const String request = client.readStringUntil('\n');
  while (client.available()) client.read();
  if (request.indexOf("/stream") >= 0) {
    streamTo(client);
  } else {
    client.print("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n"
                 "<html><body style='margin:0;background:#000'><img src='/stream' style='width:100%'></body></html>");
  }
  client.stop();
}
