#!/usr/bin/env sh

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
    _primer_step_swap_remove "$_PRIMER_STEP_SWAP_OOMDSLICE"
    yush_notice "Userspace OOM killers are left in place"
}


#### Sizes and profiles #######################################################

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
        if [ "$_swap_disk" -lt "$_swap_mem" ]; then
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


#### Runtime ##################################################################

# Succeed when changes can be applied to the running kernel. Swap, sysfs and
# sysctl are shared with the host in containers: they are never touched there.
_primer_step_swap_live() {
    if primer_os_in_container; then
        yush_debug "Not changing the running kernel from a container"
        return 1
    fi
}

# Succeed when the device or file $1 is an active swap area.
_primer_step_swap_active() {
    [ -r /proc/swaps ] && awk -v d="$1" '$1 == d { found=1 } END { exit !found }' /proc/swaps
}

# Turn off the swap area $1 when it is active.
_primer_step_swap_off() {
    if _primer_step_swap_live && _primer_step_swap_active "$1"; then
        yush_info "Turning off swap on $1"
        $PRIMER_OS_SUDO swapoff "$1"
    fi
}

# Print the init system: systemd, openrc or nothing.
_primer_step_swap_init() {
    if primer_utils_syscmd_exists systemctl; then
        echo "systemd"
    elif primer_utils_syscmd_exists rc-update; then
        echo "openrc"
    fi
}


#### Files ####################################################################

# Replace the file $1 with the content of the file $2, and remove $2. Succeeds
# when $1 changed. A missing $1 and an empty $2 are the same.
_primer_step_swap_update() {
    _su_old=
    [ -f "$1" ] && _su_old=$($PRIMER_OS_SUDO cat "$1")
    if [ "$_su_old" = "$(cat "$2")" ]; then
        rm -f "$2"
        return 1
    fi
    primer_utils_sysfile_replace "$1" < "$2"
    rm -f "$2"
}

# Remove the lines of the table $1, e.g. /etc/fstab, whose first field is one
# of the space-separated keys $2 and, when $3 is not empty, whose third field
# is $3. Then append the line $4 when not empty, after the marker, so the step
# can find its entries again. Markers go with the lines they precede. Succeeds
# when the table changed.
_primer_step_swap_table() {
    [ -f "$1" ] || [ -n "${4:-}" ] || return 1
    _st_tmp=$(mktemp)
    if [ -f "$1" ]; then
        $PRIMER_OS_SUDO cat "$1" |
            awk -v k="$2" -v t="$3" -v m="$_PRIMER_STEP_SWAP_MARKER" '
                function gone() { return ($1 in s) && (t == "" || $3 == t) }
                BEGIN { n = split(k, a, " "); for (i = 1; i <= n; i++) s[a[i]] = 1 }
                held && !gone() { print m }
                { held = 0 }
                $0 == m { held = 1; next }
                !gone()' > "$_st_tmp"
    fi
    [ -n "${4:-}" ] && printf '%s\n%s\n' "$_PRIMER_STEP_SWAP_MARKER" "$4" >> "$_st_tmp"
    _primer_step_swap_update "$1" "$_st_tmp"
}

# Write the content of stdin, preceded by the marker, to the file $1, creating
# its directory. $2 is the mode of the file, 644 by default.
_primer_step_swap_write() {
    _sw_tmp=$(mktemp)
    { printf %s\\n "$_PRIMER_STEP_SWAP_MARKER"; cat; } > "$_sw_tmp"
    $PRIMER_OS_SUDO mkdir -p "$(dirname "$1")"
    if _primer_step_swap_update "$1" "$_sw_tmp"; then
        yush_info "Wrote $1"
    fi
    $PRIMER_OS_SUDO chmod "${2:-644}" "$1"
}

# Remove the file $1 when it starts with the marker, i.e. the step wrote it.
# Other files are kept, with a warning unless $2 is quiet.
_primer_step_swap_remove() {
    [ -f "$1" ] || return 0
    if [ "$($PRIMER_OS_SUDO head -n 1 "$1")" = "$_PRIMER_STEP_SWAP_MARKER" ]; then
        yush_info "Removing $1"
        $PRIMER_OS_SUDO rm -f "$1"
    elif [ "${2:-}" != "quiet" ]; then
        yush_warn "Keeping $1, not written by primer"
    fi
}


#### Kernel command line ######################################################

