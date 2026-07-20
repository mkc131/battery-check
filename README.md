# battery-check

A more assertive battery monitor for GNOME on Linux. When your battery hits a
critical level, it puts up a persistent notification, watches for you to plug
in, and automatically suspends the machine if you don't — instead of letting
you find out the hard way with a hard shutdown.

Built and tested on Fedora GNOME. Should work on any distro with `upower`,
`gdbus`/`notify-send`, and a systemd user session.

## What it does

- **Low-battery warning** (default 30%): a single, non-repeating notification
  reminding you to plug in.
- **Critical-battery alert** (default 26%): a persistent notification, and the
  script actively watches for a charger for ~100 seconds.
  - If you plug in: the alert closes and a "Power Restored" notification
    confirms it, then disappears on its own after a few seconds.
  - If you don't: the alert closes, a "Going to Sleep — go find your charger"
    notification fires, and the machine suspends via `systemctl suspend`.
- Keeps monitoring indefinitely — including after a suspend/resume cycle — via
  a background loop, not a one-shot script.
- Ships as a systemd user service (auto-restart on crash, standard
  `systemctl`/`journalctl` tooling) and an optional GNOME Shell extension that
  lets you start/stop it by flipping a switch in the Extensions app.

## Why this exists

GNOME's built-in low-battery notifications are easy to miss, and there's no
built-in "actively wait for the charger, then suspend if it doesn't show up"
behavior. This script is a small daemon that fills that gap.

## Repo layout

```
battery-check.sh                                  # the monitor script itself
systemd/battery-check.service                      # systemd user unit
gnome-extension/battery-toggle@mohito.local/        # optional on/off toggle extension
```

## Install

### 1. The script

```bash
cp battery-check.sh ~/.battery-check.sh
chmod +x ~/.battery-check.sh
```

Open `~/.battery-check.sh` and adjust the thresholds near the top to taste:

```bash
WARNING_LEVEL=30
CRITICAL_LEVEL=26
```

### 2. The systemd service

```bash
mkdir -p ~/.config/systemd/user
cp systemd/battery-check.service ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now battery-check.service
```

Check it's running:

```bash
systemctl --user status battery-check.service
```

Optional — let it run even when you're not actively logged in graphically:

```bash
loginctl enable-linger $USER
```

### 3. The GNOME extension (optional)

Lets you start/stop the systemd service by toggling the extension on/off in
GNOME's Extensions app — no terminal needed day-to-day. It has **no panel
icon**; flipping the extension's own on/off switch *is* the control.

```bash
mkdir -p ~/.local/share/gnome-shell/extensions
cp -r "gnome-extension/battery-toggle@mohito.local" ~/.local/share/gnome-shell/extensions/
```

Reload GNOME Shell so it picks up the new extension:

- **X11**: press `Alt+F2`, type `r`, press Enter
- **Wayland**: log out and back in (no in-session reload)

Then:

```bash
gnome-extensions enable battery-toggle@mohito.local
```

You should see **"Battery Check Toggle"** appear in the Extensions app with a
normal on/off switch.

> **Note:** if you've already run `systemctl --user enable` on the service, it
> will still auto-start on every login regardless of the extension's state —
> the extension only controls whether it's *currently* running, not whether
> it's enabled for future logins. If you want the extension toggle to be your
> only source of truth, run `systemctl --user disable battery-check.service`
> once so it only starts when you flip the switch.

## Debugging

Debug logging is off by default. Turn it on for a single run:

```bash
BATTERY_DEBUG=1 ~/.battery-check.sh
```

or for the systemd-managed instance:

```bash
systemctl --user set-environment BATTERY_DEBUG=1
systemctl --user restart battery-check.service
```

Logs go to `/tmp/battery-debug.log` and self-rotate once they pass ~1MB.

Live systemd logs:

```bash
journalctl --user -u battery-check.service -f
```

## Known quirks (learned the hard way)

- **GNOME suppresses banners fired too soon after closing a critical one.**
  If you close a critical-urgency notification and immediately fire a new
  one, GNOME Shell sometimes silently drops the banner (it still shows up in
  notification history, just not as a popup) because it's still mid-animation
  from the previous close. A short `sleep` between closing the old one and
  firing the new one fixes it.
- **`notify-send -t` (timeout) is ignored for critical-urgency
  notifications.** GNOME deliberately keeps critical alerts on screen until
  dismissed. If you want a critical-urgency notification that also
  auto-dismisses, you have to track its notification ID and call
  `CloseNotification` on it manually after a delay — `notify-send` alone
  can't do this.
- **Don't parse notification IDs out of `gdbus` output with a naive
  regex.** `gdbus call ... Notify ...` returns something like `(uint32 44,)`.
  A regex like `grep -oE '[0-9]+' | head -n1` will match the `32` inside the
  literal word `uint32` before it reaches the real ID. Anchor the match to
  `uint32 ([0-9]+)` specifically (e.g. via `sed`).
- **Percentages from `upower` can include decimals** (e.g. `45.0000%`), which
  breaks bash's integer comparisons (`-le`, `-gt`). Strip to an integer with
  `cut -d. -f1` after removing the `%` sign.
- **Ctrl+Z suspends a process, it doesn't kill it.** If you're testing this
  script manually and hit Ctrl+Z instead of Ctrl+C, the process (and its
  lockfile) stays alive in the background, and subsequent runs will silently
  refuse to start because the lockfile check thinks it's still running.

## Caveats

- Built and tested against one machine's `upower` output format and one
  GNOME version. Battery state strings (`discharging`, `pending-charge`,
  etc.) can vary slightly across hardware/drivers — if the script doesn't
  seem to detect state changes correctly, run it with `BATTERY_DEBUG=1` and
  check what `upower -i <device>` actually reports on your system.
- The GNOME extension is intentionally minimal — using an extension's
  enable/disable lifecycle as a start/stop proxy for a systemd service is a
  bit unconventional. It has no UI beyond the Extensions app toggle itself,
  by design.

## License

MIT
