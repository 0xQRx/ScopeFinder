#!/bin/bash
# Run progress: "[n/total]" in each module banner, the module's duration when
# it finishes, and - on a real terminal - an animated status bar pinned to the
# bottom line while the tools' output scrolls above it.
#
#   ⠹ smap_port_scan  [█████████▒░░░░░░░░░░] 8/30 · 0:42 in module · 14:03 total
#
# How the pinned bar works: the terminal's scroll region is set to every line
# except the last, so normal output scrolls above it. A background ticker
# redraws the last line ~5x a second (spinner, timers, the current module's
# cell cycling ░▒▓). It reads the current state from a small file the main
# script rewrites at each module boundary.
#
# Off when stdout isn't a terminal (piped, logged, cron, docker without -t),
# when TERM is dumb, or with SF_PROGRESS=0. The [n/total] counter and the
# durations are printed either way.

PROGRESS_TOTAL=0
PROGRESS_INDEX=0
PROGRESS_RUN_START=0
PROGRESS_MODULE_START=0
PROGRESS_LIVE=false
PROGRESS_STATE=""
PROGRESS_TICKER_PID=""

# 75 -> "1:15", 3725 -> "1:02:05"
progress_fmt_secs() {
    local s=${1:-0}
    if (( s >= 3600 )); then
        printf '%d:%02d:%02d' $((s / 3600)) $((s % 3600 / 60)) $((s % 60))
    else
        printf '%d:%02d' $((s / 60)) $((s % 60))
    fi
}

# "rows cols" of the controlling terminal, or nothing
_progress_size() {
    stty size 2>/dev/null </dev/tty || true
}

_progress_live_ok() {
    [[ "${SF_PROGRESS:-1}" != "0" ]] || return 1
    [[ -t 1 ]] || return 1
    [[ -n "${TERM:-}" && "$TERM" != "dumb" ]] || return 1
    local size; size="$(_progress_size)"
    [[ -n "$size" ]] || return 1
    local rows=${size% *}
    (( rows >= 5 ))
}

# Keep the bottom line for the bar: scroll region = lines 1..rows-1.
_progress_reserve() {
    local rows=$1
    # Push existing output up one line so the reserved line starts empty, set
    # the region (this homes the cursor), then go back to the region's bottom.
    printf '\n\033[1;%dr\033[%d;1H' $((rows - 1)) $((rows - 1))
}

