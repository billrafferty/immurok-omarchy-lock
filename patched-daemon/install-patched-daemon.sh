#!/bin/bash
# Run a locally built, patched immurok-daemon in place of the packaged one,
# via a systemd drop-in. Package files in /usr are not touched.
#
# Usage: install-patched-daemon.sh /path/to/app-linux-rs
#   (the checkout with the patch; it is built here with cargo)
set -euo pipefail

src=${1:?usage: $0 /path/to/app-linux-rs}
bin_dst=/usr/local/bin/immurok-daemon-patched
dropin_dir=/etc/systemd/system/immurok-daemon.service.d
dropin=$dropin_dir/10-patched-daemon.conf

(cd "$src" && cargo build --release -p immurok-daemon)

sudo install -Dm755 -o root -g root "$src/target/release/immurok-daemon" "$bin_dst"
sudo install -d "$dropin_dir"
sudo tee "$dropin" >/dev/null <<CONF
# Installed by immurok-omarchy-lock/patched-daemon. Remove with
# uninstall-patched-daemon.sh once the fix ships in an immurok release.
[Service]
# The daemon looks for ble-notify-helper.py next to its binary; point it at
# the packaged copy since we run from /usr/local/bin.
Environment=IMMUROK_HELPER_DIR=/usr/bin
ExecStart=
ExecStart=$bin_dst \$IMMUROK_DAEMON_ARGS
CONF
sudo systemctl daemon-reload
sudo systemctl restart immurok-daemon
systemctl --no-pager --lines=0 status immurok-daemon | head -5
echo "Patched daemon running from $bin_dst"
