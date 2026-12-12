Same issue here, still present on COSMIC 1.12.0 (Pop!_OS 24.04, Framework 13 AMD):

- cosmic-applets `1.12.0~1796693201~24.04~9a2e0f5`
- cosmic-panel `1.12.0~1796686839~24.04~5e11c96`
- cosmic-session `1.12.0~1796620792~24.04~3b7be8f`

**Trigger on my machine:** it appears after several suspend/hibernate cycles; after a reboot it is gone until the next few resumes.

**Evidence:**

```
$ time busctl --user --timeout=30 call org.kde.StatusNotifierWatcher /StatusNotifierWatcher \
    org.freedesktop.DBus.Properties Get ss org.kde.StatusNotifierWatcher IsStatusNotifierHostRegistered
Call failed: Connection timed out
real    0m30.034s
```

VLC (Qt GUI) start: 24.9 s; with `-I dummy` (no GUI, D-Bus on): 0.02 s. strace shows `Introspect` on `/StatusNotifierWatcher` followed by `poll(..., 24980) = 0 (Timeout)`.

**What restores it:** restarting `cosmic-panel` (fresh status-area applet). Afterwards the same call answers `v b true` in 3–4 ms and VLC starts in 0.39 s.

**Additional observations:**

1. Killing only the hung `cosmic-applet-status-area`: the panel respawned an applet, but it did **not** acquire `org.kde.StatusNotifierWatcher` (name stayed unowned). Only a full panel restart helped.
2. Applets survive the termination of their parent `cosmic-panel` (re-parented orphans); an orphan can keep owning the watcher name.
3. The panel sometimes stayed away for 15–60 min after it exited. Cause: `cosmic-session` before 1.12.0 restarts it with unbounded exponential backoff (launch-pad before `3349902`, counter never reset). Journal of a 14-day session: restart 17 → 917 s, 18 → 2097 s, 19 → 3670 s. Restarts 5–16 were the panel exiting **on its own** about a dozen times in those 14 days. Fixed in cosmic-session 1.12.0 (cap 60 s), but a running session keeps the old binary (`/proc/<pid>/exe` → `(deleted)`) until logout.
4. At the time of the incident `com.system76.CosmicOsd` (`cosmic-osd`) also did not answer `Introspect` within 2 s.

Possibly related: PR #1428 (hung SNI item stalls the tray); as of 2026-12-12 its change is not in the main branch (`items_stream.chain(...)` still in `status_notifier_watcher/client.rs`).

**Workaround** until a fix lands: https://github.com/peddanet/sni-watchdog — a systemd user timer checks the watcher every minute (`busctl --timeout=3`) and restarts `cosmic-panel` with its applet tree after two failed checks (waits up to 65 s for cosmic-session first). It removes duplicate panels and writes a diagnosis file (unanswering bus peers, processes, journal) before each repair, in case that helps find the trigger.

_Analysis done with the help of an AI assistant; all measurements are from my machine._
