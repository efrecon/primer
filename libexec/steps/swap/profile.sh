#!/usr/bin/env sh

# Part of the swap step, loaded with libexec/steps/swap.sh: only functions.
# Sizes of the tiers of the swap profiles, from the total memory.

# Print the total memory of the host, in KiB.
_primer_step_swap_memtotal() {
    _mt_kib=$(sed -n 's/^MemTotal:[[:space:]]*\([0-9][0-9]*\).*/\1/p' "$PRIMER_STEP_SWAP_MEMINFO")
    if [ -z "$_mt_kib" ]; then
        yush_error "Cannot find MemTotal in $PRIMER_STEP_SWAP_MEMINFO"
        return 1
    fi
    printf %s\\n "$_mt_kib"
}

# Succeed when $1 is a fraction of the memory, i.e. a decimal number.
_primer_step_swap_is_fraction() {
    case "$1" in
        ''|.|*[!0-9.]*|*.*.*) return 1;;
    esac
}

# Print the size $1 in KiB, rounded down to MiB: a fraction of the total memory
# $2 (KiB) up to 4, e.g. 0.5, or an absolute size with a K, M, G or T suffix of
# at most 9 digits, e.g. 8G. Fails on sizes that cannot be parsed, that are out
# of these bounds, so the arithmetic cannot overflow, or smaller than 1 MiB.
_primer_step_swap_kib() {
    if _primer_step_swap_is_fraction "$1"; then
        _sk_int=${1%%.*}
        _sk_dec=
        case "$1" in *.*) _sk_dec=${1#*.};; esac
        # Six decimals at most, so the arithmetic cannot overflow.
        _sk_dec=$(printf %s "$_sk_dec" | cut -c1-6)
        _sk_den=1
        _sk_i=0
        while [ "$_sk_i" -lt "${#_sk_dec}" ]; do
            _sk_den=$((_sk_den * 10))
            _sk_i=$((_sk_i + 1))
        done
        # Leading zeros would make the shell read octal numbers.
        _sk_dec=${_sk_dec#"${_sk_dec%%[!0]*}"}
        _sk_int=${_sk_int#"${_sk_int%%[!0]*}"}
        # A bare number is likely meant as an absolute size, e.g. 8192.
        if [ "${#_sk_int}" -gt 1 ] || [ "${_sk_int:-0}" -gt 4 ]; then
            yush_error "Invalid size: $1, fractions of the memory go up to 4, use a K, M, G or T suffix for absolute sizes"
            return 1
        fi
        _sk_kib=$(( $2 * (${_sk_int:-0} * _sk_den + ${_sk_dec:-0}) / _sk_den ))
        if [ "$_sk_kib" -gt $(( $2 * 4 )) ]; then
            yush_error "Invalid size: $1, fractions of the memory go up to 4"
            return 1
        fi
    else
        _sk_num=${1%[KkMmGgTt]}
        case "$_sk_num" in
            ''|*[!0-9]*|"$1")
                yush_error "Invalid size: $1, use a fraction of the memory, e.g. 0.5, or a size with a K, M, G or T suffix, e.g. 8G"
                return 1;;
        esac
        _sk_num=${_sk_num#"${_sk_num%%[!0]*}"}
        if [ "${#_sk_num}" -gt 9 ]; then
            yush_error "Invalid size: $1, too large"
            return 1
        fi
        case "$1" in
            *[Kk]) _sk_kib=$(( ${_sk_num:-0} ));;
            *[Mm]) _sk_kib=$(( ${_sk_num:-0} * 1024 ));;
            *[Gg]) _sk_kib=$(( ${_sk_num:-0} * 1048576 ));;
            *[Tt]) _sk_kib=$(( ${_sk_num:-0} * 1073741824 ));;
        esac
    fi
    _sk_kib=$(( _sk_kib / 1024 * 1024 ))
    if [ "$_sk_kib" -le 0 ]; then
        yush_error "Size $1 is smaller than 1M"
        return 1
    fi
    printf %s\\n "$_sk_kib"
}

