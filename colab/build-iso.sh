#!/bin/bash
# Build the installation medium on the build machine.
#
# usage: build-iso.sh [PART...]
#   needs  /content/src/iso      the iso repository
#          /content/ram/base     an unpacked Fedora system with dnf5
#          /content/parts/PART   what "make install DESTDIR=" of another repository produced
#   makes  /content/out/hale.iso
# The package step is kept in /content/ram/live.pkgs and repeated only when its lists change.
set -euo pipefail

here=$(dirname "$(realpath "$0")")
src=/content/src/iso ram=/content/ram out=/content/out/hale.iso
say() { printf '\n== %s (%ss)\n' "$*" "$SECONDS"; }
mkdir -p /content/out

want=$(cat "$src"/packages.txt "$src"/prune.txt "$src/build/10-packages.sh" | sha256sum | cut -c1-16)
if [[ $(cat "$ram/live.id" 2>/dev/null) != "$want" ]]; then
    say "installing packages"
    base=$ram/base
    rm -rf "$ram/live.pkgs" "$ram/live.id" "$base/live" "$base/ctx"
    mkdir -p "$base/live/dev" "$base/ctx" "$base/var/cache/libdnf5"
    cp -a "$src/." "$base/ctx/"
    cp -L /etc/resolv.conf "$base/etc/resolv.conf"
    for node in "null 1 3" "zero 1 5" "random 1 8" "urandom 1 9"; do
        read -r name major minor <<< "$node"
        [[ -c $base/dev/$name ]] || { rm -f "$base/dev/$name"; mknod -m 666 "$base/dev/$name" c "$major" "$minor"; }
    done
    mknod -m 666 "$base/live/dev/null" c 1 3
    chroot "$base" /ctx/build/10-packages.sh /live > /content/jobs/live-packages.log 2>&1 || { tail -30 /content/jobs/live-packages.log; exit 1; }
    rm -rf "$base/live/dev/null" "$base/ctx"
    mv "$base/live" "$ram/live.pkgs"
    echo "$want" > "$ram/live.id"
fi

say "assembling"
rm -rf "$ram/live" "$ram/live.side"
cp -a "$ram/live.pkgs" "$ram/live"
for part in "$@"; do
    [[ -d /content/parts/$part ]] || { echo "no such part: $part" >&2; exit 1; }
    tar -C "/content/parts/$part" --owner=0 --group=0 -cf - . | tar -C "$ram/live" --keep-directory-symlink -xpf -
    echo "added $part"
done
bash "$here/in-root.sh" "$ram/live" -b "$src:/ctx" /ctx/build/20-system.sh > /content/jobs/live-system.log 2>&1 || { tail -30 /content/jobs/live-system.log; exit 1; }
du -sm "$ram/live" | cut -f1 | sed 's/$/ MiB unpacked/'

say "medium"
bash "$src/build/30-medium.sh" "$ram/live" "$out"
say "done"
