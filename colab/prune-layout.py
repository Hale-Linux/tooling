"""Remove from an OCI layout every blob that its images do not use.  usage: prune-layout.py LAYOUT

When a new image takes over a tag, skopeo keeps the old one without a tag; that one goes too.
"""

import json
import pathlib
import sys

layout = pathlib.Path(sys.argv[1])
blobs = layout / "blobs" / "sha256"
used = set()


def use(descriptor):
    name = descriptor["digest"].removeprefix("sha256:")
    used.add(name)
    if descriptor["mediaType"].endswith(("manifest.v1+json", "index.v1+json")):
        document = json.loads((blobs / name).read_text())
        for part in [document.get("config"), *document.get("layers", []), *document.get("manifests", [])]:
            if part:
                use(part)


index = json.loads((layout / "index.json").read_text())
newest = {m.get("annotations", {}).get("org.opencontainers.image.ref.name", ""): m for m in index["manifests"]}
index["manifests"] = [m for tag, m in newest.items() if tag] or list(newest.values())
(layout / "index.json").write_text(json.dumps(index))
for manifest in index["manifests"]:
    use(manifest)
missing = [name for name in used if not (blobs / name).exists()]
if missing:
    sys.exit(f"{len(missing)} blobs are missing, nothing removed")
for blob in blobs.iterdir():
    if blob.name not in used:
        blob.unlink()
