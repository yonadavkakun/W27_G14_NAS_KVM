// Home NAS + KVM (group 14) – the file cache on the board's microSD card.
//
// While the NAS is off, the app can still browse the whole folder tree and open recently used files from here.
// The NAS agent (NAS/agent) fills the cache while the NAS is on and before it shuts down:
// the folder tree (a JSON document the board stores and serves as is) and copies of recent files.
//
// Rules (from the project plan):
//  - Read-only for the app. The cache is NEVER the only copy of a file: everything here also lives on the NAS.
//  - Per-file size limit (CACHE_MAX_FILE_MB) and a total budget (CACHE_BUDGET_MB). When a new file doesn't fit, the
//    least recently used files are deleted first (LRU).
//  - Each file keeps the NAS's size and modification time, so the agent can tell which copies are out of date.
//
// Served by the port-81 server (the one that serves the video), not port 80: esp_http_server runs one handler at a
// time per server, and a file of several MB on port 80 would freeze the KVM input and /status meanwhile.
// While someone watches the continuous MJPEG stream (:81/stream), cache requests wait until the stream ends.
//
//   GET    :81/cache/stats                    JSON: card, budget, used, files, hits, misses
//   GET    :81/cache/tree                     the folder tree, as the agent sent it (JSON)
//   GET    :81/cache/list                     JSON: [{"path","size","mtime"}] of the cached files
//   GET    :81/cache/file?path=<p>            the file (404 = not cached: the app wakes the NAS)
//   PUT    :81/cache/tree                     agent only: replace the tree (body = JSON)
//   PUT    :81/cache/file?path=<p>&mtime=<s>  agent only: store a file (body = the file, Content-Length needed)
//   DELETE :81/cache/file?path=<p>            agent only: remove a file
//   POST   :81/cache/clear                    agent only: remove every cached file and the tree
//
// Paths are relative to the NAS's users folder, e.g. "alice/photos/cat.jpg" (the same paths the homeowner sees in
// the app's Files tab). On the card a file is stored under a hash of its path (/cache/f/<16 hex>), so any name works
// (Hebrew, long names, characters FAT32 doesn't allow). The index (/cache/index.tsv) maps paths to those files.
//
// Access (put them in SECRETS.h; see SECRETS.example.h):
//   CACHE_TOKEN       the agent sends it in the X-Cache-Token header to change the cache. Empty = anyone on the
//                     network may change it (a warning is printed at start-up).
//   CACHE_READ_TOKEN  the app sends it as ?auth=<token> to read. Empty = anyone on the network may read.
#pragma once
#include "FS.h"
#include "SD_MMC.h"
#include <vector>
#include "esp_http_server.h"

#ifndef CACHE_TOKEN
#define CACHE_TOKEN ""
#endif
#ifndef CACHE_READ_TOKEN
#define CACHE_READ_TOKEN ""
#endif

// ---------- settings ----------
#define CACHE_SD_CLK 39                 // Freenove ESP32-S3-WROOM CAM microSD slot (Unit Tests/S3_sd, 1-bit mode)
#define CACHE_SD_CMD 38
#define CACHE_SD_D0  40
#ifndef CACHE_BUDGET_MB
#define CACHE_BUDGET_MB   2048          // at most this much of the card for cached files
#endif
#ifndef CACHE_MAX_FILE_MB
#define CACHE_MAX_FILE_MB 20            // bigger files are not cached (they wake the NAS)
#endif
#define CACHE_MAX_TREE_KB 2048          // the folder tree document
#define CACHE_MAX_PATH    400
#define CACHE_DIR         "/cache"
#define CACHE_FILES_DIR   "/cache/f"
#define CACHE_INDEX       "/cache/index.tsv"
#define CACHE_TREE        "/cache/tree.json"
#define CACHE_SAVE_EVERY  20            // save the index after this many reads (writes save at once)

