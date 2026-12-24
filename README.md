## Home NAS + KVM Project by : Group 14  
  
## Details about the project
A home NAS that is off by default. An ESP32 wakes it on demand from a Flutter app (Wake-on-LAN, also from outside the home), checks that it is really ready, and shuts it down gracefully when idle. The ESP32 also gives remote control of the NAS computer (camera on the screen + USB keyboard/mouse, KVM), serves recently used files from a microSD cache while the NAS is asleep, and the NAS shares its files with the family as a network drive (Samba).

 
## Folder description :
* ESP32: source code for the esp side (firmware).
* Documentation: wiring diagram + basic operating instructions
* Unit Tests: tests for individual hardware components (input / output devices)
* flutter_app : dart code for our Flutter app (tabs: Home, KVM, Power, Files). See `flutter_app/README.md`.
* NAS: code that runs on the NAS computer itself: `NAS/agent` (file API for the app, safe shutdown, and filling the controller's file cache; port 8095) and `NAS/screen_stream` (the NAS screen to the app).
* Parameters: contains description of parameters and settings that can be modified IN YOUR CODE
* Assets: link to 3D printed parts, Audio files used in this project, Fritzing file for connection diagram (FZZ format) etc

## ESP32 SDK version used in this project:
Arduino core **esp32 by Espressif Systems, version 3.3.12** (board: ESP32S3 Dev Module, PSRAM = OPI, Partition Scheme = Huge APP, USB Mode = USB-OTG (TinyUSB)). The app: Flutter 3.50.1.

## Arduino/ESP32 libraries used in this project:
* FirebaseClient (by Mobizt) - version 2.2.13
* U8g2 (by oliver) - version 2.36.19 (OLED display)
* Built into the esp32 core: esp32-camera, USB HID (TinyUSB), esp_http_server, WiFi, ESPmDNS, Preferences

## Connection diagram:
See [`Documentation/connections.md`](Documentation/connections.md).

## Project Poster:
 
This project is part of ICST - The Interdisciplinary Center for Smart Technologies, Taub Faculty of Computer Science, Technion
https://icst.cs.technion.ac.il/
