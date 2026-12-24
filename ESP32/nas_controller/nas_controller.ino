// Home NAS + KVM (group 14) – the controller: Freenove ESP32-S3-WROOM CAM.
// KVM (this file) + NAS power: Wake-on-LAN, NAS up/down, Firebase (nas_power.h).
//
// Stage 1: the board serves a web page with live video of the NAS screen. Tapping/clicking the
// image moves the NAS's mouse there and clicks (the board is a USB keyboard + absolute mouse).
// Stage 2: keyboard – type text, and special keys / combinations (Ctrl+Alt+Del, F1/F2/Del for the BIOS...).
// Stage 3: calibration – the user taps the 4 corners of the monitor in the camera image; the board computes a
//          perspective transform (homography.h) and maps every tap from image coordinates to screen coordinates.
//
//   http://<board-ip>/          the KVM page                          (port 80)
//   http://<board-ip>/input     mouse commands: ?t=click|dbl|move&x=0..32767&y=0..32767&b=1|2|4
//   http://<board-ip>/type      type text: ?s=<url-encoded text>   (ASCII only, US layout)
//   http://<board-ip>/key       one special key or combination: ?k=enter|esc|tab|backspace|delete|
//                               up|down|left|right|home|end|pgup|pgdn|f1..f12|ctrlaltdel|win|alttab|altf4
//   http://<board-ip>/capture   one JPEG frame (screenshot)
//   http://<board-ip>/video     video settings: ?res=qvga|vga|svga|xga|hd|sxga|uxga&q=4..63&mirror=0|1&flip=0|1
//                               (saved on the board)
//   http://<board-ip>/calibrate ?c=x0,y0,x1,y1,x2,y2,x3,y3 = the screen's TL,TR,BR,BL corners in IMAGE coordinates
//                               (0..32767), saved on the board; ?clear=1 removes the calibration.
//                               /input coordinates are always image coordinates; the board maps them to the screen.
//   http://<board-ip>/status    JSON: uptime, Wi-Fi signal, stream state, FPS, video settings, calibration
//   http://<board-ip>/takeover  disconnect the current video viewer, so a new one can start (the page calls it)
//   http://<board-ip>/connections/close  close every other connection on ports 80 and 81 (apps, tabs, viewers).
//                               The homeowner's app can also ask for it through Firebase, which works even when
//                               the board accepts no new connections (see nas_power.h).
//   ws://<board-ip>/ws          ordered input stream for the Flutter app: key down/up, mouse move/buttons/wheel,
//                               text (see "Input over WebSocket" below and flutter_app/README.md).
//                               With KVM_TOKEN the first message is  a <token>  (see "Several apps" below).
//   http://<board-ip>/nas/status   NAS power state (JSON);  POST /nas/wake  sends Wake-on-LAN (see nas_power.h)
//   http://<board-ip>:81/stream MJPEG live video (one viewer at a time) – smooth, but lags on a slow network
//   http://<board-ip>:81/frame  one fresh JPEG frame; the page asks for the next one only after showing this one,
//                               so frames never pile up in the network (low-latency mode, the default)
//   http://<board-ip>:81/cache/...  the file cache on the microSD card (see nas_cache.h)
//
// Arduino IDE (Tools): board "ESP32S3 Dev Module", PSRAM "OPI PSRAM",
//   Partition Scheme "Huge APP (3MB No OTA/1MB SPIFFS)", USB Mode "USB-OTG (TinyUSB)",
//   Upload Mode "UART0 / Hardware CDC". Upload through the COM port; Serial Monitor at 115200 on the COM port.
// Then connect the board's native USB port to the computer to control (keyboard + mouse).
//
// Wi-Fi credentials: copy ESP32/SECRETS.example.h to this folder as SECRETS.h and fill it in
// (SECRETS.h is in .gitignore). See README.md in this folder.

#include <WiFi.h>
#include <ESPmDNS.h>
#include <Preferences.h>
#include "esp_camera.h"
#include "esp_http_server.h"
#include <lwip/sockets.h>
#include "USB.h"
#include "USBHID.h"
#include "USBHIDKeyboard.h"
#include "USBHIDMouse.h"

#include "SECRETS.h"
#include "camera_pins.h"
#include "homography.h"
#include "nas_power.h"                     // Wake-on-LAN, NAS up/down, Firebase
#include "nas_cache.h"                     // file cache on the microSD card (served on port 81)

// Optional KVM access token: put  #define KVM_TOKEN "something"  in SECRETS.h. Then everything that controls the
// computer or shows its screen needs it: /ws?k=<token> (as before), and auth=<token> on /input, /key, /type, /capture,
// /takeover, /video, /calibrate, :81/stream, :81/frame (not "k": /key?k= is the key name). The app gets the token from Firebase (/admin/kvm_token, readable by the homeowner only), so
// family members have no KVM. The web page: open http://<board>/?auth=<token>. /status and /nas/* stay open.
// Empty = no check (anyone on the network can use the KVM).
#ifndef KVM_TOKEN
#define KVM_TOKEN ""
#endif
#define KVM_API_VERSION 6                  // reported in /status; 2 = /ws input stream, wheel, held keys/buttons;
                                           // 3 = relative mouse (trackpad mode); 4 = one controller at a time;
                                           // 5 = no control lock for now (last phase), token as "a <token>" on /ws;
                                           // 6 = absolute mouse as Pointer (its clicks work on Linux, abs_mouse.h)
#define INPUT_IDLE_RELEASE_MS 5000         // held keys/buttons are released if the app goes silent this long

// ---------- Settings ----------
#define KVM_HOSTNAME   "nas-kvm"           // http://nas-kvm.local where mDNS works
// Defaults until changed from the page (then saved in flash):
#define DEFAULT_RES     "hd"               // 1280x720 – text was readable in Unit Tests/S3_camera
#define DEFAULT_QUALITY 50                 // 4 (best) .. 63 (most compressed); 50 gave ~12 FPS and readable text
#define DEFAULT_MIRROR  0                  // horizontal mirror off (can be changed from the page)
#define DEFAULT_FLIP    0                  // vertical flip off
#define STREAM_SEND_TIMEOUT_S 5            // drop a viewer that stops reading (e.g. phone screen off)

// Types used in function signatures must be defined BEFORE the first function: the Arduino IDE inserts
// automatic prototypes for all functions just above the first function definition.
struct Resolution { const char *name; framesize_t size; const char *label; };

USBHID HID;                                // shared by the keyboard and the absolute mouse
USBHIDKeyboard Keyboard;
USBHIDRelativeMouse RelMouse;              // a normal (relative) mouse, for the app's trackpad mode
#include "abs_mouse.h"
AbsoluteMouse Mouse;

