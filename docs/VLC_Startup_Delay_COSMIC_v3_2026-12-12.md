---
title: "25-Second VLC Startup Delay on Pop!_OS 24.04 / COSMIC"
subtitle: "Root cause, evidence, recovery lessons and the sni-watchdog workaround"
author: "peddanet — analysis session with Claude"
date: "2026-12-12 (v3)"
---

# Abstract

After several suspend/hibernate cycles, VLC (and any Qt program with a tray
icon) took about 25 s to open on the Framework 13 running Pop!_OS 24.04 with
COSMIC. Systematic A/B measurements and an `strace` capture showed that VLC's
Qt interface sends a D-Bus `Introspect` call to `org.kde.StatusNotifierWatcher`
and waits for the full D-Bus default timeout (25 s). The owner of that name,
`cosmic-applet-status-area`, was still running and still held the name, but
no longer answered. Restarting `cosmic-panel` (which spawns a fresh applet)
removes the delay immediately (24.9 s → 0.39 s). No upstream fix exists in
`pop-os/cosmic-applets` as of 2026-12-12, so a systemd user timer
(`sni-watchdog`, v4) now checks the watcher every minute and restarts the
panel when it hangs. A second finding explains why the panel sometimes stayed
away for a quarter of an hour or longer: `cosmic-session` restarts the panel
with an exponentially growing delay that, before version 1.12.0, had no upper
bound and was never reset (restart 19 after a 14-day uptime: 61 min). The
session also enlarged the hibernate swap from 20 GiB
to 36 GiB and masked Pop!_OS' zram service.

# 1 Symptom

| Observation | Value |
|---|---|
| Machine | Framework Laptop 13 (AMD), Pop!_OS 24.04, COSMIC |
| Program | VLC 3.0.20 (deb, `/usr/bin/vlc`) |
| Delay | ≈ 25 s until the main window appears, no media opened |
| Trigger | appears after several suspend/hibernate cycles; a reboot cures it |
| CPU time during the delay | 0.24 s user / 0.05 s sys → the process waits, it does not compute |

# 2 Architecture

| Component | Role |
|---|---|
| VLC Qt5 interface | registers a tray icon; Qt asks the StatusNotifierWatcher whether a tray host exists |
| D-Bus session bus | forwards method calls between programs of the user session |
| `cosmic-applet-status-area` | COSMIC tray applet; owns `org.kde.StatusNotifierWatcher` (and `com.system76.CosmicStatusNotifierWatcher`) and displays the icons |
| `cosmic-panel` | top bar / dock; spawns all applets as child processes |
| `cosmic-session` | session supervisor; restarts an exited `cosmic-panel` with exponential backoff (see §6.1) |
| `sni-watchdog` (new) | systemd user timer + oneshot service; checks the watcher and repairs it |

The freedesktop specification describes the watcher as one service on the
session bus that tracks tray items and the hosts that display them. KDE and
Qt use the name `org.kde.StatusNotifierWatcher`, which COSMIC provides.

![Sequence: hung watcher and workaround](seq.png)

# 3 Analysis method and evidence

All commands ran as the normal user: VLC, the session bus and the panel all
belong to the user session; root would talk to a different bus.

## 3.1 Hypotheses

| # | Hypothesis | Test | Result |
|---|---|---|---|
| H1 | hung VLC instance holds the MPRIS name; new VLC waits for one-instance hand-off | `ps -C vlc`, `busctl --user list` | **falsified** — no VLC process, no VLC bus name |
| H2a | `xdg-desktop-portal` hangs | `busctl … Settings ReadAll` | **falsified** — reply in 0.019 s |
| H3 | memory pressure / swap after hibernate | CPU time vs. wall time | **falsified** — 0.3 s CPU in 25 s |
| H5 | Qt interface waits for an unanswered D-Bus call | A/B test + `strace` | **confirmed** |

## 3.2 A/B test: which layer is slow?

~~~bash
time vlc -I dummy --no-dbus vlc://quit
time vlc -I dummy vlc://quit
time vlc --started-from-file vlc://quit
~~~

