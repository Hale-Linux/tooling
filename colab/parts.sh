#!/bin/bash
# Build repositories of Hale and collect what each one installs.
#
# usage: parts.sh NAME...
#   needs  /content/src/NAME      the repository, with a Makefile that follows core/CONTRACTS.md
#   makes  /content/parts/NAME    the result of its "make install DESTDIR="
#          /content/parts/NAME-medium   that of "make install-medium DESTDIR=", if it has one: for build-iso.sh
# They are built side by side; the log of each is /content/jobs/part-NAME.log.
set -euo pipefail

(($#)) || { echo "usage: parts.sh NAME..." >&2; exit 64; }
export HOME=/root
mkdir -p /content/parts /content/jobs

part() {
    local name=$1 new=/content/parts/.new-$1
    cd "/content/src/$name"
    # Where a build notes a date, it is the one of the source: the same source stays the same program.
    export SOURCE_DATE_EPOCH; SOURCE_DATE_EPOCH=$(git -c safe.directory='*' log -1 --format=%ct 2> /dev/null || date +%s)
    make build
    rm -rf "$new"
    make install DESTDIR="$new" PREFIX=/usr
    [[ -n $(find "$new" -type f -print -quit) ]] || { echo "nothing was installed"; return 1; }
    rm -rf "/content/parts/$name"
    mv "$new" "/content/parts/$name"
    # What of it belongs on the installation medium, where a repository makes a difference.
    if grep -q '^install-medium:' Makefile; then
        rm -rf "$new"
        make install-medium DESTDIR="$new" PREFIX=/usr
        rm -rf "/content/parts/$name-medium"
        mv "$new" "/content/parts/$name-medium"
    fi
}

declare -A running
for name in "$@"; do
    [[ $name =~ ^[a-z-]+$ && -f /content/src/$name/Makefile ]] || { echo "parts.sh: no repository $name" >&2; exit 1; }
    (set -e; part "$name") > "/content/jobs/part-$name.log" 2>&1 &
    running[$name]=$!
done
failed=0
for name in "${!running[@]}"; do
    if wait "${running[$name]}"; then
        printf '%-14s %5s MiB  %s files\n' "$name" "$(du -sm "/content/parts/$name" | cut -f1)" "$(find "/content/parts/$name" -type f | wc -l)"
    else
        failed=1
        echo "$name FAILED:"
        tail -15 "/content/jobs/part-$name.log"
    fi
done
exit "$failed"