# Print the kernel arguments $1 without the zswap ones, followed by $2.
_primer_step_swap_args() {
    _sa_out=
    set -f
    for _sa_arg in $1; do
        case "$_sa_arg" in
            zswap.*) ;;
            *) _sa_out="${_sa_out:+$_sa_out }$_sa_arg";;
        esac
    done
    for _sa_arg in $2; do
        _sa_out="${_sa_out:+$_sa_out }$_sa_arg"
    done
    set +f
    printf %s\\n "$_sa_out"
}

# Set the zswap arguments to $3 in the KEY="value" assignment of the variable
# $2 in the shell-like file $1, e.g. /etc/default/grub. Succeeds when the file
# changed.
_primer_step_swap_assign() {
    _sv_tmp=$(mktemp)
    _sv_found=0
    while IFS= read -r _sv_line || [ -n "$_sv_line" ]; do
        case "$_sv_line" in
            "$2="*)
                _sv_found=1
                # Keep the quotes of the value, and what follows it, e.g. a
                # comment.
                _sv_val=${_sv_line#"$2="}
                _sv_q='"'
                case "$_sv_val" in
                    [\"\']*)
                        _sv_q=${_sv_val%"${_sv_val#?}"}
                        _sv_val=${_sv_val#?}
                        _sv_rest=
                        case "$_sv_val" in
                            *"$_sv_q"*)
                                _sv_rest=${_sv_val#*"$_sv_q"}
                                _sv_val=${_sv_val%%"$_sv_q"*};;
                        esac
                        ;;
                    *)
                        _sv_rest=${_sv_val#"${_sv_val%%[[:space:]]*}"}
                        _sv_val=${_sv_val%%[[:space:]]*}
                        ;;
                esac
                printf '%s=%s%s%s%s\n' "$2" "$_sv_q" "$(_primer_step_swap_args "$_sv_val" "$3")" "$_sv_q" "$_sv_rest"
                ;;
            *)
                printf %s\\n "$_sv_line";;
        esac
    done < "$1" > "$_sv_tmp"
    if [ "$_sv_found" = "0" ] && [ -n "$3" ]; then
        printf '%s="%s"\n' "$2" "$3" >> "$_sv_tmp"
    fi
    _primer_step_swap_update "$1" "$_sv_tmp"
}

# Set the zswap arguments of GRUB to $1. They go in a drop-in when
# /etc/default/grub.d exists, as its files, e.g. those of cloud images, are read
# after /etc/default/grub and can reset it. Succeeds when the configuration
# changed.
_primer_step_swap_grubcfg() {
    if ! [ -d "$(dirname "$_PRIMER_STEP_SWAP_GRUBD")" ]; then
        _primer_step_swap_assign /etc/default/grub GRUB_CMDLINE_LINUX_DEFAULT "$1"
        return
    fi
    _gc_old=$(cat "$_PRIMER_STEP_SWAP_GRUBD" 2>/dev/null || true)
    if [ -n "$1" ]; then
        # shellcheck disable=SC2016 # expanded by GRUB, when it reads the file
        printf 'GRUB_CMDLINE_LINUX_DEFAULT="${GRUB_CMDLINE_LINUX_DEFAULT} %s"\n' "$1" |
            _primer_step_swap_write "$_PRIMER_STEP_SWAP_GRUBD"
    else
        _primer_step_swap_remove "$_PRIMER_STEP_SWAP_GRUBD"
    fi
    _gc_rc=1
    # Arguments left in /etc/default/grub would come first, and lose anyway.
    _primer_step_swap_assign /etc/default/grub GRUB_CMDLINE_LINUX_DEFAULT "" && _gc_rc=0
    [ "$_gc_old" != "$(cat "$_PRIMER_STEP_SWAP_GRUBD" 2>/dev/null || true)" ] && _gc_rc=0
    return "$_gc_rc"
}

# Regenerate the configuration of GRUB from /etc/default/grub.
_primer_step_swap_grub() {
    if primer_utils_syscmd_exists update-grub; then
        $PRIMER_OS_SUDO update-grub
    elif primer_utils_syscmd_exists grub-mkconfig && [ -f /boot/grub/grub.cfg ]; then
        $PRIMER_OS_SUDO grub-mkconfig -o /boot/grub/grub.cfg
    elif primer_utils_syscmd_exists grub2-mkconfig && [ -f /boot/grub2/grub.cfg ]; then
        $PRIMER_OS_SUDO grub2-mkconfig -o /boot/grub2/grub.cfg
    else
        yush_warn "Cannot regenerate the GRUB configuration, do it before rebooting"
    fi
}

# Replace the zswap arguments of the kernel command line with $1, through the
# first boot loader configuration found. Without any, the arguments only last
# until the next reboot.
_primer_step_swap_cmdline() {
    if primer_utils_syscmd_exists grubby; then
        _sc_rm=
        for _sc_p in $_PRIMER_STEP_SWAP_ZSWAP_PARAMS; do
            _sc_rm="${_sc_rm:+$_sc_rm }zswap.$_sc_p"
        done
        yush_info "Setting kernel arguments with grubby: ${1:-none}"
        $PRIMER_OS_SUDO grubby --update-kernel=ALL --remove-args="$_sc_rm"
        if [ -n "$1" ]; then
            $PRIMER_OS_SUDO grubby --update-kernel=ALL --args="$1"
        fi
    elif [ -f /etc/default/grub ]; then
        if _primer_step_swap_grubcfg "$1"; then
            yush_info "Set kernel arguments for GRUB: ${1:-none}"
            _primer_step_swap_grub
        fi
    elif [ -f /etc/update-extlinux.conf ]; then
        if _primer_step_swap_assign /etc/update-extlinux.conf default_kernel_opts "$1"; then
            yush_info "Set kernel arguments in /etc/update-extlinux.conf: ${1:-none}"
            if primer_utils_syscmd_exists update-extlinux; then
                $PRIMER_OS_SUDO update-extlinux
            else
                yush_warn "Cannot find update-extlinux, run it before rebooting"
            fi
        fi
    elif [ -f /boot/firmware/cmdline.txt ] || [ -f /boot/cmdline.txt ]; then
        _sc_file=/boot/cmdline.txt
        [ -f /boot/firmware/cmdline.txt ] && _sc_file=/boot/firmware/cmdline.txt
        _sc_tmp=$(mktemp)
        _primer_step_swap_args "$(head -n 1 "$_sc_file")" "$1" > "$_sc_tmp"
        if _primer_step_swap_update "$_sc_file" "$_sc_tmp"; then
            yush_info "Set kernel arguments in $_sc_file: ${1:-none}"
        fi
    elif [ -n "$1" ]; then
        yush_warn "No known boot loader configuration, zswap settings only last until reboot"
    fi
}


#### zswap ####################################################################

# Write the value $2 to the zswap parameter $1 of the running kernel.
_primer_step_swap_zswap_param() {
    _zp_path=/sys/module/zswap/parameters/$1
    [ -e "$_zp_path" ] || return 0
    if ! printf %s\\n "$2" | $PRIMER_OS_SUDO tee "$_zp_path" > /dev/null 2>&1; then
        yush_warn "Cannot set zswap $1 to $2"
    fi
}

# Enable ($1 is 1) or disable ($1 is 0) zswap, at once and at boot.
_primer_step_swap_zswap() {
    if [ "$1" = "1" ]; then
        _primer_step_swap_cmdline "zswap.enabled=1 zswap.compressor=$PRIMER_STEP_SWAP_ALGORITHM zswap.max_pool_percent=$_swap_pool zswap.shrinker_enabled=1 zswap.zpool=zsmalloc"
    else
        _primer_step_swap_cmdline "zswap.enabled=0"
    fi
    _primer_step_swap_live || return 0
    if ! [ -d /sys/module/zswap/parameters ]; then
        yush_warn "The running kernel has no zswap"
        return 0
    fi
    if [ "$1" = "1" ]; then
        yush_info "Enabling zswap with $PRIMER_STEP_SWAP_ALGORITHM and a pool of $_swap_pool%"
        # The zpool goes first: it cannot change once enabled.
        _primer_step_swap_zswap_param zpool zsmalloc
        _primer_step_swap_zswap_param compressor "$PRIMER_STEP_SWAP_ALGORITHM"
        _primer_step_swap_zswap_param max_pool_percent "$_swap_pool"
        _primer_step_swap_zswap_param shrinker_enabled Y
        _primer_step_swap_zswap_param enabled Y
    else
        yush_info "Disabling zswap"
        _primer_step_swap_zswap_param enabled N
    fi
}


#### Disk swap ################################################################

# Succeed when the file $1 carries the signature of a swap area, at the end of
# its first page, whatever the page size.
_primer_step_swap_signed() {
    for _ss_off in 4086 16374 65526; do
        if [ "$($PRIMER_OS_SUDO dd if="$1" bs=1 skip="$_ss_off" count=10 2>/dev/null)" = "SWAPSPACE2" ]; then
            return 0
        fi
    done
    return 1
}

# Succeed when the table $1 has a line whose field $2 is $3 and, when $4 is
# set, whose third field is $4.
_primer_step_swap_has() {
    [ -f "$1" ] && $PRIMER_OS_SUDO cat "$1" |
        awk -v f="$2" -v v="$3" -v t="${4:-}" '$f == v && (t == "" || $3 == t) { found=1 } END { exit !found }'
}

# Succeed when the dmcrypt configuration of OpenRC has the block of the step,
# for the file $1.
_primer_step_swap_dmcrypt_has() {
    [ -f /etc/conf.d/dmcrypt ] &&
        sed -n "/^$_PRIMER_STEP_SWAP_MARKER\$/,/^# End of primer swap step\$/p" /etc/conf.d/dmcrypt |
            grep -qxF "source='$1'"
}

# Remove the block of the step from the dmcrypt configuration of OpenRC, and
# append the content of stdin, when $1 is 1, between markers.
_primer_step_swap_dmcrypt() {
    [ -f /etc/conf.d/dmcrypt ] || [ "$1" = "1" ] || return 0
    _sd_tmp=$(mktemp)
    if [ -f /etc/conf.d/dmcrypt ]; then
        # Lines after a block that never ends are kept, all but its marker.
        awk -v b="$_PRIMER_STEP_SWAP_MARKER" -v e="# End of primer swap step" '
            !in_block && $0 == b { in_block = 1; kept = ""; next }
            in_block && $0 == e { in_block = 0; next }
            in_block { kept = kept $0 "\n"; next }
            { print }
            END { if (in_block) printf "%s", kept }' /etc/conf.d/dmcrypt > "$_sd_tmp"
    fi
    if [ "$1" = "1" ]; then
        { printf %s\\n "$_PRIMER_STEP_SWAP_MARKER"; cat; printf %s\\n "# End of primer swap step"; } >> "$_sd_tmp"
    fi
    _primer_step_swap_update /etc/conf.d/dmcrypt "$_sd_tmp" || true
}

# Succeed when the swap file is set up as requested, with the size $1 (KiB).
_primer_step_swap_file_ok() {
    _fo_file=$PRIMER_STEP_SWAP_FILE
    [ -f "$_fo_file" ] || return 1
    [ "$(stat -c %s "$_fo_file")" = "$(( $1 * 1024 ))" ] || return 1
    if yush_is_true "$PRIMER_STEP_SWAP_ENCRYPT"; then
        _primer_step_swap_has /etc/fstab 1 "/dev/mapper/$_PRIMER_STEP_SWAP_MAPPER" swap || return 1
        _primer_step_swap_has /etc/fstab 1 "$_fo_file" swap && return 1
        if [ "$(_primer_step_swap_init)" = "openrc" ]; then
            _primer_step_swap_dmcrypt_has "$_fo_file"
        else
            _primer_step_swap_has /etc/crypttab 2 "$_fo_file"
        fi
    else
        _primer_step_swap_signed "$_fo_file" &&
            _primer_step_swap_has /etc/fstab 1 "$_fo_file" swap &&
            ! _primer_step_swap_has /etc/fstab 1 "/dev/mapper/$_PRIMER_STEP_SWAP_MAPPER" swap
    fi
}

# Print the swap file that the step set up last, from its entries in
# /etc/crypttab, the dmcrypt configuration or /etc/fstab. Nothing when none.
_primer_step_swap_previous() {
    _pv_file=
    if [ -f /etc/crypttab ]; then
        _pv_file=$($PRIMER_OS_SUDO cat /etc/crypttab |
            awk -v n="$_PRIMER_STEP_SWAP_MAPPER" '$1 == n { print $2; exit }')
    fi
    if [ -z "$_pv_file" ] && [ -f /etc/conf.d/dmcrypt ]; then
        _pv_file=$(sed -n "/^$_PRIMER_STEP_SWAP_MARKER\$/,/^# End of primer swap step\$/s/^source='\(.*\)'\$/\1/p" /etc/conf.d/dmcrypt)
    fi
    if [ -z "$_pv_file" ] && [ -f /etc/fstab ]; then
        _pv_file=$($PRIMER_OS_SUDO cat /etc/fstab |
            awk -v m="$_PRIMER_STEP_SWAP_MARKER" -v d="/dev/mapper/$_PRIMER_STEP_SWAP_MAPPER" '
                held && $3 == "swap" && $1 != d { print $1; exit }
                { held = ($0 == m) }')
    fi
    printf %s "$_pv_file"
}

# Turn off and remove the swap file that the step set up last, when it is not
# the one of the settings, i.e. --file changed.
_primer_step_swap_file_moved() {
    _fm_prev=$(_primer_step_swap_previous)
    if [ -n "$_fm_prev" ] && [ "$_fm_prev" != "$PRIMER_STEP_SWAP_FILE" ]; then
        yush_notice "Swap file moves from $_fm_prev to $PRIMER_STEP_SWAP_FILE"
        _primer_step_swap_file_drop "$_fm_prev"
    fi
}

# Turn off and remove the swap file of the settings, and the one that the step
# set up last.
_primer_step_swap_file_remove() {
    _primer_step_swap_file_moved
    _primer_step_swap_file_drop "$PRIMER_STEP_SWAP_FILE"
}

# Turn off and remove the swap file $1 and its entries in /etc/fstab,
# /etc/crypttab and the dmcrypt configuration. The file is only removed when it
# is a swap area or one of these entries points to it, and kept with a warning
# otherwise.
_primer_step_swap_file_drop() {
    _fr_file=$1
    _fr_map=/dev/mapper/$_PRIMER_STEP_SWAP_MAPPER
    _fr_ours=0
    if _primer_step_swap_has /etc/fstab 1 "$_fr_file" swap ||
            _primer_step_swap_has /etc/crypttab 2 "$_fr_file" ||
            _primer_step_swap_dmcrypt_has "$_fr_file"; then
        _fr_ours=1
    fi

    # Release the encrypted device, then the file.
    _primer_step_swap_off "$_fr_map"
    if [ -e "$_fr_map" ] && _primer_step_swap_live; then
        yush_info "Closing $_fr_map"
        $PRIMER_OS_SUDO cryptsetup close "$_PRIMER_STEP_SWAP_MAPPER" || yush_warn "Cannot close $_fr_map"
    fi
    _primer_step_swap_off "$_fr_file"

    if _primer_step_swap_table /etc/fstab "$_fr_file $_fr_map" swap; then
        yush_info "Removed swap entries from /etc/fstab"
    fi
    if _primer_step_swap_table /etc/crypttab "$_PRIMER_STEP_SWAP_MAPPER" ""; then
        yush_info "Removed $_PRIMER_STEP_SWAP_MAPPER from /etc/crypttab"
    fi
    _primer_step_swap_dmcrypt 0

    if [ -f "$_fr_file" ]; then
        if [ "$_fr_ours" = "1" ] || _primer_step_swap_signed "$_fr_file"; then
            yush_notice "Removing swap file $_fr_file"
            $PRIMER_OS_SUDO rm -f "$_fr_file"
        else
            yush_warn "Keeping $_fr_file, not a swap file"
        fi
    fi
}

# Create the swap file of $1 KiB, without content.
_primer_step_swap_file_create() {
    _fc_file=$PRIMER_STEP_SWAP_FILE
    _fc_dir=$(dirname "$_fc_file")
    if ! [ -d "$_fc_dir" ]; then
        yush_error "Cannot create swap file $_fc_file: no directory $_fc_dir"
        return 1
    fi
    _fc_avail=$(df -Pk "$_fc_dir" | awk 'NR == 2 { print $4 }')
    if [ "${_fc_avail:-0}" -le "$1" ]; then
        yush_error "Not enough space for a swap file of $(($1 / 1024))M in $_fc_dir, $((${_fc_avail:-0} / 1024))M available"
        return 1
    fi

    yush_notice "Creating swap file $_fc_file of $(($1 / 1024))M"
    $PRIMER_OS_SUDO touch "$_fc_file"
    $PRIMER_OS_SUDO chmod 600 "$_fc_file"
    # Swap files must have no holes. fallocate is only fine for ext4 and xfs,
    # btrfs also needs to turn copy-on-write off before writing.
    _fc_fill="dd"
    case "$(stat -f -c %t "$_fc_dir")" in
        ef53|58465342)
            primer_utils_syscmd_exists fallocate && _fc_fill=fallocate;;
        9123683e)
            $PRIMER_OS_SUDO chattr +C "$_fc_file" || yush_warn "Cannot turn copy-on-write off for $_fc_file";;
    esac
    if [ "$_fc_fill" = "fallocate" ] && $PRIMER_OS_SUDO fallocate -l "$(($1 * 1024))" "$_fc_file"; then
        return 0
    fi
    $PRIMER_OS_SUDO dd if=/dev/zero of="$_fc_file" bs=1048576 count="$(($1 / 1024))" 2>/dev/null
}

