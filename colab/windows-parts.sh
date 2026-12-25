#!/bin/bash
# Makes the two things vm/windows-disk.sh needs for a disk that looks like one with Windows on it: a file system
# of NTFS and a boot program that says who it is. Nothing of Microsoft is in them.
#
# usage: windows-parts.sh [OUTDIR]      then copy OUTDIR to ~/.cache/hale/files/dual, which hale-registry serves
set -euo pipefail

out=${1:-/content/out/dual}
command -v mkntfs > /dev/null || apt-get install -y -qq ntfs-3g > /dev/null
[[ -d /usr/lib/grub/x86_64-efi ]] || apt-get install -y -qq grub-efi-amd64-bin grub-common > /dev/null
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
mkdir -p "$out"

truncate -s 96M "$work/ntfs.img"
mkntfs -F -Q -L Windows "$work/ntfs.img" > /dev/null
echo "Bu dosya kurulumdan sonra da burada olmali." > "$work/keep.txt"
ntfscp -q "$work/ntfs.img" "$work/keep.txt" keep.txt
zstd -q -f "$work/ntfs.img" -o "$out/ntfs.img.zst"

# After a moment it restarts, as if the person had enough of it. GRUB measures its clock at every start, and on a busy
# machine that goes wrong: 20 seconds have become 77.
printf 'echo\necho "  Burasi Windows. Acilis menusunden geldin."\nsleep 5\nreboot\n' > "$work/grub.cfg"
grub-mkstandalone -O x86_64-efi -o "$out/bootmgfw.efi" --modules="echo sleep reboot normal" \
    --install-modules="echo sleep reboot normal configfile" --locales= --fonts= --themes= "boot/grub/grub.cfg=$work/grub.cfg"
ls -l "$out"