| Variant | Meaning | Time |
|---|---|---|
| `-I dummy --no-dbus` | no GUI, no D-Bus | 0.032 s |
| `-I dummy` | no GUI, D-Bus active | 0.024 s |
| default (Qt GUI) | full start | **24.913 s** |

`vlc://quit` is an internal pseudo-item that makes VLC exit immediately, so
only the start-up is measured.

## 3.3 strace: where does it wait?

~~~bash
strace -f -tt -s 256 \
  -e trace=connect,sendmsg,recvmsg,poll,ppoll \
  -o /tmp/vlc.strace vlc vlc://quit
~~~

~~~bash
awk '{split($2,t,":"); s=t[1]*3600+t[2]*60+t[3];
  if(p && s-p>2){print "=== gap " s-p " s, line " NR;
  for(i=NR-8;i<NR;i++) if(i>0) print buf[i%8]; print $0}
  buf[NR%8]=$0; p=s}' /tmp/vlc.strace
~~~

Decisive lines (shortened):

~~~text
02:06:45.497127 sendmsg(18, ... "/StatusNotifierWatcher"
                 "org.kde.StatusNotifierWatcher"
                 "org.freedesktop.DBus.Introspectable" "Introspect" ...)
02:06:45.497160 poll([{fd=17,...},{fd=18,...}], 2, 24980) = 0 (Timeout)
02:07:10.482088 poll(...)   <- 24.98 s later
~~~

## 3.4 Cross-check without VLC

~~~bash
time busctl --user --timeout=30 call \
  org.kde.StatusNotifierWatcher /StatusNotifierWatcher \
  org.freedesktop.DBus.Properties Get ss \
  org.kde.StatusNotifierWatcher IsStatusNotifierHostRegistered
~~~

Result before the fix: `Call failed: Connection timed out` after 30 s, owner
`cosmic-applet-status-area` (PID 4102079). After restarting the panel:
`v b true` in 3–4 ms, and `time vlc vlc://quit` = 0.39 s.

`busctl`'s own default for `call` is 25 s, which matches the libdbus default
that VLC hit.

# 4 Root cause

`cosmic-applet-status-area` keeps running and keeps owning
`org.kde.StatusNotifierWatcher` after suspend/hibernate, but its event loop no
longer answers D-Bus calls. Every Qt program that checks the tray at startup
blocks for the 25 s default timeout.

The same symptom is reported upstream as pop-os/cosmic-applets issue #1317
(watcher does not answer, Qt start-up delayed by about 25 s); that report names
no trigger. On this machine the trigger is suspend/hibernate, and the bug is
still present in COSMIC 1.12.0.

A related, unmerged upstream change (PR #1428, May 2026) addresses a stall
where one hung tray item blocks the applet at startup. As of 2026-12-12 the
main branch still chains the seed stream before the live streams
(`items_stream.chain(...)` in `status_notifier_watcher/client.rs`). Whether
PR #1428 would fix this exact case is not proven.

A scan of all bus peers during the incident additionally found
`com.system76.CosmicOsd` (`cosmic-osd`, running since boot) not answering —
a separate, unexplained finding.

# 5 Workaround: sni-watchdog 1.2.0

## 5.1 Behaviour

1. Every minute (systemd user timer): if more than one `cosmic-panel` runs,
   keep the one started by `cosmic-session` (otherwise the newest) and stop the
   others together with their applet processes.
2. Check the watcher with a 3 s timeout.
3. After **two consecutive** failures (at most one repair per 10 min):
   write a diagnosis file, freeze the panel (`SIGSTOP`), stop its child
   processes, kill the panel, stop orphaned status-area applets.
4. Wait up to 65 s for `cosmic-session` to restart the panel (1.12.0 does so
   within 60 s). Only if none appears does the watchdog start it itself in a
   transient scope unit with the old panel's environment (minus
   `WAYLAND_SOCKET`).