# Set up the swap file of the profile, plain or encrypted, at once and at boot.
_primer_step_swap_file_install() {
    _fi_file=$PRIMER_STEP_SWAP_FILE
    _fi_map=/dev/mapper/$_PRIMER_STEP_SWAP_MAPPER
    _fi_init=$(_primer_step_swap_init)
    _fi_encrypt=0
    yush_is_true "$PRIMER_STEP_SWAP_ENCRYPT" && _fi_encrypt=1
    if [ "$_fi_encrypt" = "1" ] && [ -z "$_fi_init" ]; then
        yush_error "Encrypted swap needs systemd or OpenRC"
        return 1
    fi

    _primer_step_swap_file_moved
    if _primer_step_swap_file_ok "$_swap_disk"; then
        yush_notice "Swap file $_fi_file already set up"
        # Swapped-out memory must only be readable by root.
        $PRIMER_OS_SUDO chown 0:0 "$_fi_file"
        $PRIMER_OS_SUDO chmod 600 "$_fi_file"
    else
        _primer_step_swap_file_drop "$_fi_file"
        if [ -e "$_fi_file" ]; then
            yush_error "$_fi_file exists and is not a swap file, not touching it"
            return 1
        fi
        _primer_step_swap_file_create "$_swap_disk"
        if [ "$_fi_encrypt" = "1" ]; then
            # The swap area is made on the encrypted device at every boot.
            if [ "$_fi_init" = "openrc" ]; then
                primer_os_dependency cryptsetup cryptsetup cryptsetup-openrc
                printf "swap=%s\nsource='%s'\n" "$_PRIMER_STEP_SWAP_MAPPER" "$_fi_file" | _primer_step_swap_dmcrypt 1
            else
                _primer_step_swap_table /etc/crypttab "$_PRIMER_STEP_SWAP_MAPPER" "" \
                    "$_PRIMER_STEP_SWAP_MAPPER $_fi_file /dev/urandom swap,cipher=aes-xts-plain64,size=512" || true
            fi
            _primer_step_swap_table /etc/fstab "$_fi_file $_fi_map" swap "$_fi_map none swap defaults 0 0" || true
        else
            $PRIMER_OS_SUDO mkswap "$_fi_file" > /dev/null
            _primer_step_swap_table /etc/fstab "$_fi_file $_fi_map" swap "$_fi_file none swap defaults 0 0" || true
        fi
    fi

    # Swap is turned on at boot by the swap service of OpenRC, after dmcrypt.
    if [ "$_fi_init" = "openrc" ] && _primer_step_swap_live; then
        $PRIMER_OS_SUDO rc-update add swap boot > /dev/null 2>&1 || true
        if [ "$_fi_encrypt" = "1" ]; then
            $PRIMER_OS_SUDO rc-update add dmcrypt boot > /dev/null 2>&1 || true
        fi
    fi

    # Turn on at once.
    _primer_step_swap_live || return 0
    if [ "$_fi_encrypt" = "1" ]; then
        if ! [ -e "$_fi_map" ]; then
            if [ "$_fi_init" = "openrc" ]; then
                $PRIMER_OS_SUDO rc-service dmcrypt restart
            else
                $PRIMER_OS_SUDO systemctl daemon-reload
                $PRIMER_OS_SUDO systemctl start "systemd-cryptsetup@$_PRIMER_STEP_SWAP_MAPPER.service"
            fi
        fi
        _fi_dev=$_fi_map
    else
        _fi_dev=$_fi_file
    fi
    if ! _primer_step_swap_active "$_fi_dev"; then
        yush_info "Turning on swap on $_fi_dev"
        $PRIMER_OS_SUDO swapon "$_fi_dev"
    fi
}