#include "kvm_page.h"

static httpd_handle_t controlServer = nullptr;   // port 80
static httpd_handle_t streamServer  = nullptr;   // port 81
static volatile bool  streamActive  = false;
static volatile float streamFps     = 0;
static volatile uint32_t streamAvgKB = 0;        // average frame size in the last window, in KB
static volatile uint32_t lastPullMs = 0;          // last /frame request (low-latency mode)
static bool videoActive() { return streamActive || (lastPullMs && millis() - lastPullMs < 3000); }
static volatile uint32_t streamGeneration = 0;   // bumped by /takeover: the running stream exits

// ---------- Video settings (resolution + JPEG quality), saved in flash ----------
static const Resolution RESOLUTIONS[] = {
  {"qvga", FRAMESIZE_QVGA, "320x240"},  {"vga", FRAMESIZE_VGA, "640x480"},
  {"svga", FRAMESIZE_SVGA, "800x600"},  {"xga", FRAMESIZE_XGA, "1024x768"},
  {"hd",   FRAMESIZE_HD,   "1280x720"}, {"sxga", FRAMESIZE_SXGA, "1280x1024"},
  {"uxga", FRAMESIZE_UXGA, "1600x1200"},
};
static Preferences prefs;
static char currentRes[8] = DEFAULT_RES;
static int  currentQuality = DEFAULT_QUALITY;
static int  currentMirror = DEFAULT_MIRROR;
static int  currentFlip = DEFAULT_FLIP;

static const Resolution *findResolution(const char *name) {
  for (const Resolution &r : RESOLUTIONS) if (!strcmp(r.name, name)) return &r;
  return nullptr;
}

// Apply resolution + quality to the camera; returns false if the values are invalid.
static bool applyVideoSettings(const char *res, int quality, int mirror, int flip) {
  const Resolution *r = findResolution(res);
  if (!r || quality < 4 || quality > 63) return false;
  sensor_t *s = esp_camera_sensor_get();
  if (!s) return false;
  s->set_framesize(s, r->size);
  s->set_quality(s, quality);
  s->set_hmirror(s, mirror ? 1 : 0);
  s->set_vflip(s, flip ? 1 : 0);
  strncpy(currentRes, r->name, sizeof(currentRes) - 1);
  currentQuality = quality;
  currentMirror = mirror ? 1 : 0;
  currentFlip = flip ? 1 : 0;
  return true;
}

#define PART_BOUNDARY "kvmframe"
static const char *STREAM_CONTENT_TYPE = "multipart/x-mixed-replace;boundary=" PART_BOUNDARY;
// Boundary + part header go out as ONE small chunk (fewer tiny TCP segments per frame = less jitter)
static const char *STREAM_PART_HEADER  = "\r\n--" PART_BOUNDARY "\r\nContent-Type: image/jpeg\r\nContent-Length: %u\r\n\r\n";

static void loadCalibration();               // defined in the calibration section below

// ---------- Camera ----------
static bool initCamera() {
  camera_config_t c = {};
  c.ledc_channel = LEDC_CHANNEL_0;
  c.ledc_timer   = LEDC_TIMER_0;
  c.pin_d0 = Y2_GPIO_NUM; c.pin_d1 = Y3_GPIO_NUM; c.pin_d2 = Y4_GPIO_NUM; c.pin_d3 = Y5_GPIO_NUM;
  c.pin_d4 = Y6_GPIO_NUM; c.pin_d5 = Y7_GPIO_NUM; c.pin_d6 = Y8_GPIO_NUM; c.pin_d7 = Y9_GPIO_NUM;
  c.pin_xclk = XCLK_GPIO_NUM; c.pin_pclk = PCLK_GPIO_NUM;
  c.pin_vsync = VSYNC_GPIO_NUM; c.pin_href = HREF_GPIO_NUM;
  c.pin_sccb_sda = SIOD_GPIO_NUM; c.pin_sccb_scl = SIOC_GPIO_NUM;
  c.pin_pwdn = PWDN_GPIO_NUM; c.pin_reset = RESET_GPIO_NUM;
  c.xclk_freq_hz = 20000000;
  c.pixel_format = PIXFORMAT_JPEG;
  // Allocate the frame buffers for the LARGEST resolution, so it can be switched up to UXGA at run time;
  // the saved resolution is applied right after init.
  c.frame_size   = FRAMESIZE_UXGA;
  c.jpeg_quality = DEFAULT_QUALITY;
  c.fb_count     = 2;                       // two buffers in PSRAM...
  c.fb_location  = CAMERA_FB_IN_PSRAM;
  c.grab_mode    = CAMERA_GRAB_LATEST;      // ...and always hand out the newest frame (no lag build-up)

  if (!psramFound()) {
    Serial.println("PSRAM not found: set Tools > PSRAM to 'OPI PSRAM'");
    return false;
  }
  esp_err_t err = esp_camera_init(&c);
  if (err != ESP_OK) {
    Serial.printf("Camera init failed: 0x%x (check camera_pins.h and PSRAM settings)\n", err);
    return false;
  }
  // Load the saved video settings (or the defaults)
  prefs.begin("kvm", false);
  String res = prefs.getString("res", DEFAULT_RES);
  int q = prefs.getInt("q", DEFAULT_QUALITY);
  int m = prefs.getInt("mirror", DEFAULT_MIRROR);
  int f = prefs.getInt("flip", DEFAULT_FLIP);
  if (!applyVideoSettings(res.c_str(), q, m, f))
    applyVideoSettings(DEFAULT_RES, DEFAULT_QUALITY, DEFAULT_MIRROR, DEFAULT_FLIP);
  Serial.printf("Video: %s, quality %d, mirror %d, flip %d\n", currentRes, currentQuality, currentMirror, currentFlip);
  loadCalibration();
  return true;
}

// ---------- Calibration (stage 3) ----------
// Corners of the monitor as seen in the camera image (TL, TR, BR, BL), in 0..32767 image coordinates.
// A calibration belongs to the video settings it was made with: a different aspect ratio, mirror or flip
// moves the screen inside the image, so then it is "stale" and taps are not mapped until re-calibrated.
static int  calCorners[8] = {0};
static bool calStored = false;
static char calAspect[6] = "";
static int  calMirror = 0, calFlip = 0;
static Homography screenMap;

