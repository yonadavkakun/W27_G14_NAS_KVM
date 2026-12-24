// NAS power on the S3: Wake-on-LAN, "is the NAS up?", and Firebase.
//
// Local network (same HTTP server as the KVM, port 80):
//   GET  /nas/status   {"state":"off|waking|on|no_response","nas_ip":...,"since_wake_s":..,"last_boot_s":..,"firebase":..}
//   POST /nas/wake     {"result":"sent|already_on|error"}
// Firebase Realtime Database (if FIREBASE_API_KEY in SECRETS.h is filled in; the board signs in as a user whose
// role in /users/<uid>/role is "device"):
//   /nas/command       the app writes {"action":"wake",...}. The board wakes the NAS and deletes it.
//                      Homeowner only (database rules): "close_connections" closes every connection to the KVM
//                      (apps, tabs, video viewers) and "restart" restarts the board. They come through Firebase on
//                      purpose: that connection is already open, so they work even when the board accepts no new
//                      connections on the local network.
//   /nas/last_command  {"action":"wake","result":"sent|already_on|error","at":<server time>}
//                      (close_connections: "closed <n>", restart: "restarting")
//   /nas/status        {"state","nas_ip","since_wake_s","last_boot_s","brain_ip","rssi","updated":<server time>}
//                      written on every change and every 60 s (an old "updated" = the board is offline)
// The BOOT button and 'w' in the Serial Monitor (COM port) also send the packet.
// The NAS is "up" when port 445 (Samba) or 22 (SSH) on it accepts a connection.
#pragma once

#define ENABLE_USER_AUTH
#define ENABLE_DATABASE
#include <FirebaseClient.h>
#include <WiFiClientSecure.h>
#include <WiFiUdp.h>

// ---------- settings ----------
// The NAS network card (eno1 on the M93p), verified with Wake-on-LAN. Same as NAS_MAC in parameters.h.
static const uint8_t NAS_MAC_BYTES[6] = {0xD8, 0xCB, 0x8A, 0x06, 0x5E, 0xEE};

// How the board finds the NAS IP (to check whether it is up):
//  1. NAS_MDNS_NAME: the NAS hostname (run `hostname` on the NAS), without ".local". Ubuntu answers mDNS.
//  2. NAS_STATIC_IP: used when mDNS did not answer. Leave 0.0.0.0 to skip.
static const char *NAS_MDNS_NAME = "icst-ThinkCentre-M93p";
static const IPAddress NAS_STATIC_IP(0, 0, 0, 0);

static const uint16_t      NAS_PORTS[]        = {445, 22};
static const unsigned long NAS_CHECK_MS       = 3000;
static const int           NAS_OFF_FAILS      = 3;      // consecutive failed checks before on -> off
static const unsigned long NAS_WAKE_TIMEOUT   = 180000;   // no answer 3 min after the packet = "no response"
static const unsigned long NAS_RESOLVE_MS     = 30000;
static const unsigned long NAS_HEARTBEAT_MS   = 60000;    // rewrite /nas/status at least this often
static const int           WAKE_BUTTON_PIN    = 0;        // BOOT button (LOW when pressed)
static const int           STATUS_LED_PIN     = 2;        // on-board LED (IO2)
static const uint16_t      WOL_PORT           = 9;
static const int           WOL_REPEATS        = 3;

// ---------- state ----------
enum NasState { NAS_OFF, NAS_WAKING, NAS_ON, NAS_NO_RESPONSE };
static const char *nasStateName(NasState s) {
  switch (s) {
    case NAS_OFF:         return "off";
    case NAS_WAKING:      return "waking";
    case NAS_ON:          return "on";
    case NAS_NO_RESPONSE: return "no_response";
  }
  return "?";
}

