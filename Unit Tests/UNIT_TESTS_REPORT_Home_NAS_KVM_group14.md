HOME NAS + KVM – GROUP 14

**<u>HARDWARE UNIT TESTS REPORT -</u>**

<table>
<colgroup>
<col style="width: 2%" />
<col style="width: 20%" />
<col style="width: 26%" />
<col style="width: 26%" />
<col style="width: 23%" />
</colgroup>
<thead>
<tr class="header">
<th></th>
<th><strong>Hardware name</strong></th>
<th><strong>Test conditions and results when relevant</strong></th>
<th><strong>Test code filename in git repo – UNIT TESTS sub
folder</strong></th>
<th><strong>References – if any</strong></th>
</tr>
</thead>
<tbody>
<tr class="odd">
<td>1</td>
<td>Freenove ESP32-S3 CAM – camera (OV2640)</td>
<td>HD 1280×720: ~12 FPS, text on a laptop screen is readable</td>
<td>S3_camera.ino</td>
<td>esp32-camera, CameraWebServer example</td>
</tr>
<tr class="even">
<td>2</td>
<td>ESP32-S3 – USB keyboard + mouse (HID)</td>
<td>Keyboard and mouse work on Windows, Linux, and in the BIOS of a laptop and of a desktop PC</td>
<td>S3_hid.ino</td>
<td>Arduino-ESP32 USB HID</td>
</tr>
<tr class="odd">
<td>3</td>
<td>ESP32-S3 – USB mouse with absolute position</td>
<td>Pointer jumps exactly to the 4 corners and the center</td>
<td>S3_abs_mouse.ino</td>
<td>Arduino-ESP32 USB HID</td>
</tr>
<tr class="even">
<td>4</td>
<td>ESP32-S3 – built-in microSD slot</td>
<td>32GB FAT32: write ~1.9 MB/s, read ~3.5 MB/s</td>
<td>S3_sd.ino</td>
<td>SD_MMC example (SDMMC_Test)</td>
</tr>
<tr class="odd">
<td>5</td>
<td>2.42" OLED display, SSD1309 (I2C)</td>
<td>Found at I2C address 0x3C (SDA IO41, SCL IO42); text and a moving bar are drawn</td>
<td>S3_oled.ino</td>
<td>U8g2 library</td>
</tr>
<tr class="even">
<td>6</td>
<td>ESP32-S3 – on-board LEDs and BOOT button</td>
<td>Both LEDs light up in the expected colors; each BOOT press is counted once</td>
<td>S3_led_button.ino</td>
<td></td>
</tr>
</tbody>
</table>

**<u>COMMUNICATION AND NETWORK UNIT TESTS REPORT -</u>**

<table>
<colgroup>
<col style="width: 2%" />
<col style="width: 20%" />
<col style="width: 26%" />
<col style="width: 26%" />
<col style="width: 23%" />
</colgroup>
<thead>
<tr class="header">
<th></th>
<th><strong>Interface name</strong></th>
<th><strong>Test conditions and results when relevant</strong></th>
<th><strong>Test code filename in git repo – UNIT TESTS sub
folder</strong></th>
<th><strong>References – if any</strong></th>
</tr>
</thead>
<tbody>
<tr class="odd">
<td>1</td>
<td>Wi-Fi MJPEG video stream, ESP32-S3 → app</td>
<td>One viewer on home Wi-Fi: ~12 FPS at HD</td>
<td>S3_camera.ino</td>
<td>CameraWebServer example</td>
</tr>
<tr class="even">
<td>2</td>
<td>Wake-on-LAN, ESP32-S3 → NAS</td>
<td>Power on from the app: the S3 sends the packet and the NAS powers on within a few seconds</td>
<td><p>S3_wol.ino</p><p>NAS settings – NAS_wol/README.md</p></td>
<td></td>
</tr>
<tr class="odd">
<td>3</td>
<td>NAS up check (TCP port 445 / 22)</td>
<td>After a wake the board sees the NAS up, and the app shows it as on</td>
<td>S3_wol.ino</td>
<td></td>
</tr>
<tr class="even">
<td>4</td>
<td>Firebase Realtime Database, app ↔ ESP32-S3</td>
<td>Wake command from the app reaches the board and is cleared</td>
<td>S3_firebase.ino</td>
<td>mobizt/FirebaseClient</td>
</tr>
<tr class="odd">
<td>5</td>
<td>WebSocket keyboard/mouse control, app → ESP32-S3</td>
<td>Typing, clicks and drag from the app on the real board; one controller at a time</td>
<td>On PC – flutter_app/test/kvm_client_test.dart</td>
<td></td>
</tr>
<tr class="even">
<td>6</td>
<td>Samba file share, NAS ↔ computers and phones</td>
<td>Share opens from a Mac on the local network</td>
<td>NAS_samba/README.md</td>
<td>Samba</td>
</tr>
</tbody>
</table>
