#!/bin/bash
[ "${G8R_DEBUG:-n}" != "n" ] && set -x
set -euo pipefail
G8R_HOME="${G8R_HOME:-$(cd "$(dirname "$0")"/.. && pwd)}"
cd "$G8R_HOME"
PATH="$G8R_HOME:$G8R_HOME/tools:$PATH"
export PATH G8R_HOME

# Mirror tree/ into build/: real directories, and a relative symlink to
# the tree/ path of every file or symlink. make runs in build/, so
# everything it generates stays out of tree/. Generated files are the
# only regular files in build/. tree/ must not contain a Makefile, so
# nobody builds there by accident; build/Makefile is created here.

mkdir -p build

# State files that templates read but automations only create later.
# A missing input is rebuilt on every make, so start with empty ones
# (templates treat a missing file as {} anyway).
mkdir -p tree/status
for f in tree/status/summary.json tree/status/events.json \
    tree/status/metrics.json tree/manifest-backups.json; do
    [ -e "$f" ] || echo '{}' >"$f"
done

# A new or removed source makes make recompute dependencies.
changed() {
    touch build/.depend.up
}

# Points build/<path> at <target> (relative to G8R_HOME) with a relative
# link, so a copied or moved checkout never reads the original tree/.
# Replaces whatever is there if it points anywhere else.
link() {
    local path="$1" target="$2" ups
    ups=$(echo "$path" | tr -cd / | sed -e 's|/|../|g')
    if [ "$(readlink "build/$path" || true)" != "../$ups$target" ]; then
        rm -f "build/$path"
        ln -s "../$ups$target" "build/$path"
        changed
    fi
}

# Directories (and their generated files) that left tree/
(cd build && find . -mindepth 1 -type d | sort -r) | while read -r d; do
    if [ ! -d "tree/$d" ] || [ -L "tree/$d" ]; then
        rm -rf "build/${d:?}"
        changed
    fi
done

# Links to sources that left tree/, or that are now directories
(cd build && find . -type l ! -path ./Makefile) | while read -r l; do
    if [ ! -e "build/$l" ] || { [ -d "tree/$l" ] && [ ! -L "tree/$l" ]; }; then
        rm -f "build/$l"
        changed
    fi
done

(cd tree && find . -mindepth 1 -type d) | while read -r d; do
    if [ ! -d "build/$d" ]; then
        mkdir -p "build/$d"
        changed
    fi
done

(cd tree && find . ! -type d ! -name Makefile) | while read -r f; do
    # Dangling links in tree/ would be removed and re-added every run.
    # A regular file in its place is stale output; link() replaces it.
    link "${f#./}" "tree/${f#./}"
done

link Makefile tools/g8r.makefile
