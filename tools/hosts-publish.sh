#!/bin/bash
[ "${G8R_DEBUG:-n}" != "n" ] && set -x
set -euo pipefail
G8R_HOME="${G8R_HOME:-$(cd "$(dirname "$0")"/.. && pwd)}"
cd "$G8R_HOME"
PATH="$G8R_HOME:$G8R_HOME/tools:$PATH"
export PATH G8R_HOME

# Usage:
#   hosts-publish.sh [-n] [--no-review] [-a | -d <domain> | <host> ...]
#   hosts-publish.sh --rollback <snapshot>
#   hosts-publish.sh --diff [-a | -d <domain> | <host> ...]
#
# Hosts fetch from exposed/hosts, a symlink to a snapshot directory
# exposed/hosts.<hex unix time>/<url-secret>/. Publishing builds a new
# snapshot from the files generated in build/ and swaps the symlink, so
# hosts never see a half-written set.
#
# Builds only contain the placeholder @G8R_URL_SECRET@; it is replaced
# with each host's URL secret (host-url-secret.sh) as files are copied,
# so the secrets never appear in tree/, build/ or diffs.

KEEP="${G8R_PUBLISH_KEEP:-5}"
SNAP_GLOB="hosts.[0-9a-f][0-9a-f]*"

usage() {
    cat "$G8R_HOME/docs/help/${1:-publish}.txt" >&2
    exit 1
}

MODE="publish"
DRY_RUN=n
REVIEWED=y
ALL=n
ROLLBACK_TO=
# Records what each user last reviewed with --diff, so publish can refuse
# a build that changed since (e.g. rebuilt by an automation).
REVIEW_FILE="build/.reviewed.${USER:-$(id -un)}"
while [ "${1:-}" = "-n" ] || [ "${1:-}" = "--no-review" ]; do
    [ "$1" = "-n" ] && DRY_RUN=y
    [ "$1" = "--no-review" ] && REVIEWED=n
    shift
done
case "${1:-}" in
    --diff)
        MODE="diff"
        shift
        ;;
    --rollback)
        MODE="rollback"
        ROLLBACK_TO="${2:-}"
        [ "$ROLLBACK_TO" = "" ] && usage
        [ "${3:-}" != "" ] && usage
        set --
        ;;
esac
case "${1:-}" in -h | --help) usage "$MODE" ;; esac

# Host directories, relative to tree/ and build/: hosts-<domain>/host-<type>-<name>
HOST_DIRS=""
case "${1:-}" in
    "" | -a)
        [ "$MODE" = "publish" ] && ALL=y
        HOST_DIRS=$(g8r hosts -d)
        ;;
    -d)
        [ "${2:-}" = "" ] && usage "$MODE"
        HOST_DIRS=$(g8r hosts -d -d "$2")
        ;;
    *)
        for host in "$@"; do
            hd=$(g8r host-dir "$host")
            [ "$hd" = "" ] && exit 1
            HOST_DIRS="$HOST_DIRS $hd"
        done
        ;;
esac

PLACEHOLDER="@G8R_URL_SECRET@"
declare -A SECRET_OF HOSTDIR_OF
URL_SECRETS=$(host-url-secret.sh -m)
while read -r s hd; do
    [ "$s" = "" ] && continue
    SECRET_OF[$hd]="$s"
    HOSTDIR_OF[$s]="$hd"
done <<<"$URL_SECRETS"

# Takes a host-dir; prints its name for messages, never the secret.
host_label() {
    local json="tree/${1:-none}/host.json"
    if [ -e "$json" ]; then
        local domain
        domain=$(dirname "$1")
        echo "$(jq -r '.g8r_hosts|keys[0]' "$json").${domain#hosts-}"
    else
        echo "(removed host)"
    fi
}

secret_of() {
    local s="${SECRET_OF[$1]:-}"
    if [ "$s" = "" ]; then
        echo "No URL secret for $(host_label "$1"); see host-url-secret.sh" >&2
        return 1
    fi
    echo "$s"
}

# Generated files of one host: regular files only (sources are links),
# skipping temporary dot-files.
built_files() {
    find "build/$1" -maxdepth 1 -type f ! -name '.*' | sort
}

# Changes whenever any file publish would copy for this host changes.
fingerprint() {
    built_files "$1" | xargs -r md5sum | md5sum | cut -d' ' -f1
}