5. Success only if exactly one panel runs and a **new** process owns the
   watcher and answers.

Monotonic systemd timers pause during suspend; after resume the next check
runs within about one minute.

## 5.2 Files

| Path | Content |
|---|---|
| `~/.local/bin/sni-watchdog` | the script (repository file `sni-watchdog.sh`) |
| `~/.config/systemd/user/sni-watchdog.service` | oneshot unit, `TimeoutStartSec=180` |
| `~/.config/systemd/user/sni-watchdog.timer` | `OnBootSec=2min`, `OnUnitActiveSec=1min` |
| `<data>/logs/watchdog.log` | event log (last 2000 lines) |
| `<data>/logs/diag/` | diagnosis per repair |
| `<data>/state/` | failure counter, last repair time |

`<data>` is `$SNI_WATCHDOG_DIR` if set (absolute), else
`$XDG_STATE_HOME/sni-watchdog`, else `~/.local/state/sni-watchdog`.

## 5.3 Installation (normal user, no sudo)

~~~bash
mkdir -p ~/.local/bin ~/.config/systemd/user && \
install -m 755 sni-watchdog.sh ~/.local/bin/sni-watchdog && \
install -m 644 systemd/sni-watchdog.service systemd/sni-watchdog.timer \
  ~/.config/systemd/user/ && \
systemctl --user daemon-reload && \
systemctl --user enable --now sni-watchdog.timer
~~~

`install -m` copies and sets the permissions in one step. `enable` makes the
timer start after every login.

Keeping the data in another directory (drop-in):

~~~bash
mkdir -p ~/.config/systemd/user/sni-watchdog.service.d && \
printf '[Service]\nEnvironment=SNI_WATCHDOG_DIR=%%h/sni-watchdog-data\n' \
  > ~/.config/systemd/user/sni-watchdog.service.d/override.conf && \
systemctl --user daemon-reload
~~~

## 5.4 Operation

~~~bash
sni-watchdog --status
sni-watchdog --check
systemctl --user list-timers sni-watchdog.timer
tail -n 20 ~/.local/state/sni-watchdog/logs/watchdog.log
ls ~/.local/state/sni-watchdog/logs/diag/
~~~

Manual repair (panel disappears for a few seconds — do not start a panel by
hand meanwhile):

~~~bash
sni-watchdog --recover
~~~

## 5.5 Removal (once upstream is fixed)

~~~bash
systemctl --user disable --now sni-watchdog.timer
~~~

# 6 Lessons learned during recovery

| Finding | Consequence |
|---|---|
| `pkill -x cosmic-applet-status-area` matches nothing: process names (`comm`) are cut to 15 characters (`cosmic-applet-s`) | match long names with `pgrep -f` on the full command line |
| killing the hung applet alone: the panel respawns an applet, but it did **not** take over the watcher name | restart the whole panel instead |
| applets survive the death of their panel (orphans) | freeze the panel, stop its children, then kill it |
| the panel did not come back for minutes after it was killed | not a missing restart but the unbounded backoff of the old `cosmic-session` (§6.1); the watchdog waits 65 s, then starts the panel itself |
| starting a panel by hand while another runs → duplicate bars, every tray icon twice/three times | the watchdog removes duplicates on every run |
| a "success" check against the old applet is a false positive | success requires a new watcher owner |

## 6.1 Why the panel stayed away for minutes: restart backoff

`cosmic-session` starts the panel through the process manager `launch-pad` with
unlimited restarts and `RestartMode::ExponentialBackoff(10 ms)`. Before every
restart `launch-pad` sleeps 2^n × a random value between 0 and 10 ms, where n is
the number of earlier restarts. Exiting by a signal counts as a failure and
triggers a restart.

