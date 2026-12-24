#!/bin/bash
# Start Plasma without a screen inside a Fedora tree, as a brand-new user, and save a picture.
#
# usage: shot.sh [-r ROOT] [-s WIDTHxHEIGHT] [-x SCALE] [-d SECONDS] [-l LANG] [-b HOST:TREE]... [-p SCRIPT] OUT.png
#   -r  tree to run (default /content/ram/root; give your own copy if you changed files)
#   -s  screen size, default 1920x1080      -x  output scale, default 1
#   -d  seconds to let the desktop settle, default 12
#   -b  extra bind mount, may be repeated
#   -p  bash script on this machine, run inside the session after the panel is up (WAYLAND_DISPLAY and
#       the session bus are set; start windows with &, call qdbus-qt6/gdbus, wtype is not available).
#       It may take further pictures with:  shot NAME   (saved next to OUT.png as OUT-NAME.png)
#   -e  NAME=VALUE for the session, may be repeated (KSCREEN..., HALE_..., QT_...)
# Prints where the logs are (kwin.log, plasmashell.log, session.log).
set -euo pipefail
here=$(dirname "$(realpath "$0")")
die() { echo "shot.sh: $*" >&2; exit 64; }
root=/content/ram/root size=1920x1080 scale=1 settle=12 lang=tr_TR.UTF-8 prepare= binds=() env=()
(($#)) || { sed -n '2,18s/^# \{0,1\}//p' "$0"; exit 64; }
while getopts r:s:x:d:l:b:p:e: opt; do case $opt in
  r) root=${OPTARG%/} ;; s) [[ $OPTARG =~ ^[0-9]{3,4}x[0-9]{3,4}$ ]] || die "-s WIDTHxHEIGHT"; size=$OPTARG ;;
  x) scale=$OPTARG ;; d) settle=$OPTARG ;; l) lang=$OPTARG ;; b) binds+=(-b "$OPTARG") ;; p) prepare=$(realpath "$OPTARG") ;; e) env+=("$OPTARG") ;; *) exit 64 ;; esac; done
