# Work log: CDP browser desktop environment (native file dialogs)

Date: 2026-11-13
Status: implemented and installed on Linux; the `lib/bach/cdp.sh` source change
is uncommitted. The running CDP browser still needs a relaunch to pick it up.

## Scope and symptom

`vivaldi_cdp 9022` is the browser used for CDP/Playwright work. The user
reported that a web app's **Choose an audio file** field never opened the
native upload dialog in that browser, while the page itself rendered and
worked. The same page's `Decode a file` button also appeared dead.

The web app was not at fault: in the live 9022 tab,
`Page.setInterceptFileChooserDialog` + a trusted `Input.dispatchMouseEvent`
fired `Page.fileChooserOpened`, proving the renderer asked for a chooser. No
native dialog ever appeared. The desktop Vivaldi is a **separate process**
(`vivaldi-bin --ignore-certificate-errors`) with the Plasma session
environment.

## Root cause

`_cdp_launch` inherits the environment of the shell that invokes it. When that
shell is an OpenCode/tmux/agent shell, the inherited desktop identity is
wrong:

| Variable | Agent shell | Plasma session |
|---|---|---|
| `XDG_SESSION_TYPE` | `tty` | `x11` |
| `XDG_CURRENT_DESKTOP` | *(empty)* | `KDE` |
| `DESKTOP_SESSION` / `GDMSESSION` | *(empty)* | `plasma` |
| `XDG_DATA_DIRS` | GNOME-only | includes `/usr/share/plasma` |
| `XDG_CONFIG_DIRS` | *(empty)* | includes `/etc/xdg/xdg-plasma` |

Chromium/Vivaldi choose their native file-dialog backend from these values. A
browser launched with `XDG_SESSION_TYPE=tty` and no desktop identity requests a
chooser but does not get a working Plasma dialog. `DISPLAY`,
`XAUTHORITY`, and `DBUS_SESSION_BUS_ADDRESS` were present and correct, which is
why the browser window, pages, and CDP all worked — only the desktop
integration failed.

`setsid` itself was **not** the cause: the process is connected to
`@/tmp/.X11-unix/X0` and the user system bus, and the earlier VS Code fix
(`01c5ea0`) already established that `setsid+nohup` preserves the environment.
The problem was the **values** in the launching shell.

## Changes

`lib/bach/cdp.sh`:

- add `_cdp_import_desktop_env()`, called from `_cdp_launch` before the browser
  starts on Linux;
- read `systemctl --user show-environment` and restore:
  - `XDG_SESSION_TYPE` when the current value is `tty`/empty (keep an explicit
    `x11`/`wayland`);
  - `XDG_CURRENT_DESKTOP`, `DESKTOP_SESSION`, `GDMSESSION`,
    `KDE_FULL_SESSION`, `XDG_SESSION_DESKTOP` when empty;
  - always prefer the session's `XDG_DATA_DIRS` / `XDG_CONFIG_DIRS` (the
    agent-shell GNOME-only paths hide the Plasma dialog);
- keep the function Linux-only and `systemctl`-optional; macOS behavior is
  unchanged.

Installed with `make install PREFIX="$HOME/.local"` so
`~/.local/lib/bach/cdp.sh` has the same function.

## Verification

- Simulated an agent shell (`XDG_SESSION_TYPE=tty`, empty desktop identity,
  GNOME-only data dirs) and sourced the installed module; it recovered:
  `XDG_CURRENT_DESKTOP=KDE`, `XDG_SESSION_TYPE=x11`,
  `DESKTOP_SESSION=plasma`, `GDMSESSION=plasma`, `KDE_FULL_SESSION=true`,
  `XDG_SESSION_DESKTOP=plasma`, and the Plasma `XDG_DATA_DIRS` /
  `XDG_CONFIG_DIRS`.
- `shellcheck --severity=error lib/bach/cdp.sh` passed; `bash -n` passed;
  `bash test/test_reload.sh` passed.
- `git diff --check` passed.
- **Not yet verified:** the native dialog in a relaunched 9022 browser. The
  running process keeps its old environment; a relaunch from a shell after
  `eval "$(bach reload)"` is required.
- Xvfb trial: a throwaway Vivaldi on `:99` fired `Page.fileChooserOpened` with
  **and** without `--disable-gpu`, but never showed a dialog. That display has
  no Plasma/portal, so it was not a valid negative for the fix — it only
  confirmed the renderer side.

## Trials and observed failures

1. **Blamed `setsid` first.** A new session looked like the obvious culprit,
   but the process is attached to X0 and the user bus, and the VS Code work log
   already documented that `setsid+nohup` preserves the full environment. The
   real difference was the launching shell's `XDG_*` values.
2. **Blamed `--disable-gpu`.** Vivaldi on Xvfb with and without the flag both
   fired the chooser event and both failed to show a dialog. Rejected.
3. **Read `/proc/<pid>/environ`.** Chromium overwrites or hides its
   environment area; the file is 0 bytes/corrupted for both the normal and CDP
   Vivaldi. Do not use it to diagnose the browser env; inspect the systemd user
   session and the launcher shell instead.
4. **Ran a virtual-display test.** Xvfb has no Plasma/portal, so no dialog is
   expected. It was useful for the renderer-vs-desktop split, not for proving
   the fix.
5. **Nearly patched the web app again.** `Page.fileChooserOpened` proved the
   page was correct. The remaining failure was the browser launcher, not
   `FileInput`, `display:none`, Safari, or the app.

## Lessons learned

1. A GUI app launched from an agent shell needs more than `DISPLAY` and
   `DBUS_SESSION_BUS_ADDRESS`: the `XDG_*` desktop identity is part of the
   runtime. Recover it from `systemctl --user show-environment`.
2. `setsid`/`nohup` are not the problem when the inherited **values** are
   wrong. Check the launcher shell before changing the detach strategy.
3. Do not validate desktop dialogs on Xvfb; it has no portal. Use the real
   session for the final check.
4. Chromium's `/proc/<pid>/environ` is not a reliable diagnostic.
5. Source edits, `make install`, `bach reload`, and **process restart** are four
   separate steps. Installing a module cannot update an already-running
   browser.
6. A web page can correctly request a chooser (`Page.fileChooserOpened`) and
   still show nothing; always check the harness before changing app code.

## Follow-ups

1. Relaunch the 9022 browser from a bach-reloaded shell and confirm the native
   dialog appears; then record the result here.
2. Add a small `test/test_cdp_env.sh` with a fake `systemctl` to pin the env
   import, and add it to `make test`.
3. Mention the requirement in `docs/important/cdp-browser-desktop-environment.md`
   and the README's CDP section.
4. If a future browser still fails, check the `xdg-desktop-portal` units and
   backend (`plasma-xdg-desktop-portal-kde`), not just the env.

## See also

- [CDP browser desktop environment guide](../../../../important/cdp-browser-desktop-environment.md)
- [Installation, packaging, and reload](../../../../important/how-installation-packaging-and-reload-work.md)
- ALT bug record: `~/git/android-live-translator/docs/issues/bugs/2026/11/13/2026-11-13-drz-decode-button-no-file-picker.md`
- ALT parent plan: `~/git/android-live-translator/docs/plans/2026/11/13/2026-11-13-super-app-session-drz-conversation-and-uploads.md`