static volatile NasState nasState = NAS_OFF;
static IPAddress     nasIp(0, 0, 0, 0);
static unsigned long wakeSentAt   = 0;
static unsigned long lastBootSecs = 0;
static unsigned long lastNasCheck = 0;
static int nasFailCount = 0;
static unsigned long lastResolve  = 0;
static WiFiUDP       wolUdp;
static portMUX_TYPE  nasMux = portMUX_INITIALIZER_UNLOCKED;

// ---------- Firebase ----------
static void firebaseResult(AsyncResult &aResult);
static bool firebaseOn = false;
static UserAuth         *fbAuth = nullptr;
static FirebaseApp       fbApp;
static WiFiClientSecure  fbSsl, fbSslStream;
static AsyncClientClass  fbClient(fbSsl), fbStream(fbSslStream);
static RealtimeDatabase  fbDb;
static volatile bool     fbWakeRequested = false;
static volatile bool     fbCloseRequested = false;     // "close_connections" from the homeowner's app
static volatile bool     fbRestartRequested = false;   // "restart" from the homeowner's app
static String            fbCommandAt;                  // "at" of the last command (server time, ms)
static unsigned long     restartAtMs = 0;              // restart the board at this millis() (0 = no)

static int kvmCloseAllConnections();                   // in nas_controller.ino: closes every KVM connection
static volatile bool     fbStatusDirty   = true;
static unsigned long     fbLastStatus    = 0;
static bool              fbReadyLogged   = false;

// ---------- Wake-on-LAN ----------
static IPAddress broadcastAddress() {
  IPAddress ip = WiFi.localIP(), mask = WiFi.subnetMask();
  return IPAddress(ip[0] | (uint8_t)~mask[0], ip[1] | (uint8_t)~mask[1],
                   ip[2] | (uint8_t)~mask[2], ip[3] | (uint8_t)~mask[3]);
}

static bool sendMagicPacket() {
  if (WiFi.status() != WL_CONNECTED) return false;
  uint8_t packet[102];
  memset(packet, 0xFF, 6);
  for (int i = 0; i < 16; i++) memcpy(packet + 6 + i * 6, NAS_MAC_BYTES, 6);
  // Both the subnet broadcast and 255.255.255.255: on the lab setup (phone hotspot + Archer as range extender)
  // the NAS woke from the laptop script that sends to both, not from the subnet broadcast alone.
  const IPAddress targets[2] = {broadcastAddress(), IPAddress(255, 255, 255, 255)};
  int sent = 0;
  for (int r = 0; r < WOL_REPEATS; r++) {
    for (const IPAddress &bc : targets) {
      if (wolUdp.beginPacket(bc, WOL_PORT) && wolUdp.write(packet, sizeof(packet)) == sizeof(packet) &&
          wolUdp.endPacket()) sent++;
    }
    delay(100);
  }
  Serial.printf("Magic packet via %s and 255.255.255.255, port %u (%d/%d sent)\n",
                targets[0].toString().c_str(), WOL_PORT, sent, 2 * WOL_REPEATS);
  return sent > 0;
}

// Returns "sent", "already_on" or "error". Called from the HTTP server, Firebase, the button or Serial.
static const char *wakeNas(const char *source) {
  Serial.printf("Wake requested from %s\n", source);
  if (nasState == NAS_ON) return "already_on";
  if (!sendMagicPacket()) return "error";
  portENTER_CRITICAL(&nasMux);
  nasState = NAS_WAKING;
  wakeSentAt = millis();
  lastNasCheck = 0;                       // check right away
  portEXIT_CRITICAL(&nasMux);
  fbStatusDirty = true;
  return "sent";
}

// ---------- is the NAS up? ----------
static void resolveNasIp() {
  lastResolve = millis();
  if (NAS_MDNS_NAME[0]) {
    IPAddress ip = MDNS.queryHost(NAS_MDNS_NAME, 1000);
    if (ip != IPAddress(0, 0, 0, 0)) {
      if (ip != nasIp) Serial.printf("NAS %s.local = %s\n", NAS_MDNS_NAME, ip.toString().c_str());
      nasIp = ip;
      return;
    }
  }
  if (nasIp == IPAddress(0, 0, 0, 0)) nasIp = NAS_STATIC_IP;
}

