#!/bin/bash
# Installs the NAS agent (file API for the app) on the NAS (Ubuntu). Run from this folder:
#   sudo ./install.sh
# Safe to run again (e.g. after pulling a new version).
set -euo pipefail
cd "$(dirname "$0")"

if [ "$(id -u)" -ne 0 ]; then
  echo "Run with sudo: sudo ./install.sh"
  exit 1
fi
RUN_USER="${SUDO_USER:-icst}"
DESKTOP=$(sudo -u "$RUN_USER" xdg-user-dir DESKTOP 2>/dev/null || echo "/home/$RUN_USER/Desktop")
ROOT="$DESKTOP/NAS"

echo "== 1/5 Self test (fake Firebase, temporary folder)"
python3 test_nas_agent.py 2>&1 | tail -n 3

echo "== 2/5 Install the service (runs as $RUN_USER, files in $ROOT)"
install -d /opt/nas-agent
install -m 755 nas_agent.py /opt/nas-agent/nas_agent.py
sed "s/__USER__/$RUN_USER/" nas-agent.service > /etc/systemd/system/nas-agent.service
if [ ! -f /etc/default/nas-agent ]; then
  cat > /etc/default/nas-agent <<EOF
# Options for /opt/nas-agent/nas_agent.py (see --help). Then: sudo systemctl restart nas-agent
#   --port 8095  --root DIR  --max-upload-mb 2048  --keep-free-mb 2048
#   File cache on the board: --cache-url http://nas-kvm.local:81 (default; "" = off)  --cache-token <CACHE_TOKEN>
#   --cache-recent 50  --cache-max-file-mb 20  --cache-interval 300
NAS_AGENT_OPTS="--port 8095 --root $ROOT"
EOF
fi
sudo -u "$RUN_USER" mkdir -p "$ROOT/users"

echo "== 3/5 Allow the agent to shut the NAS down (exactly one command, no password)"
SUDOERS=/etc/sudoers.d/nas-agent
echo "$RUN_USER ALL=(root) NOPASSWD: /usr/bin/systemctl poweroff -i" > "$SUDOERS.tmp"
chmod 440 "$SUDOERS.tmp"
if visudo -cf "$SUDOERS.tmp" >/dev/null; then mv "$SUDOERS.tmp" "$SUDOERS"; echo "   $SUDOERS"; else rm -f "$SUDOERS.tmp"; echo "   !! sudoers check failed, shutdown from the app won't work"; fi

echo "== 4/5 Firewall"
if command -v ufw >/dev/null && ufw status | grep -q 'Status: active'; then
  ufw allow 8095/tcp >/dev/null && echo "   opened port 8095"
else
  echo "   ufw not active, nothing to do"
fi

echo "== 5/5 Start the service (also at every boot)"
systemctl daemon-reload
systemctl enable --now nas-agent
systemctl restart nas-agent
sleep 1
systemctl --no-pager --lines=3 status nas-agent || true
IP=$(hostname -I | awk '{print $1}')
echo
echo "Done. From a computer on the same network:  curl http://$IP:8095/api/health"
