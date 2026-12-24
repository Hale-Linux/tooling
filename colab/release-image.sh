#!/bin/bash
# Give a finished image to GitHub, where it is signed and published: the last step after build-image.sh. It runs
# on a computer that is signed in with gh, not on the build machine.
#
# usage: release-image.sh OCI-LAYOUT NAME NOTES-FILE [TAG]
#   NAME   the release, such as 0.1.20261224      NOTES-FILE   what is new, for people
#   TAG    45 unless given: all installed computers take it. "test" reaches nobody.
set -euo pipefail

(($# == 3 || $# == 4)) || { sed -n '2,8s/^# \{0,1\}//p' "$0" >&2; exit 64; }
layout=$1 name=$2 notes=$3 tag=${4:-45} repo=Hale-Linux/image
[[ -s $layout/index.json && -s $notes ]] || { echo "release-image.sh: no image or no notes" >&2; exit 1; }

work=$(mktemp -d "${layout%/}.XXXXXX"); trap 'rm -rf "$work"' EXIT
tar -C "$layout" -cf "$work/hale-oci.tar" .
sum=$(sha256sum "$work/hale-oci.tar" | cut -d' ' -f1)
gh release view "$name" -R "$repo" >/dev/null 2>&1 || gh release create "$name" -R "$repo" --title "Hale $name" --notes-file "$notes" --prerelease
gh release upload "$name" "$work/hale-oci.tar" -R "$repo" --clobber
gh workflow run publish.yml -R "$repo" -f release="$name" -f sha256="$sum" -f tag="$tag"
echo "on its way: gh run list -R $repo -w publish.yml"
