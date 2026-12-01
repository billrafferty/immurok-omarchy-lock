**Title:** Screen unlock fails for lockers that run PAM as the user (swaylock, hyprlock, Quickshell/Omarchy…): AUTH denied for uid 1000

### Summary

immurok can't unlock screen lockers that run PAM inside the user's own session instead of as root. That's most lockers outside GNOME and KDE: swaylock, hyprlock, gtklock, Quickshell-based lockers and others. The daemon refuses every request they make:

```
WARN Denied Auth request from uid 1000: uid 1000 may not request AUTH (root/polkitd only)
```

`authorize()` in `crates/immurok-daemon/src/socket.rs` only allows the `Auth` tier from root and polkitd. That suits `sudo` and polkit's root helper. A locker running as the user can still check passwords, because `pam_unix` calls its root helper, `unix_chkpwd`. `pam_immurok` has no equivalent, so its request to the daemon arrives from the user's uid and is denied. GNOME isn't affected because GDM runs PAM as root. KDE isn't affected because it uses the `LockedHint` / `loginctl unlock-session` path. The lockers above set no `LockedHint`, so that path doesn't help them either (see also #10, Cinnamon).

**Where I hit it:** [Omarchy](https://omarchy.org/) (Arch + Hyprland), whose lock screen is Quickshell's `WlSessionLock`. It already runs a fingerprint PAM service (`omarchy-lock-fingerprint`) alongside the password field, so pointing that service at `pam_immurok.so` should be all it takes.

**Also confirmed on swaylock 1.8.6.** I put `auth sufficient pam_immurok.so` in front of `auth include login` in `/etc/pam.d/swaylock`. With the stock 0.9.4 daemon, every attempt is refused immediately and swaylock falls through to the password. With the patch below, a touch after Enter unlocks: `pam_immurok(swaylock:auth): Approved for user bill`. I haven't tested hyprlock or gtklock, but they also run PAM as the user.

### Proposal

Also accept `AUTH` from the **recorded device owner when logind reports an active session for them**:

- `handle_auth` already rejects any `AUTH` whose user field isn't the owner, so a normal-user caller can only ever ask about its own account.
- This matches what `unix_chkpwd` and fprintd's verify allow: a user may check their own credential.
- If logind can't answer, the request is refused. Unlike the Manage tier there's no owner fallback, since this tier authenticates.

This fixes the daemon side for all of these lockers. How smooth the result feels then depends on the locker. Lockers with a separate fingerprint flow, like Omarchy's, unlock on a touch alone. Lockers that run PAM only when you press Enter would wait for the touch at that point.

A small related change: PAM services whose name contains `lock` could follow the *screen unlock* toggle and not *sudo*'s. They should stay out of `is_graphical`, because a dialog pushed while the screen is locked would show up behind the locker.

I have a patch for both, with unit tests, and I'm running it now. Touch-to-unlock works on the Omarchy lock and on swaylock. Happy to open a PR if this direction is acceptable.

### Questions for you

1. Is relaxing the `Auth` tier this way acceptable, or would you prefer a different design? One alternative would be a setuid or socket-activated root helper, like `unix_chkpwd`.
2. `pam_immurok` draws its prompt on `/dev/tty` and never sends a PAM conversation message. Graphical lockers have no tty, so they never see the prompt. Omarchy's lock also waits for a PAM message before deciding the reader was reached, and otherwise aborts the attempt after 20s. I worked around it with `auth optional pam_echo.so ...` placed before `pam_immurok.so`. Would you take a change that sends the prompt with `pam_info()` when there's no controlling tty? Any locker that shows PAM messages would then tell the user to touch the key.

### Environment (tested setup)

- immurok 0.9.4 (Arch package), firmware 1.9.0
- Omarchy, Hyprland, Quickshell lock (`/usr/share/omarchy/shell/plugins/lock/`)
- swaylock 1.8.6 (Arch), same machine, launched without a controlling tty
- swaylock PAM: `auth sufficient pam_immurok.so` + `auth include login`
- Omarchy lock PAM service used:

```
#%PAM-1.0
auth       optional    pam_faildelay.so delay=2000000
auth       optional    pam_echo.so Touch your immurok key
auth       required    pam_immurok.so
account    include     system-local-login
```
