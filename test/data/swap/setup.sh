#!/bin/sh

# Sourced inside test containers (with test/lib.sh) to fake a host for the swap
# step: 256M of memory in /tmp/meminfo, read through PRIMER_STEP_SWAP_MEMINFO.
# The step never touches swap, sysfs or sysctl from a container, so these need
# no stubs. Use swap_stub for the tools of boot loaders and init systems.

printf 'MemTotal:         262144 kB\nMemFree:          131072 kB\n' > /tmp/meminfo
PRIMER_STEP_SWAP_MEMINFO=/tmp/meminfo
export PRIMER_STEP_SWAP_MEMINFO

# The swap file, not the default /swapfile: containers share /proc/swaps with
# the host, and mkswap from util-linux refuses to touch a file listed there,
# such as the /swapfile of GitHub runners.
PRIMER_STEP_SWAP_FILE=/primer.swap
export PRIMER_STEP_SWAP_FILE

# Arguments of the zswap profiles, with the pool $1 and the compressor $2.
swap_zswap_args() {
    printf 'zswap.enabled=1 zswap.compressor=%s zswap.max_pool_percent=%s zswap.shrinker_enabled=1 zswap.zpool=zsmalloc\n' \
        "${2:-zstd}" "$1"
}

# Replace the commands passed as arguments with stubs logging their calls to
# $MOCK_LOG, visible to primer.
swap_stub() {
    for _ss in "$@"; do
        stub_bin "$_ss" "printf '%s\\n' \"$_ss \$*\" >> $MOCK_LOG"
    done
}

# Fake a GRUB boot loader, as on Debian.
swap_grub() {
    mkdir -p /etc/default
    printf 'GRUB_DEFAULT=0\nGRUB_CMDLINE_LINUX_DEFAULT="quiet"\nGRUB_CMDLINE_LINUX=""\n' > /etc/default/grub
    swap_stub update-grub
}

# Fake an extlinux boot loader, as on Alpine.
swap_extlinux() {
    printf 'overwrite=1\ndefault_kernel_opts="quiet rootfstype=ext4"\n' > /etc/update-extlinux.conf
    swap_stub update-extlinux
}

# Print the signature of the swap file $1, SWAPSPACE2 for 4K pages.
swap_signature() {
    dd if="$1" bs=1 skip=4086 count=10 2>/dev/null
}
