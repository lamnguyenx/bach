# CDP browser desktop environment (native file dialogs)

**Scope:** `vivaldi_cdp`, `vivaldi_snapshot_cdp`, and `chrome_cdp` on Linux.
**Last updated:** 2026-11-13

The CDP launchers inherit the environment of the shell that starts them. Agent
shells (OpenCode, tmux, cron, CI) often have a **non-graphical desktop
identity** even when they have `DISPLAY` and `DBUS_SESSION_BUS_ADDRESS`:

| Variable | Agent shell | Plasma session |
|---|---|---|
| `XDG_SESSION_TYPE` | `tty` | `x11` |
| `XDG_CURRENT_DESKTOP` | *(empty)* | `KDE` |
| `DESKTOP_SESSION` / `GDMSESSION` | *(empty)* | `plasma` |
| `XDG_DATA_DIRS` | GNOME-only | includes `/usr/share/plasma` |
| `XDG_CONFIG_DIRS` | *(empty)* | includes `/etc/xdg/xdg-plasma` |

Chromium picks its native file-dialog backend from those variables. A browser
launched with the agent-shell values still renders pages and exposes CDP, but
**upload/file dialogs never appear** — the renderer asks for a chooser
(`Page.fileChooserOpened` fires) and nothing reaches the desktop.

## What the launcher does now

`_cdp_launch` calls `_cdp_import_desktop_env` on Linux before starting the
browser. It reads `systemctl --user show-environment` and restores the desktop
identity:

- replaces `XDG_SESSION_TYPE=tty`/empty with the session's `x11`/`wayland`;
- fills `XDG_CURRENT_DESKTOP`, `DESKTOP_SESSION`, `GDMSESSION`,
  `KDE_FULL_SESSION`, `XDG_SESSION_DESKTOP` when empty;
- always prefers the session's `XDG_DATA_DIRS` / `XDG_CONFIG_DIRS`, because the
  agent-shell GNOME-only paths hide the Plasma dialog.

`DISPLAY`, `XAUTHORITY`, and `DBUS_SESSION_BUS_ADDRESS` were already inherited;
the import is a no-op when they are absent or when the shell already reports a
graphical session.

## Launch and apply

```bash
# in the shell that will launch the browser
eval "$(bach reload)"     # only needed after a bach update
vivaldi_cdp 9022
```

The source checkout and the installed files are separate:

```bash
cd ~/git/bach
make install PREFIX="$HOME/.local"
```

Installing does **not** update a running browser. Quit the CDP browser and
launch it again from a shell after the reload. Closing only the CDP instance:

```bash
PID=$(ss -ltnp | sed -n 's/.*:9022.*pid=\([0-9]*\).*/\1/p' | head -1)
[ -n "$PID" ] && kill "$PID"
```

## Diagnose a missing upload dialog

1. Confirm the page requests the chooser without opening a desktop dialog.
   Over CDP:

   ```js
   await send('Page.setInterceptFileChooserDialog', { enabled: true })
   // trusted mouse press/release on the file input
   // expect: Page.fileChooserOpened { mode: 'selectSingle' }
   ```

   If no event fires, the problem is in the page (or the click target).
2. Check the **launching shell**, not the page:

   ```bash
   for v in XDG_SESSION_TYPE XDG_CURRENT_DESKTOP DESKTOP_SESSION \
            GDMSESSION KDE_FULL_SESSION XDG_DATA_DIRS XDG_CONFIG_DIRS; do
       printf '%s=%s\n' "$v" "$(printenv "$v")"
   done
   ```

   `XDG_SESSION_TYPE=tty` or an empty `XDG_CURRENT_DESKTOP` is the signature.
3. Compare with the desktop session:

   ```bash
   systemctl --user show-environment | grep -E 'XDG_|DESKTOP|KDE'
   ```

4. Do **not** use `/proc/<pid>/environ` for Chromium: it is often empty or
   corrupted. Do not validate the dialog on Xvfb either — a virtual display has
   no desktop portal, so no dialog is expected even when the env is correct.

## Troubleshooting

- **No dialog after a relaunch:** check the portal units
  (`xdg-desktop-portal`, `plasma-xdg-desktop-portal-kde`,
  `xdg-desktop-portal-gtk`) and the user journal for segfaults/backend
  failures. The file-dialog backend can fail independently of the browser env.
- **`XDG_SESSION_TYPE` is still `tty`:** the shell was not reloaded, or a
  wrapper cleared the environment. Export the values manually or launch from a
  desktop terminal.
- **Dialog appears behind the window:** a known Vivaldi/Linux focus issue; use
  the app's drag & drop / paste fallback or a different browser.
- **Normal desktop Vivaldi works but the CDP one does not:** that is the
  expected signature of the environment mismatch described above.

## Related

- Work log: [2026-11-13 CDP desktop environment](../plans/2026/11/13/2026-11-13-cdp-desktop-environment.md)
- ALT bug record: `~/git/android-live-translator/docs/issues/bugs/2026/11/13/2026-11-13-drz-decode-button-no-file-picker.md`
