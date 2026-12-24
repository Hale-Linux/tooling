#!/bin/bash
# Turns the empty disk of a test machine into one with Windows on it, the way Microsoft's installer lays it
# out, with free space behind it. For test-install.sh -p; runs as root on Hale's medium.
# The parts come from colab/windows-parts.sh and are served by hale-registry below /files/dual.
set -euo pipefail

disk=/dev/vda from=http://10.0.2.2:5000/files/dual
total=$(blockdev --getsize64 $disk)
sector=$(((total / 1048576 - 501) * 2048))
sfdisk -q $disk <<TABLE
label: gpt
size=100MiB, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="EFI system partition"
size=16MiB, type=E3C9E316-0B5C-4DB8-817D-F92DF00215AE, name="Microsoft reserved partition"
size=12GiB, type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7, name="Basic data partition"
start=$sector, size=500MiB, type=DE94BBA4-06D1-4D40-A16A-BFD50179D6AC
TABLE
udevadm settle
mkfs.fat -F 32 ${disk}1 > /dev/null
curl -fsS $from/ntfs.img.zst | zstd -dc | dd of=${disk}3 bs=1M conv=fsync status=none
mount ${disk}1 /mnt
mkdir -p /mnt/EFI/Microsoft/Boot /mnt/EFI/Boot
curl -fsS $from/bootmgfw.efi -o /mnt/EFI/Microsoft/Boot/bootmgfw.efi
cp /mnt/EFI/Microsoft/Boot/bootmgfw.efi /mnt/EFI/Boot/bootx64.efi
umount /mnt
if [[ -d /sys/firmware/efi ]]; then
    efibootmgr -q -c -d $disk -p 1 -L "Windows Boot Manager" -l '\EFI\Microsoft\Boot\bootmgfw.efi'
fi
udevadm settle
# To compare after the installation: nothing of this may change.
{ sfdisk -d $disk | grep -E "^${disk}[1-4]"; head -c 96M ${disk}3 | sha256sum; sha256sum < ${disk}4; } | tee /run/windows.before
lsblk -o NAME,SIZE,FSTYPE,LABEL,PARTLABEL $disk
