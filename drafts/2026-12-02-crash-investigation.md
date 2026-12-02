# Crash investigation: 2026-12-02

These notes cover two separate problems found while checking whether the
immurok lock-screen work in this repo had broken anything. **Neither problem
was caused by this repo or by immurok.** One of them does involve immurok's
PAM child, which affects the lock screen's crash recovery (see Problem 2).

---

## Problem 1: login-screen Hyprland segfaults on every login

**What happened:** each time someone logged in, SDDM's greeter compositor
(`Hyprland --config /usr/share/sddm/hyprland.lua`, run as the `sddm` user)
crashed with SIGSEGV. That was 7 out of 7 logins from 11 Sep to 2 Dec. It
did no harm: the user session always started normally and no data was lost.

**Not immurok:** the crashes started on 11 Sep, the first boot after
`hyprland 0.56.2-2` / `aquamarine 0.15.0`. That's almost 3 months before
immurok was installed on 1 Dec. SDDM's PAM files don't mention immurok and
haven't changed since 3 Sep. Also, the process that crashes doesn't do PAM.

**Cause (Aquamarine, upstream):** `~CDRMBackend()` resets each connector
*while looping over them*:

```cpp
for (auto& conn : connectors) {
    conn->disconnect();   // → cancelAsyncOutput → flushAsyncCommitEvents
    conn.reset();         // leaves a null slot that flushAsyncCommitEvents reads
}
```

`flushAsyncCommitEvents()` then reads one of those null slots, a null
dereference (`segfault at 0`). Any machine with more than one DRM connector
hits it; the test machine has 11 connectors and one monitor attached. Upstream fixed
one of the code paths that reads the null slot (`fc77bd5`, released in
v0.16.0). A second reader, `restateConnectors`, still crashes the same way.

**Local fix:** rebuilt Arch's `aquamarine 0.15.1` as `0.15.1-1.1` with a
patch that:
- disconnects every connector first, then moves the whole list out before
  destroying it
- adds `fc77bd5`'s `connector &&` check
- adds the same check in `restateConnectors`

- Built from Arch's `aquamarine` packaging at the `0.15.1-1` commit, with a `fix-null-connector-teardown.patch` added to `source=()` and applied in `prepare()`
- Same library ABI version (`.so.14`) and identical exported symbols, so the
  existing Hyprland works without a rebuild
- **Result:** the greeter exits cleanly; no crashes since installing
- Arch's `0.16.0-1` (or any `0.15.1-2`) will replace it automatically
- Revert: `sudo pacman -S aquamarine`

**Reported upstream:**
- hyprwm/aquamarine#383: https://github.com/hyprwm/aquamarine/issues/383
- omacom/omarchy#11376: https://github.com/omacom/omarchy/issues/11376

---

## Problem 2: "lockscreen app died" after the screen wakes, needing a power-off

**What happened:** after the screen was locked and the display went to
sleep, waking it showed Hyprland's grey "lockscreen app died" screen. The
only way out was a hard power-off. The logs show this going back to 6 Oct,
again well before immurok.

**Two layers:**

1. **Trigger (upstream, not fixed):** the HDMI monitor disconnects and
   reconnects on wake. During that, the Omarchy Quickshell lock logs
   `attempted to use dangling screen object`, Hyprland cuts it off
   (`Wayland connection experienced a fatal error: Invalid argument`), and
   the shell exits with status 255. The session correctly stays locked
   behind Hyprland's failsafe. Tracked in omarchy #12208, #18494 and #18896.

2. **Why it never recovered (Omarchy bug, fixed locally):** the relaunched
   shell is supposed to take the stranded lock back. It asks
   `omarchy-hyprland-session-lock-stranded`, which answers "undetermined"
   while *any* other `quickshell|qs|hyprlock` process is running. The shell
   only retries for **10 s** (20 × 500 ms). Two processes kept it at
   "undetermined":
   - **voxtype's OSD**, `/usr/bin/qs -p /usr/share/voxtype/quickshell`,
     which is always running
   - **the crashed shell's immurok PAM child.** Quickshell forks a
     single-threaded `quickshell` process to run the
     `omarchy-lock-fingerprint` PAM service, and it outlives the dead shell
     for up to immurok's 40 s timeout. fprintd setups have the same problem
     (30 s timeout).

**Local fix:** the helper now counts as lockers only `hyprlock`, or a
multi-threaded Quickshell that runs the Omarchy shell (same command line as
the caller, or one containing `/usr/share/omarchy/shell`). It ignores
voxtype, other `qs` apps, zombies and forked PAM children.

- Kept in a local working directory: the fixed helper, a `.orig` backup,
  `fix.patch`, an install/revert script, and a test script
- Installed over `/usr/share/omarchy/bin/omarchy-hyprland-session-lock-stranded`.
  The shell's PATH puts `/usr/share/omarchy/bin` first, so a copy in
  `~/.local/bin` wouldn't be used. **An `omarchy` package update will
  overwrite it**, so reinstall the fixed helper afterwards unless the update includes
  a fix for #19312.
- **Live test** (lock, then `kill -9` the shell after 8 s, with the immurok
  request still pending):

  ```
  14:28:17 Omarchy shell exited with status 137; relaunching.
  14:28:20 lock-stranded: recovering      ← 3 s, with voxtype qs + orphan PAM child alive
  14:28:42 [orphaned PAM child] Failed to authenticate.   ← outlived the shell by 25 s
  14:28:44 Authenticated successfully
  ```

- **Known gap:** a live Quickshell crash reporter (omarchy #17606) has the
  shell's command line and is multi-threaded, so it would still count as a
  locker.
- **Not yet confirmed:** recovery from a *real* HDMI-wake failure. The test
  killed the shell directly instead.

**If it gets stuck anyway**, recover without powering off:
Ctrl+Alt+F3, log in, run `systemctl --user stop voxtype; omarchy-shell lock lock`
(or `omarchy-restart-shell`), switch back with Ctrl+Alt+F2, unlock, then run
`systemctl --user start voxtype`.

**Reported upstream:** this was already reported as omarchy #19312, #20704
and #17606, with candidate PRs #15912 and #17638. The tested patch and results were
added to https://github.com/omacom/omarchy/issues/19312

---

## Relevance to this repo (immurok-omarchy-lock)

- **The orphaned PAM child is a real side effect of using immurok for the
  lock.** When the lock shell dies mid-request, the
  `omarchy-lock-fingerprint` PAM child keeps waiting on the key for up to
  40 s. During that time:
  - stock Omarchy can't recover the lock (the helper counts the PAM child as
    "another locker")
  - the relaunched shell's first immurok requests **fail immediately**
    (seen at 14:28:23 and 14:28:26), because the orphan still holds the
    request. They work again once the orphan times out.
- Possible follow-ups:
  - mention this in the README's known issues
  - consider a shorter `pam_immurok` timeout in
    `pam/omarchy-lock-fingerprint`; a timeout under 10 s would fit inside the
    shell's retry window, at the cost of more retries
  - raise the "orphaned request blocks new requests" behaviour with immurok
- Nothing in `install.sh`, the PAM file, the shim or the patched daemon was
  involved in either crash.
