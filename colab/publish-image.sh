#!/bin/bash
# Sign the finished image and hand it to a registry, from where installed computers take it as an update.
#
# usage: publish-image.sh KEY PASSPHRASE-FILE [TARGET]
#   needs  /content/out/oci         the image from build-image.sh, built with everything in image/parts.txt
#          KEY                      the private half of image/signing/hale.pub
#   TARGET                          docker://ghcr.io/hale-linux/hale:45 unless given; log in before with
#                                   skopeo login ghcr.io (a token that may write packages)
#   OCI, RULES                      another place of the image and of image/signing, as in the workflow
#                                   image/.github/workflows/publish.yml, which is the usual way
# Installed computers refuse an image that this key did not sign, so everything is checked before it is sent.
set -euo pipefail

(($# == 2 || $# == 3)) || { sed -n '2,12s/^# \{0,1\}//p' "$0" >&2; exit 64; }
key=$1 phrase=$2 target=${3:-docker://ghcr.io/hale-linux/hale:45}
rules=${RULES:-/content/src/image/signing} layout=${OCI:-/content/out/oci}
image=oci:$layout:hale name=ghcr.io/hale-linux/hale:45
fail() { echo "publish-image.sh: $*" >&2; exit 1; }

# What a computer would find at this path: the topmost layer that has it.
inside() {
    local digest
    for digest in $(skopeo inspect "$image" | jq -r '.Layers | reverse[]'); do
        zstd -dcq "$layout/blobs/${digest/://}" | tar -xO --wildcards --no-anchored "$1" 2>/dev/null && return
    done
    return 1
}

[[ -s $rules/hale.pub ]] || fail "image/signing/hale.pub is missing: installed computers would accept anything"
inside usr/share/pki/containers/hale.pub | cmp -s - "$rules/hale.pub" || fail "the image was built without this public key"
for file in usr/libexec/hale/{haled,hale-session,hale-approve,hale-greeter} usr/lib/memo/memo-backend; do
    (($(inside "$file" | wc -c) > 1000)) || fail "the image was built without $file"
done
to=() from=()
if [[ $target == docker://127.0.0.1* ]]; then to=(--dest-tls-verify=false) from=(--tls-verify=false); fi

# The signature names the place people take the image from, also when it is sent somewhere else first.
skopeo --registries.d "$rules" copy --retry-times 4 --preserve-digests "${to[@]}" \
    --sign-by-sigstore-private-key "$key" --sign-passphrase-file "$phrase" --sign-identity "$name" "$image" "$target"

digest=$(skopeo inspect "${from[@]}" --format '{{.Digest}}' "$target")
[[ $digest == "$(skopeo inspect --format '{{.Digest}}' "$image")" ]] || fail "the registry holds another image now: $digest"
signatures=$(skopeo inspect "${from[@]}" --raw "${target%:*}:${digest/:/-}.sig" | jq '.layers | length')
echo "published $digest with $signatures signature(s)"