struct CacheEntry {
  String   path;
  uint32_t size;
  uint32_t mtime;                       // the NAS's modification time (seconds since 1970)
  uint32_t used;                        // access sequence number: the lowest is the least recently used
};

static bool     cacheMounted   = false;
static std::vector<CacheEntry> cacheEntries;
static uint64_t cacheUsedBytes = 0;
static uint32_t cacheSeq       = 0;     // grows on every store / read
static uint32_t cacheHits = 0, cacheMisses = 0, cacheReadsSinceSave = 0;
static uint8_t  cacheBuf[8192];         // one handler at a time on port 81, so one buffer is enough

// ---------- helpers ----------
static uint64_t cacheHash(const String &s) {                  // FNV-1a 64
  uint64_t h = 1469598103934665603ULL;
  for (size_t i = 0; i < s.length(); i++) { h ^= (uint8_t)s[i]; h *= 1099511628211ULL; }
  return h;
}
static String cacheFileName(const String &path) {
  char name[40];
  uint64_t h = cacheHash(path);
  snprintf(name, sizeof(name), CACHE_FILES_DIR "/%08lx%08lx", (unsigned long)(h >> 32), (unsigned long)(h & 0xffffffff));
  return String(name);
}
static void cacheUrlDecode(char *s) {
  char *o = s;
  for (char *p = s; *p; p++) {
    if (*p == '%' && isxdigit((uint8_t)p[1]) && isxdigit((uint8_t)p[2])) {
      char hex[3] = {p[1], p[2], 0};
      *o++ = (char)strtol(hex, nullptr, 16);
      p += 2;
    } else if (*p == '+') {
      *o++ = ' ';
    } else {
      *o++ = *p;
    }
  }
  *o = 0;
}
// A path relative to the users folder: no leading '/', no "..", no empty parts, no control characters or tabs.
static bool cachePathOk(const String &p) {
  if (p.length() == 0 || p.length() > CACHE_MAX_PATH || p[0] == '/' || p.endsWith("/")) return false;
  for (size_t i = 0; i < p.length(); i++) if ((uint8_t)p[i] < 0x20 || p[i] == 0x7f) return false;
  int start = 0;
  while (true) {
    int slash = p.indexOf('/', start);
    String part = p.substring(start, slash < 0 ? p.length() : slash);
    if (part.length() == 0 || part == "." || part == "..") return false;
    if (slash < 0) return true;
    start = slash + 1;
  }
}
static int cacheFind(const String &path) {
  for (size_t i = 0; i < cacheEntries.size(); i++) if (cacheEntries[i].path == path) return (int)i;
  return -1;
}
static String cacheJsonString(const String &s) {
  String o = "\"";
  for (size_t i = 0; i < s.length(); i++) {
    char c = s[i];
    if (c == '"' || c == '\\') { o += '\\'; o += c; }
    else if ((uint8_t)c < 0x20) { char u[8]; snprintf(u, sizeof(u), "\\u%04x", c); o += u; }
    else o += c;
  }
  return o + "\"";
}

// ---------- the index on the card: one line per file: size \t mtime \t used \t path ----------
static bool cacheSaveIndex() {
  File f = SD_MMC.open(CACHE_INDEX ".part", FILE_WRITE);
  if (!f) return false;
  f.printf("seq\t%lu\t%lu\t%lu\n", (unsigned long)cacheSeq, (unsigned long)cacheHits, (unsigned long)cacheMisses);
  for (auto &e : cacheEntries)
    f.printf("%lu\t%lu\t%lu\t%s\n", (unsigned long)e.size, (unsigned long)e.mtime, (unsigned long)e.used, e.path.c_str());
  f.close();
  SD_MMC.remove(CACHE_INDEX);
  cacheReadsSinceSave = 0;
  return SD_MMC.rename(CACHE_INDEX ".part", CACHE_INDEX);
}

