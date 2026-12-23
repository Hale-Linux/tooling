#!/bin/bash
# Install the compilers and headers the parts of Hale need. Safe to run again.
set -euo pipefail

[[ $EUID == 0 ]] || { echo "toolchains.sh: must run as root" >&2; exit 64; }
export DEBIAN_FRONTEND=noninteractive HOME=/root
logs=/content/jobs
mkdir -p "$logs"

packages() {
    apt-get update -qq || true
    apt-get install -y -qq --no-install-recommends pkg-config make clang llvm lld libxkbcommon-dev libinput-dev \
        libudev-dev libseat-dev libpam0g-dev libdrm-dev libgbm-dev libwayland-dev libbpf-dev libelf-dev \
        fontconfig libfontconfig-dev grub2-common librsvg2-bin jq rsync
}
rust() {
    command -v cargo > /dev/null || curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal -c clippy -c rustfmt
    ln -sf /root/.cargo/bin/* /usr/local/bin/
}
go_tools() {
    if ! command -v go > /dev/null; then
        version=$(curl -sSf 'https://go.dev/dl/?mode=json' | jq -r '.[0].version')
        curl -sSf -L "https://go.dev/dl/$version.linux-amd64.tar.gz" | tar -C /usr/local -xz
        ln -sf /usr/local/go/bin/go /usr/local/go/bin/gofmt /usr/local/bin/
    fi
}

packages > "$logs/toolchain-apt.log" 2>&1 & apt=$!
rust > "$logs/toolchain-rust.log" 2>&1 & rust=$!
go_tools > "$logs/toolchain-go.log" 2>&1 & go=$!
for job in "$apt apt" "$rust rust" "$go go"; do
    read -r pid name <<< "$job"
    wait "$pid" || { tail -20 "$logs/toolchain-$name.log" >&2; echo "toolchains.sh: $name failed" >&2; exit 1; }
done
echo "ready: $(go version | cut -d' ' -f3), $(rustc --version | cut -d' ' -f1,2), $(clang --version | head -1)"