static const char *aspectOf(const char *res) {          // resolutions with the same field of view share a group
  if (!strcmp(res, "hd"))   return "16:9";
  if (!strcmp(res, "sxga")) return "5:4";
  return "4:3";
}
static bool isCalibrated() {
  return calStored && screenMap.valid && !strcmp(calAspect, aspectOf(currentRes)) &&
         calMirror == currentMirror && calFlip == currentFlip;
}
static bool buildScreenMap() {
  double src[8];
  for (int i = 0; i < 8; i++) src[i] = calCorners[i] / 32767.0;
  return computeScreenHomography(src, screenMap);
}
static void saveCalibration() {
  prefs.putBool("calOn", calStored);
  prefs.putBytes("cal", calCorners, sizeof(calCorners));
  prefs.putString("calAsp", calAspect);
  prefs.putInt("calM", calMirror);
  prefs.putInt("calF", calFlip);
}
static void loadCalibration() {
  if (!prefs.getBool("calOn", false) || prefs.getBytes("cal", calCorners, sizeof(calCorners)) != sizeof(calCorners)) return;
  strncpy(calAspect, prefs.getString("calAsp", "").c_str(), sizeof(calAspect) - 1);
  calMirror = prefs.getInt("calM", 0);
  calFlip = prefs.getInt("calF", 0);
  calStored = buildScreenMap();
  Serial.printf("Calibration loaded (%s)\n", isCalibrated() ? "active" : "stale: video settings changed");
}

// Image coordinates (0..32767) -> screen coordinates (0..32767). Returns false if the point is outside the screen.
// Without a valid calibration the image is assumed to be exactly the screen (stage 1 behaviour).
static bool imageToScreen(int x, int y, int &sx, int &sy) {
  if (!isCalibrated()) { sx = x; sy = y; return true; }
  double u, v;
  if (!applyHomography(screenMap, x / 32767.0, y / 32767.0, u, v)) return false;
  const double margin = 0.02;                          // forgive taps slightly outside the edge
  if (u < -margin || u > 1 + margin || v < -margin || v > 1 + margin) return false;
  sx = (int)lround(fmin(fmax(u, 0.0), 1.0) * 32767);
  sy = (int)lround(fmin(fmax(v, 0.0), 1.0) * 32767);
  return true;
}

// ---------- HTTP helpers ----------
static int queryInt(const char *query, const char *key, int fallback) {
  char val[12];
  if (httpd_query_key_value(query, key, val, sizeof(val)) != ESP_OK) return fallback;
  return atoi(val);
}

// KVM_TOKEN check for the HTTP endpoints (the WebSocket checks it in its handshake). On failure it has already
// answered 401, so the handler just returns ESP_OK.
static bool kvmAuthorized(httpd_req_t *req) {
  if (!strlen(KVM_TOKEN)) return true;
  char q[512] = {0}, t[80] = {0};
  if (httpd_req_get_url_query_str(req, q, sizeof(q)) == ESP_OK &&
      httpd_query_key_value(q, "auth", t, sizeof(t)) == ESP_OK && !strcmp(t, KVM_TOKEN))
    return true;
  httpd_resp_set_status(req, "401 Unauthorized");
  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
  httpd_resp_sendstr(req, "KVM token required (open the page as http://<board>/?auth=<token>)");
  return false;
}
#define REQUIRE_KVM_TOKEN(req) do { if (!kvmAuthorized(req)) return ESP_OK; } while (0)

// ---------- Handlers: control server (port 80) ----------
static esp_err_t pageHandler(httpd_req_t *req) {
  httpd_resp_set_type(req, "text/html");
  return httpd_resp_send(req, KVM_PAGE, HTTPD_RESP_USE_STRLEN);
}

static esp_err_t inputHandler(httpd_req_t *req) {
  REQUIRE_KVM_TOKEN(req);
  char query[256];
  if (httpd_req_get_url_query_str(req, query, sizeof(query)) != ESP_OK)
    return httpd_resp_send_err(req, HTTPD_400_BAD_REQUEST, "missing query");

  char type[8] = {0};
  httpd_query_key_value(query, "t", type, sizeof(type));
  int x = queryInt(query, "x", -1);
  int y = queryInt(query, "y", -1);
  int b = queryInt(query, "b", MOUSE_BTN_LEFT);
  if (x < 0 || x > 32767 || y < 0 || y > 32767)
    return httpd_resp_send_err(req, HTTPD_400_BAD_REQUEST, "x and y must be 0..32767");
  if (b != MOUSE_BTN_LEFT && b != MOUSE_BTN_RIGHT && b != MOUSE_BTN_MIDDLE) b = MOUSE_BTN_LEFT;
  if (strcmp(type, "move") && strcmp(type, "click") && strcmp(type, "dbl"))
    return httpd_resp_send_err(req, HTTPD_400_BAD_REQUEST, "t must be move, click or dbl");

  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
  int sx, sy;                                          // x, y are image coordinates; map them to the screen
  if (!imageToScreen(x, y, sx, sy)) return httpd_resp_sendstr(req, "outside");

  if      (!strcmp(type, "move"))  Mouse.moveTo(sx, sy);
  else if (!strcmp(type, "click")) Mouse.clickAt(sx, sy, b);
  else                             Mouse.doubleClickAt(sx, sy);

  Serial.printf("input: %s image(%d,%d) -> screen(%d,%d) b=%d\n", type, x, y, sx, sy, b);
  return httpd_resp_sendstr(req, "ok");
}

// ---------- Keyboard (stage 2) ----------
// Decode %XX and '+' in a URL query value, in place.
static void urlDecode(char *s) {
  char *out = s;
  for (char *in = s; *in; in++) {
    if (*in == '+') *out++ = ' ';
    else if (*in == '%' && isxdigit((unsigned char)in[1]) && isxdigit((unsigned char)in[2])) {
      char hex[3] = { in[1], in[2], 0 };
      *out++ = (char)strtol(hex, nullptr, 16);
      in += 2;
    } else *out++ = *in;
  }
  *out = 0;
}

// Press a combination of up to 3 keys together, then release all.
// (no default arguments: the Arduino IDE's automatic prototypes break on them)
static void pressCombo(uint8_t k1, uint8_t k2, uint8_t k3) {
  Keyboard.press(k1);
  if (k2) Keyboard.press(k2);
  if (k3) Keyboard.press(k3);
  delay(60);
  Keyboard.releaseAll();
}

