#!/bin/bash
# Installs Hale in a virtual machine through the real medium and the installer's engine, then starts the
# installed disk alone and checks the system from the inside.
#
# usage: test-install.sh [-n NAME] [-m MiB] [-d SIZE] [-i ISO] PLAN.json [FLAG...]
#   PLAN.json  what the installer screens would send (core/CONTRACTS.md, chapter 5); the disk is /dev/vda
#   FLAG       for "hale-vm start", used for the medium and for the installed disk: -bios, -secureboot
#
# Needs ~/.cache/hale/iso/hale.iso and this computer as registry:
#   hale-registry -files ~/.cache/hale/files hale-linux/hale=$HOME/.cache/hale/oci
# The machine keeps running at the end:  hale-vm -n NAME stop
set -euo pipefail

tools=$(dirname "$(dirname "$(realpath "$0")")")
cache=${XDG_CACHE_HOME:-$HOME/.cache}/hale
name=install memory=3072 size=40G iso=$cache/iso/hale.iso
while getopts n:m:d:i: option; do
    case $option in
        n) name=$OPTARG ;; m) memory=$OPTARG ;; d) size=$OPTARG ;; i) iso=$OPTARG ;;
        *) sed -n '2,13s/^# \{0,1\}//p' "$0"; exit 64 ;;
    esac
done
shift $((OPTIND - 1))
plan=${1:?no plan given}; shift
jq -e .version "$plan" > /dev/null
disk=$cache/vm/$name.qcow2 medium=$cache/vm/$name.iso
engine=/usr/libexec/hale/hale-install
vm() { "$tools/build/hale-vm" -n "$name" "$@"; }
say() { printf '\n== %s (%ss)\n' "$*" "$SECONDS"; }

# The same medium with a root shell on the serial line: the menu's kernel arguments are exchanged in place,
# so it still starts through its own boot loader.
cp --reflink=auto "$iso" "$medium"
python3 - "$medium" <<'EOF'
import mmap, sys
calm, shell = b"loglevel=3 rd.udev.log_level=3 vt.global_cursor_default=0", b"systemd.debug_shell=ttyS0"
with open(sys.argv[1], "r+b") as file, mmap.mmap(file.fileno(), 0) as medium:
    at, found = medium.find(calm), 0
    while at >= 0:
        medium[at:at + len(calm)] = shell.ljust(len(calm))
        at, found = medium.find(calm, at + 1), found + 1
    if not found:
        sys.exit("the boot menu of this medium has other kernel arguments than expected")
EOF

say "starting the medium"
rm -f "$disk"
cp "$plan" "$cache/files/plan-$name.json"
vm start -mem "$memory" -cpus 4 -disk "$disk:$size" -iso "$medium" "$@"
vm sh -t 120 "curl -fsS --retry 30 --retry-delay 1 --retry-all-errors -o /run/plan.json http://10.0.2.2:5000/files/plan-$name.json 2>/dev/null && $engine probe | jq -c '{firmware,secure_boot,memory_mb,disks:[.disks[]|{path,size,usable}]}'"
rm -f "$cache/files/plan-$name.json"
vm sh -t 60 "$engine check < /run/plan.json"

say "installing"
vm sh "systemd-run -q --unit=install -p StandardInput=file:/run/plan.json -p StandardOutput=file:/run/install.jsonl -p StandardError=file:/run/install.err $engine run"
last=''
while :; do
    sleep 4
    now=$(vm sh -t 30 'tail -n 1 /run/install.jsonl | jq -r "\"\(.step) \(.state) \((.overall * 100) | floor)% \(.text.tr)\""; systemctl show -p SubState --value install' || true)
    line=$(head -n 1 <<< "$now")
    [[ $line == "$last" ]] || printf '%5ss  %s\n' "$SECONDS" "$line"
    last=$line
    [[ $(tail -n 1 <<< "$now") == @(dead|failed|exited) ]] && break
    ((SECONDS < 1500)) || { echo "this takes too long"; exit 1; }
done
vm sh 'tail -n 1 /run/install.jsonl | jq -e ".step == \"finish\" and .state == \"done\"" > /dev/null || { cat /run/install.err; tail -n 40 /run/hale/install.log; exit 1; }'

say "adding a root shell for the checks, then starting the installed disk alone"
vm sh -t 60 'for part in /dev/vda?*; do
    mount "$part" /mnt 2> /dev/null || continue
    for entry in /mnt/loader/entries/*.conf; do [[ -f $entry ]] && sed -i "/^options /s/\$/ systemd.debug_shell=ttyS0/" "$entry" && grep "^options" "$entry"; done
    umount /mnt
done; sync'
vm stop 20
rm -f "$medium"
vm start -mem "$memory" -cpus 4 -disk "$disk" "$@"
echo "started; an encrypted disk now waits for its passphrase"
