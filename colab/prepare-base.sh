#!/bin/bash
# Put the unpacked base image into memory for the builders. The image and the medium may be built at
# the same time: the second caller waits, and nobody ever sees a half-copied tree.
#
# usage: prepare-base.sh      makes /content/ram/base
set -euo pipefail

here=$(dirname "$(realpath "$0")")
ram=/content/ram
exec 9>"$ram/.base.lock"
flock 9
if [[ -x $ram/base/usr/bin/dnf5 ]]; then exit 0; fi
[[ ! -e $ram/base ]] || { echo "prepare-base.sh: $ram/base is incomplete, remove it first" >&2; exit 1; }
bash "$here/base.sh" quay.io/fedora/fedora-bootc:45
cp -a /content/work/tree "$ram/base.copy"
mv -T "$ram/base.copy" "$ram/base"
