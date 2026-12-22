#!/usr/bin/env bash
# Apply a named window layout preset in AeroSpace, adapting to the display.
#
# usage: layout.sh <preset> [wide|laptop]   apply a preset (mode auto-detected)
#        layout.sh --mode                   print the detected mode
#        layout.sh --refresh                re-apply every preset applied so far
#
# Modes:
#   wide    an external (non built-in) monitor is connected
#   laptop  only the built-in display
#
# Presets are defined at the bottom of this file, one `apply` line per
# (preset, mode):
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
STATE_DIR="$HOME/.cache/aerospace-layout"
STATE_FILE="$STATE_DIR/applied"

# Print "wide" if any connected monitor isn't the built-in display, "laptop"
# if only the built-in one is, or "unknown" if AeroSpace can't be queried
# (e.g. it is restarting). LAYOUT_MODE=wide|laptop forces the answer.
detect_mode() {
    if [ -n "${LAYOUT_MODE:-}" ]; then echo "$LAYOUT_MODE"; return; fi
    local names
    names=$(aerospace list-monitors --format '%{monitor-name}' 2>/dev/null) || { echo unknown; return; }
    [ -z "$names" ] && { echo unknown; return; }
    if printf '%s\n' "$names" | grep -viE 'built-in|color lcd|liquid retina' | grep -q .; then
        echo wide
    else
        echo laptop
    fi
}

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
# ~10s) if it doesn't exist yet. With NO_CREATE=1 (used by --refresh) a
# missing window is skipped instead, so apps I quit don't get relaunched.
window_for() {
    local bundle="$1" n="$2" id
    id=$(nth_window "$bundle" "$n")
    if [ -z "$id" ] && [ "${NO_CREATE:-0}" != 1 ]; then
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
    local col app id nth count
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
# Each preset has a "wide" (external monitor) and a "laptop" variant.
# ---------------------------------------------------------------------------
SLACK="com.tinyspeck.slackmacgap"
CLAUDE="com.anthropic.claudefordesktop"
ZEN="app.zen-browser.zen"
REX="com.superlogical.rex"

run_preset() {
    local preset="$1" mode="$2"
    case "$preset:$mode" in
        # Desktop 1: working environment
        work:wide)   apply 1 "$SLACK | $CLAUDE | $ZEN" ;;
        work:laptop) apply 1 "$SLACK / $CLAUDE | $ZEN" ;;
        # Desktop 2: coding environment (Rex + its own Zen window)
        code:wide|code:laptop) apply 2 "$REX | $ZEN#2" ;;
        *) return 2 ;;
    esac || return $?
    mkdir -p "$STATE_DIR"
    grep -qx "$preset" "$STATE_FILE" 2>/dev/null || echo "$preset" >> "$STATE_FILE"
}

# Re-apply every preset that has been applied before, for the current mode.
# Used by layout-watch.sh when a monitor is plugged in or unplugged.
refresh() {
    [ -s "$STATE_FILE" ] || return 0
    local orig mode p
    mode=$(detect_mode)
    [ "$mode" = unknown ] && return 1
    orig=$(aerospace list-workspaces --focused 2>/dev/null)
    NO_CREATE=1
    while read -r p <&3; do
        run_preset "$p" "$mode"
    done 3< "$STATE_FILE"
    [ -n "$orig" ] && aerospace workspace "$orig"
}

case "${1:-}" in
    --mode)    detect_mode ;;
    --refresh) refresh ;;
    *)
        mode="${2:-$(detect_mode)}"
        case "$mode" in wide|laptop) ;; *)
            echo "layout: can't detect the display mode (is AeroSpace running?)" >&2; exit 1 ;;
        esac
        run_preset "${1:-}" "$mode"
        status=$?
        [ "$status" -eq 2 ] && echo "usage: $(basename "$0") <work|code> [wide|laptop] | --mode | --refresh" >&2
        exit "$status"
        ;;
esac
