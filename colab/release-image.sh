#!/bin/bash
# Give a finished image to GitHub, where it is signed and published: the last step after build-image.sh. It runs
# on a computer that is signed in with gh, not on the build machine.
#
# usage: release-image.sh OCI-LAYOUT NAME NOTES-FILE [TAG]
#   NAME   the release, such as 0.2                NOTES-FILE   what is new, for people
#   TAG    "test" unless given, which reaches nobody. With 45 all installed computers take it.
set -euo pipefail

(($# == 3 || $# == 4)) || { sed -n '2,8s/^# \{0,1\}//p' "$0" >&2; exit 64; }
layout=$1 name=$2 notes=$3 tag=${4:-test} repo=Hale-Linux/image
# The release line counts on from the newest number: a trial must not look like a version.
[[ $tag == 45 || ! $name =~ ^[0-9.]+$ ]] || { echo "release-image.sh: call a trial something like $name-test" >&2; exit 64; }
trial=(); [[ $tag == 45 ]] || trial=(--prerelease)
[[ -s $layout/index.json && -s $notes ]] || { echo "release-image.sh: no image or no notes" >&2; exit 1; }

work=$(mktemp -d "${layout%/}.XXXXXX"); trap 'rm -rf "$work"' EXIT
# In pieces: a line that breaks costs one of them and not everything, and pieces that arrived are not sent again.
tar -C "$layout" --sort=name --mtime=@0 --owner=0 --group=0 -cf - . | tee >(sha256sum | cut -d' ' -f1 > "$work/sum") | split -b 64M -d -a 3 - "$work/hale-oci.tar."
until [[ -s $work/sum ]]; do sleep 0.2; done
sum=$(<"$work/sum")
gh release view "$name" -R "$repo" >/dev/null 2>&1 || gh release create "$name" -R "$repo" --title "Hale $name" --notes-file "$notes" "${trial[@]}"
there() { gh release view "$name" -R "$repo" --json assets --jq '.assets[] | select(.state == "uploaded") | "\(.name) \(.digest)"'; }
have=$(there)
for piece in "$work"/hale-oci.tar.*; do
    file=$(basename "$piece") digest=sha256:$(sha256sum "$piece" | cut -d' ' -f1)
    if grep -qxF "$file $digest" <<< "$have"; then continue; fi
    for try in 1 2 3 4 5 6; do
        timeout 600 gh release upload "$name" "$piece" -R "$repo" --clobber && break
        ((try < 6)) || { echo "release-image.sh: $file does not arrive; run this again to go on from there" >&2; exit 1; }
        sleep $((try * 5))
    done
    echo "$file"
done
gh workflow run publish.yml -R "$repo" -f release="$name" -f sha256="$sum" -f tag="$tag"
echo "on its way: gh run list -R $repo -w publish.yml"