static bool nasReachable() {
  if (nasIp == IPAddress(0, 0, 0, 0)) return false;
  for (uint16_t port : NAS_PORTS) {
    WiFiClient c;
    if (c.connect(nasIp, port, 400)) { c.stop(); return true; }
  }
  return false;
}

static void checkNas() {
  lastNasCheck = millis();
  bool up = nasReachable();
  if (!up && millis() - lastResolve > NAS_RESOLVE_MS) {   // DHCP may have changed the NAS IP
    resolveNasIp();
    up = nasReachable();
  }
  nasFailCount = up ? 0 : nasFailCount + 1;
  const NasState before = nasState;
  portENTER_CRITICAL(&nasMux);
  if (up) {
    if (nasState == NAS_WAKING) lastBootSecs = (millis() - wakeSentAt) / 1000;
    nasState = NAS_ON;
  } else if (nasState == NAS_WAKING) {
    if (millis() - wakeSentAt > NAS_WAKE_TIMEOUT) nasState = NAS_NO_RESPONSE;
  } else if (nasState == NAS_ON && nasFailCount >= NAS_OFF_FAILS) {   // one failed probe is not enough
    nasState = NAS_OFF;
  }
  portEXIT_CRITICAL(&nasMux);
  if (nasState != before) {
    fbStatusDirty = true;
    Serial.printf("NAS: %s -> %s\n", nasStateName(before), nasStateName(nasState));
  }
}

// ---------- Firebase ----------
// The value of "key" in a flat JSON object: a string without quotes, or a number. "" if missing.
static String jsonField(const String &json, const char *key) {
  const String k = String("\"") + key + "\":";
  int i = json.indexOf(k);
  if (i < 0) return "";
  i += k.length();
  while (i < (int)json.length() && json[i] == ' ') i++;
  if (i < (int)json.length() && json[i] == '"') {
    const int end = json.indexOf('"', i + 1);
    return end < 0 ? "" : json.substring(i + 1, end);
  }
  int end = i;
  while (end < (int)json.length() && (isDigit(json[end]) || json[end] == '-' || json[end] == '.')) end++;
  return json.substring(i, end);
}

static void firebaseResult(AsyncResult &aResult) {
  if (!aResult.isResult()) return;
  if (aResult.isError())
    Serial.printf("[firebase] ERROR %s: %s (%d)\n", aResult.uid().c_str(), aResult.error().message().c_str(),
                  aResult.error().code());
  if (aResult.available()) {
    RealtimeDatabaseResult &rtdb = aResult.to<RealtimeDatabaseResult>();
    if (rtdb.isStream()) {
      // /nas/command changed; the first event after (re)connecting carries the current value
      const String data = rtdb.to<String>();
      Serial.printf("[firebase] command: %s %s\n", rtdb.event().c_str(), data.c_str());
      if (rtdb.event() == "put" || rtdb.event() == "patch") {
        const String action = jsonField(data, "action");
        fbCommandAt = jsonField(data, "at");
        if (action == "close_connections") fbCloseRequested = true;
        else if (action == "restart") fbRestartRequested = true;
        else if (action == "wake" || (action.isEmpty() && data.indexOf("wake") >= 0)) fbWakeRequested = true;
      }
    }
  }
}

static String fbServerTime() { return "{\".sv\":\"timestamp\"}"; }