`launch-pad` commit `3349902` (2026-11-10, "reset restart count after uptime and
cap backoff") caps the delay at 60 s and resets the counter after 60 s of
uptime. `cosmic-session` uses it from commit `8a60899` (Epoch 1.12.0) on;
before, it pinned `5b516ee` (no cap, no reset).

On this machine `cosmic-session` had been running since 2026-11-27 (14 days)
with the 1.11.0 binary; the 1.12.0 package was installed during the session, so
`/proc/<pid>/exe` showed `/usr/bin/cosmic-session (deleted)`. The journal shows
the doubling:

| Restart n | Delay | Time |
|---|---|---|
| 5–9 | 0.3–1 s | 30 Nov – 2 Dec |
| 10–13 | 8–41 s | 2 Dec – 9 Dec |
| 14–16 | 2.5–4.4 min | 9 Dec – 11 Dec |
| 17 | 15.3 min | 12 Dec 02:19:31 → panel back 02:34:49 |
| 18 | 35 min | 12 Dec 02:46:57 |
| 19 | 61 min | 12 Dec 15:11:46 |

Restarts 5–16 were not caused by the analysis: the panel exited about a dozen
times on its own within 14 days. Remedy: log out or reboot so that the 1.12.0
session runs.

~~~bash
readlink "/proc/$(pgrep -xo cosmic-session)/exe"
~~~

~~~bash
journalctl -b --no-pager | grep -E 'before restarting process cosmic-panel' | tail -n 5
~~~

Emergency start if no bar is visible at all (normal user):

~~~bash
cosmic-panel & disown
~~~

# 7 Related changes in this session

## 7.1 Hibernate swap 20 GiB → 36 GiB (online, LVM)

`resume=` and `RESUME=` reference the swap by UUID, so the UUID was kept.
`sudo` is required because only root may change block devices and LVM metadata.

~~~bash
SWAP_UUID=$(sudo blkid -s UUID -o value /dev/popvg/swap)
sudo swapoff /dev/popvg/swap
sudo lvextend -L 36G /dev/popvg/swap
sudo mkswap -U "$SWAP_UUID" /dev/popvg/swap
sudo swapon /dev/popvg/swap
swapon --show
~~~

Result: `/dev/dm-2 36G`, UUID `a91b076b-c368-4fbd-b900-dbf5297ea7fe`
unchanged. `free -h` showed 51 GiB because it adds the 16 GiB zram device.

## 7.2 zram

zram was active although `dev-zram0.swap` had been masked: it is enabled by
`pop-default-settings-zram.service` (package `pop-default-settings-zram`).

~~~bash
sudo systemctl mask pop-default-settings-zram.service
~~~

Effective from the next boot; afterwards `swapon --show` lists only
`/dev/dm-2`.

# 8 Open points

| Item | Next step |
|---|---|
| actual trigger of the hang | read `logs/diag/` after the next automatic repair |
| `cosmic-osd` not answering | observe; not touched by the watchdog |
| zram mask | verify with `swapon --show` after reboot |
| panel exits on its own (12 times in 14 days) | check the journal for the exit reason after the reboot |
| upstream report | comment with the data of this analysis on issue #1317 (`docs/upstream-comment_issue-1317_2026-12-12.md`) |

# Glossary

| Term | Explanation | Further reading |
|---|---|---|
| D-Bus | message bus for communication between programs of a session | <https://wiki.freedesktop.org/Software/dbus/> |
| Session bus | the per-login D-Bus instance; `busctl --user` talks to it | <https://www.freedesktop.org/software/systemd/man/latest/busctl.html> |
| Bus name | well-known name a process claims on the bus (e.g. `org.kde.StatusNotifierWatcher`) | <https://dbus.freedesktop.org/doc/dbus-specification.html> |
| Introspect | standard D-Bus method that returns an object's interfaces | <https://dbus.freedesktop.org/doc/dbus-specification.html> |
| StatusNotifierItem (SNI) | tray icon of a program, published over D-Bus | <https://wiki.freedesktop.org/Specifications/StatusNotifierItem/> |
| StatusNotifierWatcher | central registry of tray items and hosts | <https://wiki.freedesktop.org/Specifications/StatusNotifierItem/StatusNotifierWatcher/> |
| MPRIS | D-Bus interface for media-player remote control | <https://specifications.freedesktop.org/mpris-spec/latest/> |
| xdg-desktop-portal | D-Bus service for desktop settings and dialogs | <https://flatpak.github.io/xdg-desktop-portal/docs/> |
| strace | traces system calls of a process | <https://man7.org/linux/man-pages/man1/strace.1.html> |
| poll() | system call that waits for file-descriptor events with a timeout | <https://man7.org/linux/man-pages/man2/poll.2.html> |
| comm (process name) | short process name, max. 15 visible characters | <https://man7.org/linux/man-pages/man5/proc_pid_comm.5.html> |
| SIGSTOP / SIGKILL | signals that freeze / unconditionally terminate a process | <https://man7.org/linux/man-pages/man7/signal.7.html> |
| Orphan process | child whose parent died; re-parented to a subreaper | <https://man7.org/linux/man-pages/man2/prctl.2.html> |
| systemd user timer | timer unit of the per-user service manager | <https://www.freedesktop.org/software/systemd/man/latest/systemd.timer.html> |
| Scope unit | transient unit grouping externally started processes | <https://www.freedesktop.org/software/systemd/man/latest/systemd-run.html> |
| LVM | Linux logical volume manager | <https://man7.org/linux/man-pages/man8/lvextend.8.html> |
| zram | compressed swap device in RAM | <https://docs.kernel.org/admin-guide/blockdev/zram.html> |
| Hibernate / resume | suspend-to-disk; the kernel finds the image via `resume=` | <https://docs.kernel.org/power/swsusp.html> |
| Watchdog | program that checks a service and repairs it | — |
| Exponential backoff | waiting time that doubles after every failed attempt | <https://en.wikipedia.org/wiki/Exponential_backoff> |

# Sources

All links, including those in the glossary, checked on 2026-12-12; none was dead.

1. VLC Launchpad bug #2007042 — "VLC UI Takes Long Time to Load" (25 s
   without media): <https://bugs.launchpad.net/bugs/2007042>