struct NamedKey { const char *name; uint8_t key; };
static const NamedKey SINGLE_KEYS[] = {
  {"enter", KEY_RETURN}, {"esc", KEY_ESC}, {"tab", KEY_TAB}, {"backspace", KEY_BACKSPACE},
  {"delete", KEY_DELETE}, {"up", KEY_UP_ARROW}, {"down", KEY_DOWN_ARROW},
  {"left", KEY_LEFT_ARROW}, {"right", KEY_RIGHT_ARROW}, {"home", KEY_HOME}, {"end", KEY_END},
  {"pgup", KEY_PAGE_UP}, {"pgdn", KEY_PAGE_DOWN}, {"win", KEY_LEFT_GUI},
  {"f1", KEY_F1}, {"f2", KEY_F2}, {"f3", KEY_F3}, {"f4", KEY_F4}, {"f5", KEY_F5}, {"f6", KEY_F6},
  {"f7", KEY_F7}, {"f8", KEY_F8}, {"f9", KEY_F9}, {"f10", KEY_F10}, {"f11", KEY_F11}, {"f12", KEY_F12},
};

static esp_err_t keyHandler(httpd_req_t *req) {
  REQUIRE_KVM_TOKEN(req);
  char query[192], name[16] = {0};
  if (httpd_req_get_url_query_str(req, query, sizeof(query)) != ESP_OK ||
      httpd_query_key_value(query, "k", name, sizeof(name)) != ESP_OK)
    return httpd_resp_send_err(req, HTTPD_400_BAD_REQUEST, "missing k");

  bool done = true;
  if      (!strcmp(name, "ctrlaltdel")) pressCombo(KEY_LEFT_CTRL, KEY_LEFT_ALT, KEY_DELETE);
  else if (!strcmp(name, "alttab"))     pressCombo(KEY_LEFT_ALT, KEY_TAB, 0);
  else if (!strcmp(name, "altf4"))      pressCombo(KEY_LEFT_ALT, KEY_F4, 0);
  else {
    done = false;
    for (const NamedKey &k : SINGLE_KEYS)
      if (!strcmp(name, k.name)) { pressCombo(k.key, 0, 0); done = true; break; }
  }
  if (!done) return httpd_resp_send_err(req, HTTPD_400_BAD_REQUEST, "unknown key");

  Serial.printf("key: %s\n", name);
  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
  return httpd_resp_sendstr(req, "ok");
}

static esp_err_t typeHandler(httpd_req_t *req) {
  REQUIRE_KVM_TOKEN(req);
  size_t qlen = httpd_req_get_url_query_len(req);
  if (qlen == 0 || qlen > 1024) return httpd_resp_send_err(req, HTTPD_400_BAD_REQUEST, "text missing or too long");
  char *query = (char *)malloc(qlen + 1);
  char *text  = (char *)malloc(qlen + 1);
  if (!query || !text) { free(query); free(text); return httpd_resp_send_500(req); }

  esp_err_t res;
  if (httpd_req_get_url_query_str(req, query, qlen + 1) == ESP_OK &&
      httpd_query_key_value(query, "s", text, qlen + 1) == ESP_OK) {
    urlDecode(text);
    // The keyboard types US-layout ASCII only; skip anything else (e.g. Hebrew letters)
    size_t typed = 0;
    for (char *c = text; *c; c++)
      if ((unsigned char)*c >= 0x20 && (unsigned char)*c < 0x7F) { Keyboard.write((uint8_t)*c); typed++; delay(5); }
    Serial.printf("type: %u characters\n", (unsigned)typed);
    httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
    res = httpd_resp_sendstr(req, "ok");
  } else {
    res = httpd_resp_send_err(req, HTTPD_400_BAD_REQUEST, "missing s");
  }
  free(query); free(text);
  return res;
}

// ---------- Input over WebSocket (/ws) – used by the Flutter app ----------
// One WebSocket carries all input in order (separate HTTP requests can arrive out of order). Each text message holds
// one or more commands, one per line:
//   m X Y      move the pointer to IMAGE coordinates 0..32767 (mapped through the calibration); replies "outside"
//              if the point is not on the screen (then button presses are ignored until the next valid move)
//   M X Y      move the pointer to SCREEN coordinates 0..32767 (no calibration)
//   R DX DY    move the pointer like a normal mouse, by DX, DY (trackpad mode; the computer's pointer
//              acceleration applies)
//   T a|r      which mouse the b / c / w commands use: a = absolute (tap on the picture, default),
//              r = relative (trackpad). The app sends it on connect and when the mode changes.
//   b MASK     hold exactly these mouse buttons (1 left, 2 right, 4 middle, 8 back, 16 forward; 0 = release)
//   c MASK N   click these buttons N times (1..3) at the current position
//   w V H      wheel: V > 0 scrolls up, H > 0 scrolls right (notches)
//   d USAGE    key down, USB HID usage (0x04..0xA4 keys, 0xE0..0xE7 modifiers), decimal or 0x hex
//   u USAGE    key up
//   r          release all keys and buttons
//   t TEXT     type ASCII text (US layout)
//   p          ping, replies "pong"
// When the connection closes, or nothing arrives for INPUT_IDLE_RELEASE_MS while something is held (the app pings
// every 2 s), everything is released, so a dropped phone connection can't leave a key or button stuck down.
//
// Several apps may be connected at once: there is no lock on who controls the computer for now ("one controller
// at a time" is planned). wsFd = the connection that sent input last; when it
// closes, everything it held is released.
//
// KVM_TOKEN on /ws: the app's first message is  a <token>. ESP-IDF 5.5 (arduino-esp32 3.3.x) answers the WebSocket
// handshake by itself and never calls the handler for it, so the firmware can't read ?k= from the URL (older cores
// can: then the URL token counts too). Input from a connection without the right token closes it.
static int wsFd = -1;
static volatile uint32_t wsLastMsgMs = 0;            // any message, pings included (stuck-key watchdog)
static int wsAuthFds[8];                             // connections that sent the right token (with KVM_TOKEN)
static int wsAuthCount = 0;
static bool pointerOutside = false;
static bool relTarget = false;                       // b / c / w go to the relative mouse (trackpad mode)
static uint32_t keysHeld[8] = {0};                   // bit per HID usage 0..255

static bool anyInputHeld() {
  if (Mouse.buttons() || RelMouse.isPressed(MOUSE_ALL)) return true;
  for (uint32_t w : keysHeld) if (w) return true;
  return false;
}
static void releaseAllInput() {
  Keyboard.releaseAll();
  Mouse.setButtons(0);
  RelMouse.buttons(0);
  memset(keysHeld, 0, sizeof(keysHeld));
}
static bool validKeyUsage(int u) { return (u >= 0x04 && u < 0xA5) || (u >= 0xE0 && u <= 0xE7); }

