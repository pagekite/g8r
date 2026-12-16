#!/bin/bash
[ "${G8R_DEBUG:-n}" != "n" ] && set -x
set -euo pipefail
G8R_HOME="${G8R_HOME:-$(cd "$(dirname "$0")"/.. && pwd)}"
cd "$G8R_HOME"
PATH="$G8R_HOME:$G8R_HOME/tools:$PATH"
export PATH G8R_HOME

# Usage: wireguard-governator.sh <domain>
#
# Puts the Governator in the domain's WireGuard mesh, at <net>::1.
# The private key stays in private/wireguard/; the public key and the
# Governator's listening port go in the domain's 009_automation.json,
# so every host adds the Governator as a peer once it updates.
# Rerun after hosts join, to add them as peers here too.

DOMAIN="${1:-}"
DDIR="tree/hosts-$DOMAIN"
if [ "$DOMAIN" = "" ] || [ ! -d "$DDIR" ]; then
    cat "$G8R_HOME/docs/help/wireguard.txt" >&2
    exit 1
fi
if ! command -v wg >/dev/null; then
    echo "Please install wireguard-tools first." >&2
    exit 1
fi

KEY="private/wireguard/$DOMAIN.key"
if [ ! -s "$KEY" ]; then
    (umask 077 && mkdir -p private/wireguard && wg genkey >"$KEY")
fi
PUB="$(wg pubkey <"$KEY")"

# Each domain is a separate interface here, so each needs its own port.
PORT="$(jq -r '.g8r_wireguard_governator.port // empty' "$DDIR/009_automation.json")"
if [ "$PORT" = "" ]; then
    USED="$(jq -r '.g8r_wireguard_governator.port // empty' \
        tree/hosts-*/009_automation.json | sort -n)"
    PORT=51820
    while echo "$USED" | grep -q -x "$PORT"; do
        PORT=$((PORT + 1))
    done
fi

json_edit.py "$DDIR/009_automation.json" \
    "g8r_wireguard_governator/key" = "$PUB" \
    "g8r_wireguard_governator/port" = "$PORT" >/dev/null
[ -e "$DDIR/wireguard-governator.jinja-sh" ] \
    || ln -s ../recipes/wireguard-governator.jinja-sh "$DDIR/"

G8R_LOCK_WAIT=y g8r make
echo "About to configure WireGuard - sudo may prompt for a password." >&2
sudo "build/hosts-$DOMAIN/wireguard-governator.sh"

cat <<tac >&2
The Governator is $(grep -o 'fd[0-9a-f:]*::1' "build/hosts-$DOMAIN/wireguard-governator.sh" | head -1)
in the $DOMAIN mesh, listening on UDP port $PORT.
Hosts add it as a peer when they next update (g8r update -d $DOMAIN),
if the update has been published.
tac
