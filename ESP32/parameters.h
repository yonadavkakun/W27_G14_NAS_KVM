// User-defined parameters for the Home NAS + KVM project (group 14).
// Pin numbers: see Documentation/connections.md.
// Secrets (Wi-Fi password, Firebase keys) go in SECRETS.h, never here.

#ifndef _PARAMETERS_H
#define _PARAMETERS_H

// ---------- The controller: Freenove ESP32-S3-WROOM CAM ----------
// Pins already taken: camera 4-13 and 15-18, SD 38-40, USB 19/20, PSRAM 35-37,
// UART0 (COM port) 43/44, strapping pins 0/3/45/46.

// OLED 2.42" 128x64 with an SSD1309 controller (I2C, 3.3V). Works with U8g2
// (U8G2_SSD1309_128X64_NONAME0_F_HW_I2C), address 0x3C. Test: Unit Tests/S3_oled/.
#define SCREEN_WIDTH   128
#define SCREEN_HEIGHT  64
#define OLED_ADDRESS   0x3C
#define OLED_SDA       41
#define OLED_SCL       42

// On-board micro-SD slot (SD_MMC, 1-bit), used for the cache. Tested in Unit Tests/S3_sd/.
#define SD_MMC_CLK     39
#define SD_MMC_CMD     38
#define SD_MMC_D0      40

// The NAS agent talks to the controller over the network (HTTP through the router),
// on the same HTTP server as the KVM page.
#define CONTROLLER_HTTP_PORT 80

// ---------- NAS (Lenovo ThinkCentre M93p) ----------
// MAC of the wired network card (eno1), verified with Wake-on-LAN.
#define NAS_MAC        "D8:CB:8A:06:5E:EE"
#define NAS_IP         "192.168.1.100"   // placeholder: the NAS is found by mDNS (its hostname) or set here
#define NAS_SMB_PORT   445   // "up" = Samba (445) or SSH (22) accepts a connection
#define NAS_SSH_PORT   22

// ---------- Behaviour ----------
#define STATUS_POLL_MS          5000            // how often to check whether the NAS is up
#define BOOT_TIMEOUT_MS         (3UL * 60000)   // give up waiting for the NAS after this
#define WOL_RETRIES             3               // magic packets before reporting a failure
#define DEFAULT_IDLE_SHUTDOWN_MIN 30            // default idle time before auto shutdown (app can change it)

#endif  // _PARAMETERS_H
