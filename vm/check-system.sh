#!/bin/bash
# Checks an installed and started Hale from the inside, as root:  check-system.sh [USER]
# With a user name it also checks that person's running session.
set -uo pipefail

person=${1:-}
bad=0
check() { if eval "$2" > /dev/null 2>&1; then printf '  ok    %s\n' "$1"; else printf '  FAIL  %s\n' "$1"; bad=$((bad + 1)); fi; }
show() { printf '  %-22s %s\n' "$1" "$2"; }
# Without the question that "bootc status" asks the kernel on purpose with a label that does not exist, and without a note of
# systemd-hostnamed that Fedora's rules forget: it is to go away when the network has a name for the computer, and changes nothing.
refused() {
    journalctl -b -q -o cat _TRANSPORT=audit | grep 'avc:  denied.*permissive=0' |
        grep -v -e 'mac_admin.*comm="chcon"' -e 'unlink.*name="default-hostname".*:systemd_hostnamed_t:'
}

echo "System"
check "started completely" '[[ $(systemctl is-system-running) == running ]]'
check "no service failed" '[[ -z $(systemctl --failed --no-legend) ]]'
check "is Hale" 'grep -q "^ID=hale$" /etc/os-release'
check "was started from the image" '[[ $(bootc status --json | jq -r .status.booted.image.image.image) == */hale* ]]'
check "programs cannot be changed" '! touch /usr/bin/hale-test'
check "SELinux protects" '[[ $(getenforce) == Enforcing ]]'
check "SELinux had nothing to refuse" '[[ -z $(refused) ]]'
refused | sed -E 's/.*denied +//; s/pid=[0-9]+ //; s/ (dev|ino)="?[^ ]*//g' | sort | uniq -c | sort -rn | head -5 | cut -c1-200
check "firewall runs" 'systemctl is-active -q firewalld'
check "no remote login" '[[ -z $(ss -Hltn "sport = :22") ]]'
check "compressed memory is on" 'swapon --show=NAME --noheadings | grep -q zram'
check "no program crashed" '[[ -z $(journalctl -b -q -o cat MESSAGE_ID=fc2e22bc6ee647b6b90729ab34a250b1) ]]'
check "disk is healthy" '[[ -z $(btrfs device stats /sysroot | grep -vE " 0$") ]]'
check "boot partition has room" '(( $(df --output=avail -m /boot | tail -1) > 900 ))'
check "Flathub is known" 'flatpak remotes --system | grep -q flathub'

if [[ -n $person ]]; then
    echo "Session of $person"
    id=$(id -u "$person") home=$(getent passwd "$person" | cut -d: -f6)
    as() { runuser -u "$person" -- env XDG_RUNTIME_DIR="/run/user/$id" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$id/bus" "$@"; }
    check "uses fish" '[[ $(getent passwd "$person") == *:/usr/bin/fish ]]'
    check "runs on Wayland" 'loginctl list-sessions --json=short | jq -e ".[] | select(.user == \"$person\" and .seat == \"seat0\")" && pgrep -u "$person" -x kwin_wayland'
    check "the desktop runs" 'pgrep -u "$person" -x plasmashell'
    check "no part of the session failed" '[[ -z $(as systemctl --user --failed --no-legend) ]]'
    check "sound works" 'as wpctl status'
    # It says itself when it is ready, so a start that succeeds means that it answers.
    check "Memo runs, if it was set up" '[[ ! -e $home/.memo/config/config.yaml ]] || { as systemctl --user start memo.service && [[ $(as systemctl --user show -p NRestarts --value memo.service) == 0 ]]; }'

    # What the assistant can and cannot do, asked with the rights of the person.
    echo "Hale's own services"
    ask() { as curl -s --max-time 20 --unix-socket /run/hale/sysd.sock -d "{\"tool\":\"$1\",\"action\":\"$2\",\"args\":{},\"approved\":true}" http://h/v1/execute; }
    check "answer the assistant" 'ask sys_btrfs_snapshot list | grep -q "\"status\":\"ok\""'
    check "can start programs of the system" 'ask sys_package_env bootc_status | grep -q "\"status\":\"ok\""'
    check "are ready to ask the person" 'systemctl is-active -q hale-approve'
    check "keep the approval door shut for programs" '! as curl -s --max-time 5 --unix-socket /run/hale/approve.sock http://h/'
    check "leave programs no way to press keys" '! as test -w /dev/uinput && ! as test -r /dev/input/event0'
    check "tell the desktop what happens" 'as busctl --user --timeout=5 get-property org.halelinux.Session1 /org/halelinux/Session1 org.halelinux.Session1 State'
fi

echo "Numbers"
show "start" "$(systemd-analyze time | head -1 | sed 's/Startup finished in //')"
show "memory used" "$(free -m | awk '/^Mem/ {print $3 " MiB of " $2}' 2>/dev/null || free -m | sed -n 2p)"
show "processes" "$(ps -e --no-headers | grep -vc '\[') and $(systemctl list-units --type=service --state=running --no-legend | wc -l) services"
show "disk used" "$(df -h --output=used /sysroot | tail -1 | tr -d ' ')"
show "errors in the log" "$(journalctl -b -q -p err -o cat | sort -u | wc -l)"
journalctl -b -q -p err -o cat | sort | uniq -c | sort -rn | head -12 | cut -c1-220

echo
if ((bad)); then echo "$bad checks failed"; exit 1; fi
echo "all checks passed"
