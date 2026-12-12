#!/usr/bin/env bash
# sni-watchdog.sh  (1.2.0)
#
# Workaround for COSMIC: cosmic-applet-status-area (owner of the D-Bus name
# org.kde.StatusNotifierWatcher) sometimes stops answering after sleep/hibernate.
# Every Qt program with a tray icon (e.g. VLC) then waits ~25 s at startup.
#
# Strategy:
#   1. Every run: if more than one cosmic-panel is running, keep exactly one
#      (the one started by cosmic-session if present, else the newest) and stop
#      the others including their applet process trees.
#   2. If the watcher does not answer twice in a row: write diagnosis, stop the
#      panel + its applet tree + orphaned status-area applets, then wait up to
#      SESSION_WAIT seconds for cosmic-session to restart the panel (cosmic-session
#      >= 1.12.0 restarts it within 60 s). Only if none appears does the script
#      start one itself (systemd-run --scope, environment of the old panel).
#
# Note: cosmic-session < 1.12.0 (launch-pad before commit 3349902) doubles the
# restart delay after every panel exit and never resets the counter; after a
# long uptime the panel can stay away for an hour. --status reports when the
# running cosmic-session is older than the installed one.
#
# Modes:
#   --check     read-only: does the watcher answer?  (exit 0 OK / 1 no reply)
#   --status    read-only: panels, their parents, watcher owner
#   --diagnose  read-only: write diagnosis file
#   --dedupe    keep exactly one panel (only acts if >1 panel runs)
#   --recover   manual recovery (diagnose + restart)
#   --timer     mode for the systemd user timer
set -u

