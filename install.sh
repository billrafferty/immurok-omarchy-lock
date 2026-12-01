#!/bin/bash
# Enable immurok fingerprint unlock on the Omarchy lock screen.
# Run as your normal user; sudo is used only to write the PAM file.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
pam_dst=/etc/pam.d/omarchy-lock-fingerprint
shim_dst="$HOME/.local/bin/fprintd-list"
force=false
[[ ${1:-} == "--force" ]] && force=true

if [[ $EUID -eq 0 ]]; then
  echo "Run as your normal user, not root (the shim goes in your ~/.local/bin)." >&2
  exit 1
fi

if [[ ! -e /usr/lib/security/pam_immurok.so ]]; then
  echo "pam_immurok.so not found — install the immurok package first." >&2
  exit 1
fi

if [[ ! -e /usr/share/omarchy/shell/plugins/lock/Service.qml ]]; then
  echo "Omarchy lock screen plugin not found — this is only for Omarchy." >&2
  exit 1
fi

# Don't clobber a working fprintd setup.
if [[ -f $pam_dst ]] && grep -q pam_fprintd "$pam_dst" && ! $force; then
  echo "$pam_dst already uses pam_fprintd (a built-in fingerprint reader)." >&2
  echo "Re-run with --force to replace it with immurok." >&2
  exit 1
fi

if [[ -x /usr/bin/fprintd-list ]]; then
  echo "Note: /usr/bin/fprintd-list exists and will be used instead of the shim;" >&2
  echo "the lock will only offer fingerprint if fprintd reports an enrolled finger." >&2
fi

# Shim
install -Dm755 "$here/bin/fprintd-list" "$shim_dst"
echo "Installed $shim_dst"

# PAM file (back up anything that's there first)
if [[ -f $pam_dst ]] && ! cmp -s "$here/pam/omarchy-lock-fingerprint" "$pam_dst"; then
  backup="$pam_dst.bak.$(date +%s)"
  sudo cp -a "$pam_dst" "$backup"
  echo "Backed up existing $pam_dst to $backup"
fi
sudo install -Dm644 -o root -g root "$here/pam/omarchy-lock-fingerprint" "$pam_dst"
echo "Installed $pam_dst"

cat <<'EOF'

Done. The lock re-checks fingerprint support each time it locks, so no restart
is needed. Lock with Super+Ctrl+L and touch the key.

Note: immurok treats this PAM service like sudo — it follows the "sudo"
toggle in immurok's Features page, not "screen unlock".
EOF
