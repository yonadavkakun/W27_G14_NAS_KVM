// Unit test – Freenove ESP32-S3-WROOM CAM: Firebase Realtime Database (the cloud link for remote power-on).
// What it tests, with the same library and settings as the firmware (ESP32/nas_controller/nas_power.h):
//   1. Sign-in with the board's own account (email/password, role "device" in /users/<uid>).
//   2. Write a random number to /nas/unit_test, read it back, compare, and measure the round trip.
//   3. The database rules: a write outside /nas and /log must be refused.
//   4. The command stream: the board listens to /nas/command. Press "Power on" in the app (or add the node in the
//      Firebase console) and the command must arrive here within a second or two. The test prints it and deletes
//      it, like the firmware does, but does NOT send Wake-on-LAN.
// Tools: board "ESP32S3 Dev Module", USB Mode = "Hardware CDC and JTAG", Partition Scheme = "Huge APP".
// Library: FirebaseClient by Mobizt (2.x).
// SECRETS.h: copy ESP32/SECRETS.example.h into this folder and fill in all of it (Wi-Fi + Firebase).

#define ENABLE_USER_AUTH
#define ENABLE_DATABASE
#include <WiFi.h>
#include <WiFiClientSecure.h>
#include <FirebaseClient.h>
#include "SECRETS.h"

static WiFiClientSecure ssl, sslStream;
static AsyncClientClass client(ssl), streamClient(sslStream);
static FirebaseApp app;
static RealtimeDatabase db;
static UserAuth *userAuth = nullptr;
static int failures = 0;

static void check(bool ok, const String &what) {
  Serial.printf("[%s] %s\n", ok ? "PASS" : "FAIL", what.c_str());
  if (!ok) failures++;
}

static void onResult(AsyncResult &r) {
  if (!r.isResult()) return;
  if (r.isError()) Serial.printf("  %s error: %s (%d)\n", r.uid().c_str(), r.error().message().c_str(), r.error().code());
  if (r.available()) {
    RealtimeDatabaseResult &rtdb = r.to<RealtimeDatabaseResult>();
    if (rtdb.isStream()) {
      const String data = rtdb.to<String>();
      Serial.printf("Stream /nas/command: event=%s data=%s\n", rtdb.event().c_str(), data.c_str());
      if ((rtdb.event() == "put" || rtdb.event() == "patch") && data.indexOf("wake") >= 0) {
        check(true, "command from the app arrived through the stream");
        db.remove(client, "/nas/command", onResult, "clearCommand");
      }
    }
  }
}

void setup() {
  Serial.begin(115200);
  delay(1500);
  Serial.println("\n=== S3 Firebase test ===");
  WiFi.begin(WIFI_SSID, WIFI_PASSWORD);
  for (int i = 0; i < 40 && WiFi.status() != WL_CONNECTED; i++) delay(500);
  check(WiFi.status() == WL_CONNECTED, "Wi-Fi connected");
  if (WiFi.status() != WL_CONNECTED) return;

  ssl.setInsecure();                      // no certificate check, same as the firmware
  sslStream.setInsecure();
  userAuth = new UserAuth(FIREBASE_API_KEY, FIREBASE_USER_EMAIL, FIREBASE_USER_PASSWORD, 3000);
  initializeApp(client, app, getAuth(*userAuth), onResult, "auth");
  const unsigned long start = millis();
  while (!app.ready() && millis() - start < 20000) app.loop();
  check(app.ready(), String("signed in as ") + FIREBASE_USER_EMAIL + " (" + (millis() - start) + " ms)");
  if (!app.ready()) return;
  app.getApp<RealtimeDatabase>(db);
  db.url(FIREBASE_DATABASE_URL);

  // 2. write, read back, compare
  const int value = (int)(esp_random() % 1000000);
  unsigned long t = millis();
  const bool written = db.set<int>(client, "/nas/unit_test", value);
  const unsigned long writeMs = millis() - t;
  t = millis();
  const int readBack = db.get<int>(client, "/nas/unit_test");
  const unsigned long readMs = millis() - t;
  check(written, String("write /nas/unit_test = ") + value + " (" + writeMs + " ms)");
  check(readBack == value, String("read back ") + readBack + " (" + readMs + " ms)");
  db.remove(client, "/nas/unit_test");

  // 3. the rules must refuse a write outside /nas and /log
  const bool denied = !db.set<int>(client, "/unit_test_not_allowed", 1);
  check(denied, String("write outside /nas refused (error ") + client.lastError().code() + ")");

  // 4. command stream
  streamClient.setSSEFilters("get,put,patch,keep-alive,cancel,auth_revoked");
  db.get(streamClient, "/nas/command", onResult, true /* stream */, "commandStream");
  Serial.printf("=== steps 1-3: %d failure(s). Now press Power on in the app and watch for the command. ===\n",
                failures);
}

void loop() {
  app.loop();
}
