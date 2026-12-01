**Title:** Screen unlock doesn't work with lockers that run PAM as the user (Omarchy / Quickshell): AUTH denied for uid 1000

### Summary

On [Omarchy](https://omarchy.org/) (Arch + Hyprland), immurok 0.9.4 works well for `sudo` and polkit, but the screen lock can't use the key. The lock is Quickshell's `WlSessionLock`, and it runs PAM itself, in the user's session. It already supports a separate fingerprint PAM service (`omarchy-lock-fingerprint`), so pointing that service at `pam_immurok.so` should be enough. The daemon refuses every request:

```
WARN Denied Auth request from uid 1000: uid 1000 may not request AUTH (root/polkitd only)
```

`authorize()` in `crates/immurok-daemon/src/socket.rs` only allows the `Auth` tier from root and polkitd. That suits `sudo` and polkit's root helper. It doesn't suit lockers that call PAM from the user's own process: Quickshell-based lockers, and as far as I know swaylock, hyprlock and similar. For those lockers, `pam_unix` works only because it calls its root helper, `unix_chkpwd`.

The `LockedHint` / `loginctl unlock-session` path doesn't help either, because these lockers don't set `LockedHint`. The README already notes this, and #10 covers the Cinnamon case.

### Proposal

Also accept `AUTH` from the **recorded device owner when logind reports an active session for them**:

- `handle_auth` already rejects any `AUTH` whose user field isn't the owner, so a normal-user caller can only ever ask about its own account.
- This matches what `unix_chkpwd` and fprintd's verify allow: a user may check their own credential.
- If logind can't answer, the request is refused. Unlike the Manage tier there's no owner fallback, since this tier authenticates.

A small related change: PAM services whose name contains `lock` could follow the *screen unlock* toggle and not *sudo*'s. They should stay out of `is_graphical`, because a dialog pushed while the screen is locked would show up behind the locker.

I have a patch for both, with unit tests, and I'm running it now. Touch-to-unlock works on the Omarchy lock. Happy to open a PR if this direction is acceptable.

### Questions for you

1. Is relaxing the `Auth` tier this way acceptable, or would you prefer a different design? One alternative would be a setuid or socket-activated root helper, like `unix_chkpwd`.
2. `pam_immurok` draws its prompt on `/dev/tty` and never sends a PAM conversation message. Quickshell's lock waits for a PAM message before deciding the reader was reached, and otherwise aborts the attempt after 20s. I worked around it with `auth optional pam_echo.so ...` placed before `pam_immurok.so`. Would you take a change that sends the prompt with `pam_info()` when there's no controlling tty? That would help any graphical locker that shows PAM messages.

### Environment

- immurok 0.9.4 (Arch package), firmware 1.9.0
- Omarchy, Hyprland, Quickshell lock (`/usr/share/omarchy/shell/plugins/lock/`)
- Lock PAM service used:

```
#%PAM-1.0
auth       optional    pam_faildelay.so delay=2000000
auth       optional    pam_echo.so Touch your immurok key
auth       required    pam_immurok.so
account    include     system-local-login
```