if [ "$MODE" = "diff" ]; then
    CHANGED=0
    mkdir -p build
    touch "$REVIEW_FILE"
    for hd in $HOST_DIRS; do
        secret=$(secret_of "$hd") || { CHANGED=1; continue; }
        name=$(host_label "$hd")
        fp=$(fingerprint "$hd")
        { grep -v "^$hd " "$REVIEW_FILE" || true; } >"$REVIEW_FILE.tmp"
        echo "$hd $fp" >>"$REVIEW_FILE.tmp"
        mv -f "$REVIEW_FILE.tmp" "$REVIEW_FILE"
        if [ ! -d "exposed/hosts/$secret" ]; then
            echo "Not published yet: $name"
            CHANGED=1
            continue
        fi
        names=$({ built_files "$hd" | xargs -r -n1 basename
                  ls -1 "exposed/hosts/$secret"; } | sort -u)
        for fn in $names; do
            a="exposed/hosts/$secret/$fn"
            b="build/$hd/$fn"
            [ -e "$a" ] || a=/dev/null
            [ -e "$b" ] || b=/dev/null
            # Compared as built, so the diff shows no secrets.
            sed -e "s|$secret|$PLACEHOLDER|g" "$a" | cmp -s - "$b" && continue
            CHANGED=1
            if [ "${1:-}" = "" ]; then
                echo "Pending changes: $name"
                break
            fi
            sed -e "s|$secret|$PLACEHOLDER|g" "$a" \
                | diff -u --label "published/$name/$fn" --label "build/$name/$fn" \
                    - "$b" || true
        done
    done
    # Keeps automations from rebuilding what is being reviewed.
    [ "$CHANGED" = 1 ] && build-hold.sh diff
    exit $CHANGED
fi

# Same lock as `g8r make`: people get an error rather than wait, so they
# never publish a build they did not review; automations wait.
if [ "${G8R_LOCKED:-}" = "" ]; then
    mkdir -p build
    exec 9>>build/.lock
    if [ "${G8R_LOCK_WAIT:-n}" = "y" ]; then
        flock 9
    elif ! flock -n 9; then
        echo "Busy, another build or publish is running: $(cat build/.lock)" >&2
        exit 1
    fi
    echo "pid $$: g8r publish $MODE" >build/.lock
    export G8R_LOCKED=y
fi

LIVE=""
if [ -L exposed/hosts ]; then
    LIVE=$(readlink exposed/hosts)
fi

if [ "$MODE" = "rollback" ]; then
    ROLLBACK_TO="hosts.${ROLLBACK_TO#hosts.}"
    if [ ! -d "exposed/$ROLLBACK_TO" ] || [ "$ROLLBACK_TO" = "$LIVE" ] \
        || [ "$LIVE" = "" ]; then
        echo "Cannot roll back to: $ROLLBACK_TO (live: ${LIVE:-none})" >&2
        # shellcheck disable=SC2086 ## Glob wanted
        echo "Snapshots: $(cd exposed && echo $SNAP_GLOB)" >&2
        exit 1
    fi
fi
if [ "$MODE" = "publish" ] && [ "$REVIEWED" = "y" ] && [ "$DRY_RUN" = "n" ]; then
    STALE=""
    for hd in $HOST_DIRS; do
        if ! grep -q -x "$hd $(fingerprint "$hd")" "$REVIEW_FILE" 2>/dev/null; then
            STALE="$STALE $(host_label "$hd")"
        fi
    done
    if [ "$STALE" != "" ]; then
        echo "Not reviewed, or changed since your last \`g8r diff\`:$STALE" >&2
        echo "Run \`g8r diff\` again, or publish with --no-review." >&2
        exit 1
    fi
fi
if [ "$MODE" = "publish" ] && [ "$ALL" = "n" ] && [ "$LIVE" = "" ]; then
    echo "Nothing published yet, publish all hosts first: g8r publish -a" >&2
    exit 1
fi

TS=$(printf %x "$(date +%s)")
while [ -e "exposed/hosts.$TS" ]; do
    sleep 1
    TS=$(printf %x "$(date +%s)")
done
NEW="hosts.$TS"
mkdir "exposed/$NEW"
# A failed or dry run must not leave a snapshot behind.
trap 'rm -rf "exposed/${NEW:?}"' EXIT

if [ "$MODE" = "rollback" ]; then
    # Files that differ get a fresh time, so wget -N on the hosts fetches
    # them even though they are older; unchanged files keep their time.
    cp -a "exposed/$LIVE/." "exposed/$NEW/"
    (cd "exposed/$ROLLBACK_TO" && find . -type f) | while read -r f; do
        if ! cmp -s "exposed/$ROLLBACK_TO/$f" "exposed/$NEW/$f"; then
            mkdir -p "$(dirname "exposed/$NEW/$f")"
            rm -f "exposed/$NEW/$f"
            cp --preserve=mode "exposed/$ROLLBACK_TO/$f" "exposed/$NEW/$f"
        fi
    done
    (cd "exposed/$NEW" && find . -type f) | while read -r f; do
        [ -e "exposed/$ROLLBACK_TO/$f" ] || rm -f "exposed/$NEW/$f"
    done
    find "exposed/$NEW" -mindepth 1 -type d -empty -delete
