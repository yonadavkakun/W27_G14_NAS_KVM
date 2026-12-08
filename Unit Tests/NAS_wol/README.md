# Unit test – NAS: Wake-on-LAN settings (Lenovo M93p)

**What it tests:** the NAS side of power-on: the NAS powers on from full shutdown (S5) when a magic packet reaches
its network card. The packet is sent here from a laptop, so a failure is clearly on the NAS side (BIOS, Linux),
not on the board. The board side is `../S3_wol/`.
**Status:** works.

## Setup
- **NAS:** Lenovo ThinkCentre M93p with Ubuntu. Network card `eno1` (Intel I217-LM), on a cable.
- **Network:** a phone hotspot, extended by an Archer router. Addresses `10.113.93.x`, broadcast `10.113.93.255`.
- **Sender:** a Windows laptop on the same network over Wi-Fi.

## Settings on the NAS
1. **BIOS** (F1 at power-on):
   - Power → Automatic Power On → **Wake on LAN = Primary**
   - Power → **Enhanced Power Saving Mode = Disabled**
2. **Linux:**
   ```bash
   sudo ethtool -s eno1 wol g
   sudo nmcli connection modify netplan-eno1 802-3-ethernet.wake-on-lan magic
   sudo ethtool eno1 | grep Wake-on   # must show: Wake-on: g
   ```
   The connection is called `netplan-eno1`, not `Wired connection 1`. Check with `nmcli connection show`.

## How to run
**Without shutting the NAS down**, on the NAS:
```bash
sudo tcpdump -i eno1 udp port 9
```
The packet arrives as `UDP, length 102` (6 bytes of 0xFF, then the MAC 16 times).

**The real test:** `sudo poweroff` on the NAS, wait until it is off, then send from the laptop (PowerShell):
```powershell
$mac = "D8-CB-8A-06-5E-EE"
$macBytes = $mac -split '-' | ForEach-Object { [byte]('0x' + $_) }
$packet = [byte[]](,0xFF * 6) + ($macBytes * 16)
$udp = New-Object System.Net.Sockets.UdpClient
$udp.EnableBroadcast = $true
foreach ($bc in "10.113.93.255", "255.255.255.255") { $udp.Send($packet, $packet.Length, $bc, 9) | Out-Null }
$udp.Close()
```
If the network changes, change the subnet broadcast address too.

## Expected result (pass)
`Wake-on: g` after a reboot, and the NAS powers on within a few seconds of the packet.

## Results
| Date | Result | Notes |
|---|---|---|
| 1/12/2026 | works | from `poweroff` (S5), subnet broadcast |
| 8/12/2026 | works only with both broadcasts | on this network the subnet broadcast alone did not wake it; the board now sends both |
