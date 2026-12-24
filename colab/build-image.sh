#!/bin/bash
# Build the system image on the build machine and save it as an OCI layout.
#
# usage: build-image.sh [--no-pack] [PART...]      without names: everything in image/parts.txt
#   needs  /content/src/image       the image repository
#          /content/parts/PART      what "make install DESTDIR=" of another repository produced
#   makes  /content/ram/image       the finished tree, checked by tests/image.sh
#          /content/out/oci         the image, layers compressed with zstd, tag "hale"
# The package step is kept in /content/ram/pkgs and repeated only when its lists or the base change.
set -euo pipefail

here=$(dirname "$(realpath "$0")")
src=/content/src/image ram=/content/ram out=/content/out pack=1
if [[ ${1:-} == --no-pack ]]; then pack=0; shift; fi
all=($(grep -v '^#' "$src/parts.txt")) parts=("$@") incomplete=
if ((${#parts[@]} == 0)); then parts=("${all[@]}"); fi
for part in "${all[@]}"; do [[ " ${parts[*]} " == *" $part "* ]] || incomplete+="$part "; done
if [[ $incomplete ]]; then echo "for tests only, without: $incomplete"; fi
say() { printf '\n== %s (%ss)\n' "$*" "$SECONDS"; }
inside() { bash "$here/in-root.sh" "$ram/image" -b "$src:/ctx" "$@"; }

say "base image"; bash "$here/prepare-base.sh"
base_id=$(cat /content/work/base.digest)
want=$(cat "$src"/packages/*.txt "$src/build/10-packages.sh" <(echo "$base_id") | sha256sum | cut -c1-16)
if [[ $(cat "$ram/pkgs.id" 2>/dev/null) != "$want" ]]; then
    say "installing packages"
    rm -rf "$ram/pkgs" "$ram/pkgs.id"
    cp -a "$ram/base" "$ram/pkgs"
    rm -rf "$ram/pkgs/sysroot/ostree"  # the base's own object store; our layers are plain files
    mkdir -p /content/dnfcache
    # The list of packages notes when each was installed. With the date of the base it stays the same as long as they do.
    epoch=$(date -d "$(skopeo inspect --config "dir:/content/work/base" | jq -r .created)" +%s)
    DNF_CACHE=/content/dnfcache bash "$here/in-root.sh" "$ram/pkgs" -b "$src:/ctx" env SOURCE_DATE_EPOCH="$epoch" /ctx/build/10-packages.sh > /content/jobs/packages.log 2>&1 \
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
# systemd-hwdb cannot finish its file in the memory file system of this machine, so it works in a folder on the disk.
libs=$ram/image/usr/lib64 devices=/content/work/hwdb
rm -rf "$devices"; mkdir -p "$devices"/{etc,usr/lib}/udev
cp -r "$ram/image/usr/lib/udev/hwdb.d" "$devices/usr/lib/udev/"
"$libs/ld-linux-x86-64.so.2" --library-path "$libs/systemd:$libs" "$ram/image/usr/bin/systemd-hwdb" update --usr --root="$devices"
install -m444 "$devices/usr/lib/udev/hwdb.bin" "$ram/image/usr/lib/udev/hwdb.bin"
rm -f "$ram/image/etc/udev/hwdb.bin"
say "initramfs"; inside /ctx/build/30-initramfs.sh > /content/jobs/initramfs.log 2>&1 || { tail -30 /content/jobs/initramfs.log; exit 1; }
tail -1 /content/jobs/initramfs.log
say "checks"; inside env HALE_INCOMPLETE="$incomplete" /ctx/tests/image.sh
say "finishing"; inside env HALE_LINT=0 /ctx/build/40-finish.sh
say "lint"; bash "$here/lint.sh" "$ram/image"

if ((pack)); then
    say "layers"
    # The files of the image repository are one more part: os-release among them changes with every version.
    own=("${parts[@]/#//content/parts/}" "$src/rootfs")
    rm -rf "$ram/rest"; cp -al "$ram/image" "$ram/rest"
    python3 -I "$here/part-layers.py" leave-out "$ram/rest" "${own[@]}"
    rm -rf "$out/raw"; mkdir -p "$out"
    skopeo inspect --config "dir:/content/work/base" | jq -c '.config | del(.Labels["org.opencontainers.image.version"])' > "$out/config.json"
    # Many layers, so that a package that changed takes few others along. The tool also asks how often a package has changed
    # up to a day, and puts those that change alike together. That day never changes, or the layers would be mixed anew
    # with every month that passes and people would download programs in which nothing is new. It is the day Fedora 45 came out;
    # part-layers.py writes the true date into the image.
    epoch=$(date -u -d 2026-11-03 +%s)
    # The layering tool only reads files and asks rpm, so it runs with Fedora's own libraries and
    # without the slow file system translation.
    libs=$ram/base/usr/lib64
    mkdir -p "$out/bin"
    printf '#!/bin/bash\nexport RPM_CONFIGDIR=%s\nexec %s --library-path %s %s "$@"\n' \
        "$ram/base/usr/lib/rpm" "$libs/ld-linux-x86-64.so.2" "$libs" "$ram/base/usr/bin/rpm" > "$out/bin/rpm"
    chmod +x "$out/bin/rpm"
    PATH=$out/bin:$PATH "$libs/ld-linux-x86-64.so.2" --library-path "$libs" "$ram/base/usr/bin/chunkah" build \
        --rootfs "$ram/rest" --config "$out/config.json" \
        --prune /sysroot/ --label ostree.commit- --label ostree.final-diffid- --label rpmostree.inputhash- \
        --label "ostree.linux=$(ls "$ram/image/usr/lib/modules")" --label org.opencontainers.image.title=Hale --label "org.opencontainers.image.version=$(. "$ram/image/usr/lib/os-release"; echo "$VERSION")" \
        --max-layers 200 --skip-special-files --source-date-epoch "$epoch" -t hale -o "oci:$out/raw" 2>&1 | tail -3
    python3 -I "$here/part-layers.py" add "$out/raw" "$ram/image" "${own[@]}"
    rm -rf "$ram/rest"
    say "compressing"
    # Copying over the previous result reuses every layer that did not change.
    skopeo copy -q --dest-compress-format zstd --dest-compress-level "${LEVEL:-9}" "oci:$out/raw:hale" "oci:$out/oci:hale"
    rm -rf "$out/raw"
    python3 -I "$here/prune-layout.py" "$out/oci"
    skopeo inspect "oci:$out/oci:hale" | jq -r '"image \(.Digest)  layers \(.Layers|length)  size \([.LayersData[].Size]|add/1048576|floor) MiB"'
fi
say "done"
