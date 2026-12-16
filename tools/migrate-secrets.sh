#!/bin/bash
[ "${G8R_DEBUG:-n}" != "n" ] && set -x
set -euo pipefail
G8R_HOME="${G8R_HOME:-$(cd "$(dirname "$0")"/.. && pwd)}"
cd "$G8R_HOME"
PATH="$G8R_HOME:$G8R_HOME/tools:$PATH"
export PATH G8R_HOME

# Usage: migrate-secrets.sh [-n]
#
# Moves host URL secrets out of tree/ directory names, once:
#
#   tree/hosts-<domain>/<type>-<name>-<random>/  ->  .../host-<type>-<name>/
#
# Each host keeps its secret (so hosts need no new bootstrap), stored
# age-encrypted in url-secret.age. State keyed by the secret is re-keyed
# by the host's FQDN: tree/status/, private/backups/, the manifests,
# canary links, and `#host=` sections in each domain's secrets.age.
# Rerunning skips hosts that are already migrated. -n shows what would
# be done. Run `g8r make` and `g8r publish -a` afterwards.

DRY_RUN=n
[ "${1:-}" = "-n" ] && DRY_RUN=y && shift
if [ "${1:-}" != "" ]; then
    sed -n '9,21p' "$0" | cut -c3- >&2
    exit 1
fi

run() {
    echo "  $*" >&2
    [ "$DRY_RUN" = "y" ] || "$@"
}

# Rename key $2 to $3 in object $1 of a JSON file.
rekey() {
    local f="$1" path="$2" old="$3" new="$4"
    [ -e "$f" ] || return 0
    jq -e --arg o "$old" "$path | has(\$o)" "$f" >/dev/null 2>&1 || return 0
    echo "  $f: $path: $old -> $new" >&2
    [ "$DRY_RUN" = "y" ] && return 0
    jq --indent 2 --arg o "$old" --arg n "$new" \
        "$path |= with_entries(if .key == \$o then .key = \$n else . end)" \
        "$f" >"$f.tmp"
    mv -f "$f.tmp" "$f"
}

# Same lock as `g8r make` and `g8r publish`.
mkdir -p build
exec 9>>build/.lock
if ! flock -n 9; then
    echo "Busy, another build or publish is running: $(cat build/.lock)" >&2
    exit 1
fi
echo "pid $$: migrate-secrets" >build/.lock

