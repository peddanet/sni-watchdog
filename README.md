# sni-watchdog

Workaround for a COSMIC desktop bug (Pop!_OS 24.04, COSMIC 1.12.0):
`cosmic-applet-status-area` sometimes keeps owning the D-Bus name
`org.kde.StatusNotifierWatcher` but stops answering - on the author's machine
after several suspend/hibernate cycles. Every Qt program with a tray icon (for
example VLC) then waits for the D-Bus default timeout of 25 s before its window
appears.

Upstream report: [pop-os/cosmic-applets#1317](https://github.com/pop-os/cosmic-applets/issues/1317).
This is a stop-gap until that is fixed.

> **Warning:** when the watcher hangs, this tool **stops and restarts
> `cosmic-panel`** (top bar and dock disappear for a few seconds). It only
> makes sense on COSMIC. Read the script before you install it.

## How it works

A systemd user timer runs `sni-watchdog --timer` every minute:

1. If more than one `cosmic-panel` runs, keep one (the one started by
   `cosmic-session`, otherwise the newest) and stop the others together with
   their applet processes.
2. Ask the watcher `IsStatusNotifierHostRegistered` with a 3 s timeout.
3. After **two failed checks in a row** (at most one repair per 10 min): write a
   diagnosis file, freeze the panel, stop its applets, kill the panel and wait up
   to 65 s for `cosmic-session` to restart it (1.12.0 does so within 60 s). Only
   if no panel appears, start one in a transient systemd scope with the old
   panel's environment.
4. Success only if exactly one panel runs and a **new** process owns the
   watcher and answers.

Monotonic systemd timers pause during suspend, so after resume the next check
runs within about one minute.

## Panel gone for minutes? Check cosmic-session first

`cosmic-session` restarts an exited panel with an exponentially growing delay.
Before cosmic-session 1.12.0 (launch-pad before commit `3349902`) that delay had
no upper bound and the counter never reset, so after a long uptime with a few
panel exits the panel stays away for up to an hour (measured: 15 min at restart
17, 35 min at restart 18, 61 min at restart 19 in a 14-day session). The fix is
in cosmic-session 1.12.0, but a running session keeps the old binary until you
log out:

~~~bash
readlink "/proc/$(pgrep -xo cosmic-session)/exe"
journalctl -b --no-pager | grep -E 'before restarting process cosmic-panel' | tail -n 5
~~~

`/usr/bin/cosmic-session (deleted)` means the session runs an outdated binary:
log out or reboot. `sni-watchdog --status` reports the same.

## Check whether you are affected

~~~bash
time busctl --user --timeout=30 call \
  org.kde.StatusNotifierWatcher /StatusNotifierWatcher \
  org.freedesktop.DBus.Properties Get ss \
  org.kde.StatusNotifierWatcher IsStatusNotifierHostRegistered
~~~

Healthy: `v b true` within milliseconds. Affected: `Connection timed out`.

## Install (normal user, no sudo)

From a clone of this repository:

~~~bash
mkdir -p ~/.local/bin ~/.config/systemd/user && \
install -m 755 sni-watchdog.sh ~/.local/bin/sni-watchdog && \
install -m 644 systemd/sni-watchdog.service systemd/sni-watchdog.timer ~/.config/systemd/user/ && \
systemctl --user daemon-reload && \
systemctl --user enable --now sni-watchdog.timer && \
systemctl --user list-timers sni-watchdog.timer
~~~

No root rights are needed: the panel, the session bus and the user units all
belong to your login session.

## Use

| Command | What it does |
|---|---|
| `sni-watchdog --check` | read-only: does the watcher answer? (exit 0/1) |
| `sni-watchdog --status` | read-only: panels, their parents, watcher owner |
| `sni-watchdog --diagnose` | read-only: write a diagnosis file |
| `sni-watchdog --dedupe` | keep exactly one panel (acts only if more than one runs) |
| `sni-watchdog --recover` | manual repair (panel gone for a few seconds) |

Do not start `cosmic-panel` by hand while a repair runs; the next run would
remove the duplicate anyway.

## Files

| Path | Content |
|---|---|
| `~/.local/state/sni-watchdog/logs/watchdog.log` | event log (last 2000 lines) |
| `~/.local/state/sni-watchdog/logs/diag/` | one diagnosis file per repair |
| `~/.local/state/sni-watchdog/state/` | failure counter, time of the last repair |

`$XDG_STATE_HOME` is honoured. To keep the data elsewhere, set an absolute
`SNI_WATCHDOG_DIR` in a drop-in:

~~~bash
mkdir -p ~/.config/systemd/user/sni-watchdog.service.d && \
printf '[Service]\nEnvironment=SNI_WATCHDOG_DIR=%%h/sni-watchdog-data\n' \
  > ~/.config/systemd/user/sni-watchdog.service.d/override.conf && \
systemctl --user daemon-reload
~~~

## Remove

~~~bash
systemctl --user disable --now sni-watchdog.timer && \
rm ~/.config/systemd/user/sni-watchdog.service ~/.config/systemd/user/sni-watchdog.timer ~/.local/bin/sni-watchdog && \
systemctl --user daemon-reload
~~~

The data directory is left in place; delete it yourself if you no longer need it.

## Documentation

- [docs/VLC_Startup_Delay_COSMIC_v2_2026-12-12.md](docs/VLC_Startup_Delay_COSMIC_v2_2026-12-12.md)
  (PDF next to it): analysis, evidence, sequence diagram, lessons learned.
- [docs/upstream-comment_issue-1317_2026-12-12.md](docs/upstream-comment_issue-1317_2026-12-12.md):
  the data posted to the upstream issue.

## Development

`tools/check.sh` runs shellcheck over all shell files.

## License

MIT, see [LICENSE](LICENSE).
