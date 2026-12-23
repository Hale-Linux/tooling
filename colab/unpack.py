#!/usr/bin/env python3
"""Unpack an image saved in skopeo's dir: layout into one root filesystem.

usage: unpack.py IMAGE_DIR ROOT_DIR

Layers are applied in order. A layer's whiteouts act on what the layers below it
left behind, so they are applied before the layer's own files are extracted. Every
layer's uncompressed checksum is compared with the image's config.
Does nothing if ROOT_DIR already holds the same image.
"""
import concurrent.futures
import hashlib
import json
import os
import shutil
import subprocess
import sys
import time

WHITEOUT = ".wh."
OPAQUE = ".wh..wh..opq"


def die(message):
    sys.exit(f"unpack.py: {message}")


def decompressor(media_type):
    if media_type.endswith("zstd"):
        return ["zstd", "-dc"]
    if media_type.endswith("gzip"):
        return ["igzip", "-dc"] if shutil.which("igzip") else ["pigz", "-dc"]
    if media_type.endswith(".tar"):
        return ["cat"]
    die(f"unknown layer type {media_type}")


def decompress(blob, media_type, out):
    """Write the plain tar to out and return its sha256."""
    digest = hashlib.sha256()
    with open(blob, "rb") as src, open(out, "wb") as dst:
        proc = subprocess.Popen(decompressor(media_type), stdin=src, stdout=subprocess.PIPE)
        while chunk := proc.stdout.read(1 << 20):
            digest.update(chunk)
            dst.write(chunk)
    if proc.wait():
        die(f"cannot decompress {blob}")
    return "sha256:" + digest.hexdigest()


def inside(root, path):
    """Resolve path below root, following links as the image itself would see them."""
    parts, done, hops = [p for p in path.split("/") if p not in ("", ".")], [], 0
    while parts:
        part = parts.pop(0)
        if part == "..":
            done = done[:-1]
            continue
        full = os.path.join(root, *done, part)
        if os.path.islink(full):
            hops += 1
            if hops > 40:
                die(f"too many links in {path}")
            target = os.readlink(full)
            if target.startswith("/"):
                done = []
            parts = [p for p in target.split("/") if p not in ("", ".")] + parts
        else:
            done.append(part)
    return os.path.join(root, *done)


def remove(path):
    if os.path.isdir(path) and not os.path.islink(path):
        shutil.rmtree(path)
    elif os.path.lexists(path):
        os.unlink(path)


def apply_whiteouts(tar, root):
    """Delete what this layer hides from the layers below it; return how many."""
    found = subprocess.run(["tar", "--quoting-style=literal", "-tf", tar, "--wildcards", "*" + WHITEOUT + "*"],
                           capture_output=True, text=True, errors="surrogateescape").stdout.splitlines()
    count = 0
    for entry in found:
        parent, name = os.path.split(entry.rstrip("/"))
        if not name.startswith(WHITEOUT):
            continue
        folder = inside(root, parent)
        if name == OPAQUE:
            for child in os.listdir(folder) if os.path.isdir(folder) else []:
                remove(os.path.join(folder, child))
        else:
            remove(os.path.join(folder, name[len(WHITEOUT):]))
        count += 1
    return count


def extract(tar, root):
    # No --overwrite: tar must replace files, not write through them, or a hard
    # link shared with another path would change too.
    proc = subprocess.run(["tar", "-C", root, "--numeric-owner", "--xattrs", "--xattrs-include=*",
                           "--exclude=" + WHITEOUT + "*", "-xpf", tar], capture_output=True, text=True)
    if proc.returncode or proc.stderr.strip():
        die(f"tar failed on {tar}: {proc.stderr.strip()[:800]}")


def main():
    if len(sys.argv) != 3:
        die(__doc__.split("\n\n")[1])
    image, root = (os.path.abspath(p) for p in sys.argv[1:])
    if root == "/" or image == root:
        die("ROOT_DIR must be a separate directory")
    try:
        with open(os.path.join(image, "manifest.json"), encoding="utf-8") as f:
            manifest = json.load(f)
    except OSError as e:
        die(f"{image} is not a skopeo dir: image ({e})")
    if "layers" not in manifest:
        die("this is an image index, not a single image; pull one platform")
    stamp, digest = root + ".json", manifest["config"]["digest"]
    if os.path.exists(stamp) and json.load(open(stamp, encoding="utf-8")).get("config") == digest:
        print(f"already unpacked: {digest}")
        return
    if os.path.exists(root) and os.listdir(root):
        die(f"{root} is not empty and is not this image; remove it first")
    os.makedirs(root, exist_ok=True)
    with open(os.path.join(image, digest.split(":")[1]), encoding="utf-8") as f:
        diff_ids = json.load(f)["rootfs"]["diff_ids"]
    layers = manifest["layers"]
    if len(diff_ids) != len(layers):
        die("the image's config and manifest disagree on the number of layers")

    scratch, start, whiteouts = root + ".tmp", time.time(), 0
    shutil.rmtree(scratch, ignore_errors=True)
    os.makedirs(scratch)
    with concurrent.futures.ThreadPoolExecutor(1) as pool:
        def fetch(i):
            blob = os.path.join(image, layers[i]["digest"].split(":")[1])
            return pool.submit(decompress, blob, layers[i]["mediaType"], os.path.join(scratch, f"{i}.tar"))
        ahead = {i: fetch(i) for i in range(min(2, len(layers)))}
        for i in range(len(layers)):
            if ahead.pop(i).result() != diff_ids[i]:
                die(f"layer {i} does not match the checksum in the image's config")
            if i + 2 < len(layers):
                ahead[i + 2] = fetch(i + 2)
            tar = os.path.join(scratch, f"{i}.tar")
            whiteouts += apply_whiteouts(tar, root)
            extract(tar, root)
            os.unlink(tar)
    shutil.rmtree(scratch)
    with open(stamp, "w", encoding="utf-8") as f:
        json.dump({"config": digest, "layers": len(layers), "whiteouts": whiteouts}, f)
    print(f"unpacked {len(layers)} layers, {whiteouts} whiteouts applied, {time.time() - start:.0f}s")


if __name__ == "__main__":
    main()
