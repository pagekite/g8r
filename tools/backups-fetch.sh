#!/bin/bash
[ "${G8R_DEBUG:-n}" != "n" ] && set -x
set -e
G8R_HOME="${G8R_HOME:-$(cd "$(dirname "$0")"/.. && pwd)}"
cd "$G8R_HOME"
PATH="$(pwd):$(pwd)/tools:$PATH"
export PATH G8R_HOME

if [ "${1:-}" = "" ]; then
    cat "$G8R_HOME/docs/help/backups.txt"
    exit 1
fi
if [ "$1" = "-a" ] || [ "$1" = "-d" ] || [ "$1" = "-l" ]; then
    [ "$1" != "-a" ] && ARGS="$*" || ARGS=""
    # shellcheck disable=SC2086  ## Deliberate $ARGS whitespace expansion
    for HOST in $(g8r hosts -s $ARGS); do
        backups-fetch.sh "$HOST" || true
    done
    exit 0
fi

# shellcheck disable=SC2048 ## We like expanding this white-space
for TARGET_HOST in $*; do
    TARGET_SECRET=$(g8r host-secret "$TARGET_HOST")
    if ! cd "$G8R_HOME"/tree/hosts-*/"$TARGET_SECRET" 2>/dev/null; then
        echo "Unknown host: $TARGET_HOST"
        exit 1
    fi
done

# shellcheck disable=SC2048,SC2154 ## We like expanding this white-space
for TARGET_HOST in $*; do
    # shellcheck disable=SC1090,SC1091
    source <(g8r host-cfg "$TARGET_HOST")
    [ "${host_g8r_secret}" = "" ] && exit 2

    TARGET_DIR="$G8R_HOME"/private/backups/"${host_g8r_secret}"
    mkdir -p "$TARGET_DIR"
    cd "$TARGET_DIR"

    # FIXME: Come up with a clevererer retention policy.
    find . -name \*.tgz -mtime +7 -exec rm -f \{\} \;

    rsync -a --rsh="ssh -p ${g8r_sshd_port:-22} -o ConnectTimeout=5" \
        root@"$host_ipv4":/var/lib/g8r/backups/. .

    TOTAL_FILES=0
    TOTAL_BYTES=0
    TOTAL_MTIME=0
    for backup in *.tgz; do
        BYTES=$(stat -c %s "$backup")
        MTIME=$(stat -c %Y "$backup")
        TOTAL_BYTES=$((TOTAL_BYTES + BYTES))
        TOTAL_FILES=$((TOTAL_FILES + 1))
        [ "$MTIME" -gt "$TOTAL_MTIME" ] && TOTAL_MTIME=$MTIME
        json_edit.py manifest-new.json \
            "g8r_backups/$host_g8r_secret/TOTALS/ts" = "$TOTAL_MTIME" \
            "g8r_backups/$host_g8r_secret/TOTALS/bytes" = "$TOTAL_BYTES" \
            "g8r_backups/$host_g8r_secret/TOTALS/count" = "$TOTAL_FILES" \
            "g8r_backups/$host_g8r_secret/$backup/bytes" = "$BYTES" \
            "g8r_backups/$host_g8r_secret/$backup/ts" = "$MTIME" \
            >/dev/null
    done

    if [ -e manifest-new.json ] && { [ ! -e manifest.json ] \
            || [ "$(md5sum <manifest-new.json)" != "$(md5sum <manifest.json)" ]; }; then
        mv -f manifest-new.json manifest.json
    else
        rm -f manifest-new.json
    fi
done
echo 'AUTOMATION: VARS_UPDATE'
