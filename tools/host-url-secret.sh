#!/bin/bash
[ "${G8R_DEBUG:-n}" != "n" ] && set -x
set -euo pipefail
G8R_HOME="${G8R_HOME:-$(cd "$(dirname "$0")"/.. && pwd)}"
cd "$G8R_HOME"
PATH="$G8R_HOME:$G8R_HOME/tools:$PATH"
export PATH G8R_HOME

# Usage:
#   host-url-secret.sh <host-dir>          # print the host's URL secret
#   host-url-secret.sh -r <secret>         # print the host-dir it belongs to
#   host-url-secret.sh -m                  # print "<secret> <host-dir>" lines
#   host-url-secret.sh -n <host-dir> [<secret>]  # store a (new) secret
#
# <host-dir> is relative to tree/: hosts-<domain>/host-<type>-<name>
#
# The URL secret names the host's directory on the web server. It is kept
# age-encrypted in <host-dir>/url-secret.age, to the domain's
# secrets-rcpts.txt (as for `g8r secrets`), so tree/ can be shared.
# Decrypted secrets are cached in build/.url-secrets (mode 600), which is
# rebuilt whenever an url-secret.age file is added, changed or removed.

CACHE=build/.url-secrets
KEY="${G8R_AGE_KEY:-$HOME/.ssh/id_ed25519}"

# Changes when any secret file is added, removed or changed.
state() {
    find tree -mindepth 3 -maxdepth 3 -path 'tree/hosts-*/*/url-secret.age' \
        -printf '%p %T@ %s\n' | sort | md5sum | cut -d' ' -f1
}

refresh() {
    local st
    st=$(state)
    if [ -e "$CACHE" ] && [ "$(head -1 "$CACHE")" = "# $st" ]; then
        return 0
    fi
    mkdir -p build
    (
        umask 077
        echo "# $st"
        for f in tree/hosts-*/*/url-secret.age; do
            [ -e "$f" ] || continue
            hd=${f#tree/}
            hd=${hd%/url-secret.age}
            if ! s=$(age -d -i "$KEY" "$f"); then
                echo "Cannot decrypt: $f" >&2
                exit 1
            fi
            echo "$s $hd"
        done
    ) >"$CACHE.tmp"
    mv -f "$CACHE.tmp" "$CACHE"
}

case "${1:-}" in
    -m)
        refresh
        grep -v '^#' "$CACHE" || true
        ;;
    -r)
        [ "${2:-}" = "" ] && exit 1
        refresh
        awk -v s="$2" '$1 == s {print $2; f=1} END {exit !f}' "$CACHE"
        ;;
    -n)
        hd="${2:-}"
        [ -d "tree/$hd" ] || { echo "No such host-dir: $hd" >&2; exit 1; }
        secret="${3:-}"
        if [ "$secret" = "" ]; then
            # Published as <type>-<name>-<random>, without the host- prefix.
            secret="$(basename "$hd" | sed -e 's/^host-//')-$(python3 -c \
                'import os,base64;print(str(base64.urlsafe_b64encode(os.urandom(16)),"utf-8")[:12])')"
        fi
        rcpt="tree/$(dirname "$hd")/secrets-rcpts.txt"
        [ -e "$rcpt" ] || cp "$KEY.pub" "$rcpt"
        echo "$secret" | age -a -R "$rcpt" -o "tree/$hd/url-secret.age"
        ;;
    "" | -*)
        sed -n '9,16p' "$0" | cut -c3- >&2
        exit 1
        ;;
    *)
        refresh
        awk -v d="${1%/}" '$2 == d {print $1; f=1} END {exit !f}' "$CACHE" \
            || { echo "No URL secret for: $1" >&2; exit 1; }
        ;;
esac
