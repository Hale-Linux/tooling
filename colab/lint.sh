#!/bin/bash
# Run "bootc container lint" on an unpacked system tree. Changes nothing but the list below.
#
# usage: lint.sh ROOT
#
# bootc wants a real /proc and real mounts, which neither chroot nor proot can give on Colab.
# So this boots Linux as an ordinary process (user-mode Linux) with the tree as its disk.
# Exits with bootc's own exit code; warnings alone do not fail. Folders that a package has only in the image's /var are added to
# usr/lib/tmpfiles.d/hale-var.conf in the tree.
set -euo pipefail

DEB=user-mode-linux_7.3um1_amd64.deb
SHA1=debca4c891713322ae3eeef88d88ec3cee12db9c
SHA256=d925b3b5ba1c95d4f2d0fb9e8cbaa881f5d98c169f79ae6969a28080fbc155f5

die() { echo "lint.sh: $*" >&2; exit 64; }
[[ $# == 1 && -d $1/usr ]] || die "usage: lint.sh ROOT"
ROOT=$(realpath "$1")

uml=/usr/local/lib/uml/usr/bin/linux.uml
if [[ ! -x $uml ]]; then
    deb=$(mktemp --suffix=.deb)
    for url in "https://deb.debian.org/debian/pool/main/u/user-mode-linux/$DEB" "https://snapshot.debian.org/file/$SHA1"; do
        curl -sfL --retry 2 -o "$deb" "$url" && echo "$SHA256  $deb" | sha256sum -c --status && break
        : > "$deb"
    done
    [[ -s $deb ]] || die "cannot download $DEB"
    mkdir -p /usr/local/lib/uml
    dpkg -x "$deb" /usr/local/lib/uml
    rm -f "$deb"
fi

mkdir -p /content/lint
try=$(mktemp -d /content/lint/run.XXXXXX)
trap 'fusermount3 -uz "$try/root" 2>/dev/null; umount -l "$try/mem" 2>/dev/null; rm -rf --one-file-system "${try:?}"' EXIT
mkdir "$try"/{up,overlay-work,root,mem}
fuse-overlayfs -o "lowerdir=$ROOT,upperdir=$try/up,workdir=$try/overlay-work" "$try/root" </dev/null >/dev/null 2>&1
mount -t tmpfs -o size=4g,exec tmpfs "$try/mem"  # the guest's memory; /dev/shm forbids programs
cat > "$try/root/lint-init" <<'X'
#!/usr/bin/bash
export PATH=/usr/bin:/usr/sbin HOME=/tmp LANG=C.UTF-8 TERM=dumb
mount -t proc proc /proc; mount -t sysfs sys /sys; mount -t devtmpfs dev /dev; ln -s /proc/self/fd /dev/fd
for d in /run /tmp /var/tmp; do mount -t tmpfs tmpfs $d; done
bootc container lint --no-truncate
echo "lint exit code: $?"
sync; echo o > /proc/sysrq-trigger; sleep 5
X
chmod 755 "$try/root/lint-init"
TMPDIR=$try/mem timeout 600 "$uml" mem=3G seccomp=on rootfstype=hostfs rootflags="$try/root" rw init=/lint-init \
    con=null con0=null,fd:1 quiet loglevel=3 </dev/null >"$try/log" 2>&1 || true
sed -n '/^Lint\|^Checks\|^Warnings\|^error\|^lint exit\|^  /p' "$try/log" | grep -vE 'soft -|hard -' || true
rc=$(sed -n 's/^lint exit code: \([0-9]*\).*/\1/p' "$try/log")
[[ -n $rc ]] || { tail -20 "$try/log" >&2; echo "lint.sh: the check did not finish" >&2; exit 70; }
# /var is handed out once, at the installation. Without a line, computers that are updated would never get a new folder; and which
# folders there are changes with Fedora's packages, so nobody has to be there for it.
if sed -nE 's/^ +([dL]\+? \/var\/.*)$/\1/p' "$try/log" | grep . > "$try/var"; then
    mkdir -p "$ROOT/usr/lib/tmpfiles.d"; cat "$try/var" >> "$ROOT/usr/lib/tmpfiles.d/hale-var.conf"
    echo "lint.sh: added to hale-var.conf, so that every computer has them:"; cat "$try/var"
fi
exit "$rc"