static void cacheLoadIndex() {
  cacheEntries.clear();
  cacheUsedBytes = 0;
  File f = SD_MMC.open(CACHE_INDEX);
  if (!f) return;
  while (f.available()) {
    String line = f.readStringUntil('\n');
    if (line.startsWith("seq\t")) {
      unsigned long s = 0, h = 0, m = 0;
      sscanf(line.c_str() + 4, "%lu\t%lu\t%lu", &s, &h, &m);
      cacheSeq = s; cacheHits = h; cacheMisses = m;
      continue;
    }
    int t1 = line.indexOf('\t'), t2 = line.indexOf('\t', t1 + 1), t3 = line.indexOf('\t', t2 + 1);
    if (t1 < 0 || t2 < 0 || t3 < 0) continue;
    CacheEntry e;
    e.size  = strtoul(line.substring(0, t1).c_str(), nullptr, 10);
    e.mtime = strtoul(line.substring(t1 + 1, t2).c_str(), nullptr, 10);
    e.used  = strtoul(line.substring(t2 + 1, t3).c_str(), nullptr, 10);
    e.path  = line.substring(t3 + 1);
    // Keep only entries whose file is really on the card, with the right size
    File d = SD_MMC.open(cacheFileName(e.path));
    bool ok = d && !d.isDirectory() && d.size() == e.size;
    if (d) d.close();
    if (!ok || !cachePathOk(e.path)) continue;
    if (e.used > cacheSeq) cacheSeq = e.used;
    cacheUsedBytes += e.size;
    cacheEntries.push_back(e);
  }
  f.close();
}

static void cacheRemoveAt(int i) {
  SD_MMC.remove(cacheFileName(cacheEntries[i].path));
  cacheUsedBytes -= cacheEntries[i].size;
  cacheEntries.erase(cacheEntries.begin() + i);
}

// Delete least-recently-used files until `need` more bytes fit in the budget and on the card.
static bool cacheMakeRoom(uint64_t need, const String &except) {
  const uint64_t budget = (uint64_t)CACHE_BUDGET_MB * 1024 * 1024;
  while (true) {
    uint64_t cardFree = SD_MMC.totalBytes() - SD_MMC.usedBytes();
    if (cacheUsedBytes + need <= budget && need + 1024 * 1024 <= cardFree) return true;
    int lru = -1;
    for (size_t i = 0; i < cacheEntries.size(); i++)
      if (cacheEntries[i].path != except && (lru < 0 || cacheEntries[i].used < cacheEntries[lru].used)) lru = (int)i;
    if (lru < 0) return false;
    Serial.printf("cache: evict %s (%lu bytes)\n", cacheEntries[lru].path.c_str(), (unsigned long)cacheEntries[lru].size);
    cacheRemoveAt(lru);
  }
}

