#!/bin/bash
# Prepare a fresh Colab machine for image work. Safe to run again.
set -euo pipefail

PROOT_VERSION=5.5.0
PROOT_SHA256=db185300a9daabbce86aca7632d8c7fdc4249f6f153171954013b70c5f491ec0

[[ $EUID == 0 ]] || { echo "setup.sh: must run as root" >&2; exit 64; }
here=$(dirname "$(realpath "$0")")
export DEBIAN_FRONTEND=noninteractive
missing() { local tool; for tool in skopeo fuse-overlayfs igzip zstd pigz jq getcap gcc xorriso mksquashfs mcopy mkfs.vfat; do command -v "$tool" >/dev/null || echo "$tool"; done; }
if [[ -n $(missing) ]]; then
    apt-get update -qq 2>/dev/null || true
    apt-get install -y -qq --no-install-recommends \
        skopeo fuse-overlayfs fuse3 isal zstd pigz jq libcap2-bin gcc libc6-dev xorriso squashfs-tools mtools dosfstools >/dev/null
    [[ -z $(missing) ]] || { echo "setup.sh: still missing: $(missing | tr '\n' ' ')" >&2; exit 1; }
fi

# Ubuntu's proot (5.1.0) does not translate statx() and must not be used.
bin=/usr/local/bin/proot
if ! echo "$PROOT_SHA256  $bin" | sha256sum -c --status 2>/dev/null; then
    tmp=$(mktemp)
    trap 'rm -f "$tmp"' EXIT
    curl -sfL --retry 3 -o "$tmp" "https://github.com/proot-me/proot/releases/download/v$PROOT_VERSION/proot"
    echo "$PROOT_SHA256  $tmp" | sha256sum -c --status || { echo "setup.sh: proot has the wrong checksum" >&2; exit 1; }
    install -m 755 "$tmp" "$bin"
fi
hash -r

# Only for pictures of the desktop, see shot.sh.
gcc -shared -fPIC -O2 -Wall -Wextra -Werror -o /usr/local/lib/soft-udmabuf.so "$here/soft-udmabuf.c"

# Builds happen in memory, that is several times faster than the disk.
mkdir -p /content/{ram,jobs,out,parts,src}
mountpoint -q /content/ram || mount -t tmpfs -o size=85%,mode=755 tmpfs /content/ram
echo "ready: $(skopeo --version), proot $PROOT_VERSION, $(nproc) CPUs, $(free -g | awk '/Mem/{print $2}') GB RAM, $(df -BG --output=avail /content | tail -1 | tr -d ' ') free"