static void fbWriteStatus() {
  const unsigned long sinceWake = wakeSentAt ? (millis() - wakeSentAt) / 1000 : 0;
  const String json = String("{\"state\":\"") + nasStateName(nasState) + "\",\"nas_ip\":\"" + nasIp.toString() +
                      "\",\"since_wake_s\":" + sinceWake + ",\"last_boot_s\":" + lastBootSecs +
                      ",\"brain_ip\":\"" + WiFi.localIP().toString() + "\",\"rssi\":" + WiFi.RSSI() +
                      ",\"updated\":" + fbServerTime() + "}";
  fbDb.set<object_t>(fbClient, "/nas/status", object_t(json), firebaseResult, "status");
  fbStatusDirty = false;
  fbLastStatus = millis();
}

static void fbHandleWake() {
  fbWakeRequested = false;
  const char *result = wakeNas("Firebase");
  Serial.printf("-> %s\n", result);
  fbDb.remove(fbClient, "/nas/command", firebaseResult, "clearCommand");   // so it doesn't run again on reconnect
  const String json = String("{\"action\":\"wake\",\"result\":\"") + result + "\",\"at\":" + fbServerTime() + "}";
  fbDb.set<object_t>(fbClient, "/nas/last_command", object_t(json), firebaseResult, "lastCommand");
  fbStatusDirty = true;
}

static void fbWriteLastCommand(const char *action, const String &result) {
  fbDb.remove(fbClient, "/nas/command", firebaseResult, "clearCommand");   // so it doesn't run again on reconnect
  const String json = String("{\"action\":\"") + action + "\",\"result\":\"" + result + "\",\"at\":" +
                      fbServerTime() + "}";
  fbDb.set<object_t>(fbClient, "/nas/last_command", object_t(json), firebaseResult, "lastCommand");
}

static void fbHandleCloseConnections() {
  fbCloseRequested = false;
  const int closed = kvmCloseAllConnections();
  fbWriteLastCommand("close_connections", String("closed ") + closed);
}

// Restart in 3 s, so the Firebase writes above go out first. The command's "at" is kept in flash: if deleting the
// command failed, the board would see it again after the restart and must not restart in a loop.
static void fbHandleRestart() {
  fbRestartRequested = false;
  Preferences p;
  p.begin("nas", false);
  const bool again = fbCommandAt.length() && p.getString("restart_at", "") == fbCommandAt;
  p.putString("restart_at", fbCommandAt);
  p.end();
  if (again) {
    Serial.println("[firebase] restart: this command was already done before the last restart, ignoring it");
    fbDb.remove(fbClient, "/nas/command", firebaseResult, "clearCommand");
    return;
  }
  Serial.println("[firebase] restart requested by the homeowner: restarting in 3 s");
  fbWriteLastCommand("restart", "restarting");
  restartAtMs = millis() + 3000;
}

static void startFirebase() {
  if (!strlen(FIREBASE_API_KEY) || !strlen(FIREBASE_DATABASE_URL) || !strlen(FIREBASE_USER_EMAIL)) {
    Serial.println("[firebase] not configured in SECRETS.h – local network only");
    return;
  }
  firebaseOn = true;
  fbSsl.setInsecure();                    // no certificate check (light security, per the course)
  fbSslStream.setInsecure();
  fbSsl.setConnectionTimeout(3000);
  fbSslStream.setConnectionTimeout(3000);
  fbSsl.setHandshakeTimeout(10);
  fbSslStream.setHandshakeTimeout(10);
  fbAuth = new UserAuth(FIREBASE_API_KEY, FIREBASE_USER_EMAIL, FIREBASE_USER_PASSWORD, 3000);
  initializeApp(fbClient, fbApp, getAuth(*fbAuth), firebaseResult, "auth");
  fbApp.getApp<RealtimeDatabase>(fbDb);
  fbDb.url(FIREBASE_DATABASE_URL);
  fbStream.setSSEFilters("get,put,patch,keep-alive,cancel,auth_revoked");
  fbDb.get(fbStream, "/nas/command", firebaseResult, true /* stream */, "commandStream");
}

