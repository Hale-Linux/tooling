# For test-install.sh and test-pages.sh: a root shell on the serial line, for "hale-vm sh". Neither a finished medium nor the
# system that it installs has one.

# A copy of a medium that opens the shell. The kernel arguments in its boot menu are exchanged in place, so it still starts
# through its own boot loader.
medium_with_shell() {   # ISO COPY
    mkdir -p "$(dirname "$2")"
    cp --reflink=auto "$1" "$2"
    python3 - "$2" <<'EOF'
import mmap, sys
calm, shell = b"loglevel=3 rd.udev.log_level=3 vt.global_cursor_default=0", b"systemd.debug_shell=ttyS0"
with open(sys.argv[1], "r+b") as file, mmap.mmap(file.fileno(), 0) as medium:
    at, found = medium.find(calm), 0
    while at >= 0:
        medium[at:at + len(calm)] = shell.ljust(len(calm))
        at, found = medium.find(calm, at + 1), found + 1
    if not found:
        sys.exit("the boot menu of this medium has other kernel arguments than expected")
EOF
}

# For the shell of the medium, before the first start of what was installed: that opens one, too.
# shellcheck disable=SC2034
shell_for_installed='for part in /dev/vda?*; do
    mount -t ext4 "$part" /mnt 2> /dev/null || continue  # nothing else: a Windows beside Hale has to stay as it is
    for entry in /mnt/loader/entries/*.conf /mnt/grub2/hale/entries/*.conf; do [[ -f $entry ]] && sed -i "/^options /s/\$/ systemd.debug_shell=ttyS0/" "$entry" && grep "^options" "$entry"; done
    touch -c -d "@$(date +%s)" /mnt/{loader,grub2/hale}/entries{,/*}  # the menu names the versions only while both are equally old
    umount /mnt
done; sync'