#### zram #####################################################################

# Print a script that sets up zram0 as swap, of $1 KiB compressed with $2.
_primer_step_swap_zram_script() {
    cat <<EOF
#!/bin/sh
# Set up zram0 as swap: $(($1 / 1024))M compressed with $2.
if grep -q '^/dev/zram0[[:space:]]' /proc/swaps; then swapoff /dev/zram0; fi
modprobe zram
if [ -e /sys/block/zram0/reset ]; then echo 1 > /sys/block/zram0/reset; fi
echo $2 > /sys/block/zram0/comp_algorithm
echo ${1}K > /sys/block/zram0/disksize
mkswap /dev/zram0 > /dev/null
swapon -p 100 /dev/zram0
EOF
}

# Install the zram generator of systemd, unless present.
_primer_step_swap_zramgen() {
    for _zg_dir in /usr/lib/systemd/system-generators /lib/systemd/system-generators; do
        [ -x "$_zg_dir/zram-generator" ] && return 0
    done
    case "$(primer_os_distribution)" in
        *bian|*buntu)
            primer_os_packages add systemd-zram-generator;;
        fedora*)
            primer_os_packages add zram-generator;;
        *)
            yush_error "Do not know how to install zram-generator on $(primer_os_distribution)"
            return 1;;
    esac
}

