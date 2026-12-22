#!/usr/bin/env bash
# Background watcher: when you plug in or unplug an external monitor
# (display mode flips between "wide" and "laptop"), re-apply the layout
# presets you've used so far. AeroSpace has no monitor-change event, so this
# polls its monitor list every few seconds (cheap).
#
# Started from after-startup-command in aerospace.toml. Safe to start more
# than once: only one copy runs. Log: /tmp/aerospace-layout-watch.log

DIR="$(cd "$(dirname "$0")" && pwd)"
LOCK=/tmp/aerospace-layout-watch.lock
LOG=/tmp/aerospace-layout-watch.log

if ! mkdir "$LOCK" 2>/dev/null; then
    # Someone holds the lock: exit if that process is alive, else take over.
    kill -0 "$(cat "$LOCK/pid" 2>/dev/null)" 2>/dev/null && exit 0
    rm -rf "$LOCK"
    mkdir "$LOCK" || exit 1
fi
echo $$ > "$LOCK/pid"
trap 'rm -rf "$LOCK"' EXIT

log() { echo "$(date '+%F %T') $*" >> "$LOG"; }
mode() { "$DIR/layout.sh" --mode; }

last=$(mode)
log "watcher started (pid $$, mode=$last)"

while sleep 3; do
    cur=$(mode)
    [ "$cur" = unknown ] && continue        # AeroSpace restarting; ignore
    if [ "$last" = unknown ]; then last=$cur; continue; fi
    [ "$cur" = "$last" ] && continue

    sleep 4                                 # let macOS settle the displays
    cur=$(mode)
    [ "$cur" = unknown ] && continue
    if [ "$cur" != "$last" ]; then
        log "mode $last -> $cur; refreshing layouts"
        last=$cur
        "$DIR/layout.sh" --refresh >> "$LOG" 2>&1
    fi
done
