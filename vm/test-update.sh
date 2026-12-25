#!/bin/bash
# Takes an update as a person does: logs in, opens Hale Center from the field, looks for the new version, allows it on the
# approval screen, restarts and logs in again. Then looks whether everything is still there and the system is sound.
# Run test-install.sh with an older image first; that machine is used. When the wanted version runs already, only the login
# and the checks are left.
# What test-install.sh was asked for decides about the rest: the passphrase of an encrypted disk is typed at every start. Next to
# the Windows of windows-disk.sh, that one is started from the boot menu first, so call this right after test-install.sh. In the
# end that Windows has to be as it was.
#
# usage: test-update.sh [-a] [-n NAME] [-o FOLDER] USER PASSWORD VERSION
#   -a        nobody looks for it: the computer has to find it, fetch it and tell the person by itself. When the message has a
#             button to restart (since 0.2.3), that is clicked, otherwise the restart comes from Hale Center
#   VERSION   the number that has to run at the end, such as 0.2.1
#   FOLDER    gets a picture of every step
set -euo pipefail

tools=$(dirname "$(dirname "$(realpath "$0")")")
name=install out=. alone= button=
while getopts an:o: option; do
    case $option in a) alone=1 ;; n) name=$OPTARG ;; o) out=$OPTARG ;; *) sed -n '2,15s/^# \{0,1\}//p' "$0"; exit 64 ;; esac
done
shift $((OPTIND - 1))
(($# == 3)) || { sed -n '2,15s/^# \{0,1\}//p' "$0" >&2; exit 64; }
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
plan() { local file=${XDG_CACHE_HOME:-$HOME/.cache}/hale/vm/$name/plan.json; [[ ! -e $file ]] || jq -r "$1 // empty" "$file"; }

# The other system is the last entry of the boot menu, which waits for good once a key was pressed. What it writes comes over
# the serial line too. Then it restarts, and nobody touches the menu: Hale has to start by itself.
windows() {
    for _ in {1..20}; do vm key home; sleep 1; done
    shot menu
    vm key end enter
    vm wait -t 60 "Burasi Windows"; sleep 1; shot windows
    vm wait -t 240 "(?s)Burasi Windows.*BdsDxe: starting" > /dev/null; sleep 4; shot menu-after-it
    [[ $passphrase ]] || vm wait -t 240 'sh-[0-9.]+# ' > /dev/null
}

# The boot screen asks for the passphrase while nothing inside can answer, so only the start that goes on shows that it was
# right. A slow computer that has not asked in time gets more tries.
unlock() {
    for _ in 1 2 3; do
        sleep 25; vm type -l "$(plan .keyboard.layout)" "$passphrase"; shot passphrase; vm key enter
        ! vm sh -t 40 "[[ \$(cat /proc/sys/kernel/random/boot_id) != '${boot:-}' ]] && cryptsetup status hale-root | grep type:" || return 0
    done
    echo "test-update.sh: the passphrase does not open the disk" >&2; exit 1
}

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
    if [[ $beside ]]; then vm sh -t 120 "echo $(base64 -w0 "$tools/vm/windows-disk.sh") | base64 -d | bash -s after"; fi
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

passphrase=$(plan 'select(.disk.encrypt).disk.passphrase') beside=$(plan 'select(.disk.mode == "alongside").disk.mode')
if [[ $beside ]]; then say "the other system, from the boot menu"; windows; fi
say "the first login"
if [[ $passphrase ]]; then unlock; fi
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
    # What the desktop is asked to tell the person: up to 0.2.2 the message is gone after some seconds, and a picture could miss it.
    vm sh "systemd-run -q --unit=listen --uid=$person -E DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/\$(id -u $person)/bus \
        -p StandardOutput=file:/run/messages busctl --user --json=short monitor --match=\"interface='org.freedesktop.Notifications',member='Notify'\""
    end=$((SECONDS + 1800))
    until vm sh -t 20 "$staged" > /dev/null 2>&1; do
        ((SECONDS < end)) || { shot "waited-in-vain"; echo "test-update.sh: it did not come by itself" >&2; exit 1; }
        vm key ctrl; sleep 5  # without a key now and then the screen would lock itself
    done
    await "the message about it" 60 "grep -qE 'güncellemesi hazır|update is ready' /run/messages"
    sleep 1; shot message
    vm sh 'systemctl stop listen; jq -r "select(.member == \"Notify\") | .payload.data[3:5] | join(\": \")" /run/messages
        journalctl -b -q -o short-monotonic --no-pager -u hale-update.service | cut -c1-160'
    ! vm sh 'jq -es "any(.[]; .member == \"Notify\" and (.payload.data[5] | index(\"restart\")))" /run/messages' > /dev/null || button=1
fi

if [[ ! $button ]]; then say "Hale Center, page Updates"; center updates; fi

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
boot=$(vm sh 'cat /proc/sys/kernel/random/boot_id')
if [[ $button ]]; then
    say "restarting from the message"
    # Messages appear above the right end of the strip. Their button is 105 and 117 pixels away from the corner of the screen.
    read -r width height < <(od -An -tu4 --endian=big -j16 -N8 "$out/$(printf '%02d' "$picture")-message.png")
    vm click $(((width - 105) * 1000 / width)) $(((height - 117) * 1000 / height))
else
    sleep 8; shot ready
    say "restarting from Hale Center"
    vm key enter
fi
sleep 5; shot restart
vm key enter  # the desktop asks first; without an answer it goes on after half a minute
if [[ $passphrase ]]; then unlock; fi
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