# Draw the bar once. Args: frame rows cols. Reads the state file.
_progress_draw() {
    local frame=$1 rows=$2 cols=$3
    local idx total name mstart rstart
    IFS='|' read -r idx total name mstart rstart < "$PROGRESS_STATE" 2>/dev/null || return 0
    [[ -n "$total" && "$total" -gt 0 ]] || return 0

    local now; now=$(date +%s)
    local spin=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
    local shade=(░ ▒ ▓ ▒)
    local s="${spin[frame % 10]}"
    local tail_txt=" ${idx}/${total} · $(progress_fmt_secs $((now - mstart))) in module · $(progress_fmt_secs $((now - rstart))) total"
    local head_txt="${s} ${name}  "

    # Bar width: whatever is left, 10..40 cells.
    local width=$(( cols - ${#head_txt} - ${#tail_txt} - 3 ))
    (( width > 40 )) && width=40
    local bar=""
    if (( width >= 10 )); then
        local done_cells=$(( (idx - 1) * width / total ))
        local cur_end=$(( idx * width / total ))
        (( cur_end <= done_cells )) && cur_end=$(( done_cells + 1 ))
        local i
        for (( i = 0; i < width; i++ )); do
            if (( i < done_cells )); then bar+="█"
            elif (( i < cur_end )); then bar+="${shade[(frame / 2 + i) % 4]}"
            else bar+="░"
            fi
        done
        bar="[${bar}]"
    fi

    local line="${head_txt}${bar}${tail_txt}"
    # Never wrap: a wrapped bar would scroll the region and leave debris.
    (( ${#line} > cols - 1 )) && line="${line:0:cols-1}"
    # save cursor, go to the last line, clear it, draw, restore cursor
    printf '\0337\033[%d;1H\033[2K\033[36m%s\033[0m\0338' "$rows" "$line"
}

_progress_ticker() {
    set +e +u
    trap - INT TERM EXIT
    local frame=0 rows cols size
    size="$(_progress_size)"; rows=${size% *}; cols=${size#* }
    while [[ -f "$PROGRESS_STATE" ]]; do
        # Window resized? Re-reserve the bottom line at the new size.
        if (( frame % 5 == 0 )); then
            size="$(_progress_size)"
            if [[ -n "$size" && "$size" != "$rows $cols" ]]; then
                rows=${size% *}; cols=${size#* }
                printf '\0337\033[1;%dr\0338' $((rows - 1))
            fi
        fi
        _progress_draw "$frame" "$rows" "$cols"
        frame=$(( frame + 1 ))
        sleep 0.2
    done
}

_progress_write_state() {
    [[ -n "$PROGRESS_STATE" ]] || return 0
    printf '%s|%s|%s|%s|%s\n' "$PROGRESS_INDEX" "$PROGRESS_TOTAL" "$1" \
        "$PROGRESS_MODULE_START" "$PROGRESS_RUN_START" > "${PROGRESS_STATE}.tmp" \
        && mv -f "${PROGRESS_STATE}.tmp" "$PROGRESS_STATE"
}

# Start tracking a run of $1 modules.
progress_init() {
    PROGRESS_TOTAL=$1
    PROGRESS_INDEX=0
    PROGRESS_RUN_START=$(date +%s)
    PROGRESS_MODULE_START=$PROGRESS_RUN_START
    _progress_live_ok || return 0

    PROGRESS_STATE="$(mktemp "${TMPDIR:-/tmp}/sf_progress.XXXXXX")" || return 0
    local size; size="$(_progress_size)"
    _progress_reserve "${size% *}"
    PROGRESS_LIVE=true
    _progress_write_state "starting"
    _progress_ticker &
    PROGRESS_TICKER_PID=$!
}

# A module is about to run.
progress_module_start() {
    PROGRESS_INDEX=$(( PROGRESS_INDEX + 1 ))
    PROGRESS_MODULE_START=$(date +%s)
    [[ "$PROGRESS_LIVE" == "true" ]] && _progress_write_state "$1"
    return 0
}

# Seconds since the current module started
progress_module_elapsed() {
    echo $(( $(date +%s) - PROGRESS_MODULE_START ))
}

# "[n/total]" for banners, empty when not tracking
progress_tag() {
    (( PROGRESS_TOTAL > 0 )) && printf '[%d/%d]' "$PROGRESS_INDEX" "$PROGRESS_TOTAL"
    return 0
}

# Without the live bar: a static bar line after each module, so a plain log
# still shows how far along the run is.
progress_module_done() {
    [[ "$PROGRESS_LIVE" == "true" ]] && return 0
    (( PROGRESS_TOTAL > 0 )) || return 0
    local width=24 filled bar="" i
    filled=$(( PROGRESS_INDEX * width / PROGRESS_TOTAL ))
    for (( i = 0; i < width; i++ )); do
        (( i < filled )) && bar+="█" || bar+="░"
    done
    echo "[${bar}] ${PROGRESS_INDEX}/${PROGRESS_TOTAL} · elapsed $(progress_fmt_secs $(( $(date +%s) - PROGRESS_RUN_START )))"
}

# Stop the ticker and give the terminal back (safe to call more than once).
progress_finish() {
    [[ "$PROGRESS_LIVE" == "true" ]] || return 0
    PROGRESS_LIVE=false
    rm -f "$PROGRESS_STATE" "${PROGRESS_STATE}.tmp"
    if [[ -n "$PROGRESS_TICKER_PID" ]]; then
        kill "$PROGRESS_TICKER_PID" 2>/dev/null || true
        wait "$PROGRESS_TICKER_PID" 2>/dev/null || true
        PROGRESS_TICKER_PID=""
    fi
    local size rows
    size="$(_progress_size)"; rows=${size% *}
    # reset the scroll region, clear the bar line, cursor back where output was
    if [[ -n "$rows" ]]; then
        printf '\0337\033[r\033[%d;1H\033[2K\0338' "$rows"
    else
        printf '\033[r'
    fi
}
