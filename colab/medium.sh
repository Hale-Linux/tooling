#!/bin/bash
# Makes both installation media out of a published Hale, on a fresh build machine (Ubuntu 24.04, root, 8 cores, 50 GB of
# memory) that has nothing yet:
#
#   git clone https://github.com/Hale-Linux/tooling /content/tooling && bash /content/tooling/colab/medium.sh
#
# usage: medium.sh [TAG [BRANCH]]
#   TAG     of the image in the registry, 45 unless given; "test" is the last trial of the release line, for a rehearsal
#   BRANCH  of installer and iso, main unless given; a repository without it stays on main
#
# /content/line and /content/src are removed and fetched again. The system on the large medium is the one from the registry,
# so whoever installs without internet gets exactly what computers have. The rest comes from the tags in release/versions.txt.
# build-iso.sh looks through both media at the end; the last lines are their sizes and sums, below /content/out.
set -euo pipefail

tag=${1:-45} branch=${2:-main}
[[ $tag =~ ^[a-z0-9.-]+$ && $EUID == 0 && -d /content ]] || { sed -n '2,14s/^# \{0,1\}//p' "$0" >&2; exit 64; }
mkdir -p /content/jobs /content/out && cd /content

rm -rf line src
git clone -q https://github.com/Hale-Linux/image line
bash line/release/fetch.sh line/release/versions.txt /content/src
for name in iso installer; do
    git clone -q "https://github.com/Hale-Linux/$name" "src/$name"
    git -C "src/$name" checkout -q "origin/$branch" 2> /dev/null || git -C "src/$name" checkout -q origin/main
done
for folder in src/*; do printf '%-13s %s\n' "${folder#src/}" "$(git -C "$folder" log -1 --format='%h %s')"; done

cd src
bash tooling/colab/setup.sh
bash tooling/colab/toolchains.sh
MEMO_SRC=/content/src/memo bash tooling/colab/parts.sh brand boot installer tooling memo-package
rm -rf /content/out/oci
skopeo copy -q --retry-times 3 --preserve-digests "docker://ghcr.io/hale-linux/hale:$tag" oci:/content/out/oci:hale
echo "the system is $(jq -r '.manifests[0].digest' /content/out/oci/index.json)"
bash tooling/colab/build-iso.sh --full
ls -l /content/out/*.iso && sha256sum /content/out/*.iso