2. VideoLAN forum — "VLC takes forever to start (very slow)":
   <https://forum.videolan.org/viewtopic.php?p=336443>
3. vlc-commits — "dbus: start interface before hand-off" (one-instance
   logic): <https://mailman.videolan.org/pipermail/vlc-commits/2017-June/041771.html>
4. freedesktop — StatusNotifierWatcher specification:
   <https://wiki.freedesktop.org/Specifications/StatusNotifierItem/StatusNotifierWatcher/>
5. pop-os/cosmic-applets issue #1317 — status-area watcher does not
   answer, Qt start-up delayed by about 25 s:
   <https://github.com/pop-os/cosmic-applets/issues/1317>
6. pop-os/cosmic-applets PR #1428 — "fix(status-area): don't let one hung
   SNI item stall the whole tray at startup" (not merged as of 2026-12-12):
   <https://github.com/pop-os/cosmic-applets/pull/1428>
7. busctl(1) — `--timeout`, default 25 s:
   <https://www.freedesktop.org/software/systemd/man/latest/busctl.html>
8. systemd.timer(5) — `OnUnitActiveSec`, monotonic timers and suspend:
   <https://www.freedesktop.org/software/systemd/man/latest/systemd.timer.html>
9. systemd-run(1) — `--scope`:
   <https://www.freedesktop.org/software/systemd/man/latest/systemd-run.html>
10. strace(1): <https://man7.org/linux/man-pages/man1/strace.1.html>
11. proc_pid_comm(5) — 15-character process name limit:
    <https://man7.org/linux/man-pages/man5/proc_pid_comm.5.html>
12. pop-os/cosmic-session `src/main.rs` — restart mode of the process manager:
    <https://github.com/pop-os/cosmic-session/blob/master/src/main.rs>
13. pop-os/launch-pad commit 3349902 — reset restart count after uptime and
    cap backoff: <https://github.com/pop-os/launch-pad/commit/3349902d55c7c51688e7641ab0102b641f118350>
