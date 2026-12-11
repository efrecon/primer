#!/usr/bin/env sh

# Settings and entry point of the swap step. Its helpers are in the files of
# the swap directory next to this file, which primer loads together with it.

# Swap profile: none, desktop, lean, server or zram. See docs/steps/swap.md.
PRIMER_STEP_SWAP_PROFILE=${PRIMER_STEP_SWAP_PROFILE:-lean}

# Size of the main tier of the profile (disk swap or zram), overriding the one
# of the profile: a fraction of the total memory, e.g. 0.3, or an absolute size
# with a K, M, G or T suffix, e.g. 8G.
PRIMER_STEP_SWAP_SIZE=${PRIMER_STEP_SWAP_SIZE:-}

# Upper bound for the disk swap size, same format as the size, e.g. 32G.
PRIMER_STEP_SWAP_MAX=${PRIMER_STEP_SWAP_MAX:-}

# Path of the swap file.
PRIMER_STEP_SWAP_FILE=${PRIMER_STEP_SWAP_FILE:-/swapfile}

# Compression algorithm for zswap or zram, e.g. zstd or lz4.
PRIMER_STEP_SWAP_ALGORITHM=${PRIMER_STEP_SWAP_ALGORITHM:-zstd}

# zswap max_pool_percent, overriding the one of the profile.
PRIMER_STEP_SWAP_POOL=${PRIMER_STEP_SWAP_POOL:-}

# Encrypt the disk swap with a random key at every boot.
PRIMER_STEP_SWAP_ENCRYPT=${PRIMER_STEP_SWAP_ENCRYPT:-0}

# Userspace OOM killer to enable: systemd-oomd, earlyoom or empty for none.
# Required by the zram profile.
PRIMER_STEP_SWAP_OOMD=${PRIMER_STEP_SWAP_OOMD:-}

# File to read the total memory from.
PRIMER_STEP_SWAP_MEMINFO=${PRIMER_STEP_SWAP_MEMINFO:-/proc/meminfo}

# First line of the files that the step writes, so clean can recognise them.
_PRIMER_STEP_SWAP_MARKER="# Managed by primer, swap step"

# Name of the device mapper target for the encrypted swap. No dash, as systemd
# would escape it in the name of the cryptsetup unit.
_PRIMER_STEP_SWAP_MAPPER=primerswap

# Files written by the step.
_PRIMER_STEP_SWAP_SYSCTL=/etc/sysctl.d/90-primer-swap.conf
_PRIMER_STEP_SWAP_ZRAMGEN=/etc/systemd/zram-generator.conf.d/primer-swap.conf
_PRIMER_STEP_SWAP_ZRAMMASK=/etc/systemd/zram-generator.conf
_PRIMER_STEP_SWAP_ZRAMINIT=/etc/local.d/primer-swap.start
_PRIMER_STEP_SWAP_TMPFILES=/etc/tmpfiles.d/90-primer-swap.conf
_PRIMER_STEP_SWAP_ZSWAPINIT=/etc/local.d/primer-zswap.start
_PRIMER_STEP_SWAP_CRYPTINIT=/etc/local.d/primer-cryptswap.start

# Active swap areas and zswap parameters, variables for the tests.
_PRIMER_STEP_SWAP_SWAPS=/proc/swaps
_PRIMER_STEP_SWAP_ZSWAPDIR=/sys/module/zswap/parameters
_PRIMER_STEP_SWAP_GRUBD=/etc/default/grub.d/99-primer-swap.cfg
_PRIMER_STEP_SWAP_OOMDSLICE=/etc/systemd/system/-.slice.d/90-primer-swap.conf

# zswap kernel parameters handled by the step.
_PRIMER_STEP_SWAP_ZSWAP_PARAMS="enabled compressor max_pool_percent shrinker_enabled zpool"

primer_step_swap() {
    case "$1" in
        "option")
            shift;
            [ "$#" = "0" ] && echo "--profile --size --max --file --algorithm --pool --encrypt --oomd"
            while [ $# -gt 0 ]; do
                case "$1" in
                    --profile)
                        PRIMER_STEP_SWAP_PROFILE=$2; shift 2;;
                    --size)
                        PRIMER_STEP_SWAP_SIZE=$2; shift 2;;
                    --max)
                        PRIMER_STEP_SWAP_MAX=$2; shift 2;;
                    --file)
                        PRIMER_STEP_SWAP_FILE=$2; shift 2;;
                    --algorithm)
                        PRIMER_STEP_SWAP_ALGORITHM=$2; shift 2;;
                    --pool)
                        PRIMER_STEP_SWAP_POOL=$2; shift 2;;
                    --encrypt)
                        PRIMER_STEP_SWAP_ENCRYPT=$2; shift 2;;
                    --oomd)
                        PRIMER_STEP_SWAP_OOMD=$2; shift 2;;
                    -*)
                        yush_warn "Unknown option: $1 !"
                        shift
                        if [ "$#" -gt 0 ]; then shift; fi
                        ;;
                    *)
                        break;;
                esac
            done
            ;;
        "install")
            _primer_step_swap_profile
            _primer_step_swap_oomd_policy
            case "$PRIMER_STEP_SWAP_PROFILE" in
                none)
                    yush_warn "Profile none is discouraged: without swap, the kernel cannot move cold pages out of memory"
                    _primer_step_swap_clean
                    ;;
                # The new tier goes first, so the pages of the old one have
                # somewhere to go when it is turned off.
                zram)
                    _primer_step_swap_zram_install
                    _primer_step_swap_file_remove
                    _primer_step_swap_sysctl_install
                    _primer_step_swap_zswap 0
                    _primer_step_swap_oomd
                    ;;
                *)
                    _primer_step_swap_file_install
                    _primer_step_swap_zram_remove all
                    _primer_step_swap_sysctl_remove
                    _primer_step_swap_zswap 1
                    if [ -n "$PRIMER_STEP_SWAP_OOMD" ]; then
                        _primer_step_swap_oomd
                    fi
                    ;;
            esac
            ;;
        "clean")
            _primer_step_swap_file_check
            _primer_step_swap_clean
            ;;
    esac
}

# Remove everything that install sets up, but the OOM killer.
_primer_step_swap_clean() {
    _primer_step_swap_file_remove
    _primer_step_swap_zram_remove ours
    _primer_step_swap_sysctl_remove
    _primer_step_swap_cmdline ""
    _primer_step_swap_compressor 0
    _primer_step_swap_remove "$_PRIMER_STEP_SWAP_OOMDSLICE"
    yush_notice "Userspace OOM killers are left in place"
}
