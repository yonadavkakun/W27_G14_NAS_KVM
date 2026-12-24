// Template for SECRETS.h.
// Copy this file to SECRETS.h (same folder) and fill in your own values.
// SECRETS.h is listed in .gitignore and must never be committed.

#ifndef _SECRETS_H
#define _SECRETS_H

// Wi-Fi of the router the NAS is connected to
const char* WIFI_SSID     = "";
const char* WIFI_PASSWORD = "";

// Firebase project (from the Firebase console)
const char* FIREBASE_API_KEY      = "";
const char* FIREBASE_DATABASE_URL = "";   // copy from the Realtime Database page, e.g.
                                          // https://<project>-default-rtdb.europe-west1.firebasedatabase.app
const char* FIREBASE_USER_EMAIL    = "";  // account the ESP32 signs in with
const char* FIREBASE_USER_PASSWORD = "";

// KVM access token (optional). When set, the board's KVM (input, video, the web page) needs it: open the page as
// http://<board>/?auth=<token>; the app gets it from Firebase (/admin/kvm_token, homeowner only). Empty = no check.
// #define KVM_TOKEN "change-me-to-a-long-random-string"

// File cache on the board's microSD card (nas_cache.h). Optional; empty = no check on the local network.
//  CACHE_TOKEN: the NAS agent sends it to fill the cache (the same value goes in the agent's --cache-token).
//  CACHE_READ_TOKEN: the app sends it to read from the cache.
// #define CACHE_TOKEN "change-me-too"
// #define CACHE_READ_TOKEN "and-me"

#endif  // _SECRETS_H
