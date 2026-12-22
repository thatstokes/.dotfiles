#!/usr/bin/env bash
# Toggle an app in/out of the aerospace-scratchpad, robust to the window
# having been closed (red button) or the app having quit.
#
# usage: scratchpad-toggle.sh <app-name-pattern> <bundle-id>
#   e.g. scratchpad-toggle.sh Messages com.apple.MobileSMS

app="$1"
bundle="$2"

window_count() {
    aerospace list-windows --monitor all --app-bundle-id "$bundle" --count 2>/dev/null || echo 0
}

# Un-minimize any windows (yellow button) so AeroSpace can manage them again.
osascript -e "tell application \"System Events\" to if exists process \"$app\" then tell process \"$app\" to set value of attribute \"AXMinimized\" of every window to false" >/dev/null 2>&1

if [ "$(window_count)" -eq 0 ]; then
    # No window exists: either the app isn't running, or it's still running
    # with its last window closed. `open` handles both (it sends a "reopen"
    # event, which makes a running app create a fresh window).
    open -b "$bundle"

    # Wait (up to ~5s) for AeroSpace to see the new window, rather than a
    # fixed sleep that sometimes loses the race.
    for _ in $(seq 50); do
        [ "$(window_count)" -gt 0 ] && break
        sleep 0.1
    done

    # The new window is already floating (on-window-detected rule in
    # aerospace.toml). Use summon, not show, so it's pulled here and
    # focused instead of being toggled straight back to the scratchpad.
    aerospace-scratchpad summon "$app"
    exit 0
fi

aerospace-scratchpad show "$app"