static void wsReply(httpd_req_t *req, const char *text) {
  httpd_ws_frame_t f = {};
  f.type = HTTPD_WS_TYPE_TEXT;
  f.payload = (uint8_t *)text;
  f.len = strlen(text);
  httpd_ws_send_frame(req, &f);
}

// Relative mouse: move by (dx, dy), in steps of at most 127 (one HID report each)
static void relMove(int dx, int dy) {
  while (dx || dy) {
    const int x = constrain(dx, -127, 127), y = constrain(dy, -127, 127);
    RelMouse.move(x, y);
    dx -= x; dy -= y;
  }
}
static void relClick(uint8_t button, int count) {
  for (int i = 0; i < count; i++) {
    RelMouse.press(button); delay(30);
    RelMouse.release(button);
    if (i + 1 < count) delay(60);
  }
}

static void typeAscii(const char *text) {
  for (const char *c = text; *c; c++)
    if ((unsigned char)*c >= 0x20 && (unsigned char)*c < 0x7F) { Keyboard.write((uint8_t)*c); delay(5); }
}

static void runInputCommand(httpd_req_t *req, char *line) {
  const char cmd = line[0];
  const char *arg = line[1] ? line + 2 : "";
  int a = 0, b = 0;
  switch (cmd) {
    case 'm':
      if (sscanf(arg, "%d %d", &a, &b) == 2 && a >= 0 && a <= 32767 && b >= 0 && b <= 32767) {
        int sx, sy;
        if (imageToScreen(a, b, sx, sy)) { pointerOutside = false; Mouse.moveTo(sx, sy); }
        else { pointerOutside = true; wsReply(req, "outside"); }
      }
      break;
    case 'M':
      if (sscanf(arg, "%d %d", &a, &b) == 2) {
        pointerOutside = false;
        Mouse.moveTo(constrain(a, 0, 32767), constrain(b, 0, 32767));
      }
      break;
    case 'R':
      if (sscanf(arg, "%d %d", &a, &b) == 2) relMove(constrain(a, -2000, 2000), constrain(b, -2000, 2000));
      break;
    case 'T':
      if ((arg[0] == 'r') != relTarget) {                // switching mice: release the buttons of both
        Mouse.setButtons(0);
        RelMouse.buttons(0);
        relTarget = arg[0] == 'r';
      }
      break;
    case 'b':
      if (relTarget) {
        if (sscanf(arg, "%i", &a) == 1) RelMouse.buttons(a & MOUSE_ALL);
        break;
      }
      if (sscanf(arg, "%i", &a) == 1) {
        a &= MOUSE_BTN_ALL;
        if (pointerOutside) a &= Mouse.buttons();   // outside the screen: releases only
        Mouse.setButtons(a);
      }
      break;
    case 'c':
      b = 1;
      if (sscanf(arg, "%i %d", &a, &b) >= 1) {
        if (relTarget) relClick(a & MOUSE_ALL, constrain(b, 1, 3));
        else if (!pointerOutside) Mouse.click(a & MOUSE_BTN_ALL, constrain(b, 1, 3));
      }
      break;
    case 'w':
      if (sscanf(arg, "%d %d", &a, &b) >= 1) {
        a = constrain(a, -1000, 1000); b = constrain(b, -1000, 1000);
        if (relTarget) {
          while (a || b) {
            const int v = constrain(a, -127, 127), h = constrain(b, -127, 127);
            RelMouse.move(0, 0, v, h);
            a -= v; b -= h;
          }
        } else {
          Mouse.scroll(a, b);
        }
      }
      break;
    case 'd':
      if (sscanf(arg, "%i", &a) == 1 && validKeyUsage(a)) { Keyboard.pressRaw(a); keysHeld[a >> 5] |= 1u << (a & 31); }
      break;
    case 'u':
      if (sscanf(arg, "%i", &a) == 1 && validKeyUsage(a)) { Keyboard.releaseRaw(a); keysHeld[a >> 5] &= ~(1u << (a & 31)); }
      break;
    case 'r': releaseAllInput(); break;
    case 't': typeAscii(arg); break;
    case 'p': wsReply(req, "pong"); break;
    default:  wsReply(req, "err unknown command"); break;
  }
}

static bool wsAuthorized(int fd) {
  if (!strlen(KVM_TOKEN)) return true;
  for (int i = 0; i < wsAuthCount; i++) if (wsAuthFds[i] == fd) return true;
  return false;
}
static void wsAuthorize(int fd) {
  if (wsAuthorized(fd) || !strlen(KVM_TOKEN)) return;
  if (wsAuthCount < (int)(sizeof(wsAuthFds) / sizeof(wsAuthFds[0]))) wsAuthFds[wsAuthCount++] = fd;
}
static void wsForget(int fd) {
  for (int i = 0; i < wsAuthCount; i++)
    if (wsAuthFds[i] == fd) { wsAuthFds[i] = wsAuthFds[--wsAuthCount]; return; }
}

static esp_err_t wsHandler(httpd_req_t *req) {
  const int fd = httpd_req_to_sockfd(req);

  if (req->method == HTTP_GET) {                     // older ESP-IDF only: the handshake, with the URL
    char q[256] = {0}, k[64] = {0};
    httpd_req_get_url_query_str(req, q, sizeof(q));
    if (strlen(KVM_TOKEN) && httpd_query_key_value(q, "k", k, sizeof(k)) == ESP_OK && !strcmp(k, KVM_TOKEN))
      wsAuthorize(fd);
    Serial.println("ws: app connected");
    return ESP_OK;
  }

  httpd_ws_frame_t f = {};
  if (httpd_ws_recv_frame(req, &f, 0) != ESP_OK) return ESP_FAIL;   // get the length
  if (f.len == 0) return ESP_OK;
  if (f.len > 2048) return ESP_FAIL;
  char *buf = (char *)malloc(f.len + 1);
  if (!buf) return ESP_ERR_NO_MEM;
  f.payload = (uint8_t *)buf;
  esp_err_t res = httpd_ws_recv_frame(req, &f, f.len);
  if (res != ESP_OK || f.type != HTTPD_WS_TYPE_TEXT) {
    free(buf);
    return res;
  }
  buf[f.len] = 0;
  wsLastMsgMs = millis();
  char *save = nullptr;
  for (char *line = strtok_r(buf, "\n", &save); line; line = strtok_r(nullptr, "\n", &save)) {
    if (!*line) continue;
    if (line[0] == 'a' && (line[1] == ' ' || !line[1])) {   // a <token>
      if (!strlen(KVM_TOKEN) || (line[1] && !strcmp(line + 2, KVM_TOKEN))) {
        wsAuthorize(fd);
        continue;
      }
      Serial.println("ws: wrong token, closing");
      httpd_sess_trigger_close(req->handle, fd);
      break;
    }
    if (!wsAuthorized(fd)) {
      Serial.println("ws: input without the token, closing");
      httpd_sess_trigger_close(req->handle, fd);
      break;
    }
    if (fd != wsFd) {                                // input from another connection than last time
      wsFd = fd;
      pointerOutside = false;
      relTarget = false;                             // the app sends "T r" if it is in trackpad mode
      Serial.println("ws: app connected (first input)");
    }
    runInputCommand(req, line);
  }
  free(buf);
  return ESP_OK;
}