// ---------- HTTP handlers (registered on the KVM's control server) ----------
static esp_err_t nasStatusHandler(httpd_req_t *req) {
  const unsigned long sinceWake = wakeSentAt ? (millis() - wakeSentAt) / 1000 : 0;
  char json[256];
  snprintf(json, sizeof(json),
           "{\"state\":\"%s\",\"nas_ip\":\"%s\",\"since_wake_s\":%lu,\"last_boot_s\":%lu,\"firebase\":\"%s\"}",
           nasStateName(nasState), nasIp.toString().c_str(), sinceWake, lastBootSecs,
           !firebaseOn ? "off" : fbApp.ready() ? "ready" : "connecting");
  httpd_resp_set_type(req, "application/json");
  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
  return httpd_resp_sendstr(req, json);
}

static esp_err_t nasWakeHandler(httpd_req_t *req) {
  const char *result = wakeNas("web");
  char json[48];
  snprintf(json, sizeof(json), "{\"result\":\"%s\"}", result);
  httpd_resp_set_type(req, "application/json");
  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
  if (!strcmp(result, "error")) httpd_resp_set_status(req, "500 Internal Server Error");
  return httpd_resp_sendstr(req, json);
}

static void nasPowerRegister(httpd_handle_t server) {
  httpd_uri_t st = {};
  st.uri = "/nas/status"; st.method = HTTP_GET; st.handler = nasStatusHandler;
  httpd_uri_t wk = {};
  wk.uri = "/nas/wake"; wk.method = HTTP_POST; wk.handler = nasWakeHandler;
  httpd_register_uri_handler(server, &st);
  httpd_register_uri_handler(server, &wk);
}

// ---------- setup / loop ----------
static void nasPowerSetup() {
  pinMode(WAKE_BUTTON_PIN, INPUT_PULLUP);
  pinMode(STATUS_LED_PIN, OUTPUT);
  digitalWrite(STATUS_LED_PIN, HIGH);
  startFirebase();
  resolveNasIp();
  checkNas();
  Serial.printf("NAS power: broadcast %s, NAS %s%s\n", broadcastAddress().toString().c_str(),
                nasIp.toString().c_str(), nasIp == IPAddress(0, 0, 0, 0) ? " (unknown: set NAS_MDNS_NAME or NAS_STATIC_IP)" : "");
}

static void nasPowerLoop() {
  if (firebaseOn) {
    fbApp.loop();                         // sign-in, token refresh, the command stream, writes
    if (fbApp.ready()) {
      if (!fbReadyLogged) { fbReadyLogged = true; Serial.println("[firebase] signed in"); }
      if (fbWakeRequested) fbHandleWake();
      if (fbCloseRequested) fbHandleCloseConnections();
      if (fbRestartRequested) fbHandleRestart();
      if (fbStatusDirty || millis() - fbLastStatus > NAS_HEARTBEAT_MS) fbWriteStatus();
    }
  }
  if (restartAtMs && (long)(millis() - restartAtMs) >= 0) {
    Serial.println("Restarting (command from the app)");
    Serial.flush();
    ESP.restart();
  }
  digitalWrite(STATUS_LED_PIN, WiFi.status() == WL_CONNECTED ? HIGH : LOW);
  if (millis() - lastNasCheck > NAS_CHECK_MS && WiFi.status() == WL_CONNECTED) checkNas();

  // BOOT button: falling edge, 1 s lockout
  static bool lastPressed = false;
  static unsigned long lastPress = 0;
  const bool pressed = digitalRead(WAKE_BUTTON_PIN) == LOW;
  if (pressed && !lastPressed && millis() - lastPress > 1000) {
    lastPress = millis();
    Serial.printf("-> %s\n", wakeNas("BOOT button"));
  }
  lastPressed = pressed;

  while (Serial.available()) {
    const char c = Serial.read();
    if (c == 'w' || c == 'W') Serial.printf("-> %s\n", wakeNas("serial"));
  }
}
