#!/bin/bash
# Remove immurok fingerprint unlock from the Omarchy lock screen.
set -euo pipefail

pam_dst=/etc/pam.d/omarchy-lock-fingerprint
shim_dst="$HOME/.local/bin/fprintd-list"

if [[ -f $shim_dst ]] && grep -q IMMUROK_OMARCHY_LOCK_SHIM "$shim_dst"; then
  rm -f "$shim_dst"
  echo "Removed $shim_dst"
fi

# Only remove the PAM file if it's ours (uses pam_immurok, not pam_fprintd).
if [[ -f $pam_dst ]] && grep -q pam_immurok "$pam_dst"; then
  sudo rm -f "$pam_dst"
  echo "Removed $pam_dst"
fi

echo "Done. The lock screen is back to password only (or fprintd, if configured)."
