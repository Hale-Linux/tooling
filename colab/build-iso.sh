#!/bin/bash
# Build the installation medium on the build machine.
#
# usage: build-iso.sh [--full]
#   --full also makes /content/out/hale-full.iso, which carries the image from /content/out/oci
#   needs  /content/src/iso      the iso repository
#          /content/src/image    for the key that signs Hale's updates
#          /content/ram/base     an unpacked Fedora system with dnf5
#          /content/parts/       what "parts.sh brand boot installer tooling memo-package" made
#   makes  /content/out/hale.iso
# The package step is kept in /content/ram/live.pkgs and repeated only when its lists change. A medium that has a fault cannot be
# repaired once people have it, so it is looked through at the end, with tests/iso.sh of the iso repository.
set -euo pipefail

here=$(dirname "$(realpath "$0")")
src=/content/src/iso ram=/content/ram out=/content/out/hale.iso
say() { printf '\n== %s (%ss)\n' "$*" "$SECONDS"; }
mkdir -p /content/out
large=()
if [[ ${1:-} == --full ]]; then shift; large=(/content/out/oci /content/out/hale-full.iso); fi
(($# == 0)) || { sed -n '4,11s/^# \{0,1\}//p' "$0" >&2; exit 64; }
# Fixed, so that none is forgotten: without memo-package-medium the medium works, and only the page for signing in to a
# subscription fails.
parts=(boot installer tooling memo-package-medium)
for part in "${parts[@]}" brand; do
    [[ -d /content/parts/$part ]] || { echo "build-iso.sh: the part $part is missing" >&2; exit 1; }
done

want=$(cat "$src"/packages.txt "$src"/prune.txt "$src/build/10-packages.sh" | sha256sum | cut -c1-16)
if [[ $(cat "$ram/live.id" 2>/dev/null) != "$want" ]]; then
    say "installing packages"
    bash "$here/prepare-base.sh"
    host=$ram/live.host  # dnf5 runs in a copy, the base stays untouched for the image
    rm -rf "$ram/live.pkgs" "$ram/live.id" "$host"
    cp -a "$ram/base" "$host"
    mkdir -p "$host/live/dev" "$host/ctx" "$host/var/cache/libdnf5"
    cp -a "$src/." "$host/ctx/"
    cp -L --remove-destination /etc/resolv.conf "$host/etc/resolv.conf"
    for node in "null 1 3" "zero 1 5" "random 1 8" "urandom 1 9"; do
        read -r name major minor <<< "$node"
        [[ -c $host/dev/$name ]] || { rm -f "$host/dev/$name"; mknod -m 666 "$host/dev/$name" c "$major" "$minor"; }
    done
    mknod -m 666 "$host/live/dev/null" c 1 3
    chroot "$host" /ctx/build/10-packages.sh /live > /content/jobs/live-packages.log 2>&1 || { tail -30 /content/jobs/live-packages.log; exit 1; }
    rm -rf "$host/live/dev/null" "$host/live"/var/{cache,log,tmp}/* "$host/live/var/lib/dnf"
    mv "$host/live" "$ram/live.pkgs"
    rm -rf "$host"
    echo "$want" > "$ram/live.id"
fi

say "assembling"
rm -rf "$ram/live" "$ram/live.side"
cp -a "$ram/live.pkgs" "$ram/live"
for part in "${parts[@]}"; do
    tar -C "/content/parts/$part" --owner=0 --group=0 -cf - . | tar -C "$ram/live" --keep-directory-symlink -xpf -
    echo "added $part"
done
bash "$here/in-root.sh" "$ram/live" -b "$src:/ctx" /ctx/build/20-system.sh > /content/jobs/live-system.log 2>&1 || { tail -30 /content/jobs/live-system.log; exit 1; }
# The pictures that people choose for themselves; of brand nothing else is needed here.
avatars=usr/share/hale/avatars
[[ -s /content/parts/brand/$avatars/index.json ]] || { echo "build-iso.sh: the part brand with its pictures is missing" >&2; exit 1; }
mkdir -p "$ram/live/usr/share/hale"
cp -r --no-preserve=ownership "/content/parts/brand/$avatars" "$ram/live/usr/share/hale/"
# With Hale's key the installer may take a newer system from the internet than the one it carries; without it, never.
signing=/content/src/image/signing rules=$ram/live/usr/share/containers/policy.json
install -Dm644 "$signing/hale.pub" "$ram/live/usr/share/pki/containers/hale.pub"
install -Dm644 "$signing/hale.yaml" "$ram/live/usr/share/containers/registries.d/hale.yaml"
jq -f "$signing/policy.jq" "$rules" > "$rules.new"
mv "$rules.new" "$rules"
du -sm "$ram/live" | cut -f1 | sed 's/$/ MiB unpacked/'

say "medium"
bash "$src/build/30-medium.sh" "$ram/live" "$out" "${large[@]}"
for medium in "$out" "${large[@]:1}"; do
    say "checking ${medium##*/}"
    bash "$src/tests/iso.sh" "$medium"
done
say "done"
