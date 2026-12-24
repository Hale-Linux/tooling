#!/bin/bash
# Takes an update as a person does: logs in, opens Hale Center from the field, looks for the new version, allows it on the
# approval screen, restarts and logs in again. Then looks whether everything is still there and the system is sound.
# Run test-install.sh with an older image first; that machine is used. When the wanted version runs already, only the login
# and the checks are left.
#
# usage: test-update.sh [-a] [-n NAME] [-o FOLDER] USER PASSWORD VERSION
#   -a        nobody looks for it: the computer has to find it, fetch it and tell the person by itself
#   VERSION   the number that has to run at the end, such as 0.2.1
#   FOLDER    gets a picture of every step
set -euo pipefail

tools=$(dirname "$(dirname "$(realpath "$0")")")
name=install out=. alone=
while getopts an:o: option; do
    case $option in a) alone=1 ;; n) name=$OPTARG ;; o) out=$OPTARG ;; *) sed -n '2,11s/^# \{0,1\}//p' "$0"; exit 64 ;; esac
done
shift $((OPTIND - 1))
(($# == 3)) || { sed -n '2,11s/^# \{0,1\}//p' "$0" >&2; exit 64; }
person=$1 password=$2 version=$3 picture=0
mkdir -p "$out"
vm() { "$tools/build/hale-vm" -n "$name" "$@"; }
say() { printf '\n== %s (%ss)\n' "$*" "$SECONDS"; }
shot() { picture=$((picture + 1)); vm shot "$out/$(printf '%02d' "$picture")-$1.png"; }
# Waits until a command succeeds inside; the last thing on the screen helps when it never does.
await() {
    local what=$1 end=$((SECONDS + $2)); shift 2
    until vm sh -t 20 "$*" > /dev/null 2>&1; do
        ((SECONDS < end)) || { shot "waited-in-vain"; echo "test-update.sh: waited in vain for $what" >&2; exit 1; }
        sleep 2
    done
}
image() { vm sh -t 20 "bootc status --json | jq -r '$1'"; }
login() {
    await "the login screen" 240 "pgrep -x hale-greeter && systemctl is-active -q hale-approve"
    sleep 6; shot login
    vm type "$password"; vm key enter
    await "the desktop" 120 "pgrep -u $person -x plasmashell"
    sleep 20; shot desktop
}

inspect() {
    vm sh "echo $(gzip -9 < "$tools/vm/check-system.sh" | base64 -w0) | base64 -d | gunzip > /run/check"
    vm sh -t 90 "bash /run/check $person"
}

# Hale Center from the field, on the page about updates.
center() {
    local word="hale cen"; if [[ $(vm sh 'cat /etc/locale.conf') == *tr_TR* ]]; then word="hale mer"; fi
    vm key meta; sleep 3
    vm type "$word"; sleep 3; shot field
    vm key enter
    await "Hale Center" 30 "pgrep -u $person -x hale-center"
    sleep 5; vm key ctrl+2; sleep 3; shot "$1"
}

say "the first login"
login
if vm sh "grep -qx 'VERSION=\"$version\"' /etc/os-release"; then
    say "$version runs already"
    inspect
    exit
fi
vm sh "echo keep > /home/$person/keep.txt; chown $person: /home/$person/keep.txt; grep PRETTY_NAME /etc/os-release"
before=$(image .status.booted.image.imageDigest) files=$(vm sh "find /home/$person -xdev -type f -not -path '*/.cache/*' | wc -l")
echo "runs $before, $files files in the home folder"

staged='bootc status --json | jq -e .status.staged'
if [[ $alone ]]; then
    say "at work, without a thought of updates"
    end=$((SECONDS + 1800))
    until vm sh -t 20 "$staged" > /dev/null 2>&1; do
        ((SECONDS < end)) || { shot "waited-in-vain"; echo "test-update.sh: it did not come by itself" >&2; exit 1; }
        vm key ctrl; sleep 5  # without a key now and then the screen would lock itself
    done
    sleep 3; shot message
    vm sh 'journalctl -b -q -o short-monotonic --no-pager -u hale-update.service | cut -c1-160'
fi

say "Hale Center, page Updates"
center updates

# The computer looks by itself a few minutes after the start, so the new version may be there already.
if ! vm sh -t 20 "$staged" > /dev/null 2>&1; then
    say "looking for the new version"
    vm key enter
    await "the new version" 120 "$staged || bootc status --json | jq -e '.status.booted | .cachedUpdate.imageDigest // .image.imageDigest | . != \"$before\"'"
    sleep 6; shot found
fi
if ! vm sh -t 20 "$staged" > /dev/null 2>&1; then
    say "allowing it"
    screen=$(vm sh 'cat /sys/class/tty/tty0/active')
    vm key enter
    await "the approval screen" 40 "[[ \$(cat /sys/class/tty/tty0/active) != $screen ]]"
    sleep 3; shot approval
    vm hold enter 2700
    sleep 6; shot downloading
    await "the download" 1500 "$staged"
fi
echo "ready: $(image '.status.staged.image | .version + " " + .imageDigest')"
sleep 8; shot ready

say "restarting from Hale Center"
boot=$(vm sh 'cat /proc/sys/kernel/random/boot_id')
vm key enter
await "the restart" 240 "[[ \$(cat /proc/sys/kernel/random/boot_id) != $boot ]]"
login

say "what is there now"
vm sh "grep PRETTY_NAME /etc/os-release; cat /home/$person/keep.txt; find /home/$person -xdev -type f -not -path '*/.cache/*' | wc -l"
echo "runs $(image '.status.booted.image | .version + " " + .imageDigest'), can go back to $(image '.status.rollback.image.version')"
vm sh "grep -qx 'VERSION=\"$version\"' /etc/os-release" || { echo "test-update.sh: this is not $version" >&2; exit 1; }
vm sh "grep -qx keep /home/$person/keep.txt"
[[ $(image .status.rollback.image.imageDigest) == "$before" ]] || { echo "test-update.sh: the version before is gone" >&2; exit 1; }
vm sh "cat /usr/share/hale/versions.txt 2> /dev/null || true"
inspect
center renewed