# Set up zram swap, with zram-generator under systemd, with a local script
# under OpenRC.
_primer_step_swap_zram_install() {
    _zi_mib=$((_swap_zram_kib / 1024))
    case "$(_primer_step_swap_init)" in
        systemd)
            _primer_step_swap_zramgen
            # A drop-in, overriding the configuration of the distribution.
            _zi_size=$_zi_mib
            if _primer_step_swap_is_fraction "$_swap_zram"; then
                _zi_size="ram * $_swap_zram"
            fi
            _primer_step_swap_remove "$_PRIMER_STEP_SWAP_ZRAMMASK" quiet
            _primer_step_swap_write "$_PRIMER_STEP_SWAP_ZRAMGEN" <<EOF
[zram0]
zram-size = $_zi_size
compression-algorithm = $PRIMER_STEP_SWAP_ALGORITHM
swap-priority = 100
EOF
            if _primer_step_swap_live; then
                yush_info "Setting up zram swap of ${_zi_mib}M"
                $PRIMER_OS_SUDO systemctl daemon-reload
                $PRIMER_OS_SUDO systemctl restart systemd-zram-setup@zram0.service
            fi
            ;;
        openrc)
            _primer_step_swap_zram_script "$_swap_zram_kib" "$PRIMER_STEP_SWAP_ALGORITHM" |
                sed 1d | _primer_step_swap_write "$_PRIMER_STEP_SWAP_ZRAMINIT" 755
            primer_os_service enable local
            if _primer_step_swap_live; then
                yush_info "Setting up zram swap of ${_zi_mib}M"
                $PRIMER_OS_SUDO sh "$_PRIMER_STEP_SWAP_ZRAMINIT"
            fi
            ;;
        *)
            yush_warn "No systemd or OpenRC, zram swap only lasts until reboot"
            if _primer_step_swap_live; then
                yush_info "Setting up zram swap of ${_zi_mib}M"
                _primer_step_swap_zram_script "$_swap_zram_kib" "$PRIMER_STEP_SWAP_ALGORITHM" | $PRIMER_OS_SUDO sh
            fi
            ;;
    esac
}

