#!/bin/bash
# Try Hale in a window on this computer: installs from the medium into a new virtual disk, or starts
# the disk that is already installed.
#
# usage: try.sh [--new] [--bios]      --new throws the installed disk away and installs again
#
# Needs qemu with its GTK window, OVMF, and the large medium in ~/.cache/hale/iso/hale-full.iso. That one
# carries the whole system, so nothing has to be published or served for it.
set -euo pipefail

tools=$(dirname "$(dirname "$(realpath "$0")")")
cache=${XDG_CACHE_HOME:-$HOME/.cache}/hale
disk=$cache/vm/try.qcow2 new=0 flags=()
for word in "$@"; do
    case $word in
        --new) new=1 ;;
        --bios) flags+=(-bios) ;;
        *) sed -n '2,8s/^# \{0,1\}//p' "$0"; exit 64 ;;
    esac
done

[[ -x $tools/build/hale-vm ]] || make -C "$tools" build
medium=$cache/iso/hale-full.iso
[[ -s $medium ]] || { echo "try.sh: $medium is missing" >&2; exit 1; }

mkdir -p "$cache/vm"
# Half of the memory that is free, at least what Hale needs, at most what it recommends.
free=$(awk '/^MemAvailable/ {print int($2 / 1024)}' /proc/meminfo)
memory=$((free / 2)); ((memory >= 3072)) || memory=3072; ((memory <= 8192)) || memory=8192

if ((new)); then rm -f "$disk"; fi
# The medium stays in the drive: the machine only starts from it while the disk holds no system.
"$tools/build/hale-vm" -n try start -window -gl -mem "$memory" -cpus 4 -disk "$disk:40G" \
    -iso "$medium" -disk-first "${flags[@]}"
echo "Hale is starting in a window. To stop it:  $tools/build/hale-vm -n try stop"
