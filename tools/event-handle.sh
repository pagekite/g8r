#!/bin/bash
[ "${G8R_DEBUG:-n}" != "n" ] && set -x
set -e
G8R_HOME="${G8R_HOME:-$(cd "$(dirname "$0")"/.. && pwd)}"
cd "$G8R_HOME"
PATH="$(pwd):$(pwd)/tools:$PATH"
export PATH G8R_HOME

EVENT="$1"
if [ "${2:-}" = "" ]; then
    echo "Usage: $0 <event> <url-secret> [<ip> [<log-time>]]" >&2
    exit 1
fi
# Only the URL secret identifies a host: anyone can send a host name.
if ! HD=$(host-url-secret.sh -r "$2"); then
    echo "Unknown host secret in event: $EVENT" >&2
    exit 2
fi
HOST_DIR="$G8R_HOME/tree/$HD"
# shellcheck disable=SC1090,SC1091
source <(g8r host-cfg "$HD")
# shellcheck disable=SC2154
HOST="$host_name.$host_domain"

R_IP="$(echo "$3" | sed -e 's/^::ffff://; s/[^a-fA-F0-9:\.]//g')"
L_TS="$(echo "$4" | sed -e 's/:/ /; s,/, ,g')"

if [ "$L_TS" != "" ] && [ "$NOW" = "" ]; then
    NOW=$(date +%s --date "$L_TS")
fi
NOW=${NOW:-$(date +%s)}

# All events update /seen/
if [ "$R_IP" != "" ]; then
    CHANGED=$(json_edit.py tree/status/host-"${HOST}".json \
        "status/${HOST}/seen/when" = "$NOW" \
        "status/${HOST}/seen/ip" = "$R_IP")
fi

# Custom functionality
case "$EVENT" in
    age-id)
	AGE_ID="$5"
        CHANGED=$(json_edit.py "$HOST_DIR"/009_automation.json \
            "age_id" = "$AGE_ID" )
	;;
    wg-key)
        # Sent URL-safe; "none" means the host left the mesh.
        WG_KEY="$(echo "$5" | tr -- '-_' '+/')"
        if [ "$5" = "none" ]; then
            CHANGED=$(json_edit.py "$HOST_DIR"/host.json \
                "g8r_hosts/${host_name}" remove "wg_key")
        elif echo "$WG_KEY" | grep -q -x '[A-Za-z0-9+/]\{43\}='; then
            CHANGED=$(json_edit.py "$HOST_DIR"/host.json \
                "g8r_hosts/${host_name}/wg_key" = "$WG_KEY")
        else
            echo "Bad WireGuard key from $HOST" >&2
            exit 3
        fi
        ;;
    drain)
        CHANGED=$(json_edit.py tree/status/host-"${HOST}".json \
            "status/${HOST}/drained/when" = "$NOW" \
            "status/${HOST}/drained/ip" = "$R_IP")
        ;;
    undrain)
        CHANGED=$(json_edit.py tree/status/host-"${HOST}".json \
            "status/${HOST}" rm "drained")
        ;;
esac

# All events get logged, except the seen event
if [ "$EVENT" != "seen" ]; then
    # shellcheck disable=SC2034
    CHANGED=$(json_edit.py tree/status/events.json \
        "LATEST/ANY" max "$NOW" \
        "LATEST/${EVENT}" max "$NOW" \
        "log" add "[$NOW, \"$HOST\", \"$EVENT\"]" \
        "log" bound "${g8r_eventlog_max:-50}" \
        "log" sort 1)
fi

cat <<tac
AUTOMATION: VARS_UPDATE
AUTOMATION: REBUILD
tac
