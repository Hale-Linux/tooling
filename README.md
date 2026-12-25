# Hale tooling

Tools for building and testing Hale. Nothing in here is installed on a Hale computer.

| path | what it does |
|---|---|
| `cmd/hale-registry` | serves an image to a test machine without publishing it |
| `cmd/hale-vm` | starts a test machine and uses it like a person: keys, pointer, pictures, a shell |
| `colab/setup.sh`, `colab/toolchains.sh` | prepare a new build machine; compilers for the parts |
| `colab/parts.sh` | builds other repositories and collects what they install |
| `colab/build-image.sh` | builds the system image out of `image` and the parts |
| `colab/build-iso.sh` | builds the installation medium out of `iso` and the parts |
| `colab/medium.sh` | makes both media out of a published Hale, on a machine that has nothing yet |
| `colab/release-image.sh` | gives a finished image to GitHub, which signs and publishes it |
| `colab/publish-image.sh` | signs an image and sends it to a registry; the workflow of `image` uses it |
| `colab/in-root.sh` | runs a command inside an unpacked system |
| `colab/shot.sh` | starts the desktop without a screen and takes a picture |
| `colab/lint.sh` | runs bootc's own checks on an unpacked system |
| `colab/base.sh`, `colab/unpack.py`, `colab/prepare-base.sh` | fetch and unpack the base image |
| `colab/windows-parts.sh` | makes what a disk needs to look like one with Windows on it |
| `colab/part-layers.py` | gives each part a layer of its own, so that a small change is a small update |
| `colab/prune-layout.py` | drops layers a finished image no longer uses |
| `colab/compare-images.py` | shows what an update from one build to the next consists of |
| `vm/install-by-hand.sh` | installs an image on a test machine without the installer |
| `vm/try.sh` | installs and starts Hale in a window on this computer, for trying it by hand |
| `vm/check-system.sh` | looks for faults from inside an installed system |
| `vm/shell.sh` | gives a medium and what it installs a root shell for the tests |
| `vm/memory.sh` | shows which programs of a running system take the memory |
| `vm/test-install.sh` | installs in a virtual machine from the medium, through the installer's engine, and starts the result |
| `vm/test-pages.sh` | installs in a virtual machine through the pages, with the keyboard, as a person does |
| `vm/test-update.sh` | logs in to that machine and takes an update in Hale Center as a person does, then checks everything |
| `vm/windows-disk.sh` | turns the empty disk of a test machine into one with Windows on it, for `test-install.sh -p`, and tells later whether Hale left it alone |
| `vm/plans/` | the answers of a person to the installer's questions, for `test-install.sh` |

`make check` tests the tools, `make build` compiles them into `build/`.

A build machine needs neither podman nor a privileged container; the scripts run on a Google Colab
machine and in any Ubuntu 24.04 container.

## Licence

GPL-3.0-or-later, see `LICENSE`.
