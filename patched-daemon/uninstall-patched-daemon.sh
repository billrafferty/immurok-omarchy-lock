#!/bin/bash
# Go back to the packaged /usr/bin/immurok-daemon.
set -euo pipefail
sudo rm -f /etc/systemd/system/immurok-daemon.service.d/10-patched-daemon.conf
sudo rmdir --ignore-fail-on-non-empty /etc/systemd/system/immurok-daemon.service.d 2>/dev/null || true
sudo rm -f /usr/local/bin/immurok-daemon-patched
sudo systemctl daemon-reload
sudo systemctl restart immurok-daemon
echo "Back on the packaged immurok-daemon."