// Called by the control server whenever a socket closes (we must close it ourselves).
static void onSocketClose(httpd_handle_t hd, int fd) {
  wsForget(fd);
  if (fd == wsFd) {
    wsFd = -1;
    releaseAllInput();
    Serial.println("ws: app disconnected, released all keys and buttons");
  }
  close(fd);
}
// ---------- Open connections: how many, and "close them all" ----------
// lwIP has 16 sockets for the whole board. Connections that phones and browser tabs leave open (or that belong to
// a phone that left the network) fill them, and then new connections fail. /status shows the counts, and the
// homeowner can close them all (the app, from anywhere through Firebase, or /connections/close).
static int clientCount(httpd_handle_t hd) {
  if (!hd) return 0;
  int fds[8];
  size_t n = sizeof(fds) / sizeof(fds[0]);
  return httpd_get_client_list(hd, &n, fds) == ESP_OK ? (int)n : -1;
}

// Close every connection on both servers, except keepFd on port 80 (the request that asked for it, or -1).
// The app in control loses control (and reconnects), the video viewer is dropped, held keys are released.
static int closeAllConnections(int keepFd) {
  streamGeneration++;                      // a running MJPEG stream exits at its next frame
  releaseAllInput();
  int closed = 0;
  const httpd_handle_t servers[2] = {controlServer, streamServer};
  for (httpd_handle_t hd : servers) {
    if (!hd) continue;
    int fds[8];
    size_t n = sizeof(fds) / sizeof(fds[0]);
    if (httpd_get_client_list(hd, &n, fds) != ESP_OK) continue;
    for (size_t i = 0; i < n; i++) {
      if (hd == controlServer && fds[i] == keepFd) continue;
      if (httpd_sess_trigger_close(hd, fds[i]) == ESP_OK) closed++;
    }
  }
  Serial.printf("connections: closed %d (apps, tabs and video viewers)\n", closed);
  return closed;
}
static int kvmCloseAllConnections() { return closeAllConnections(-1); }   // declared in nas_power.h

static esp_err_t closeConnectionsHandler(httpd_req_t *req) {
  REQUIRE_KVM_TOKEN(req);
  char msg[48];
  snprintf(msg, sizeof(msg), "closed %d connections", closeAllConnections(httpd_req_to_sockfd(req)));
  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
  return httpd_resp_sendstr(req, msg);
}

static void releaseIfIdleWork(void *) {               // runs on the control server's task
  if (anyInputHeld() && millis() - wsLastMsgMs > INPUT_IDLE_RELEASE_MS) {
    releaseAllInput();
    Serial.println("ws: app silent while keys/buttons were held, released them");
  }
}

static esp_err_t captureHandler(httpd_req_t *req) {
  REQUIRE_KVM_TOKEN(req);
  camera_fb_t *fb = esp_camera_fb_get();
  if (!fb) return httpd_resp_send_500(req);
  httpd_resp_set_type(req, "image/jpeg");
  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
  esp_err_t res = httpd_resp_send(req, (const char *)fb->buf, fb->len);
  esp_camera_fb_return(fb);
  return res;
}

// The video server handles one viewer at a time; a second viewer would wait forever behind a stale one
// (e.g. a tab that was left open). The page calls /takeover first, which makes the current stream exit.
static esp_err_t takeoverHandler(httpd_req_t *req) {
  REQUIRE_KVM_TOKEN(req);
  streamGeneration++;
  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
  return httpd_resp_sendstr(req, streamActive ? "previous viewer disconnected" : "no viewer");
}

// /video?res=hd&q=50 – change the resolution and/or the JPEG quality, and save them.
static esp_err_t videoHandler(httpd_req_t *req) {
  REQUIRE_KVM_TOKEN(req);
  char query[192] = {0}, res[8] = {0};
  httpd_req_get_url_query_str(req, query, sizeof(query));
  if (httpd_query_key_value(query, "res", res, sizeof(res)) != ESP_OK) strcpy(res, currentRes);
  int q = queryInt(query, "q", currentQuality);
  int m = queryInt(query, "mirror", currentMirror);
  int f = queryInt(query, "flip", currentFlip);
  if (!applyVideoSettings(res, q, m, f))
    return httpd_resp_send_err(req, HTTPD_400_BAD_REQUEST, "res must be qvga|vga|svga|xga|hd|sxga|uxga, q 4..63");
  prefs.putString("res", currentRes);
  prefs.putInt("q", currentQuality);
  prefs.putInt("mirror", currentMirror);
  prefs.putInt("flip", currentFlip);
  Serial.printf("video: %s, quality %d, mirror %d, flip %d\n", currentRes, currentQuality, currentMirror, currentFlip);
  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
  return httpd_resp_sendstr(req, "ok");
}

// /calibrate?c=x0,y0,x1,y1,x2,y2,x3,y3  (TL,TR,BR,BL corners of the screen in image coordinates 0..32767)
// /calibrate?clear=1
static esp_err_t calibrateHandler(httpd_req_t *req) {
  REQUIRE_KVM_TOKEN(req);
  char query[256] = {0}, list[96] = {0};
  httpd_req_get_url_query_str(req, query, sizeof(query));
  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
  if (queryInt(query, "clear", 0) == 1) {
    calStored = false;
    screenMap.valid = false;
    saveCalibration();
    Serial.println("calibration: cleared");
    return httpd_resp_sendstr(req, "ok");
  }
  if (httpd_query_key_value(query, "c", list, sizeof(list)) != ESP_OK)
    return httpd_resp_send_err(req, HTTPD_400_BAD_REQUEST, "missing c");
  urlDecode(list);                                     // commas may arrive as %2C
  int c[8];
  char *p = list;
  for (int i = 0; i < 8; i++) {
    char *end;
    long v = strtol(p, &end, 10);
    if (end == p || v < 0 || v > 32767 || (i < 7 && *end != ',')) return httpd_resp_send_err(req, HTTPD_400_BAD_REQUEST, "c needs 8 numbers 0..32767");
    c[i] = (int)v;
    p = end + 1;
  }
  memcpy(calCorners, c, sizeof(calCorners));
  if (!buildScreenMap()) {
    calStored = false;
    return httpd_resp_send_err(req, HTTPD_400_BAD_REQUEST, "corners are degenerate (tap the 4 corners in order)");
  }
  calStored = true;
  strncpy(calAspect, aspectOf(currentRes), sizeof(calAspect) - 1);
  calMirror = currentMirror;
  calFlip = currentFlip;
  saveCalibration();
  Serial.println("calibration: saved");
  return httpd_resp_sendstr(req, "ok");
}

