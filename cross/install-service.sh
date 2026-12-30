#!/usr/bin/env bash
# Run Grey Eminence in the background from login (systemd user service).
#   ./install-service.sh              install, enable and start it
#   ./install-service.sh --uninstall  stop and remove it
# Logs: journalctl --user -u greyeminence -f
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
unit="$HOME/.config/systemd/user/greyeminence.service"

if [ "${1:-}" = "--uninstall" ]; then
  systemctl --user disable --now greyeminence.service 2>/dev/null || true
  rm -f "$unit"
  systemctl --user daemon-reload
  echo "removed"
  exit 0
fi

mkdir -p "$(dirname "$unit")"
cat > "$unit" <<EOF
[Unit]
Description=Grey Eminence: local meeting transcription
# Needs the audio server for capture, and the desktop session for notifications.
After=pipewire-pulse.service graphical-session.target
Wants=pipewire-pulse.service

[Service]
Type=simple
ExecStart=$here/start.sh
Environment=PATH=$HOME/.bun/bin:$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin
Restart=on-failure
RestartSec=10
# Long enough to finish transcribing what was queued when you log out.
TimeoutStopSec=60

[Install]
WantedBy=default.target
EOF

systemctl --user daemon-reload
systemctl --user enable --now greyeminence.service
echo "installed: $unit"
echo "status:    systemctl --user status greyeminence"
echo "logs:      journalctl --user -u greyeminence -f"
