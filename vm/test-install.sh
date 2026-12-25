#!/bin/bash
# Installs Hale in a virtual machine through the real medium and the installer's engine, then starts the
# installed disk alone and checks the system from the inside.
#
# usage: test-install.sh [-n NAME] [-m MiB] [-d SIZE] [-i ISO] [-p SCRIPT] [-t TAG] PLAN.json [FLAG...]
#   ISO        ~/.cache/hale/iso/hale.iso unless given. The large medium asks the registry for a newer system, as the
#              pages do, and installs the image it carries when there is none, or with -offline. For the small one
#              the plan has to name a registry, such as this computer:
#              hale-registry hale-linux/hale=$HOME/.cache/hale/oci    is docker://10.0.2.2:5000/hale-linux/hale:45
#   SCRIPT     runs as root on the medium before the installer looks at the disk, such as windows-disk.sh
#   TAG        what the large medium asks the registry for in place of 45, and what the installed computer then follows:
#              "test" is what a trial of the release line has made
#   PLAN.json  what the installer screens would send (core/CONTRACTS.md, chapter 5); the disk is /dev/vda.
#              With the mode "alongside" and no place given, the largest free space is used.
#   FLAG       for "hale-vm start", used for the medium and for the installed disk: -bios, -secureboot, -offline
#
# The machine keeps running at the end:  hale-vm -n NAME stop
set -euo pipefail

tools=$(dirname "$(dirname "$(realpath "$0")")")
cache=${XDG_CACHE_HOME:-$HOME/.cache}/hale
name=install memory=3072 size=40G iso=$cache/iso/hale.iso prepare= tag=45
while getopts n:m:d:i:p:t: option; do
    case $option in
        n) name=$OPTARG ;; m) memory=$OPTARG ;; d) size=$OPTARG ;; i) iso=$OPTARG ;; p) prepare=$OPTARG ;; t) tag=$OPTARG ;;
        *) sed -n '2,18s/^# \{0,1\}//p' "$0"; exit 64 ;;
    esac
done
shift $((OPTIND - 1))
plan=${1:?no plan given}; shift
[[ $tag =~ ^[a-z0-9.-]+$ ]] || { echo "test-install.sh: '$tag' is not a tag" >&2; exit 64; }
online=true; if [[ " $* " == *" -offline "* ]]; then online=false; fi
jq -e .version "$plan" > /dev/null
disk=$cache/vm/$name.qcow2 medium=$cache/vm/$name.iso
engine=/usr/libexec/hale/hale-install
vm() { "$tools/build/hale-vm" -n "$name" "$@"; }
say() { printf '\n== %s (%ss)\n' "$*" "$SECONDS"; }

# The same medium with a root shell on the serial line: the menu's kernel arguments are exchanged in place,
# so it still starts through its own boot loader.
mkdir -p "$cache/vm"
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
vm start -mem "$memory" -cpus 4 -disk "$disk:$size" -iso "$medium" "$@"
vm sh -t 120 "echo $(jq -c . "$plan" | base64 -w0) | base64 -d > /run/plan.json
if [ -e /run/initramfs/live/images/hale/index.json ]; then
    until [ -s /run/hale/image.json ]; do sleep 0.5; done
    jq '.target |= sub(\":[^:/]*\$\"; \":$tag\")' /run/hale/image.json > /run/asks && mv /run/asks /run/hale/image.json
    if $online && nm-online -q -t 60; then $engine newest < /run/hale/image.json; else jq '{state: \"offline\", image: .}' /run/hale/image.json; fi > /run/newest.json
    jq -c '{newest: .state, bytes}' /run/newest.json
    jq '.image = input.image' /run/plan.json /run/newest.json > /run/plan && mv /run/plan /run/plan.json
else
    nm-online -q -t 90
fi
jq -c .image /run/plan.json"
if [[ -n $prepare ]]; then
    say "preparing the disk"
    vm sh -t 180 "echo $(base64 -w0 "$prepare") | base64 -d | bash"
fi
vm sh -t 60 "$engine probe > /run/probe.json
jq -c '{firmware,secure_boot,memory_mb,disks:[.disks[]|{path,size,usable,parts:[.parts[]|{path,fs,os}],free}]}' /run/probe.json
jq 'input.disks[0] as \$disk | (\$disk.free | max_by(.size)) as \$free | .disk.mark = \$disk.mark | if .disk.mode == \"alongside\" and .disk.size == 0 and \$free then
    .disk += \$free else . end' /run/plan.json /run/probe.json > /run/plan && mv /run/plan /run/plan.json
jq -c '.disk | del(.passphrase)' /run/plan.json"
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
    mount -t ext4 "$part" /mnt 2> /dev/null || continue  # nothing else: a Windows beside Hale has to stay as it is
    for entry in /mnt/loader/entries/*.conf /mnt/grub2/hale/entries/*.conf; do [[ -f $entry ]] && sed -i "/^options /s/\$/ systemd.debug_shell=ttyS0/" "$entry" && grep "^options" "$entry"; done
    touch -c -d "@$(date +%s)" /mnt/{loader,grub2/hale}/entries{,/*}  # the menu names the versions only while both are equally old
    umount /mnt
done; sync'
vm stop 20
rm -f "$medium"
cp "$plan" "$cache/vm/$name/plan.json"  # for test-update.sh
vm start -mem "$memory" -cpus 4 -disk "$disk" "$@"
echo "started; an encrypted disk now waits for its passphrase"