mkdir -p tree/status
MIGRATED=""
for json in tree/hosts-*/*/host.json; do
    [ -e "$json" ] || continue
    old_dir=$(dirname "$json")
    ddir=$(dirname "$old_dir")
    domain=${ddir#tree/hosts-}
    name=$(jq -r '.g8r_hosts|keys[0]' "$json")
    type=$(jq -r --arg n "$name" '.g8r_hosts[$n].type // empty' "$json")
    old_secret=$(jq -r --arg n "$name" '.g8r_hosts[$n].secret // empty' "$json")
    new_dir="$ddir/host-${type:?no type in $json}-$name"
    # Directories without the random part hold no secret to keep.
    if [ "$old_secret" = "" ] && [ "$old_dir" != "$new_dir" ] \
            && [ "$old_dir" != "$ddir/$type-$name" ]; then
        old_secret=$(basename "$old_dir")
    fi
    fqdn="$name.$domain"

    if [ "$old_dir" = "$new_dir" ] && [ -e "$new_dir/url-secret.age" ]; then
        continue
    fi
    if [ "$old_dir" != "$new_dir" ] && [ -e "$new_dir" ]; then
        echo "Cannot migrate $fqdn: $new_dir exists" >&2
        exit 1
    fi
    echo "Migrating $fqdn: $old_dir -> $new_dir" >&2

    [ "$old_dir" != "$new_dir" ] && run mv "$old_dir" "$new_dir"
    [ "$DRY_RUN" = "y" ] && new_dir="$old_dir"
    if [ ! -e "$new_dir/url-secret.age" ]; then
        if [ "$old_secret" = "" ]; then
            echo "  ${new_dir#tree/}/url-secret.age (new secret)" >&2
        else
            echo "  ${new_dir#tree/}/url-secret.age (keeping the secret)" >&2
        fi
        [ "$DRY_RUN" = "y" ] \
            || host-url-secret.sh -n "${new_dir#tree/}" "$old_secret"
    fi
    if grep "^host_g8r_secret=" "$new_dir/000_base.vars" 2>/dev/null | grep -q -v "@G8R_URL_SECRET@"; then
        run sed -i -e "s/^host_g8r_secret=.*/host_g8r_secret='@G8R_URL_SECRET@'/" \
            "$new_dir/000_base.vars"
    fi
    for f in "$new_dir/host.json" "$ddir/hosts.json" "$ddir/009_automation.json"; do
        if [ -e "$f" ] && jq -e --arg n "$name" '.g8r_hosts[$n]|has("secret")' "$f" >/dev/null 2>&1; then
            run json_edit.py "$f" "g8r_hosts/$name" remove secret >/dev/null
        fi
    done

    if [ "$old_secret" = "" ]; then
        MIGRATED="$MIGRATED $fqdn"
        continue
    fi

    for c in tree/canaries/*; do
        if [ -L "$c" ] && [ "$(basename "$(readlink "$c")")" = "$old_secret" ]; then
            run rm -f "$c"
            run ln -s "../${new_dir#tree/}" \
                "tree/canaries/$type-$name.$domain"
        fi
    done

    if [ -e "tree/status/host-$old_secret.json" ]; then
        rekey "tree/status/host-$old_secret.json" .status "$old_secret" "$fqdn"
        run mv "tree/status/host-$old_secret.json" "tree/status/host-$fqdn.json"
    fi
    rekey tree/status/summary.json .status "$old_secret" "$fqdn"
    if [ -e tree/status/events.json ] \
            && jq -e --arg o "$old_secret" '[.log[]?|select(.[1] == $o)]|length > 0' \
                tree/status/events.json >/dev/null; then
        echo "  tree/status/events.json: log: $old_secret -> $fqdn" >&2
        if [ "$DRY_RUN" = "n" ]; then
            jq --indent 2 --arg o "$old_secret" --arg n "$fqdn" \
                '.log |= map(if .[1] == $o then .[1] = $n else . end)' \
                tree/status/events.json >tree/status/events.json.tmp
            mv -f tree/status/events.json.tmp tree/status/events.json
        fi
    fi

    if [ -d "private/backups/$old_secret" ]; then
        rekey "private/backups/$old_secret/manifest.json" .g8r_backups "$old_secret" "$fqdn"
        run mv "private/backups/$old_secret" "private/backups/$fqdn"
    fi
    rekey tree/manifest-backups.json .g8r_backups "$old_secret" "$fqdn"

    MIGRATED="$MIGRATED $fqdn"
done

# Per-host sections of secrets.age are named by host now. Checked on
# every run, so an interrupted run can be finished by running again.
for ddir in tree/hosts-*; do
    [ -e "$ddir/secrets.age" ] || continue
    SED=()
    for json in "$ddir"/*/host.json; do
        [ -e "$json" ] || continue
        hd=$(dirname "${json#tree/}")
        name=$(jq -r '.g8r_hosts|keys[0]' "$json")
        if [ "$DRY_RUN" = "y" ] && [ ! -e "tree/$hd/url-secret.age" ]; then
            old_secret=$(basename "$hd")
        else
            old_secret=$(host-url-secret.sh "$hd")
        fi
        SED+=(-e "s/^\\(#\\+ *host=\\)$old_secret\$/\\1$name/")
    done
    [ ${#SED[@]} = 0 ] && continue
    OLD=$(age -d -i "${G8R_AGE_KEY:-$HOME/.ssh/id_ed25519}" "$ddir/secrets.age")
    NEW=$(echo "$OLD" | sed "${SED[@]}")
    [ "$OLD" = "$NEW" ] && continue
    echo "  $ddir/secrets.age: #host= sections renamed" >&2
    MIGRATED="$MIGRATED $ddir/secrets.age"
    [ "$DRY_RUN" = "y" ] && continue
    echo "$NEW" | age -a -R "$ddir/secrets-rcpts.txt" -o "$ddir/secrets.age.new"
    mv -f "$ddir/secrets.age.new" "$ddir/secrets.age"
done

if [ "$MIGRATED" = "" ]; then
    echo "Nothing to migrate." >&2
elif [ "$DRY_RUN" = "y" ]; then
    echo "Dry run, nothing changed." >&2
else
    echo "Done. Now run: g8r make && g8r diff && g8r publish -a" >&2
fi
