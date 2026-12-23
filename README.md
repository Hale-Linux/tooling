# Hale tooling

Tools for building and testing Hale. Nothing in here is installed on a Hale computer.

| path | what it does |
|---|---|
| `cmd/hale-registry` | serves an image to a test machine without publishing it |
| `cmd/hale-vm` | starts a test machine and uses it like a person: keys, pointer, pictures, a shell |
| `colab/build-image.sh` | builds the system image on a build machine |
| `colab/build-iso.sh` | builds the installation medium |
| `colab/in-root.sh` | runs a command inside an unpacked system |
| `colab/shot.sh` | starts the desktop without a screen and takes a picture |
| `colab/lint.sh` | runs bootc's own checks on an unpacked system |
| `colab/base.sh`, `colab/unpack.py` | fetch and unpack the base image |

`make check` tests the tools, `make build` compiles them into `build/`.

A build machine needs neither podman nor a privileged container; the scripts run on a Google Colab
machine and in any Ubuntu 24.04 container.
