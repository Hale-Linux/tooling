"""Give every part a layer of its own, so that a change in one of them is a small update.

usage: part-layers.py leave-out COPY PART...      remove the files of the parts from a copy of the finished tree
       part-layers.py add LAYOUT ROOT PART...     put them into an OCI layout, in layers of their own

ROOT is the finished tree, PART is what "make install DESTDIR=" of a repository produced. The contents
come from ROOT, because the build may have changed or removed a file after it was added. A large file does
not share its layer: most changes of Memo, for example, leave its big programs as they are.
"""

import datetime
import hashlib
import json
import os
import pathlib
import stat
import sys
import tarfile

LARGE = 4 << 20  # bytes


def owned(root, parts):
    """Which files of the tree belong to which part; what two parts bring belongs to the later one."""
    owner = {}
    for part in parts:
        for folder, folders, files in os.walk(part):
            for name in files + [f for f in folders if os.path.islink(os.path.join(folder, f))]:
                path = os.path.relpath(os.path.join(folder, name), part)
                if os.path.lexists(root / path):
                    owner[path] = part
    return owner


def leave_out(copy, parts):
    folders = set()
    for path in owned(copy, parts):
        os.unlink(copy / path)
        folders.add((copy / path).parent)
    for folder in folders:
        os.utime(folder, (0, 0))  # the date that every folder of the image has


def entry(root, path):
    at = root / path
    state = at.lstat()
    if os.listxattr(at, follow_symlinks=False):
        sys.exit(f"/{path} has extended attributes, which this tool would lose")
    info = tarfile.TarInfo(path)
    info.mode, info.uid, info.gid = stat.S_IMODE(state.st_mode), state.st_uid, state.st_gid
    if stat.S_ISDIR(state.st_mode):
        info.type = tarfile.DIRTYPE
    elif stat.S_ISLNK(state.st_mode):
        info.type, info.linkname = tarfile.SYMTYPE, os.readlink(at)
    elif stat.S_ISREG(state.st_mode):
        info.size = state.st_size
    else:
        sys.exit(f"/{path} is not a file")
    return info


def write(blobs, root, paths):
    folders = {str(p) for path in paths for p in pathlib.PurePath(path).parents} - {"."}
    raw = blobs / "new-layer"
    with tarfile.open(raw, "w", format=tarfile.PAX_FORMAT) as tar:
        for path in sorted(folders) + sorted(paths):
            info = entry(root, path)
            if info.isreg():
                with open(root / path, "rb") as body:
                    tar.addfile(info, body)
            else:
                tar.addfile(info)
    return keep(blobs, raw, "application/vnd.oci.image.layer.v1.tar")


def keep(blobs, file, kind):
    with open(file, "rb") as body:
        name = hashlib.file_digest(body, "sha256").hexdigest()
    size = file.stat().st_size
    file.rename(blobs / name)
    return {"mediaType": kind, "digest": f"sha256:{name}", "size": size}


def document(blobs, content, kind):
    file = blobs / "new-document"
    file.write_text(json.dumps(content, separators=(",", ":")))
    return keep(blobs, file, kind)


def add(layout, root, parts):
    blobs = layout / "blobs" / "sha256"
    load = lambda d: json.loads((blobs / d["digest"].removeprefix("sha256:")).read_text())
    index = json.loads((layout / "index.json").read_text())
    (old,) = index["manifests"]
    manifest = load(old)
    config = load(manifest["config"])
    # The layers were made for a fixed day, see build-image.sh. Computers tell a newer image from an older one by this date.
    config["created"] = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    owner = owned(root, parts)
    for part in parts:
        paths = [path for path, whose in owner.items() if whose == part]
        if not paths:
            sys.exit(f"nothing of {part.name} is in the tree")
        large = [path for path in sorted(paths) if (root / path).lstat().st_size >= LARGE]
        groups = [[path] for path in large] + [[path for path in paths if path not in large]]
        size = 0
        for group in filter(None, groups):
            layer = write(blobs, root, group)
            size += layer["size"]
            manifest["layers"].append(layer)
            config["rootfs"]["diff_ids"].append(layer["digest"])
            config.setdefault("history", []).append({"created": config["created"], "created_by": "hale", "comment": f"hale/{part.name}"})
        print(f"{part.name}: {len(paths)} files, {size / 1048576:.1f} MiB, {len(large)} of them in a layer of their own")
    manifest["config"] = document(blobs, config, manifest["config"]["mediaType"])
    index["manifests"] = [old | document(blobs, manifest, old["mediaType"])]
    (layout / "index.json").write_text(json.dumps(index))


if __name__ == "__main__":
    match sys.argv[1:]:
        case ["leave-out", copy, *parts]:
            leave_out(pathlib.Path(copy), [pathlib.Path(p) for p in parts])
        case ["add", layout, root, *parts]:
            add(pathlib.Path(layout), pathlib.Path(root), [pathlib.Path(p) for p in parts])
        case _:
            sys.exit(__doc__)
