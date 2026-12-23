#!/bin/bash
# Build the system image on the build machine and save it as an OCI layout.
#
# usage: build-image.sh [--no-pack] [PART...]
#   needs  /content/src/image       the image repository
#          /content/parts/PART      what "make install DESTDIR=" of another repository produced
#   makes  /content/ram/image       the finished tree, checked by tests/image.sh
#          /content/out/oci         the image, layers compressed with zstd, tag "hale"
# The package step is kept in /content/ram/pkgs and repeated only when its lists or the base change.
set -euo pipefail

here=$(dirname "$(realpath "$0")")
src=/content/src/image ram=/content/ram out=/content/out pack=1
if [[ ${1:-} == --no-pack ]]; then pack=0; shift; fi
parts=("$@")
say() { printf '\n== %s (%ss)\n' "$*" "$SECONDS"; }
inside() { bash "$here/in-root.sh" "$ram/image" -b "$src:/ctx" "$@"; }

base_id=$(cat /content/work/base.digest)
want=$(cat "$src"/packages/*.txt "$src/build/10-packages.sh" <(echo "$base_id") | sha256sum | cut -c1-16)
if [[ $(cat "$ram/pkgs.id" 2>/dev/null) != "$want" ]]; then
    say "installing packages"
    rm -rf "$ram/pkgs" "$ram/pkgs.id"
    cp -a "$ram/base" "$ram/pkgs"
    rm -rf "$ram/pkgs/sysroot/ostree"  # the base's own object store; our layers are plain files
    mkdir -p /content/dnfcache
    DNF_CACHE=/content/dnfcache bash "$here/in-root.sh" "$ram/pkgs" -b "$src:/ctx" /ctx/build/10-packages.sh > /content/jobs/packages.log 2>&1 \
        || { tail -30 /content/jobs/packages.log; exit 1; }
    echo "$want" > "$ram/pkgs.id"
fi

say "assembling"
rm -rf "$ram/image" "$ram/image.side"
cp -a "$ram/pkgs" "$ram/image"
for part in "${parts[@]}"; do
    [[ -d /content/parts/$part ]] || { echo "no such part: $part" >&2; exit 1; }
    [[ -z $(ls -A "/content/parts/$part" | grep -vxE 'usr|etc') ]] || { echo "$part installs outside /usr and /etc" >&2; exit 1; }
    tar -C "/content/parts/$part" --owner=0 --group=0 -cf - . | tar -C "$ram/image" --keep-directory-symlink -xpf -
    echo "added $part"
done

say "settings"; inside /ctx/build/20-system.sh
say "initramfs"; inside /ctx/build/30-initramfs.sh > /content/jobs/initramfs.log 2>&1 || { tail -30 /content/jobs/initramfs.log; exit 1; }
tail -1 /content/jobs/initramfs.log
say "checks"; inside /ctx/tests/image.sh
say "finishing"; inside env HALE_LINT=0 /ctx/build/40-finish.sh
say "lint"; bash "$here/lint.sh" "$ram/image"

if ((pack)); then
    say "layers"
    rm -rf "$out/raw" "$out/new"; mkdir -p "$out"
    skopeo inspect --config "dir:/content/work/base" | jq -c '.config | del(.Labels["org.opencontainers.image.version"])' > "$out/config.json"
    bash "$here/in-root.sh" "$ram/base" -b "$ram/image:/rootfs" -b "$out:/out" chunkah build --rootfs /rootfs --config /out/config.json \
        --prune /sysroot/ --label ostree.commit- --label ostree.final-diffid- --label rpmostree.inputhash- \
        --label "ostree.linux=$(ls "$ram/image/usr/lib/modules")" --label org.opencontainers.image.title=Hale --label org.opencontainers.image.version=0.1 \
        --max-layers 96 --skip-special-files --source-date-epoch "$(date +%s)" -t hale -o oci:/out/raw
    say "compressing"
    skopeo copy -q --dest-compress-format zstd --dest-compress-level 9 "oci:$out/raw:hale" "oci:$out/new:hale"
    rm -rf "$out/oci" "$out/raw"; mv "$out/new" "$out/oci"
    skopeo inspect "oci:$out/oci:hale" | jq -r '"image \(.Digest)  layers \(.Layers|length)  size \([.LayersData[].Size]|add/1048576|floor) MiB"'
fi
say "done"