else
    if [ "$ALL" = "n" ]; then
        cp -al "exposed/$LIVE/." "exposed/$NEW/"
    fi
    for hd in $HOST_DIRS; do
        if ! secret=$(secret_of "$hd"); then
            echo "Not publishing: $(host_label "$hd")" >&2
            continue
        fi
        rm -rf "exposed/${NEW:?}/$secret"
        if [ ! -e "build/$hd/index.html" ]; then
            # Keep what hosts have rather than publish a broken build.
            echo "Not built, keeping as is: $(host_label "$hd")" >&2
            if [ "$LIVE" != "" ] && [ -d "exposed/$LIVE/$secret" ]; then
                cp -al "exposed/$LIVE/$secret" "exposed/$NEW/$secret"
            fi
            continue
        fi
        mkdir "exposed/$NEW/$secret"
        for src in $(built_files "$hd"); do
            fn=$(basename "$src")
            old="exposed/$LIVE/$secret/$fn"
            new="exposed/$NEW/$secret/$fn"
            sed -e "s|$PLACEHOLDER|$secret|g" "$src" >"$new"
            chmod --reference="$src" "$new"
            # Unchanged files are reused, keeping their time, so hosts do
            # not download them again after a rebuild.
            if [ "$LIVE" != "" ] && cmp -s "$new" "$old"; then
                rm -f "$new"
                ln "$old" "$new"
            fi
        done
    done
fi
# Keeps the web server from listing host secrets.
[ -e "exposed/$NEW/index.html" ] || touch "exposed/$NEW/index.html"

CHANGED=""
for d in "exposed/$NEW"/*/ ${LIVE:+"exposed/$LIVE"/*/}; do
    [ -d "$d" ] || continue
    secret=$(basename "$d")
    if [ "$LIVE" = "" ] \
        || ! diff -rq "exposed/$LIVE/$secret" "exposed/$NEW/$secret" >/dev/null 2>&1; then
        CHANGED="$CHANGED $secret"
    fi
done
CHANGED=$(echo "$CHANGED" | tr ' ' '\n' | grep -v '^$' | sort -u || true)

# A manual publish ends the review that `g8r diff` held builds for.
done_reviewing() {
    if [ "$MODE" = "publish" ] && [ "$REVIEWED" = "y" ] && [ "$DRY_RUN" = "n" ]; then
        build-hold.sh publish
    fi
}

if [ "$CHANGED" = "" ]; then
    echo "Nothing to publish." >&2
    done_reviewing
    exit 0
fi
for secret in $CHANGED; do
    echo "Changed: $(host_label "${HOSTDIR_OF[$secret]:-}")" >&2
done
if [ "$DRY_RUN" = "y" ]; then
    echo "Dry run, nothing published." >&2
    exit 0
fi

ln -sfn "$NEW" exposed/.hosts.tmp
if [ -d exposed/hosts ] && [ ! -L exposed/hosts ]; then
    # First publish: the old directory of symlinks into tree/ is kept;
    # delete it when happy.
    mv exposed/hosts exposed/hosts.pre-publish
fi
mv -T exposed/.hosts.tmp exposed/hosts
trap - EXIT
echo "Published: $NEW" >&2
done_reviewing

# shellcheck disable=SC2086 ## Glob wanted
(cd exposed && ls -1d -- $SNAP_GLOB) | sort -r \
    | { grep -v -x "$NEW" || true; } | tail -n +$((KEEP + 1)) \
    | while read -r old; do
        rm -rf "exposed/${old:?}"
    done

# Canaries trigger HOST_UPDATE; run_once keeps it to one per change.
# When run by hand, nothing acts on these lines. They name hosts, not
# secrets, as they end up in logs.
CANARIES=$(for c in tree/canaries/*; do
    if [ -L "$c" ]; then readlink -f "$c"; fi
done)
for secret in $CHANGED; do
    hd="${HOSTDIR_OF[$secret]:-}"
    idx="exposed/$NEW/$secret/index.html"
    if [ "$hd" != "" ] && [ -e "$idx" ] \
        && echo "$CANARIES" | grep -q -x -F "$(readlink -f "tree/$hd")"; then
        host=$(host_label "$hd")
        run_once_id="up/$host/$(md5sum "$idx" | cut -f1 -d\ )"
        echo "AUTOMATION: HOST_UPDATE {\"host\": \"$host\", \"run_once\": \"$run_once_id\"}"
    fi
done