# Turn off and remove zram swap. With $1 set to all, also the zram swap of the
# distribution, which zram-generator sets up by default on Fedora: zram in
# front of disk swap inverts the LRU order. With ours, only the one of the step.
_primer_step_swap_zram_remove() {
    _zr_ours=0
    if [ -f "$_PRIMER_STEP_SWAP_ZRAMGEN" ] || [ -f "$_PRIMER_STEP_SWAP_ZRAMINIT" ]; then
        _zr_ours=1
    fi

    # Turn off the zram devices.
    if _primer_step_swap_live && [ -r /proc/swaps ]; then
        awk '$1 ~ /^\/dev\/zram/ { print $1 }' /proc/swaps | while IFS= read -r _zr_dev; do
            if [ "$1" = "all" ] || { [ "$_zr_ours" = "1" ] && [ "$_zr_dev" = /dev/zram0 ]; }; then
                yush_info "Turning off zram swap on $_zr_dev"
                if [ "$(_primer_step_swap_init)" = "systemd" ]; then
                    $PRIMER_OS_SUDO systemctl stop "systemd-zram-setup@${_zr_dev#/dev/}.service" || true
                fi
                _primer_step_swap_off "$_zr_dev"
            fi
        done
    fi

    _primer_step_swap_remove "$_PRIMER_STEP_SWAP_ZRAMGEN"
    _primer_step_swap_remove "$_PRIMER_STEP_SWAP_ZRAMINIT"

    # An empty configuration in /etc masks the one of the distribution.
    if [ "$1" = "all" ] && ! [ -f "$_PRIMER_STEP_SWAP_ZRAMMASK" ]; then
        for _zr_conf in /usr/lib/systemd/zram-generator.conf /usr/local/lib/systemd/zram-generator.conf; do
            if [ -f "$_zr_conf" ]; then
                yush_notice "Masking the zram swap of $_zr_conf"
                printf '' | _primer_step_swap_write "$_PRIMER_STEP_SWAP_ZRAMMASK"
                break
            fi
        done
    elif [ "$1" != "all" ]; then
        _primer_step_swap_remove "$_PRIMER_STEP_SWAP_ZRAMMASK" quiet
    fi
}


