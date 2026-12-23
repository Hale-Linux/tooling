#!/bin/bash
# Installs Hale on a whole disk without the installer, for test machines only. Runs in the live system.
#
# usage: install-by-hand.sh DISK IMAGE [KERNEL_ARGUMENT...]
#   e.g. install-by-hand.sh /dev/vda 10.0.2.2:5000/hale-linux/hale:45 systemd.debug_shell=ttyS0
set -euo pipefail

disk=${1:?usage: install-by-hand.sh DISK IMAGE [KERNEL_ARGUMENT...]} image=${2:?} target=/run/target
shift 2
arguments=()
for argument in "$@"; do arguments+=(--karg "$argument"); done

mkdir -p /etc/containers/registries.conf.d "$target"
printf '[[registry]]\nlocation = "%s"\ninsecure = true\n' "${image%%/*}" > /etc/containers/registries.conf.d/50-test.conf

wipefs -qa "$disk"
sfdisk -q "$disk" <<'EOF'
label: gpt
size=1MiB, type=21686148-6449-6E6F-744E-656564454649, name=bios
size=1GiB, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name=efi
size=2GiB, type=BC13C2FF-59E6-4262-A352-B275FD6F7172, name=boot
type=4F68BCE3-E8CD-4DB1-96E7-FBCAF984B709, name=hale
EOF
udevadm settle
mkfs.vfat -F32 -n EFI "${disk}2" > /dev/null
mkfs.ext4 -qFL boot "${disk}3"
mkfs.btrfs -qfL hale "${disk}4"
mount -o compress=zstd:1,noatime "${disk}4" "$target"
mkdir "$target/boot"
mount "${disk}3" "$target/boot"
mkdir "$target/boot/efi"
mount "${disk}2" "$target/boot/efi"

BOOTC_SKIP_SELINUX_HOST_CHECK=1 bootc install to-filesystem \
    --source-imgref "docker://$image" --target-imgref "$image" --skip-fetch-check "${arguments[@]}" "$target"
