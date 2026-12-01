# immurok-omarchy-lock

Unlock the [Omarchy](https://omarchy.org/) lock screen with an
[immurok](https://github.com/immurok/app-linux-rs) wireless fingerprint key.

Out of the box, immurok handles `sudo` and polkit on Omarchy, but the lock
screen still asks for a typed password. Making it work takes two parts:

1. **A small daemon change in immurok**, proposed upstream in
   [immurok/app-linux-rs#20](https://github.com/immurok/app-linux-rs/pull/20)
   (issue [#19](https://github.com/immurok/app-linux-rs/issues/19)). Until it
   lands in a release, run a locally patched daemon; see below. Stock immurok 0.9.4 only accepts
   fingerprint requests from root/polkitd, and Omarchy's lock runs PAM as you.
2. **Glue for Omarchy** (this repo): one PAM file and one tiny shim script.

> **Status:** working on Omarchy with immurok 0.9.4 plus the daemon patch
> (tested 2026-12-01).

## Install

```bash
git clone https://github.com/billrafferty/immurok-omarchy-lock.git && cd immurok-omarchy-lock

# 1. Patched daemon (until the fix ships in an immurok release)
git clone -b feat/auth-from-session-lockers https://github.com/billrafferty/app-linux-rs.git ../app-linux-rs
./patched-daemon/install-patched-daemon.sh ../app-linux-rs

# 2. Lock-screen glue
./install.sh          # --force to replace an existing fprintd lock config
```

Then lock (Super+Ctrl+L) and touch the key. Typing your password still works
as before. To undo: `./uninstall.sh`, and
`./patched-daemon/uninstall-patched-daemon.sh` to go back to the packaged
daemon. Do that once an immurok release includes the fix, because the
override keeps running the patched binary after package upgrades.

**Requirements:** Omarchy with the Quickshell lock screen, immurok 0.9.4
installed, paired, with a fingerprint enrolled; Rust (`cargo`) to build the
patched daemon.

## Why it doesn't work out of the box

**Omarchy's lock** (`/usr/share/omarchy/shell/plugins/lock/Service.qml`) runs
two PAM flows in parallel:

| Flow        | PAM service                 | Enabled when |
|-------------|-----------------------------|--------------|
| Password    | `omarchy-lock-password`     | always |
| Fingerprint | `omarchy-lock-fingerprint`  | that file exists **and** `fprintd-list $USER` lists an enrolled finger (`- #N:` line) |

It assumes fingerprint means fprintd. immurok doesn't use fprintd, so the
fingerprint flow never starts.

**immurok's own screen-unlock path** waits for logind's `LockedHint` and then
calls `loginctl unlock-session`. GNOME and KDE support this; Omarchy's lock
neither sets `LockedHint` nor listens for logind's `Unlock` signal. (immurok's
README already notes that swaylock and similar lockers aren't detected.)

**The immurok daemon refuses the lock's request.** Its socket authorizes
`AUTH` per caller (`authorize()` in `crates/immurok-daemon/src/socket.rs`), and
only root and polkitd are allowed. That fits `sudo` (root) and polkit's
password check (a root helper), but Quickshell runs PAM inside your session,
as your uid. Even with the PAM file in place, the daemon log shows:

```
Denied Auth request from uid 1000: uid 1000 may not request AUTH (root/polkitd only)
```

## The daemon patch

Branch `feat/auth-from-session-lockers`, all in `socket.rs`:

1. **Who may ask:** besides root and polkitd, accept `AUTH` from the
   **recorded device owner when they have an active local session** (logind).
   `handle_auth` already rejects any `AUTH` whose user field isn't the owner,
   so a normal-user caller can only ever ask about itself. If logind can't
   answer, the request is refused. This is the same rule `pam_unix`'s
   `unix_chkpwd` and fprintd's verify already follow: you may check your own
   credential.
2. **Which toggle applies:** PAM services containing `lock` follow the
   *screen unlock* toggle and not *sudo*. They are deliberately left out of
   `is_graphical`, so no auth dialog pops up behind the lock.

Unit tests cover the new rule. `patched-daemon/install-patched-daemon.sh` builds
it and runs it via a systemd drop-in (`ExecStart=` pointing to
`/usr/local/bin/immurok-daemon-patched`, plus
`IMMUROK_HELPER_DIR=/usr/bin` because the daemon looks for
`ble-notify-helper.py` next to its own binary). Package files are untouched.

## How the Omarchy glue works

1. **`/etc/pam.d/omarchy-lock-fingerprint`** runs `pam_immurok.so` in place of
   `pam_fprintd.so`.
2. **`~/.local/bin/fprintd-list`** is a shim that reports one enrolled finger,
   so the lock turns its fingerprint flow on. A real `/usr/bin/fprintd-list`
   comes earlier in `PATH` and takes precedence.

The two extra lines in the PAM file matter:

- **`pam_echo.so`**: `pam_immurok` draws its "Please verify your
  fingerprint..." prompt on `/dev/tty` and never sends a PAM conversation
  message. The lock counts an attempt as having reached the reader only once it
  receives a PAM message (`onPamMessage`). Otherwise it aborts the attempt after
  20s, backs off exponentially up to 40s, and shows "fingerprint unavailable".
  `pam_echo` sends that message. After it, each attempt waits for a touch up to
  `pam_immurok`'s 40s timeout, and the lock immediately starts the next one.
- **`pam_faildelay.so`**: with the key out of range, the daemon answers
  `NOT_CONNECTED` instantly, and the lock would retry every 250ms. A 2s fail
  delay paces that.

## Behaviour notes

- **Feature toggle:** with the patch, `omarchy-lock-fingerprint` follows
  immurok's *screen unlock* toggle. Stock immurok would map it to *sudo*.
- **Waking the screen:** if the display is off, wake it first (a key or the
  mouse). The lock pauses fingerprint attempts while the displays are off.
- **No popup:** the daemon only shows its auth dialog for `gdm*`/`*login*`/
  `polkit-1`, so nothing pops up behind the lock.
- **Key listening time:** the key is asked to listen in back-to-back 40s
  windows while the screen is locked and on. The lock pauses fingerprint
  attempts while the displays are off.
- **Busy key:** while the lock holds an auth request, the daemon answers
  `BUSY` to any other request. Nothing else should be asking while you're
  locked.
- **Omarchy can delete the PAM file:** `omarchy-apply-lock`, run by Omarchy's
  installer and `omarchy setup security fingerprint`, deletes it when no real
  fprintd is present. Re-run `./install.sh` if that happens.

## Possible upstream improvements (immurok)

1. **Accept `AUTH` from the active owner** (the daemon patch above). This is
   the one change everything depends on.
2. **Send the prompt through the PAM conversation** (`pam_info()` /
   `PAM_TEXT_INFO`) when there's no controlling tty. Graphical lockers that
   watch PAM messages (Quickshell, and probably others) would then work without
   `pam_echo`.
3. **Recognise lock-screen service names** (e.g. `*lock*`) in
   `is_service_allowed()`, so they follow the *screen unlock* toggle and not
   *sudo*. (Included in the patch.)
4. **Install the lock-screen PAM file** from the GUI's PAM page /
   `immurok-cli pam` when Omarchy is detected, and document the `fprintd-list`
   requirement (or ask Omarchy to accept a non-fprintd fingerprint provider).

## Files

```
pam/omarchy-lock-fingerprint   → /etc/pam.d/omarchy-lock-fingerprint
bin/fprintd-list               → ~/.local/bin/fprintd-list
install.sh / uninstall.sh
patched-daemon/                  build + run the patched immurok-daemon (systemd drop-in)
```