shift $((OPTIND - 1)); [[ $# == 1 && $1 == /*.png ]] || die "give one absolute path ending in .png"
out=$1; mkdir -p "$(dirname "$out")"; [[ -d $root/usr ]] || die "$root holds no tree"
bus=/content/session-bus
exec 9>/content/.bus.lock; flock 9
if [[ ! -x $bus/usr/bin/dbus-run-session ]]; then
  tools=$root; for t in root base; do [[ -x /content/ram/$t/usr/bin/dnf5 ]] && tools=/content/ram/$t; done
  mkdir -p $bus; bash "$here/in-root.sh" "$tools" -b $bus:/session-bus bash -ec 'cd /session-bus && dnf5 -q -y download --arch=x86_64 dbus-daemon && rpm2cpio dbus-daemon-*.rpm | cpio -idm --quiet' || die "cannot fetch dbus-daemon"
fi
flock -u 9
# not on tmpfs: proot breaks O_TMPFILE + linkat there
mkdir -p /content/shots; run=$(mktemp -d /content/shots/run.XXXXXX); mkdir -m 700 "$run/home" "$run/runtime"; mkdir "$run/pics"
{ cat "$root/etc/passwd"; echo "deniz:x:1000:1000:Deniz Kaya:/shot/home:/bin/bash"; } > "$run/passwd"
{ cat "$root/etc/group"; echo "deniz:x:1000:"; } > "$run/group"
cp /usr/local/lib/soft-udmabuf.so "$run/"; [[ -z $prepare ]] || cp "$prepare" "$run/prepare.sh"
cat > "$run/session.sh" <<'EOF'
#!/bin/bash
[ -d /etc/skel ] && cp -rT /etc/skel "$HOME" 2>/dev/null
kbuildsycoca6 >/shot/sycoca.log 2>&1
LD_PRELOAD=/shot/soft-udmabuf.so KWIN_DISABLE_VULKAN=1 kwin_wayland --virtual --width "$W" --height "$H" --scale "$SCALE" --no-lockscreen --xwayland --socket shot-0 >/shot/kwin.log 2>&1 &
kwin=$!
for _ in $(seq 120); do [[ -S $XDG_RUNTIME_DIR/shot-0 ]] && break; sleep 0.25; done
[[ -S $XDG_RUNTIME_DIR/shot-0 ]] || { echo "the window manager did not start"; tail -20 /shot/kwin.log; exit 1; }
export WAYLAND_DISPLAY=shot-0
dbus-update-activation-environment WAYLAND_DISPLAY XDG_CURRENT_DESKTOP QT_QPA_PLATFORM XDG_DATA_DIRS XDG_CONFIG_DIRS LANG
kded6 >/shot/kded.log 2>&1 &
plasmashell --no-respawn >/shot/plasmashell.log 2>&1 &
shell=$!
for _ in $(seq 160); do gdbus call --session --dest org.kde.plasmashell --object-path /PlasmaShell --method org.kde.PlasmaShell.evaluateScript 'print(panels().length)' 2>/dev/null | grep -q '[1-9]' && break; sleep 0.25; done
shot() { rm -f "/shot/pics/$1.png"; timeout 60 spectacle -b -n -f -o "/shot/pics/$1.png" >>/shot/spectacle.log 2>&1; for _ in $(seq 60); do [[ -s /shot/pics/$1.png ]] && return 0; sleep 0.25; done; echo "no picture: $1"; tail -5 /shot/spectacle.log; return 1; }
export -f shot
sleep "$SETTLE"
if [[ -f /shot/prepare.sh ]]; then bash /shot/prepare.sh || echo "the preparation script failed with $?"; fi
kill -0 $shell 2>/dev/null || { echo "plasmashell stopped"; tail -20 /shot/plasmashell.log; exit 1; }
kill -0 $kwin 2>/dev/null || { echo "kwin stopped"; tail -20 /shot/kwin.log; exit 1; }
shot MAIN
EOF
chown -R 1000:1000 "$run"
rc=0; start=$SECONDS
timeout 280 bash "$here/in-root.sh" "$root" -b "$run:/shot" -b "$run/passwd:/etc/passwd" -b "$run/group:/etc/group" "${binds[@]}" \
  -b "$bus/usr/bin/dbus-daemon:/usr/bin/dbus-daemon" -b "$bus/usr/bin/dbus-run-session:/usr/bin/dbus-run-session" \
  env W="${size%x*}" H="${size#*x}" SCALE="$scale" SETTLE="$settle" HOME=/shot/home USER=deniz XDG_RUNTIME_DIR=/shot/runtime LANG="$lang" \
  XDG_CURRENT_DESKTOP=KDE XDG_SESSION_TYPE=wayland XDG_MENU_PREFIX=plasma- KDE_FULL_SESSION=true KDE_SESSION_VERSION=6 \
  XDG_DATA_DIRS=/usr/local/share:/usr/share XDG_CONFIG_DIRS="${HALE_XDG:-/etc/xdg:/usr/share/kde-settings/kde-profile/default/xdg}" \
  QT_QPA_PLATFORM=wayland LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1 QT_FORCE_STDERR_LOGGING=1 "${env[@]}" \
  setpriv --reuid=1000 --regid=1000 --clear-groups dbus-run-session -- bash /shot/session.sh >"$run/session.log" 2>&1 || rc=$?
for p in "$run"/pics/*.png; do [[ -s $p ]] || continue; n=$(basename "$p" .png); if [[ $n == MAIN ]]; then cp "$p" "$out"; else cp "$p" "${out%.png}-$n.png"; fi; done
grep -v '^dbus-daemon' "$run/session.log" | tail -15 || true
echo "logs: $run   time: $((SECONDS - start))s"
[[ $rc == 0 && -s $out ]] || { echo "shot.sh: failed (exit $rc)" >&2; exit 1; }
ls -la "${out%.png}"*.png | awk '{print $5, $9}'
