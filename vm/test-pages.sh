#!/bin/bash
# Installs Hale in a virtual machine as a person does: goes through the pages of the large medium with the keyboard, goes back
# once, holds Enter on the last page, and restarts at the end. Then it starts the installed disk alone, for test-update.sh.
# The person is Işıl Güneş, "isil" with the password hale1234. All else stays as the pages propose it: in Turkish, on the whole
# disk, with Firefox and with Memo.
#
# usage: test-pages.sh [-n NAME] [-m MiB] [-i ISO] [-t TAG] [-o FOLDER] [FLAG...]
#   ISO     ~/.cache/hale/iso/hale-full.iso unless given
#   TAG     what the medium asks the registry for in place of 45, and what the installed computer then follows
#   FOLDER  gets a picture of every page
#   FLAG    for "hale-vm start", used for the medium and for the installed disk: -bios, -secureboot
#
# The machine keeps running at the end:  hale-vm -n NAME stop
set -euo pipefail

tools=$(dirname "$(dirname "$(realpath "$0")")")
cache=${XDG_CACHE_HOME:-$HOME/.cache}/hale
name=install memory=3072 iso=$cache/iso/hale-full.iso tag=45 out=. picture=0
while [[ ${1-} == -? ]]; do  # the flags of hale-vm have longer names
    case $1 in
        -n) name=$2 ;; -m) memory=$2 ;; -i) iso=$2 ;; -t) tag=$2 ;; -o) out=$2 ;;
        *) sed -n '2,13s/^# \{0,1\}//p' "$0"; exit 64 ;;
    esac
    shift 2
done
[[ $tag =~ ^[a-z0-9.-]+$ ]] || { echo "test-pages.sh: '$tag' is not a tag" >&2; exit 64; }
disk=$cache/vm/$name.qcow2 medium=$cache/vm/$name.iso
mkdir -p "$out"
vm() { "$tools/build/hale-vm" -n "$name" "$@"; }
say() { printf '\n== %s (%ss)\n' "$*" "$SECONDS"; }
shot() { picture=$((picture + 1)); vm shot "$out/page-$(printf '%02d' "$picture")-$1.png"; }
source "$tools/vm/shell.sh"
fail() {
    echo "test-pages.sh: $*" >&2
    shot failed || true
    vm sh -t 30 'journalctl -b -u hale-installer -o cat --no-pager | tail -n 40; tail -n 60 /run/hale/install.log' || true
    exit 1
}
# The page that is open. The installer names each one in the journal.
page() { vm sh -t 30 'journalctl -b -u hale-installer -o cat --no-pager | sed -n "s/^page: //p" | tail -n 1' 2> /dev/null || true; }

medium_with_shell "$iso" "$medium"
rm -rf "$disk" "$cache/vm/$name/plan.json"  # the plan of another installation
say "starting the medium"
vm start -mem "$memory" -cpus 4 -disk "$disk:40G" -iso "$medium" "$@"
if [[ $tag != 45 ]]; then
    vm sh -t 120 "until [ -s /run/hale/image.json ]; do sleep 0.5; done
        jq '.target |= sub(\":[^:/]*\$\"; \":$tag\")' /run/hale/image.json > /run/asks && mv /run/asks /run/hale/image.json
        jq -c . /run/hale/image.json; systemctl restart hale-installer"
fi

# Whoever presses Enter gets what the page proposes. A key that comes too early is pressed once more after a while.
last='' end=$((SECONDS + 300)) again=$end
while :; do
    now=$(page)
    if [[ -z $now || $now == "$last" ]]; then
        ((SECONDS < end)) || fail "the page '${last:-first}' stays"
        if ((SECONDS > again)); then echo "       once more"; shot "$last-stays"; vm key enter; again=$((SECONDS + 20)); fi
        sleep 1; continue
    fi
    printf '%5ss  %s\n' "$SECONDS" "$now"
    sleep 3; shot "$now"
    last=$now end=$((SECONDS + 150)) again=$((SECONDS + 20))
    case $now in
        look) ;;  # goes on by itself
        person)
            vm type -l tr "Işıl Güneş"; vm key enter; sleep 1
            vm type -l tr "hale1234"; vm key enter; sleep 1
            vm type -l tr "hale1234"; sleep 1; shot person-filled; vm key enter ;;
        apps) vm key esc; sleep 3; shot back; vm key enter; sleep 3; shot apps-again; vm key enter ;;
        memo) vm key f2; sleep 2; shot memo-other-look; vm key f2; sleep 2; vm key enter ;;
        summary) break ;;
        failed) fail "the installer gave up" ;;
        *) vm key enter ;;
    esac
done

say "a short press must not begin"
vm key enter; sleep 3
[[ $(page) == summary ]] || fail "a short press began the installation"
say "holding Enter"
vm hold enter 2600; sleep 5; shot begun
[[ $(page) == work ]] || fail "the installation did not begin"
end=$((SECONDS + 1500)) next=$((SECONDS + 60)) line=''
while now=$(page); [[ $now == work || -z $now ]]; do
    ((SECONDS < end)) || fail "this takes too long"
    text=$(vm sh -t 20 'tail -n 1 /run/hale/install.log' 2> /dev/null | cut -c1-150 || true)
    [[ $text == "$line" ]] || printf '%5ss  %s\n' "$SECONDS" "$text"
    line=$text
    if ((SECONDS > next)); then shot working; next=$((SECONDS + 60)); fi
    sleep 5
done
sleep 4; shot "$now"
[[ $now == "done" ]] || fail "it ended on the page '$now'"
[[ $(vm sh 'systemctl show -p NRestarts --value hale-installer') == 0 ]] || fail "the installer fell on the way and began anew"
vm sh -t 60 "$shell_for_installed"

say "Enter restarts the computer"
boot=$(vm sh 'cat /proc/sys/kernel/random/boot_id') end=$((SECONDS + 150))
vm key enter
until now=$(vm sh -t 10 'cat /proc/sys/kernel/random/boot_id' 2> /dev/null) && [[ $now && $now != "$boot" ]]; do
    ((SECONDS < end)) || fail "it did not restart"
    sleep 3
done
vm stop 10
rm -f "$medium"

say "the installed disk alone"
vm start -mem "$memory" -cpus 4 -disk "$disk" "$@"
# What the medium could not fetch comes after the first start.
vm sh -t 700 'until [[ ! -e /etc/hale/firstboot.json && ! -e /var/lib/hale/apps.json ]] || ((SECONDS > 600)); do sleep 3; done
    getent passwd isil && flatpak list --app --columns=application,version | grep .' || fail "the person or the chosen apps are missing"
