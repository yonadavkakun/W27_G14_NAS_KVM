#!/bin/bash
# Installs the NAS screen stream on the NAS (Ubuntu). Run from this folder:
#   sudo ./install.sh
# Safe to run again (e.g. after pulling a new version).
set -euo pipefail
cd "$(dirname "$0")"

if [ "$(id -u)" -ne 0 ]; then
  echo "Run with sudo: sudo ./install.sh"
  exit 1
fi

echo "== 1/5 Packages: ffmpeg + VA-API driver for the Intel GPU (the M93p's HD 4600 uses i965)"
apt-get update -qq
apt-get install -y ffmpeg vainfo i965-va-driver || apt-get install -y ffmpeg vainfo

echo "== 2/5 Draw the mouse pointer into the picture"
# GNOME (mutter) normally draws the pointer on a separate hardware layer that screen capture doesn't see.
# This makes it draw the pointer into the picture itself. Takes effect after a reboot (or logout + GDM restart).
if ! grep -q '^MUTTER_DEBUG_DISABLE_HW_CURSORS=' /etc/environment; then
  echo 'MUTTER_DEBUG_DISABLE_HW_CURSORS=1' >> /etc/environment
  echo "   added MUTTER_DEBUG_DISABLE_HW_CURSORS=1 to /etc/environment (reboot needed for the pointer)"
else
  echo "   already set"
fi

echo "== 3/5 Install the service"
install -d /opt/nas-screen
install -m 755 screen_stream.py /opt/nas-screen/screen_stream.py
install -m 644 nas-screen.service /etc/systemd/system/nas-screen.service
if [ ! -f /etc/default/nas-screen ]; then
  cat > /etc/default/nas-screen <<'EOF'
# Options for /opt/nas-screen/screen_stream.py (see --help). Then: sudo systemctl restart nas-screen
#   --fps 20  --width 1280  --quality 6  --token SECRET  --device /dev/dri/card1
NAS_SCREEN_OPTS="--port 8090"
EOF
fi
if command -v ufw >/dev/null && ufw status | grep -q 'Status: active'; then
  ufw allow 8090/tcp >/dev/null && echo "   firewall: opened port 8090"
fi

echo "== 4/5 Self test: capture one frame of the screen"
systemctl stop nas-screen 2>/dev/null || true
if python3 /opt/nas-screen/screen_stream.py --snapshot /tmp/nas-screen-test.jpg; then
  echo "   open /tmp/nas-screen-test.jpg to see it"
else
  echo "   !! capture failed. Check: vainfo (VA-API driver), ls /dev/dri, and README.md (Troubleshooting)."
fi

echo "== 5/5 Start the service (also at every boot)"
systemctl daemon-reload
systemctl enable --now nas-screen
sleep 2
systemctl --no-pager --lines=5 status nas-screen || true
IP=$(hostname -I | awk '{print $1}')
echo
echo "Done. Test from a computer on the same network:  http://$IP:8090/stream"
echo "In the app: Settings -> NAS IP address = $IP; KVM -> settings -> Video = Auto."
