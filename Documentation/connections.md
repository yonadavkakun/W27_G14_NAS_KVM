# Connections

One controller, a Freenove ESP32-S3-WROOM CAM, runs the whole system: it wakes the NAS, watches its state, and is the
KVM (a camera filming the NAS screen, plus a USB keyboard and mouse).

```
                 ┌──────────────────────────── Router ────────────────────────────┐
                 │ Wi-Fi                                           Ethernet cable │
                 │                                                                │
  USB charger ──USB-C──► COM port ┌─────────────────────────┐   ┌──────────────────┴──┐
  (always on)                     │  Freenove ESP32-S3 CAM  │   │  NAS                 │
                                  │                         │   │  Lenovo M93p, Ubuntu │
         OLED ◄────── I2C ────────┤  microSD slot (cache)   │   │                      │
                                  │                         │   │                      │
                                  │  native USB port ◄──────┼───┤ USB-A                │
                                  │  (keyboard + mouse)     │   │                 HDMI ├──┐
                                  └────────────┬────────────┘   └──────────────────────┘  │
                                               │ the camera films the screen               │
                                               ▼                                           ▼
                                         ┌───────────┐ ◄──────────────────────────────────┘
                                         │  Monitor  │
                                         └───────────┘
```

## Power
| Source | Board port | What it provides |
|---|---|---|
| USB charger (5V, USB-C) | COM (USB-UART) | Power, always. The controller must stay on while the NAS is off, because it is what turns the NAS on |
| The NAS (USB-A) | Native USB | Keyboard and mouse (USB HID) |

Nothing is connected to the motherboard's pins. The controller reaches the NAS only through the network and USB.

## Network
- **Controller:** Wi-Fi to the router. Sends Wake-on-LAN, talks to Firebase, streams the KVM video.
- **NAS:** Ethernet cable to the router. Wake-on-LAN needs a wired connection.
- **Phone app:** Firebase for turning the NAS on and for its state. The KVM (controller) and the files and safe
  shutdown (NAS agent) on the home network; from outside the home through Tailscale (planned).

## Connections
| Connection | What it carries | Wiring |
|---|---|---|
| Charger → controller | Power | USB-C cable to the COM port |
| Controller → NAS | Keyboard and mouse (USB HID) | USB-C to USB-A cable from the native USB port |
| Controller ↔ router | Wake-on-LAN, Firebase, KVM video and input | Wi-Fi |
| NAS ↔ router | Samba, the NAS agent (port 8095) | Ethernet cable |
| App ↔ NAS agent | Files, activity check and safe shutdown (HTTP, port 8095, with the user's Firebase token) | Network |
| Controller ↔ OLED | I2C, address 0x3C | 4 wires: 3.3V, GND, SDA = IO41, SCL = IO42 |
| Controller ↔ microSD | SD_MMC, 1-bit | Slot on the board: CLK = IO39, CMD = IO38, D0 = IO40 |
| NAS → monitor | HDMI | Standard cable. The camera faces the monitor |

## Pins in use on the controller
Camera (IO4–IO13, IO15–IO18), microSD (IO38–IO40), USB (IO19, IO20), PSRAM (IO35–IO37), COM port UART (IO43, IO44),
strapping pins (IO0, IO3, IO45, IO46), OLED (IO41, IO42). On-board LEDs: IO2 and the RGB LED on IO48.
All pin settings are in `ESP32/parameters.h`.
