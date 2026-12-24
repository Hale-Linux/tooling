"""Show which files make two builds of the image differ, layer by layer.  usage: compare-images.py OLD NEW

OLD and NEW are OCI layouts. Every layer in the list is something people have to download with the update.
"""

import collections
import hashlib
import json
import pathlib
import subprocess
import sys
import tarfile

FIELDS = ("content", "date", "mode", "owner", "group", "size", "attributes")


def blob(layout, descriptor):
    return pathlib.Path(layout) / "blobs/sha256" / descriptor["digest"].removeprefix("sha256:")


def layers(layout):
    index = json.loads((pathlib.Path(layout) / "index.json").read_text())
    return json.loads(blob(layout, index["manifests"][-1]).read_text())["layers"]


def files(layout, layer):
    unpack = subprocess.Popen(["zstd", "-dc", str(blob(layout, layer))], stdout=subprocess.PIPE)
    found = {}
    with tarfile.open(fileobj=unpack.stdout, mode="r|") as tar:
        for m in tar:
            body = tar.extractfile(m).read() if m.isreg() else m.linkname.encode()
            found[m.name] = (hashlib.sha256(body).digest(), m.mtime, m.mode, m.uid, m.gid, m.size, sorted(m.pax_headers.items()))
    if unpack.wait():
        sys.exit(f"cannot unpack {layer['digest']}")
    return found


old, new = layers(sys.argv[1]), layers(sys.argv[2])
kept = {l["digest"] for l in old} & {l["digest"] for l in new}
before = collections.defaultdict(list)  # several, because many layers bring the same folder
for layer in old:
    if layer["digest"] not in kept:
        for name, state in files(sys.argv[1], layer).items():
            before[name].append(state)

changed = [l for l in new if l["digest"] not in kept]
print(f"{len(changed)} of {len(new)} layers are new, {sum(l['size'] for l in changed) / 1048576:.0f} MiB")
seen = set()
for layer in changed:
    now = files(sys.argv[2], layer)
    seen |= now.keys()
    reasons = collections.defaultdict(list)
    for name, state in now.items():
        if name not in before:
            reasons["new"].append(name)
        elif state not in before[name]:
            reasons["+".join(f for f, a, b in zip(FIELDS, before[name][-1], state) if a != b)].append(name)
    print(f"\n{layer['size'] / 1048576:7.1f} MiB, {len(now)} files")
    if not reasons:
        print("        the same files, grouped differently")
    for reason, names in sorted(reasons.items(), key=lambda r: -len(r[1])):
        print(f"  {len(names):6} {reason}: {' '.join(names[:4])}")
gone = sorted(before.keys() - seen)
if gone:
    print(f"\n{len(gone)} files are gone: {' '.join(gone[:8])}")