// ---------- HTTP ----------
static void cacheCors(httpd_req_t *req) { httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*"); }

static esp_err_t cacheSendJson(httpd_req_t *req, const char *status, const String &json) {
  httpd_resp_set_status(req, status);
  httpd_resp_set_type(req, "application/json");
  cacheCors(req);
  return httpd_resp_sendstr(req, json.c_str());
}
static esp_err_t cacheError(httpd_req_t *req, const char *status, const char *msg) {
  return cacheSendJson(req, status, String("{\"error\":") + cacheJsonString(msg) + "}");
}

// On failure these answer the request themselves and return false.
static bool cacheReady(httpd_req_t *req) {
  if (cacheMounted) return true;
  cacheError(req, "503 Service Unavailable", "no microSD card in the board");
  return false;
}
static bool cacheCanRead(httpd_req_t *req) {
  if (!strlen(CACHE_READ_TOKEN)) return true;
  char q[600] = {0}, t[80] = {0};
  if (httpd_req_get_url_query_str(req, q, sizeof(q)) == ESP_OK &&
      httpd_query_key_value(q, "auth", t, sizeof(t)) == ESP_OK && !strcmp(t, CACHE_READ_TOKEN))
    return true;
  cacheError(req, "401 Unauthorized", "cache read token required (?auth=)");
  return false;
}
static bool cacheCanWrite(httpd_req_t *req) {
  if (!strlen(CACHE_TOKEN)) return true;
  char t[80] = {0};
  if (httpd_req_get_hdr_value_str(req, "X-Cache-Token", t, sizeof(t)) == ESP_OK && !strcmp(t, CACHE_TOKEN)) return true;
  cacheError(req, "401 Unauthorized", "X-Cache-Token header required");
  return false;
}
// The decoded ?path=, or "" (and an answer already sent) if missing or not allowed.
static String cacheQueryPath(httpd_req_t *req, uint32_t *mtime = nullptr) {
  static char q[1600], p[1300];
  q[0] = p[0] = 0;
  if (httpd_req_get_url_query_str(req, q, sizeof(q)) != ESP_OK ||
      httpd_query_key_value(q, "path", p, sizeof(p)) != ESP_OK) {
    cacheError(req, "400 Bad Request", "path= missing");
    return "";
  }
  cacheUrlDecode(p);
  String path(p);
  if (!cachePathOk(path)) {
    cacheError(req, "400 Bad Request", "bad path");
    return "";
  }
  if (mtime) {
    char m[16] = {0};
    *mtime = httpd_query_key_value(q, "mtime", m, sizeof(m)) == ESP_OK ? strtoul(m, nullptr, 10) : 0;
  }
  return path;
}

// Receive the request body into a file on the card. false = failed (the .part file is removed).
static bool cacheReceiveTo(httpd_req_t *req, const char *partName, size_t len) {
  File f = SD_MMC.open(partName, FILE_WRITE);
  if (!f) return false;
  size_t got = 0;
  int timeouts = 0;
  while (got < len) {
    int r = httpd_req_recv(req, (char *)cacheBuf, min(sizeof(cacheBuf), len - got));
    if (r == HTTPD_SOCK_ERR_TIMEOUT && ++timeouts < 5) continue;
    if (r <= 0) break;
    timeouts = 0;
    if (f.write(cacheBuf, r) != (size_t)r) break;
    got += r;
  }
  f.close();
  if (got != len) { SD_MMC.remove(partName); return false; }
  return true;
}

static esp_err_t cacheSendFile(httpd_req_t *req, const char *name, const char *type) {
  File f = SD_MMC.open(name);
  if (!f) return cacheError(req, "404 Not Found", "not cached");
  httpd_resp_set_type(req, type);
  cacheCors(req);
  char len[16];
  snprintf(len, sizeof(len), "%lu", (unsigned long)f.size());
  httpd_resp_set_hdr(req, "X-File-Size", len);       // chunked transfer, so the size goes in its own header
  esp_err_t res = ESP_OK;
  while (f.available()) {
    size_t n = f.read(cacheBuf, sizeof(cacheBuf));
    if (!n) break;
    if ((res = httpd_resp_send_chunk(req, (const char *)cacheBuf, n)) != ESP_OK) break;
  }
  f.close();
  if (res == ESP_OK) res = httpd_resp_send_chunk(req, nullptr, 0);
  return res;
}

static esp_err_t cacheStatsHandler(httpd_req_t *req) {
  char json[400];
  uint64_t total = cacheMounted ? SD_MMC.totalBytes() : 0, used = cacheMounted ? SD_MMC.usedBytes() : 0;
  snprintf(json, sizeof(json),
           "{\"mounted\":%s,\"card_mb\":%lu,\"card_free_mb\":%lu,\"budget_mb\":%d,\"max_file_mb\":%d,"
           "\"used_bytes\":%llu,\"files\":%u,\"hits\":%lu,\"misses\":%lu,\"read_token\":%s}",
           cacheMounted ? "true" : "false", (unsigned long)(total >> 20), (unsigned long)((total - used) >> 20),
           CACHE_BUDGET_MB, CACHE_MAX_FILE_MB, (unsigned long long)cacheUsedBytes, (unsigned)cacheEntries.size(),
           (unsigned long)cacheHits, (unsigned long)cacheMisses, strlen(CACHE_READ_TOKEN) ? "true" : "false");
  return cacheSendJson(req, "200 OK", json);
}

static esp_err_t cacheTreeGetHandler(httpd_req_t *req) {
  if (!cacheReady(req) || !cacheCanRead(req)) return ESP_OK;
  if (!SD_MMC.exists(CACHE_TREE)) return cacheError(req, "404 Not Found", "no tree yet (the NAS agent sends it)");
  return cacheSendFile(req, CACHE_TREE, "application/json");
}

static esp_err_t cacheTreePutHandler(httpd_req_t *req) {
  if (!cacheReady(req) || !cacheCanWrite(req)) return ESP_OK;
  if (req->content_len == 0 || req->content_len > CACHE_MAX_TREE_KB * 1024)
    return cacheError(req, "413 Payload Too Large", "tree missing or too big");
  if (!cacheReceiveTo(req, CACHE_TREE ".part", req->content_len))
    return cacheError(req, "500 Internal Server Error", "could not store the tree");
  SD_MMC.remove(CACHE_TREE);
  SD_MMC.rename(CACHE_TREE ".part", CACHE_TREE);
  Serial.printf("cache: tree updated (%u bytes)\n", (unsigned)req->content_len);
  return cacheSendJson(req, "200 OK", "{\"ok\":true}");
}

static esp_err_t cacheListHandler(httpd_req_t *req) {
  if (!cacheReady(req) || !cacheCanRead(req)) return ESP_OK;
  httpd_resp_set_type(req, "application/json");
  cacheCors(req);
  httpd_resp_send_chunk(req, "[", 1);
  for (size_t i = 0; i < cacheEntries.size(); i++) {
    auto &e = cacheEntries[i];
    String item = String(i ? "," : "") + "{\"path\":" + cacheJsonString(e.path) + ",\"size\":" + String(e.size) +
                  ",\"mtime\":" + String(e.mtime) + "}";
    if (httpd_resp_send_chunk(req, item.c_str(), item.length()) != ESP_OK) return ESP_FAIL;
  }
  httpd_resp_send_chunk(req, "]", 1);
  return httpd_resp_send_chunk(req, nullptr, 0);
}

static esp_err_t cacheFileGetHandler(httpd_req_t *req) {
  if (!cacheReady(req) || !cacheCanRead(req)) return ESP_OK;
  String path = cacheQueryPath(req);
  if (!path.length()) return ESP_OK;
  int i = cacheFind(path);
  if (i < 0) {
    cacheMisses++;
    return cacheError(req, "404 Not Found", "not cached");
  }
  cacheHits++;
  cacheEntries[i].used = ++cacheSeq;
  if (++cacheReadsSinceSave >= CACHE_SAVE_EVERY) cacheSaveIndex();
  char mt[16];
  snprintf(mt, sizeof(mt), "%lu", (unsigned long)cacheEntries[i].mtime);
  httpd_resp_set_hdr(req, "X-File-Mtime", mt);
  return cacheSendFile(req, cacheFileName(path).c_str(), "application/octet-stream");
}

static esp_err_t cacheFilePutHandler(httpd_req_t *req) {
  if (!cacheReady(req) || !cacheCanWrite(req)) return ESP_OK;
  uint32_t mtime = 0;
  String path = cacheQueryPath(req, &mtime);
  if (!path.length()) return ESP_OK;
  size_t len = req->content_len;
  if (len > (size_t)CACHE_MAX_FILE_MB * 1024 * 1024) return cacheError(req, "413 Payload Too Large", "file too big for the cache");
  if (!cacheMakeRoom(len, path)) return cacheError(req, "507 Insufficient Storage", "no room on the card");
  String name = cacheFileName(path), part = name + ".part";
  uint32_t t = millis();
  if (!cacheReceiveTo(req, part.c_str(), len)) return cacheError(req, "500 Internal Server Error", "upload failed");
  int i = cacheFind(path);
  if (i >= 0) cacheRemoveAt(i);                  // replaces the old copy (removes its file too)
  SD_MMC.remove(name);
  SD_MMC.rename(part, name);
  cacheEntries.push_back({path, (uint32_t)len, mtime, ++cacheSeq});
  cacheUsedBytes += len;
  cacheSaveIndex();
  Serial.printf("cache: stored %s (%u bytes, %lu ms)\n", path.c_str(), (unsigned)len, (unsigned long)(millis() - t));
  return cacheSendJson(req, "201 Created", "{\"ok\":true}");
}

static esp_err_t cacheFileDeleteHandler(httpd_req_t *req) {
  if (!cacheReady(req) || !cacheCanWrite(req)) return ESP_OK;
  String path = cacheQueryPath(req);
  if (!path.length()) return ESP_OK;
  int i = cacheFind(path);
  if (i >= 0) { cacheRemoveAt(i); cacheSaveIndex(); }
  return cacheSendJson(req, "200 OK", i >= 0 ? "{\"ok\":true}" : "{\"ok\":true,\"was_cached\":false}");
}

static esp_err_t cacheClearHandler(httpd_req_t *req) {
  if (!cacheReady(req) || !cacheCanWrite(req)) return ESP_OK;
  while (!cacheEntries.empty()) cacheRemoveAt(cacheEntries.size() - 1);
  SD_MMC.remove(CACHE_TREE);
  cacheHits = cacheMisses = 0;
  cacheSaveIndex();
  Serial.println("cache: cleared");
  return cacheSendJson(req, "200 OK", "{\"ok\":true}");
}

// ---------- setup ----------
static void cacheSetup() {
  SD_MMC.setPins(CACHE_SD_CLK, CACHE_SD_CMD, CACHE_SD_D0);
  if (!SD_MMC.begin("/sdcard", true)) {            // true = 1-bit mode
    Serial.println("cache: no microSD card (or not FAT32): the cache is off");
    return;
  }
  if (!SD_MMC.exists(CACHE_DIR)) SD_MMC.mkdir(CACHE_DIR);
  if (!SD_MMC.exists(CACHE_FILES_DIR)) SD_MMC.mkdir(CACHE_FILES_DIR);
  cacheMounted = true;
  cacheLoadIndex();
  Serial.printf("cache: card %llu MB, %u files cached (%llu KB), budget %d MB%s\n",
                SD_MMC.cardSize() >> 20, (unsigned)cacheEntries.size(), cacheUsedBytes >> 10, CACHE_BUDGET_MB,
                strlen(CACHE_TOKEN) ? "" : "  WARNING: no CACHE_TOKEN in SECRETS.h, anyone on the network can change it");
}

// Number of handlers this adds (for max_uri_handlers).
#define CACHE_URI_HANDLERS 8

static void cacheRegister(httpd_handle_t server) {
  httpd_uri_t h[] = {
    { "/cache/stats", HTTP_GET,    cacheStatsHandler,      nullptr },
    { "/cache/tree",  HTTP_GET,    cacheTreeGetHandler,    nullptr },
    { "/cache/tree",  HTTP_PUT,    cacheTreePutHandler,    nullptr },
    { "/cache/list",  HTTP_GET,    cacheListHandler,       nullptr },
    { "/cache/file",  HTTP_GET,    cacheFileGetHandler,    nullptr },
    { "/cache/file",  HTTP_PUT,    cacheFilePutHandler,    nullptr },
    { "/cache/file",  HTTP_DELETE, cacheFileDeleteHandler, nullptr },
    { "/cache/clear", HTTP_POST,   cacheClearHandler,      nullptr },
  };
  for (auto &u : h) httpd_register_uri_handler(server, &u);
}