#### sysctl ###################################################################

# Read one page at a time from zram, rather than 8 as from disks.
_primer_step_swap_sysctl_install() {
    printf 'vm.page-cluster = 0\n' | _primer_step_swap_write "$_PRIMER_STEP_SWAP_SYSCTL"
    if _primer_step_swap_live; then
        $PRIMER_OS_SUDO sysctl -w vm.page-cluster=0 > /dev/null
    fi
}

# Remove the sysctl settings of the step, back to the default of 8 pages.
_primer_step_swap_sysctl_remove() {
    [ -f "$_PRIMER_STEP_SWAP_SYSCTL" ] || return 0
    _primer_step_swap_remove "$_PRIMER_STEP_SWAP_SYSCTL"
    if ! [ -f "$_PRIMER_STEP_SWAP_SYSCTL" ] && _primer_step_swap_live; then
        $PRIMER_OS_SUDO sysctl -w vm.page-cluster=3 > /dev/null
    fi
}


#### OOM killer ###############################################################

# Make systemd-oomd kill when swap is almost full, or remove that policy when
# systemd-oomd is not the OOM killer of the step. Debian and Ubuntu only kill on
# memory pressure, in user sessions: a full zram would go unnoticed.
_primer_step_swap_oomd_policy() {
    if [ "$PRIMER_STEP_SWAP_OOMD" = "systemd-oomd" ]; then
        printf '[Slice]\nManagedOOMSwap=kill\n' | _primer_step_swap_write "$_PRIMER_STEP_SWAP_OOMDSLICE"
    else
        _primer_step_swap_remove "$_PRIMER_STEP_SWAP_OOMDSLICE"
    fi
}

