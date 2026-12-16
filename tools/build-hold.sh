#!/bin/bash
[ "${G8R_DEBUG:-n}" != "n" ] && set -x
set -euo pipefail
G8R_HOME="${G8R_HOME:-$(cd "$(dirname "$0")"/.. && pwd)}"
cd "$G8R_HOME"
PATH="$G8R_HOME:$G8R_HOME/tools:$PATH"
export PATH G8R_HOME

# Usage:
#   build-hold.sh hold [<time>]   # until <time>; default 06:00 next morning
#   build-hold.sh release
#   build-hold.sh status          # prints the hold; exit 1 if none
#   build-hold.sh diff            # 30m hold for `g8r diff`, if none held
#   build-hold.sh publish         # release a `g8r diff` hold of this user
#
# While a hold is in force, the automation runner defers builds
# (`hold_defers` in automations.json). The hold file has one line:
#   <who> <until, unix time> <kind: hold or diff>

HOLD=build/.hold
ME="${USER:-$(id -un)}"
NOW=$(date +%s)

# Prints who, until and kind of a hold in force; nothing otherwise.
current() {
    local who until kind
    [ -e "$HOLD" ] || return 0
    read -r who until kind <"$HOLD" || true
    [ "${until:-0}" -gt "$NOW" ] && echo "$who $until ${kind:-hold}"
    return 0
}

describe() {
    local who until
    read -r who until _ <<<"$1"
    echo "Builds by automations are held by $who until $(date -d "@$until" '+%a %H:%M')."
}

until_time() {
    case "${1:-}" in
        "")
            # 06:00 the next morning, or this morning before 06:00
            if [ "$(date +%-H)" -lt 6 ]; then
                date -d 'today 06:00' +%s
            else
                date -d 'tomorrow 06:00' +%s
            fi
            ;;
        *[0-9]m) echo $((NOW + ${1%m} * 60)) ;;
        *[0-9]h) echo $((NOW + ${1%h} * 3600)) ;;
        *) date -d "$1" +%s ;;
    esac
}

take() {
    mkdir -p build
    echo "$ME $1 $2" >"$HOLD"
    describe "$(current)" >&2
}

case "${1:-}" in
    hold)
        UNTIL=$(until_time "${2:-}")
        if [ "$UNTIL" -le "$NOW" ]; then
            echo "That time has passed: ${2:-}" >&2
            exit 1
        fi
        take "$UNTIL" hold
        ;;
    release)
        if [ "$(current)" = "" ]; then
            echo "No hold in force." >&2
        else
            echo "Released; held builds run on the runner's next round." >&2
        fi
        rm -f "$HOLD"
        ;;
    status)
        HELD=$(current)
        [ "$HELD" = "" ] && exit 1
        describe "$HELD" >&2
        ;;
    diff)
        HELD=$(current)
        if [ "$HELD" = "" ]; then
            take "$(until_time 30m)" diff
        else
            describe "$HELD" >&2
        fi
        ;;
    publish)
        read -r who _ kind <<<"$(current)" || true
        if [ "${who:-}" = "$ME" ] && [ "${kind:-}" = "diff" ]; then
            rm -f "$HOLD"
            echo "Released the hold taken by g8r diff." >&2
        fi
        ;;
    *)
        cat "$G8R_HOME/docs/help/hold.txt" >&2
        exit 1
        ;;
esac
