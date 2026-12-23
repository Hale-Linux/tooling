#!/bin/bash
# Run a command inside a plain unpacked root filesystem (no overlay, changes are real).
# usage: in-root.sh ROOT [-b HOST:TREE]... COMMAND [ARG...]
set -euo pipefail
root=$1; shift
binds=()
while [[ ${1:-} == -b ]]; do binds+=(-b "$2"); shift 2; done
side=$root.side; mkdir -p "$side"/{run,tmp,var-tmp,dnf} "$side/run/systemd/resolve"; chmod 1777 "$side/tmp" "$side/var-tmp"
cp -L /etc/resolv.conf "$side/run/systemd/resolve/stub-resolv.conf"
[[ -L $root/etc/resolv.conf ]] || binds+=(-b /etc/resolv.conf)
ulimit -c 0
exec proot --kill-on-exit -r "$root" -w / -b /proc -b /dev -b /sys \
  -b "$side/run:/run" -b "$side/tmp:/tmp" -b "$side/var-tmp:/var/tmp" -b "${DNF_CACHE:-$side/dnf}:/var/cache/libdnf5" "${binds[@]}" \
  /usr/bin/env -i PATH=/usr/bin:/usr/sbin HOME=/tmp LANG=C.UTF-8 TERM=dumb SYSTEMD_OFFLINE=1 "$@"
