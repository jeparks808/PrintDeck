#!/usr/bin/env bash
# Drive modern PrintDeck on a USB-connected iPhone from Linux, with no jailbreak and no simulator: install a debug
# build, launch it, open pages, tap, type, scroll, take screenshots and read its log. For quick try-and-look while
# developing; test on the printer once it looks right.
#
#   tools/phone/phone.sh setup                one-time: Python venv with pymobiledevice3, mount the developer image
#   tools/phone/phone.sh install              build a debug build and install it (xtool dev, over USB)
#   tools/phone/phone.sh launch [KEY=VAL…]    (re)start the app, optionally with environment variables
#   tools/phone/phone.sh quit                 close the app
#   tools/phone/phone.sh shot [out.png]       screenshot (the app's own window; the whole screen if the app isn't up)
#   tools/phone/phone.sh screen [out.png]     screenshot of the whole screen (status bar, alerts, other apps)
#   tools/phone/phone.sh open printdeck://page?name=slice
#   tools/phone/phone.sh elements             what's on screen: labels, values, traits, frames (points)
#   tools/phone/phone.sh tap "Slice plate" [n]   or:  tap X Y   (points, not pixels)
#   tools/phone/phone.sh type "some text"     into the focused field (tap the field first)
#   tools/phone/phone.sh clear | enter | done empty the field / press Return / close the keyboard
#   tools/phone/phone.sh up|down "Scale" [n]  step a stepper or slider
#   tools/phone/phone.sh scroll X Y DY [DX]
#   tools/phone/phone.sh back | home
#   tools/phone/phone.sh log                  the app's log, until Ctrl-C
#
# Taps, typing and pages go through DevRemote, a control on the phone's loopback port 17990 that only debug builds
# contain (modern/Sources/PrintDeck/DevRemote.swift); this script forwards it over USB with usbmuxd.
# PHONE_UDID picks the phone (default: the iPhone 14 Pro Max).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
MODERN="$HERE/../../modern"
VENV="${PMD3_VENV:-$HOME/.local/share/pmd3-venv}"
PMD="$VENV/bin/pymobiledevice3"
UDID="${PHONE_UDID:-00008120-0010698A0292201E}"
BUNDLE="${PHONE_BUNDLE:-XTL-6VMUZ6LU2K.io.github.jeparks808.PrintDeck}"
PORT=17990
LOCAL_PORT="${PHONE_LOCAL_PORT:-17990}"
BASE="http://127.0.0.1:$LOCAL_PORT"

need_pmd() { [[ -x "$PMD" ]] || { echo "Run: $0 setup" >&2; exit 1; }; }

# Forward the app's control port over USB, once; the forwarder keeps running in the background.
forward() {
    need_pmd
    curl -s -m 1 "$BASE/ping" >/dev/null 2>&1 && return 0
    if ! ss -ltn 2>/dev/null | grep -q "127.0.0.1:$LOCAL_PORT "; then
        nohup "$PMD" usbmux forward --udid "$UDID" "$LOCAL_PORT" "$PORT" >/dev/null 2>&1 &
        sleep 1
    fi
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        curl -s -m 1 "$BASE/ping" >/dev/null 2>&1 && return 0
        sleep 0.5
    done
    echo "PrintDeck isn't answering on the phone. Is a debug build open and in front? ($0 launch)" >&2
    exit 1
}

# GET a DevRemote path; extra args are curl --data-urlencode pairs.
remote() {
    forward
    local path="$1"; shift
    local args=()
    for kv in "$@"; do args+=(--data-urlencode "$kv"); done
    curl -sS -m 30 -G "$BASE$path" "${args[@]}"
}

screen() {
    need_pmd
    local out="${1:-phone.png}"
    "$PMD" developer dvt screenshot --udid "$UDID" "$out" 2>/dev/null
    echo "$out"
}

cmd="${1:-help}"; shift || true
case "$cmd" in
setup)
    [[ -x "$PMD" ]] || { python3 -m venv "$VENV" && "$VENV/bin/pip" install -q pymobiledevice3; }
    "$PMD" version
    "$PMD" amfi developer-mode-status --udid "$UDID"
    "$PMD" mounter auto-mount --udid "$UDID"
    ;;
install)
    # Quit the running copy first; installing over it can fail with "Coordinator superseded".
    [[ -x "$PMD" ]] && "$PMD" developer dvt pkill --udid "$UDID" --bundle "$BUNDLE" >/dev/null 2>&1 || true
    cd "$MODERN" && APPIMAGE_EXTRACT_AND_RUN=1 xtool dev run --usb --udid "$UDID"
    ;;
launch)
    need_pmd
    envs=()
    for kv in "$@"; do envs+=(--env "$kv"); done
    "$PMD" developer dvt launch --udid "$UDID" "${envs[@]}" "$BUNDLE" 2>/dev/null
    ;;
shot)
    out="${1:-phone.png}"
    if forward 2>/dev/null; then
        curl -sS -m 30 -o "$out" "$BASE/screenshot" && echo "$out"
    else
        screen "$out"
    fi
    ;;
screen) screen "${1:-phone.png}" ;;
quit)
    need_pmd
    "$PMD" developer dvt pkill --udid "$UDID" --bundle "$BUNDLE" >/dev/null 2>&1 && echo "quit" ;;
open) remote /open "url=$1"; echo ;;
elements) remote /elements ;;
tap)
    if [[ $# -ge 2 && "$1" =~ ^[0-9.]+$ && "$2" =~ ^[0-9.]+$ ]]; then remote /tap "x=$1" "y=$2"
    else remote /tap "label=$1" "n=${2:-1}"; fi
    ;;
type) remote /type "text=$1" ;;
clear) remote /clear ;;
enter) remote /enter ;;
done) remote /done ;;
up|down) remote /adjust "label=$1" "dir=$cmd" "count=${2:-1}" ;;
scroll) remote /scroll "x=$1" "y=$2" "dy=$3" "dx=${4:-0}" ;;
back) remote /back ;;
home) remote /home ;;
views) remote /views ;;
log)
    need_pmd
    pid="$("$PMD" developer dvt process-id-for-bundle-id --udid "$UDID" "$BUNDLE" 2>/dev/null | tr -dc 0-9)"
    [[ -n "$pid" && "$pid" != 0 ]] || { echo "PrintDeck isn't running ($0 launch)" >&2; exit 1; }
    exec "$PMD" developer dvt oslog --udid "$UDID" --pid "$pid" 2>/dev/null
    ;;
*)
    sed -n '2,29p' "$0" | sed 's/^# \{0,1\}//'
    ;;
esac
