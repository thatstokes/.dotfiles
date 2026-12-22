#!/usr/bin/env bash
# Apply a named window layout preset in AeroSpace.
#
# usage: layout.sh <preset>
#
# Presets are defined at the bottom of this file in a one-line format:
#
#     apply <workspace> "<spec>"
#
#   - Apps are given by bundle id (find them with:
#       aerospace list-apps --format '%{app-name}  %{app-bundle-id}')
#   - Append #2, #3... to use an app's 2nd, 3rd... window (oldest first).
#     A missing window is created (Zen opens a new window; other apps get
#     a "reopen" request, which only works for apps that support it).
#   - '|' separates columns, left to right.
#   - '/' stacks windows within a column, top to bottom.
#
#   e.g. apply 1 "com.superlogical.rex | app.zen-browser.zen / md.obsidian"
#        ->  Rex on the left half; Zen above Obsidian on the right half.
#
# Apps that aren't running are launched. Any other tiled windows already on
# the target workspace are moved to $SPILL_WS so the layout is exact.
# Floating windows (e.g. scratchpad popups) are left alone.

set -u
SPILL_WS="${SPILL_WS:-3}"
TMP_WS=".layout-tmp"
ZEN_BUNDLE="app.zen-browser.zen"
ZEN_BIN="/Applications/Zen.app/Contents/MacOS/zen"

# Print the id of the Nth (default 1st) non-scratchpad window of an app,
# oldest first.
nth_window() {
    local bundle="$1" n="$2"
    aerospace list-windows --monitor all --app-bundle-id "$bundle" \
        --format '%{window-id} %{workspace}' 2>/dev/null |
        awk '$2 !~ /^\.scratchpad/ {print $1}' | sort -n | sed -n "${n}p"
}

# Ask an app for a new window (launching it if it isn't running).
open_window() {
    local bundle="$1"
    if [ "$bundle" = "$ZEN_BUNDLE" ] && [ -x "$ZEN_BIN" ]; then
        "$ZEN_BIN" -new-window about:blank >/dev/null 2>&1 &
    else
        open -b "$bundle"
    fi
}

# Print the id of the Nth window of an app, creating it and waiting (up to
# ~10s) if it doesn't exist yet.
window_for() {
    local bundle="$1" n="$2" id
    id=$(nth_window "$bundle" "$n")
    if [ -z "$id" ]; then
        open_window "$bundle"
        for _ in $(seq 100); do
            id=$(nth_window "$bundle" "$n")
            [ -n "$id" ] && break
            sleep 0.1
        done
    fi
    [ -n "$id" ] && echo "$id"
}

apply() {
    local ws="$1" spec="$2"
    local -a ids=() column_starts=() column_sizes=()

    # Parse the spec and resolve every app to a window id.
    local col app n id nth count
    IFS='|' read -ra columns <<< "$spec"
    for col in "${columns[@]}"; do
        column_starts+=("${#ids[@]}")
        count=0
        IFS='/' read -ra apps <<< "$col"
        for app in "${apps[@]}"; do
            app="$(echo "$app" | xargs)"   # trim
            [ -z "$app" ] && continue
            nth=1
            case "$app" in *'#'*) nth="${app##*#}"; app="${app%%#*}" ;; esac
            id=$(window_for "$app" "$nth")
            if [ -z "$id" ]; then
                echo "layout: no window $nth for '$app', skipping it" >&2
                continue
            fi
            ids+=("$id"); count=$((count + 1))
        done
        column_sizes+=("$count")
    done
    [ "${#ids[@]}" -eq 0 ] && { echo "layout: nothing to arrange" >&2; return 1; }

    # Park the layout's windows on a temp workspace, and move any other
    # tiled windows off the target workspace.
    for id in "${ids[@]}"; do
        aerospace layout --window-id "$id" tiling 2>/dev/null
        aerospace move-node-to-workspace --window-id "$id" "$TMP_WS"
    done
    aerospace list-windows --workspace "$ws" --format '%{window-id} %{window-layout}' 2>/dev/null |
        while read -r wid wlayout; do
            [ "$wlayout" = floating ] && continue
            aerospace move-node-to-workspace --window-id "$wid" "$SPILL_WS"
        done

    # Bring them back in column order; each one is appended to the right of
    # the workspace's root container.
    aerospace flatten-workspace-tree --workspace "$ws" 2>/dev/null
    for id in "${ids[@]}"; do
        aerospace move-node-to-workspace --window-id "$id" "$ws"
    done
    aerospace layout --workspace "$ws" --root tiles horizontal 2>/dev/null

    # Stack each column: join every window after the first with its left
    # neighbor (a window, then the container that join created).
    local c start size k
    for c in "${!column_starts[@]}"; do
        start="${column_starts[$c]}"; size="${column_sizes[$c]}"
        for ((k = 1; k < size; k++)); do
            aerospace join-with --window-id "${ids[$((start + k))]}" left
        done
    done

    aerospace balance-sizes --workspace "$ws"
    aerospace workspace "$ws"
    aerospace focus --window-id "${ids[0]}"
}

# ---------------------------------------------------------------------------
# Presets. Edit freely; add a matching hotkey in aerospace.toml.
# ---------------------------------------------------------------------------
SLACK="com.tinyspeck.slackmacgap"
CLAUDE="com.anthropic.claudefordesktop"
ZEN="app.zen-browser.zen"
REX="com.superlogical.rex"

case "${1:-}" in
    # Desktop 1: working environment
    work) apply 1 "$SLACK | $CLAUDE | $ZEN" ;;
    # Desktop 2: coding environment (Rex + its own Zen window)
    code) apply 2 "$REX | $ZEN#2" ;;
    *)    echo "usage: $(basename "$0") <work|code>" >&2; exit 2 ;;
esac
