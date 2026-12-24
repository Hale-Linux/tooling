#!/bin/bash
# Install the compilers and headers the parts of Hale need. Safe to run again.
#
# usage: toolchains.sh [apt|rust|go|flutter]...      all of them without a name; only memo-package needs flutter
set -euo pipefail

[[ $EUID == 0 ]] || { echo "toolchains.sh: must run as root" >&2; exit 64; }
export DEBIAN_FRONTEND=noninteractive HOME=/root
logs=/content/jobs
mkdir -p "$logs"
# Fixed: another compiler makes other files out of the same source, and everybody would have to download programs in which
# nothing has changed. Raise them now and then, together, with a tag.
RUST=1.101.0 GO=1.27.5

packages() {
    apt-get update -qq || true
    apt-get install -y -qq --no-install-recommends pkg-config make clang llvm lld libxkbcommon-dev libinput-dev \
        libudev-dev libseat-dev libpam0g-dev libdrm-dev libgbm-dev libwayland-dev libbpf-dev libelf-dev \
        fontconfig libfontconfig-dev grub2-common librsvg2-bin jq rsync \
        libgtk-3-dev liblzma-dev ninja-build cmake file patchelf
}
rust() {
    command -v cargo > /dev/null || curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal -c clippy -c rustfmt --default-toolchain "$RUST"
    ln -sf /root/.cargo/bin/* /usr/local/bin/
}
go_tools() {
    if [[ $(go version 2> /dev/null) != *"go$GO "* ]]; then
        rm -rf /usr/local/go
        curl -sSf -L "https://go.dev/dl/go$GO.linux-amd64.tar.gz" | tar -C /usr/local -xz
        ln -sf /usr/local/go/bin/go /usr/local/go/bin/gofmt /usr/local/bin/
    fi
}

# Only Memo's window needs it (repository memo-package).
flutter_kit() {
    local version=3.44.6 sum=a6320fd72e9a2690c08e2a6a70874a30cb120dee7c78f49d2c628bd7c9e20525 archive=/content/flutter.tar.xz
    if [[ ! -e /content/flutter/bin/cache/flutter-$version ]]; then
        curl -sSf -o "$archive" "https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_$version-stable.tar.xz"
        sha256sum -c <<< "$sum  $archive"
        rm -rf /content/flutter
        tar -C /content -xJf "$archive"
        rm "$archive"
        touch "/content/flutter/bin/cache/flutter-$version"
    fi
    git config --global --get-all safe.directory | grep -qx /content/flutter || git config --global --add safe.directory /content/flutter
    ln -sf /content/flutter/bin/flutter /content/flutter/bin/dart /usr/local/bin/
    flutter config --no-analytics --enable-linux-desktop
    flutter precache --linux
}

wanted=("$@"); if ((! $#)); then wanted=(apt rust go flutter); fi
declare -A running
for name in "${wanted[@]}"; do
    case $name in apt) get=packages ;; rust) get=rust ;; go) get=go_tools ;; flutter) get=flutter_kit ;; *) sed -n '4s/^# //p' "$0" >&2; exit 64 ;; esac
    "$get" > "$logs/toolchain-$name.log" 2>&1 & running[$name]=$!
done
for name in "${wanted[@]}"; do
    wait "${running[$name]}" || { tail -20 "$logs/toolchain-$name.log" >&2; echo "toolchains.sh: $name failed" >&2; exit 1; }
done
echo "ready: $(go version | cut -d' ' -f3), $(rustc --version | cut -d' ' -f1,2), $(clang --version | head -1)"
