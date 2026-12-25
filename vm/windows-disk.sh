#!/bin/bash
# Turns the empty disk of a test machine into one with Windows on it, the way Microsoft's installer lays it
# out, with free space behind it. For test-install.sh -p; runs as root on Hale's medium.
# The parts come from colab/windows-parts.sh and are served by hale-registry below /files/dual.
# With the word "after", in the installed Hale, it looks whether all of this Windows is as it was.
set -euo pipefail

disk=/dev/vda from=http://10.0.2.2:5000/files/dual
before=/mnt/EFI/Microsoft/before  # what it was like; the disk itself brings that along

# What Hale has to leave alone: the partitions and all that is in them, the files that start Windows, and its
# entry in the list of the firmware. That one is compared as it is stored, with two bytes for every letter: the
# efibootmgr of a newer Hale may say the same thing in other words than the one of the medium.
look() {
    sfdisk -d $disk | grep -E "^(label-id|${disk}[1-4])"
    sha256sum ${disk}[2-4]
    (cd /mnt/EFI && find . -type f ! -path './fedora/*' ! -path ./Microsoft/before -exec sha256sum {} + | sort -k 2)
    if [[ -d /sys/firmware/efi ]]; then grep -la 'W.i.n.d.o.w.s' /sys/firmware/efi/efivars/Boot0* | xargs sha256sum; fi
}
if [[ ${1:-} == after ]]; then
    mount ${disk}1 /mnt
    trap 'umount /mnt' EXIT
    look | diff $before -
    echo "Windows is as it was"
    exit
fi

total=$(blockdev --getsize64 $disk)
sector=$(((total / 1048576 - 501) * 2048))
sfdisk -q $disk <<TABLE
label: gpt
size=100MiB, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="EFI system partition"
size=16MiB, type=E3C9E316-0B5C-4DB8-817D-F92DF00215AE, name="Microsoft reserved partition"
size=4GiB, type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7, name="Basic data partition"
start=$sector, size=500MiB, type=DE94BBA4-06D1-4D40-A16A-BFD50179D6AC
TABLE
udevadm settle
mkfs.fat -F 32 ${disk}1 > /dev/null
curl -fsS $from/ntfs.img.zst | zstd -dc | dd of=${disk}3 bs=1M conv=fsync status=none
mount ${disk}1 /mnt
mkdir -p /mnt/EFI/Microsoft/Boot /mnt/EFI/Boot
curl -fsS $from/bootmgfw.efi -o /mnt/EFI/Microsoft/Boot/bootmgfw.efi
cp /mnt/EFI/Microsoft/Boot/bootmgfw.efi /mnt/EFI/Boot/bootx64.efi
if [[ -d /sys/firmware/efi ]]; then
    efibootmgr -q -c -d $disk -p 1 -L "Windows Boot Manager" -l '\EFI\Microsoft\Boot\bootmgfw.efi'
fi
udevadm settle
look | tee $before
umount /mnt
lsblk -o NAME,SIZE,FSTYPE,LABEL,PARTLABEL $disk
