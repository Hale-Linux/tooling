#!/bin/bash
# Download an image and unpack it as the untouched base.
#
# usage: base.sh [-r] IMAGE [WORK]      e.g. base.sh quay.io/fedora/fedora-bootc:45
#
# -r starts over: it throws away the changes made in WORK so far.
#
# Leaves WORK/base (the image as published) and WORK/tree (its files). If the registry
# has a newer image than the one unpacked, both are replaced and pending changes refused.
set -euo pipefail

die() { echo "base.sh: $*" >&2; exit 64; }

reset=
if [[ ${1:-} == -r ]]; then reset=1; shift; fi
[[ $# == 1 || $# == 2 ]] || die "usage: base.sh [-r] IMAGE [WORK]"
IMAGE=$1 WORK=${2:-/content/work}
[[ $IMAGE =~ ^[a-z0-9.-]+(:[0-9]+)?/[a-z0-9._/-]+(:[A-Za-z0-9._-]+)?(@sha256:[0-9a-f]{64})?$ ]] || die "'$IMAGE' is not an image name"
[[ $WORK =~ ^/content/[A-Za-z0-9._/-]+$ && $WORK != *..* ]] || die "WORK must be a plain path below /content"
[[ $EUID == 0 ]] || die "must run as root"
here=$(dirname "$(realpath "$0")")
mkdir -p "$WORK"
if [[ -n $reset ]]; then
    ! mountpoint -q "$WORK/merged" || fusermount3 -u "$WORK/merged" || die "something still runs inside $WORK/merged"
    rm -rf "${WORK:?}"/{up,overlay-work,run,tmp,var-tmp}
fi

start=$SECONDS
digest=$(skopeo inspect --retry-times 4 --override-os linux --override-arch amd64 --format '{{.Digest}}' "docker://$IMAGE") || die "cannot read $IMAGE"
if [[ $(cat "$WORK/base.digest" 2>/dev/null) != "$digest" ]]; then
    if mountpoint -q "$WORK/merged" || [[ -n $(ls -A "$WORK/up" 2>/dev/null) ]]; then
        die "a newer base ($digest) exists but $WORK/up has changes made on the old one; commit or clear them first"
    fi
    rm -rf "$WORK/base" "$WORK/tree" "$WORK/tree.json" "$WORK/base.digest"
    repo=${IMAGE%@*}
    [[ ${repo##*/} == *:* ]] && repo=${repo%:*}
    skopeo copy -q --retry-times 4 --override-os linux --override-arch amd64 "docker://$repo@$digest" "dir:$WORK/base" 2>&1 | grep -v 'Rolling back transaction' || true
    [[ -f $WORK/base/manifest.json ]] || die "download failed"
    echo "$digest" > "$WORK/base.digest"
    echo "downloaded $(du -sm "$WORK/base" | cut -f1) MB in $((SECONDS - start))s"
fi
python3 -I "$here/unpack.py" "$WORK/base" "$WORK/tree"
echo "base $IMAGE $digest"