# Install, enable and start the userspace OOM killer, checked by
# _primer_step_swap_profile. Fails when it cannot be installed.
_primer_step_swap_oomd() {
    _so_dist=$(primer_os_distribution)
    case "$PRIMER_STEP_SWAP_OOMD" in
        earlyoom)
            _so_cmd=earlyoom
            _so_pkgs=earlyoom
            case "$_so_dist" in alpine*) _so_pkgs="earlyoom earlyoom-openrc";; esac
            ;;
        systemd-oomd)
            _so_cmd=oomctl
            _so_pkgs=systemd-oomd
            case "$_so_dist" in fedora*) _so_pkgs=systemd-oomd-defaults;; esac
            ;;
    esac
    if ! primer_utils_syscmd_exists "$_so_cmd"; then
        # shellcheck disable=SC2086 # list of packages
        primer_os_packages add $_so_pkgs
    fi
    if ! primer_utils_syscmd_exists "$_so_cmd"; then
        yush_error "Cannot install $PRIMER_STEP_SWAP_OOMD"
        return 1
    fi
    yush_notice "Enabling $PRIMER_STEP_SWAP_OOMD"
    primer_os_service enable "$PRIMER_STEP_SWAP_OOMD"
    if [ "$PRIMER_STEP_SWAP_OOMD" = "systemd-oomd" ] && _primer_step_swap_live; then
        $PRIMER_OS_SUDO systemctl daemon-reload
    fi
    primer_os_service start "$PRIMER_STEP_SWAP_OOMD"
}