# Data directory (log, diagnoses, state):
#   SNI_WATCHDOG_DIR if set and absolute, else $XDG_STATE_HOME/sni-watchdog,
#   else ~/.local/state/sni-watchdog (XDG default; relative values are ignored).
if [[ "${SNI_WATCHDOG_DIR:-}" == /* ]]; then
    BASE="$SNI_WATCHDOG_DIR"
elif [[ "${XDG_STATE_HOME:-}" == /* ]]; then
    BASE="$XDG_STATE_HOME/sni-watchdog"
else
    BASE="$HOME/.local/state/sni-watchdog"
fi
LOGDIR="$BASE/logs"
DIAGDIR="$LOGDIR/diag"
STATEDIR="$BASE/state"
LOG="$LOGDIR/watchdog.log"
FAILS="$STATEDIR/failcount"
LASTREC="$STATEDIR/last_recover"
MIN_RECOVER_INTERVAL=600   # s: at most one automatic recovery per 10 min
SESSION_WAIT=65            # s: cosmic-session >= 1.12.0 restarts the panel within 60 s
VERIFY_WAIT=30             # s: wait for the watcher to answer afterwards
APPLET_RE='^(/usr/bin/)?cosmic-applet-status-area( |$)'

# One-time move of the old layout (before 1.3.0 the data lived in
# ~/scripts/sni-watchdog). Runs only when SNI_WATCHDOG_DIR is not set, moves
# every file with mv --backup=numbered (nothing is overwritten or deleted),
# reports every move and removes only folders that became empty.
migrate_old_layout() {
    local old="$HOME/scripts/sni-watchdog" f rel dest
    [ -n "${SNI_WATCHDOG_DIR:-}" ] && return 0
    [ -d "$old" ] || return 0
    [ "$old" = "$BASE" ] && return 0
    echo "sni-watchdog: moving the old data folder $old to $BASE" >&2
    while IFS= read -r -d '' f; do
        rel="${f#"$old"/}"
        case "$rel" in
            logs/*|state/*) dest="$BASE/$rel" ;;
            *)              dest="$BASE/migrated/$rel" ;;
        esac
        mkdir -p "$(dirname "$dest")"
        LC_ALL=C mv -v --backup=numbered -- "$f" "$dest" >&2
    done < <(find "$old" -type f -print0)
    find "$old" -depth -type d -empty -delete
    echo "sni-watchdog: old data folder moved; program files from it are kept in $BASE/migrated/" >&2
}

migrate_old_layout
mkdir -p "$DIAGDIR" "$STATEDIR"

log() {
    printf '%s %s\n' "$(date '+%F %T')" "$*" >>"$LOG"
    if [ "$(wc -l <"$LOG")" -gt 2000 ]; then
        tail -n 2000 "$LOG" >"$LOG.tmp" && mv "$LOG.tmp" "$LOG"
    fi
}

check() {
    busctl --user --timeout=3 call org.kde.StatusNotifierWatcher /StatusNotifierWatcher \
        org.freedesktop.DBus.Properties Get ss \
        org.kde.StatusNotifierWatcher IsStatusNotifierHostRegistered \
        >/dev/null 2>&1
}

watcher_owner() {
    busctl --user list --no-legend 2>/dev/null \
        | awk '$1=="org.kde.StatusNotifierWatcher"{print $2}'
}

session_pid() { pgrep -xo cosmic-session; }

ppid_of() { ps -o ppid= -p "$1" 2>/dev/null | tr -d ' '; }

# stop a panel and all its direct children (applets, buttons) without giving it
# a chance to respawn them: SIGSTOP panel -> SIGTERM children -> SIGKILL panel
stop_panel_tree() {
    local p="$1"
    kill -STOP "$p" 2>/dev/null || return 0
    pkill -P "$p" 2>/dev/null
    sleep 1
    pkill -KILL -P "$p" 2>/dev/null
    kill -KILL "$p" 2>/dev/null
}

status() {
    local s p
    s="$(session_pid)"
    echo "cosmic-session pid: ${s:-none}"
    if [ -n "$s" ] && readlink "/proc/$s/exe" 2>/dev/null | grep -q '(deleted)$'; then
        echo "! cosmic-session runs an outdated binary (updated since login): log out or reboot"
    fi
    for p in $(pgrep -x cosmic-panel); do
        echo "cosmic-panel pid=$p ppid=$(ppid_of "$p") children=$(pgrep -cP "$p")"
    done
    echo "status-area applets: $(pgrep -f "$APPLET_RE" | tr '\n' ' ')"
    echo "watcher owner: $(watcher_owner)"
    if check; then echo "watcher: answers"; else echo "watcher: NO REPLY"; fi
}

dedupe() {
    local -a panels=()
    mapfile -t panels < <(pgrep -x cosmic-panel)
    [ "${#panels[@]}" -le 1 ] && return 0

    local s keep="" p
    s="$(session_pid)"
    if [ -n "$s" ]; then
        for p in "${panels[@]}"; do
            [ "$(ppid_of "$p")" = "$s" ] && keep="$p"
        done
    fi
    [ -z "$keep" ] && keep="$(pgrep -xn cosmic-panel)"

    log "dedupe: ${#panels[@]} panels (${panels[*]}), keeping $keep"
    for p in "${panels[@]}"; do
        [ "$p" = "$keep" ] && continue
        stop_panel_tree "$p"
        log "dedupe: stopped panel $p and its children"
    done
    # orphaned status-area applets (parent is no longer a panel)
    for p in $(pgrep -f "$APPLET_RE"); do
        [ "$(ppid_of "$p")" = "$keep" ] && continue
        [ "$p" = "$(watcher_owner)" ] && continue   # keep a working watcher owner
        kill "$p" 2>/dev/null && log "dedupe: stopped orphaned status-area applet $p"
    done
}

diagnose() {
    local f
    f="$DIAGDIR/$(date '+%F_%H%M%S').txt"
    {
        echo "== $(date '+%F %T')  uptime: $(uptime -p)"
        status
        echo "== bus peers without reply (2 s timeout)"
        busctl --user list --no-legend --acquired | while read -r name pid comm _; do
            [ "$pid" = "-" ] && continue
            if busctl --user --timeout=2 call "$name" / \
                org.freedesktop.DBus.Introspectable Introspect </dev/null 2>&1 \
                | grep -q 'timed out'; then
                echo "NO REPLY: $name pid=$pid ($comm)"
            fi
        done
        echo "== cosmic-session restart delays (this boot, last 5)"
        { journalctl -b --no-pager; journalctl --user -b --no-pager; } 2>/dev/null \
            | grep -E 'before restarting process cosmic-(panel|notifications)' | tail -n 5
        echo "== journal (user, last 15 min)"
        journalctl --user --since "-15min" --no-pager 2>/dev/null \
            | grep -iE 'status-area|cosmic-panel|StatusNotifier' | tail -n 50
    } >"$f" 2>&1
    log "diagnosis written: $f"
}

recover() {
    local panel_bin pid old_owner new_owner i
    panel_bin="$(command -v cosmic-panel)" || { log "ERROR: cosmic-panel not found"; return 1; }

    dedupe
    pid="$(pgrep -xo cosmic-panel || true)"
    old_owner="$(watcher_owner)"

    # save the environment of the current panel for the fallback start
    local -a envv=() clean=()
    if [ -n "$pid" ] && [ -r "/proc/$pid/environ" ]; then
        mapfile -d '' -t envv <"/proc/$pid/environ"
        for v in "${envv[@]}"; do
            [[ $v == WAYLAND_SOCKET=* ]] || clean+=("$v")
        done
    fi

    log "recover: panel=${pid:-none} watcher owner=${old_owner:-none} session=$(session_pid)"
    [ -n "$pid" ] && stop_panel_tree "$pid"
    for i in $(pgrep -f "$APPLET_RE"); do kill "$i" 2>/dev/null; done

    # 1) wait for cosmic-session to restart the panel
    local started_by="cosmic-session"
    for i in $(seq 1 "$SESSION_WAIT"); do
        sleep 1
        pgrep -x cosmic-panel >/dev/null && break
    done
    # 2) fallback: start it ourselves (only if still none is running)
    if ! pgrep -x cosmic-panel >/dev/null; then
        started_by="watchdog"
        local unit
        unit="cosmic-panel-wd-$(date +%s)"
        if [ "${#clean[@]}" -gt 0 ]; then
            env -i "${clean[@]}" /usr/bin/systemd-run --user --scope --quiet --unit="$unit" \
                /usr/bin/setsid -f "$panel_bin" >/dev/null 2>&1
        else
            /usr/bin/systemd-run --user --scope --quiet --unit="$unit" \
                /usr/bin/setsid -f "$panel_bin" >/dev/null 2>&1
        fi
        log "recover: no panel from cosmic-session after ${SESSION_WAIT}s, started own ($unit)"
    else
        log "recover: panel restarted by cosmic-session after ${i}s"
    fi

    # 3) verify: one panel, watcher answers, owned by a NEW process
    for i in $(seq 1 "$VERIFY_WAIT"); do
        sleep 1
        dedupe
        new_owner="$(watcher_owner)"
        if [ "$(pgrep -cx cosmic-panel)" -eq 1 ] && [ -n "$new_owner" ] \
            && [ "$new_owner" != "$old_owner" ] && check; then
            log "recover: OK after ${i}s (panel=$(pgrep -xo cosmic-panel) by $started_by, watcher owner=$new_owner)"
            date +%s >"$LASTREC"
            return 0
        fi
    done
    log "recover: FAILED - panels: $(pgrep -cx cosmic-panel), watcher owner: ${new_owner:-none} (old: ${old_owner:-none})"
    date +%s >"$LASTREC"
    return 1
}

timer_run() {
    pgrep -x cosmic-comp >/dev/null || exit 0   # only inside a COSMIC session
    dedupe

    if check; then
        [ -s "$FAILS" ] && [ "$(cat "$FAILS")" != "0" ] && log "watcher answers again"
        echo 0 >"$FAILS"
        exit 0
    fi

    local n now last
    n=$(( $(cat "$FAILS" 2>/dev/null || echo 0) + 1 ))
    echo "$n" >"$FAILS"
    log "watcher not answering (consecutive failures: $n)"
    [ "$n" -lt 2 ] && exit 0

    now=$(date +%s)
    last=$(cat "$LASTREC" 2>/dev/null || echo 0)
    if [ $(( now - last )) -lt "$MIN_RECOVER_INTERVAL" ]; then
        log "recover skipped: last recovery $(( now - last ))s ago"
        exit 0
    fi
    diagnose
    recover
    echo 0 >"$FAILS"
}

case "${1:-}" in
    --check)
        if check; then echo "OK: StatusNotifierWatcher answers"; exit 0
        else echo "NO REPLY: StatusNotifierWatcher missing or hung"; exit 1; fi ;;
    --status)   status ;;
    --diagnose) diagnose; tail -n 1 "$LOG" ;;
    --dedupe)   dedupe; status ;;
    --recover)  diagnose; recover; rc=$?; tail -n 5 "$LOG"; exit $rc ;;
    --timer)    timer_run ;;
    *) echo "usage: $0 --check | --status | --diagnose | --dedupe | --recover | --timer"
       echo "data directory: $BASE"; exit 2 ;;
esac
