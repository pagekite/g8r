#!/bin/bash
[ "${G8R_DEBUG:-n}" != "n" ] && set -x
set -euo pipefail
G8R_HOME="${G8R_HOME:-$(cd "$(dirname "$0")"/.. && pwd)}"
cd "$G8R_HOME"
PATH="$G8R_HOME:$G8R_HOME/tools:$PATH"
export PATH G8R_HOME

# Usage: wireguard-peer.sh <domain> peer <name> [<public-key>]
#        wireguard-peer.sh <domain> rm-peer <name>
#
# Extra peers (an admin's machine, say) are listed in the domain's
# g8r_wireguard_peers (002_config.json). Hosts and the Governator accept
# them; they connect out, so need no fixed address. `peer` prints a
# wg-quick config for the peer, with a placeholder for its private key.

DOMAIN="${1:-}"
CMD="${2:-}"
NAME="${3:-}"
KEY="${4:-}"
CONF="tree/hosts-$DOMAIN/002_config.json"
if [ ! -e "$CONF" ] || [ "$NAME" = "" ] \
        || ! echo "$NAME" | grep -q -x '[a-z0-9][a-z0-9-]*'; then
    cat "$G8R_HOME/docs/help/wireguard.txt" >&2
    exit 1
fi

case "$CMD" in
    peer)
        # Peers share the address space (and names) with hosts.
        if g8r host-dir "$NAME.$DOMAIN" >/dev/null 2>&1; then
            echo "A host is already called $NAME.$DOMAIN" >&2
            exit 1
        fi
        if [ "$KEY" != "" ]; then
            if ! echo "$KEY" | grep -q -x '[A-Za-z0-9+/]\{43\}='; then
                echo "Not a WireGuard public key: $KEY" >&2
                exit 1
            fi
            json_edit.py "$CONF" "g8r_wireguard_peers/$NAME/key" = "$KEY" >/dev/null
            echo "Added $NAME.wg.$DOMAIN. Now: g8r make, g8r publish, and" >&2
            echo "g8r update -d $DOMAIN (and g8r wireguard $DOMAIN)." >&2
        elif ! jq -e --arg n "$NAME" '.g8r_wireguard_peers[$n]' "$CONF" >/dev/null; then
            echo "No such peer, give its public key to add it." >&2
            exit 1
        fi
        [ -e "build/hosts-$DOMAIN" ] || build-sync.sh
        # Rendered into the domain directory, so it gets the domain's vars.
        OUT="build/hosts-$DOMAIN/.g8r-tmp-$$.txt"
        trap 'rm -f "$OUT"' EXIT
        JINJATOOL_ROOT="$G8R_HOME/build" \
        JINJATOOL_VARS="000_base.vars:001_config.yml:002_config.json:009_automation.json" \
            jinjatool.py wg_peer="$NAME" "build/recipes/wireguard-peer.jinja-txt:$OUT"
        cat "$OUT"
        # Jinja drops the final newline; a saved config wants one.
        [ "$(tail -c1 "$OUT")" = "" ] || echo
        ;;
    rm-peer)
        json_edit.py "$CONF" "g8r_wireguard_peers" remove "$NAME" >/dev/null
        echo "Removed $NAME.wg.$DOMAIN. Now: g8r make, g8r publish, and" >&2
        echo "g8r update -d $DOMAIN (and g8r wireguard $DOMAIN)." >&2
        ;;
    *)
        cat "$G8R_HOME/docs/help/wireguard.txt" >&2
        exit 1
        ;;
esac
