#!/usr/bin/env bash
# Background watcher: when you plug in or unplug an external monitor
# (display mode flips between "wide" and "laptop"), re-apply the layout
# presets you've used so far. AeroSpace has no monitor-change event, so this
# polls its monitor list every few seconds (cheap).
#
# usage: layout-watch.sh             run the watcher (started by AeroSpace)
#        layout-watch.sh --recover   restart AeroSpace and rebuild layouts now
#
# Hot-plugging is racy, and AeroSpace 0.22.x has an open bug where it keeps
# workspaces attached to a monitor that's gone (stale geometry after display
# changes; upstream PRs #2405/#2470/#2471). Symptoms: windows confined to a
# laptop-sized area, hidden windows stuck in a corner. Restarting AeroSpace
# fixes it, so the watcher does that automatically:
#   - a new mode must hold for ~12s before anything is re-applied
#   - if AeroSpace's monitor list and its workspace->monitor assignments
#     disagree (stale), it restarts AeroSpace, re-hides scratchpad apps,
#     and re-applies your layouts (at most 2 times per 10 minutes)
#
# Started from after-startup-command in aerospace.toml. Safe to start more
# than once: only one copy runs. Log: /tmp/aerospace-layout-watch.log

DIR="$(cd "$(dirname "$0")" && pwd)"
LOCK=/tmp/aerospace-layout-watch.lock
LOG=/tmp/aerospace-layout-watch.log
STABLE_POLLS=4          # polls (3s apart) the new mode must persist
MAX_RECOVERIES=2        # automatic AeroSpace restarts allowed...
RECOVERY_WINDOW=600     # ...per this many seconds
recoveries=""           # epoch seconds of recent automatic recoveries

log() { echo "$(date '+%F %T') $*" >> "$LOG"; }
mode() { "$DIR/layout.sh" --mode; }

# One-line picture of what AeroSpace currently believes.
snapshot() {
    local mons wss
    mons=$(aerospace list-monitors --format '%{monitor-name}' 2>/dev/null | paste -sd, -)
    wss=$(aerospace list-workspaces --all --format '%{workspace}@%{monitor-name}' 2>/dev/null | paste -sd, -)
    echo "monitors=[$mons] workspaces=[$wss]"
}

# True if every monitor that a workspace is attached to is a monitor that
# AeroSpace currently lists. False means its internal state is stale.
monitors_consistent() {
    local mons wsmons m
    mons=$(aerospace list-monitors --format '%{monitor-name}' 2>/dev/null) || return 1
    wsmons=$(aerospace list-workspaces --all --format '%{monitor-name}' 2>/dev/null | sort -u)
    while read -r m; do
        [ -z "$m" ] && continue
        printf '%s\n' "$mons" | grep -qxF "$m" || return 1
    done <<< "$wsmons"
    return 0
}

# Apps that live in the scratchpad ("bundle-id:App Name"). After a monitor
# change macOS can drag their parked (off-screen) windows onto the visible
# display, and a restart drops them on a normal workspace. So whenever the
# display mode changes, force them back into the scratchpad.
SCRATCHPAD_APPS=("com.apple.MobileSMS:Messages" "com.spotify.client:Spotify")

hide_scratchpad() {
    local entry bundle app id
    for entry in "${SCRATCHPAD_APPS[@]}"; do
        bundle="${entry%%:*}"; app="${entry#*:}"
        for id in $(aerospace list-windows --monitor all --app-bundle-id "$bundle" --format '%{window-id}' 2>/dev/null); do
            # Hop through workspace 3 first so AeroSpace re-parks the window
            # even if it already thinks it is in the scratchpad.
            aerospace move-node-to-workspace --window-id "$id" 3 >/dev/null 2>&1
            aerospace layout --window-id "$id" floating >/dev/null 2>&1
        done
        aerospace-scratchpad move "^${app}\$" >> "$LOG" 2>&1
    done
}

# Restart AeroSpace, put the scratchpad apps that were hidden back in the
# scratchpad, and re-apply the layout presets.
recover() {
    log "recovering: restarting AeroSpace ($(snapshot))"
    local i
    osascript -e 'quit app "AeroSpace"' >/dev/null 2>&1
    for i in $(seq 40); do pgrep -x AeroSpace >/dev/null || break; sleep 0.5; done
    open -a AeroSpace

    # Wait (up to ~30s) until it answers and its monitor state is coherent.
    for i in $(seq 60); do
        sleep 0.5
        [ "$(mode)" != unknown ] && monitors_consistent && break
    done
    sleep 3   # let it register the windows

    if ! monitors_consistent; then
        log "still inconsistent after restart: $(snapshot)"
        return 1
    fi

    hide_scratchpad
    "$DIR/layout.sh" --refresh >> "$LOG" 2>&1
    sleep 2; hide_scratchpad   # macOS can reposition windows a moment later
    log "recovery done: $(snapshot)"
}

# True if fewer than MAX_RECOVERIES automatic restarts happened recently.
can_recover() {
    local now t kept="" n=0
    now=$(date +%s)
    for t in $recoveries; do
        if [ $((now - t)) -lt "$RECOVERY_WINDOW" ]; then kept="$kept $t"; n=$((n + 1)); fi
    done
    recoveries="$kept"
    [ "$n" -lt "$MAX_RECOVERIES" ]
}

if [ "${1:-}" = "--recover" ]; then
    recover
    exit $?
fi

if ! mkdir "$LOCK" 2>/dev/null; then
    # Someone holds the lock: exit if that process is alive, else take over.
    kill -0 "$(cat "$LOCK/pid" 2>/dev/null)" 2>/dev/null && exit 0
    rm -rf "$LOCK"
    mkdir "$LOCK" || exit 1
fi
echo $$ > "$LOCK/pid"
trap 'rm -rf "$LOCK"' EXIT

last=$(mode)
log "watcher started (pid $$, mode=$last) $(snapshot)"
stable=0
stale_logged=0

while sleep 3; do
    cur=$(mode)
    if [ "$cur" = unknown ]; then stable=0; continue; fi   # AeroSpace restarting
    if [ "$last" = unknown ]; then last=$cur; continue; fi
    if [ "$cur" = "$last" ]; then stable=0; stale_logged=0; continue; fi

    # Mode differs from the last applied one: make sure it's not a blip.
    stable=$((stable + 1))
    [ "$stable" -eq 1 ] && log "saw mode=$cur (was $last); waiting for it to settle: $(snapshot)"
    [ "$stable" -lt "$STABLE_POLLS" ] && continue

    if ! monitors_consistent; then
        if can_recover; then
            log "AeroSpace monitor info is STALE: $(snapshot)"
            recoveries="$recoveries $(date +%s)"
            recover
            last=$(mode); [ "$last" = unknown ] && last=$cur
            stable=0; stale_logged=0
        else
            if [ "$stale_logged" -eq 0 ]; then
                log "STALE again but the restart limit is reached; restart AeroSpace by hand, then press ctrl-cmd-1 / ctrl-cmd-2: $(snapshot)"
                stale_logged=1
            fi
            stable=$((STABLE_POLLS - 1))   # keep re-checking each poll
        fi
        continue
    fi

    log "mode $last -> $cur; refreshing layouts: $(snapshot)"
    last=$cur
    stable=0
    "$DIR/layout.sh" --refresh >> "$LOG" 2>&1
    hide_scratchpad
    sleep 2; hide_scratchpad   # macOS can reposition windows a moment later
    log "refresh done: $(snapshot)"
done