# Validate the settings, and compute the tiers of the profile into globals:
# _swap_mem (total memory, KiB), _swap_pool (zswap pool, %), _swap_disk (disk
# swap, KiB), _swap_zram (zram size, as given or from the profile) and
# _swap_zram_kib (zram size, KiB). Warns about combinations that do not work.
_primer_step_swap_profile() {
    _swap_mem=$(_primer_step_swap_memtotal)
    _swap_pool=
    _swap_disk=
    _swap_zram=
    _swap_zram_kib=
    # All profiles may remove the swap file.
    _primer_step_swap_file_check
    case "$PRIMER_STEP_SWAP_PROFILE" in
        none) return 0;;
        desktop) _swap_pool=20; _sp_size=1;;
        lean) _swap_pool=20; _sp_size=0.5;;
        server) _swap_pool=10; _sp_size=0.25;;
        zram) _sp_size=0.5;;
        *)
            yush_error "Unknown swap profile: $PRIMER_STEP_SWAP_PROFILE, use none, desktop, lean, server or zram"
            return 1;;
    esac
    _sp_size=${PRIMER_STEP_SWAP_SIZE:-$_sp_size}

    # Settings that end up in files and on command lines.
    case "$PRIMER_STEP_SWAP_ALGORITHM" in
        ''|*[!a-z0-9-]*)
            yush_error "Invalid compression algorithm: $PRIMER_STEP_SWAP_ALGORITHM"
            return 1;;
    esac
    case "$PRIMER_STEP_SWAP_OOMD" in
        ''|earlyoom) ;;
        systemd-oomd)
            if [ "$(_primer_step_swap_init)" != "systemd" ]; then
                yush_error "systemd-oomd needs systemd"
                return 1
            fi
            ;;
        *)
            yush_error "Unknown OOM killer: $PRIMER_STEP_SWAP_OOMD, use systemd-oomd or earlyoom"
            return 1;;
    esac

    if [ "$PRIMER_STEP_SWAP_PROFILE" = "zram" ]; then
        # A full zram never moves its pages elsewhere: the host hangs in
        # reclaim, unless a userspace OOM killer steps in.
        if [ -z "$PRIMER_STEP_SWAP_OOMD" ]; then
            yush_error "zram needs a userspace OOM killer, set it with --swap:oomd to systemd-oomd or earlyoom"
            return 1
        fi
        _swap_zram=$_sp_size
        _swap_zram_kib=$(_primer_step_swap_kib "$_sp_size" "$_swap_mem")
        _primer_step_swap_tmpfs_check
        return 0
    fi

    _swap_pool=${PRIMER_STEP_SWAP_POOL:-$_swap_pool}
    case "$_swap_pool" in
        ''|*[!0-9]*)
            yush_error "Invalid zswap pool: $_swap_pool, use a percentage"
            return 1;;
    esac
    if [ "$_swap_pool" -lt 1 ] || [ "$_swap_pool" -gt 100 ]; then
        yush_error "Invalid zswap pool: $_swap_pool, use a percentage"
        return 1
    fi
    _swap_disk=$(_primer_step_swap_kib "$_sp_size" "$_swap_mem")
    if [ -n "$PRIMER_STEP_SWAP_MAX" ]; then
        _sp_max=$(_primer_step_swap_kib "$PRIMER_STEP_SWAP_MAX" "$_swap_mem")
        if [ "$_swap_disk" -gt "$_sp_max" ]; then
            _swap_disk=$_sp_max
        fi
    fi
    if [ "$PRIMER_STEP_SWAP_PROFILE" = "desktop" ]; then
        # Sizes are rounded down to MiB, the memory is not.
        if [ "$_swap_disk" -lt $((_swap_mem / 1024 * 1024)) ]; then
            yush_warn "Disk swap of $((_swap_disk / 1024))M is smaller than the memory, hibernation will fail"
        fi
        if yush_is_true "$PRIMER_STEP_SWAP_ENCRYPT"; then
            yush_warn "Encrypted swap uses a random key at every boot, hibernation will fail"
        fi
    fi
}

# The swap file must be an absolute path of safe characters only, as it ends
# up in /etc/fstab, /etc/crypttab and /etc/conf.d/dmcrypt, which OpenRC sources.
_primer_step_swap_file_check() {
    case "$PRIMER_STEP_SWAP_FILE" in
        /*[!/]*) ;;
        *)
            yush_error "Invalid swap file: $PRIMER_STEP_SWAP_FILE, use an absolute path"
            return 1;;
    esac
    case "$PRIMER_STEP_SWAP_FILE" in
        *[!A-Za-z0-9._/-]*)
            yush_error "Invalid swap file: $PRIMER_STEP_SWAP_FILE, use only letters, digits, ., _, - and /"
            return 1;;
    esac
}

# Print the size of /tmp in KiB when it is a tmpfs, nothing otherwise.
_primer_step_swap_tmpfs_kib() {
    if awk '$2 == "/tmp" && $3 == "tmpfs" { found=1 } END { exit !found }' /proc/mounts 2>/dev/null; then
        df -Pk /tmp | awk 'NR == 2 { print $2 }'
    fi
}

# Warn when a tmpfs on /tmp and zram together can claim all the memory.
_primer_step_swap_tmpfs_check() {
    _tc_tmp=$(_primer_step_swap_tmpfs_kib)
    if [ -n "$_tc_tmp" ] && [ $((_tc_tmp + _swap_zram_kib)) -ge "$_swap_mem" ]; then
        yush_warn "/tmp is a tmpfs of $((_tc_tmp / 1024))M: with zram of $((_swap_zram_kib / 1024))M, they can claim all the memory"
    fi
}