static esp_err_t statusHandler(httpd_req_t *req) {
  char json[700];
  snprintf(json, sizeof(json),
           "{\"clients\":[%d,%d],\"uptime_s\":%lu,\"rssi\":%d,\"streaming\":%s,\"fps\":%.1f,\"kb_per_frame\":%u,\"res\":\"%s\",\"q\":%d,\"mirror\":%d,\"flip\":%d,"
           "\"calibrated\":%s,\"cal_stale\":%s,\"cal\":[%d,%d,%d,%d,%d,%d,%d,%d],\"free_psram\":%u,"
           "\"api\":%d,\"ws_client\":%s,\"token\":%s,\"nas\":\"%s\"}",
           clientCount(controlServer), clientCount(streamServer),
           millis() / 1000, WiFi.RSSI(), videoActive() ? "true" : "false",
           videoActive() ? streamFps : 0.0f, videoActive() ? (unsigned)streamAvgKB : 0u,
           currentRes, currentQuality, currentMirror, currentFlip,
           isCalibrated() ? "true" : "false", (calStored && !isCalibrated()) ? "true" : "false",
           calCorners[0], calCorners[1], calCorners[2], calCorners[3], calCorners[4], calCorners[5], calCorners[6], calCorners[7],
           (unsigned)ESP.getFreePsram(), KVM_API_VERSION, wsFd >= 0 ? "true" : "false",
           strlen(KVM_TOKEN) ? "true" : "false", nasStateName(nasState));
  httpd_resp_set_type(req, "application/json");
  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
  return httpd_resp_sendstr(req, json);
}

// ---------- Handler: stream server (port 81) ----------
// esp_http_server runs one handler at a time per server, so there is only ever one viewer.
// A second viewer waits until the first disconnects (or times out after STREAM_SEND_TIMEOUT_S).
static esp_err_t streamHandler(httpd_req_t *req) {
  REQUIRE_KVM_TOKEN(req);
  esp_err_t res = httpd_resp_set_type(req, STREAM_CONTENT_TYPE);
  if (res != ESP_OK) return res;
  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");

  streamActive = true;
  const uint32_t myGeneration = streamGeneration;
  Serial.println("stream: viewer connected");
  char partHeader[96];
  uint32_t frames = 0, windowStart = millis();
  uint64_t windowBytes = 0;

  while (true) {
    if (streamGeneration != myGeneration) {         // a new viewer asked to take over
      Serial.println("stream: taken over by a new viewer");
      res = ESP_OK;
      break;
    }
    camera_fb_t *fb = esp_camera_fb_get();
    if (!fb) { Serial.println("stream: camera capture failed"); res = ESP_FAIL; break; }
    size_t hlen = snprintf(partHeader, sizeof(partHeader), STREAM_PART_HEADER, (unsigned)fb->len);
    res = httpd_resp_send_chunk(req, partHeader, hlen);
    if (res == ESP_OK) res = httpd_resp_send_chunk(req, (const char *)fb->buf, fb->len);
    const size_t frameLen = fb->len;
    esp_camera_fb_return(fb);
    if (res != ESP_OK) break;                       // viewer closed the page or stopped reading

    windowBytes += frameLen;
    frames++;
    uint32_t now = millis();
    if (now - windowStart >= 2000) {
      streamFps = frames * 1000.0f / (now - windowStart);
      streamAvgKB = (uint32_t)(windowBytes / frames / 1024);
      Serial.printf("stream: %.1f fps, %u KB/frame, %.0f KB/s\n", streamFps, (unsigned)streamAvgKB,
                    windowBytes / 1024.0f * 1000.0f / (now - windowStart));
      frames = 0; windowBytes = 0; windowStart = now;
    }
  }
  streamActive = false;
  streamFps = 0;
  streamAvgKB = 0;
  Serial.println("stream: viewer disconnected");
  return res;
}

// Low-latency video: one fresh frame per request (the client pulls the next frame when it has shown this one).
// Served on the video server (port 81) so it never delays mouse/keyboard commands on port 80.
static volatile uint32_t pullFrames = 0, pullBytes = 0, pullWindowStart = 0;
static esp_err_t frameHandler(httpd_req_t *req) {
  REQUIRE_KVM_TOKEN(req);
  camera_fb_t *fb = esp_camera_fb_get();
  if (!fb) return httpd_resp_send_500(req);
  httpd_resp_set_type(req, "image/jpeg");
  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
  httpd_resp_set_hdr(req, "Cache-Control", "no-store");
  esp_err_t res = httpd_resp_send(req, (const char *)fb->buf, fb->len);
  const size_t len = fb->len;
  esp_camera_fb_return(fb);

  // Same FPS / KB-per-frame statistics as the MJPEG stream, for /status
  uint32_t now = millis();
  if (pullWindowStart == 0) pullWindowStart = now;
  pullFrames++; pullBytes += len;
  if (now - pullWindowStart >= 2000) {
    streamFps = pullFrames * 1000.0f / (now - pullWindowStart);
    streamAvgKB = pullBytes / pullFrames / 1024;
    pullFrames = 0; pullBytes = 0; pullWindowStart = now;
  }
  lastPullMs = now;
  return res;
}

static void startServers() {
  httpd_config_t cfg = HTTPD_DEFAULT_CONFIG();
  cfg.server_port = 80;
  cfg.ctrl_port = 32768;
  cfg.max_uri_handlers = 16;              // default is 8
  cfg.lru_purge_enable = true;
  // lwIP has only 16 sockets in total (both servers, Firebase TLS, WoL, the NAS probe).
  // With the default 7 + 7 client sockets, stale connections from phones fill the table and
  // accept() fails with error 23 (ENFILE). Small limits make LRU purge drop old ones first.
  cfg.max_open_sockets = 4;               // WebSocket + page + a few requests
  // TCP keep-alive: a connection whose phone left the network (no FIN, no RST) is closed after ~25 s of silence,
  // instead of holding one of the 16 sockets until LRU purge happens to pick it.
  cfg.keep_alive_enable = true;
  cfg.keep_alive_idle = 10;
  cfg.keep_alive_interval = 5;
  cfg.keep_alive_count = 3;
  cfg.close_fn = onSocketClose;             // release held keys/buttons when the app's WebSocket closes
  httpd_uri_t page    = { "/",        HTTP_GET, pageHandler,    nullptr };
  httpd_uri_t input   = { "/input",   HTTP_GET, inputHandler,   nullptr };
  httpd_uri_t key     = { "/key",     HTTP_GET, keyHandler,     nullptr };
  httpd_uri_t type    = { "/type",    HTTP_GET, typeHandler,    nullptr };
  httpd_uri_t capture = { "/capture", HTTP_GET, captureHandler, nullptr };
  httpd_uri_t status  = { "/status",  HTTP_GET, statusHandler,  nullptr };
  httpd_uri_t takeover= { "/takeover",HTTP_GET, takeoverHandler,nullptr };
  httpd_uri_t video   = { "/video",   HTTP_GET, videoHandler,   nullptr };
  httpd_uri_t calib   = { "/calibrate", HTTP_GET, calibrateHandler, nullptr };
  httpd_uri_t closeAll= { "/connections/close", HTTP_GET, closeConnectionsHandler, nullptr };
  httpd_uri_t ws = {};
  ws.uri = "/ws"; ws.method = HTTP_GET; ws.handler = wsHandler; ws.is_websocket = true;
  if (httpd_start(&controlServer, &cfg) == ESP_OK) {
    httpd_register_uri_handler(controlServer, &page);
    httpd_register_uri_handler(controlServer, &input);
    httpd_register_uri_handler(controlServer, &key);
    httpd_register_uri_handler(controlServer, &type);
    httpd_register_uri_handler(controlServer, &capture);
    httpd_register_uri_handler(controlServer, &status);
    httpd_register_uri_handler(controlServer, &takeover);
    httpd_register_uri_handler(controlServer, &video);
    httpd_register_uri_handler(controlServer, &calib);
    httpd_register_uri_handler(controlServer, &closeAll);
    httpd_register_uri_handler(controlServer, &ws);
    nasPowerRegister(controlServer);         // /nas/status, /nas/wake
  } else {
    Serial.println("Failed to start the control server (port 80)");
  }

  httpd_config_t scfg = HTTPD_DEFAULT_CONFIG();
  scfg.server_port = 81;
  scfg.ctrl_port = 32769;
  scfg.send_wait_timeout = STREAM_SEND_TIMEOUT_S;
  scfg.lru_purge_enable = true;
  scfg.max_open_sockets = 3;              // one viewer pulling /frame, plus spare (also the file cache)
  scfg.max_uri_handlers = 2 + CACHE_URI_HANDLERS;
  scfg.keep_alive_enable = true;          // same as port 80: drop viewers whose phone left the network
  scfg.keep_alive_idle = 10;
  scfg.keep_alive_interval = 5;
  scfg.keep_alive_count = 3;
  httpd_uri_t stream = { "/stream", HTTP_GET, streamHandler, nullptr };
  httpd_uri_t frame  = { "/frame",  HTTP_GET, frameHandler,  nullptr };
  if (httpd_start(&streamServer, &scfg) == ESP_OK) {
    httpd_register_uri_handler(streamServer, &stream);
    httpd_register_uri_handler(streamServer, &frame);
    cacheRegister(streamServer);             // /cache/* (nas_cache.h)
  } else {
    Serial.println("Failed to start the stream server (port 81)");
  }
}

// ---------- Wi-Fi ----------
static void connectWiFi() {
  WiFi.setHostname(KVM_HOSTNAME);          // must be set before WiFi.mode()/begin()
  WiFi.mode(WIFI_STA);
  WiFi.setSleep(false);                     // lower latency for video
  WiFi.setAutoReconnect(true);
  WiFi.begin(WIFI_SSID, WIFI_PASSWORD);
  Serial.printf("Connecting to Wi-Fi \"%s\"", WIFI_SSID);
  uint32_t start = millis();
  while (WiFi.status() != WL_CONNECTED && millis() - start < 20000) {
    delay(500);
    Serial.print('.');
  }
  Serial.println();
  if (WiFi.status() != WL_CONNECTED) {
    Serial.println("Wi-Fi failed (2.4GHz network? correct password in SECRETS.h?). Restarting in 5 s.");
    delay(5000);
    ESP.restart();
  }
}

void setup() {
  Serial.begin(115200);
  delay(500);
  Serial.println("\n=== NAS controller (ESP32-S3): KVM + Wake-on-LAN + Firebase ===");

  // USB: keyboard + absolute mouse towards the computer we control
  Keyboard.begin();
  Mouse.begin();
  RelMouse.begin();
  USB.begin();

  if (!initCamera()) {
    Serial.println("Stopping: the KVM is useless without the camera.");
    while (true) delay(1000);
  }
  cacheSetup();                             // microSD: the file cache (off if there is no card)
  connectWiFi();
  if (MDNS.begin(KVM_HOSTNAME)) MDNS.addService("http", "tcp", 80);
  startServers();
  nasPowerSetup();                          // Wake-on-LAN, NAS check, Firebase

  Serial.printf("Ready. Open http://%s/  (or http://%s.local/)\n",
                WiFi.localIP().toString().c_str(), KVM_HOSTNAME);
}

void loop() {
  // Release keys/buttons left held by an app that went silent (handled on the server's task)
  if (controlServer && anyInputHeld() && millis() - wsLastMsgMs > INPUT_IDLE_RELEASE_MS)
    httpd_queue_work(controlServer, releaseIfIdleWork, nullptr);
  // Print the address every 30 s, so it can be found later from the Serial Monitor
  static uint32_t lastPrint = 0;
  if (millis() - lastPrint > 30000) {
    lastPrint = millis();
    Serial.printf("KVM at http://%s/  rssi=%d dBm  streaming=%s  connections: port 80 %d/4, port 81 %d/3  heap %u\n",
                  WiFi.localIP().toString().c_str(), WiFi.RSSI(), videoActive() ? "yes" : "no",
                  clientCount(controlServer), clientCount(streamServer), (unsigned)ESP.getFreeHeap());
  }
  nasPowerLoop();                           // Firebase, NAS check, BOOT button, 'w' on Serial
  delay(5);
}
