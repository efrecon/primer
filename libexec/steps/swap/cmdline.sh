#!/usr/bin/env sh
# shellcheck disable=SC2154 # _swap_* globals come from _primer_step_swap_profile

# Part of the swap step, loaded with libexec/steps/swap.sh: only functions.
# zswap, at once and on the kernel command line of the boot loader.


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

# Print the configuration file of Limine, at one of the places where Limine
# looks for it on the boot partition. Nothing when there is none.
_primer_step_swap_limine_conf() {
    for _lc_file in /boot/limine/limine.conf /boot/limine.conf /boot/EFI/BOOT/limine.conf; do
        if [ -f "$_lc_file" ]; then
            printf %s\\n "$_lc_file"
            return 0
        fi
    done
}

# Set the zswap arguments to $2 on all the cmdline lines of the Limine
# configuration $1, i.e. of all its entries. Succeeds when the file changed.
_primer_step_swap_limine() {
    _sl_tmp=$(mktemp)
    while IFS= read -r _sl_line || [ -n "$_sl_line" ]; do
        _sl_lead=${_sl_line%%[![:space:]]*}
        _sl_rest=${_sl_line#"$_sl_lead"}
        case "$_sl_rest" in
            cmdline:*|kernel_cmdline:*)
                _sl_val=${_sl_rest#*:}
                printf '%s%s: %s\n' "$_sl_lead" "${_sl_rest%%:*}" "$(_primer_step_swap_args "$_sl_val" "$2")";;
            *)
                printf %s\\n "$_sl_line";;
        esac
    done < "$1" > "$_sl_tmp"
    _primer_step_swap_update "$1" "$_sl_tmp"
}

# Replace the zswap arguments of the kernel command line with $1, through the
# first boot loader configuration found. Without any, the arguments only last
# until the next reboot.
_primer_step_swap_cmdline() {
    _sc_limine=$(_primer_step_swap_limine_conf)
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
    elif [ -n "$_sc_limine" ]; then
        if _primer_step_swap_limine "$_sc_limine" "$1"; then
            yush_info "Set kernel arguments in $_sc_limine: ${1:-none}"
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
    _zp_path=$_PRIMER_STEP_SWAP_ZSWAPDIR/$1
    [ -e "$_zp_path" ] || return 0
    if ! printf %s\\n "$2" | $PRIMER_OS_SUDO tee "$_zp_path" > /dev/null 2>&1; then
        yush_warn "Cannot set zswap $1 to $2"
    fi
}

# Set the zswap compressor again once the system is up ($1 is 1), or stop
# doing so ($1 is 0). zswap starts before modules can load: with a compressor
# built as a module, e.g. zstd on Debian, it falls back to the default one.
# Writing the parameter loads the module.
_primer_step_swap_compressor() {
    _cp_param=/sys/module/zswap/parameters/compressor
    if [ "$1" = "1" ]; then
        case "$(_primer_step_swap_init)" in
            systemd)
                printf 'w- %s - - - - %s\n' "$_cp_param" "$PRIMER_STEP_SWAP_ALGORITHM" |
                    _primer_step_swap_write "$_PRIMER_STEP_SWAP_TMPFILES";;
            openrc)
                printf 'if [ -w %s ]; then echo %s > %s; fi\n' "$_cp_param" "$PRIMER_STEP_SWAP_ALGORITHM" "$_cp_param" |
                    _primer_step_swap_write "$_PRIMER_STEP_SWAP_ZSWAPINIT" 755
                primer_os_service enable local;;
        esac
    else
        _primer_step_swap_remove "$_PRIMER_STEP_SWAP_TMPFILES"
        _primer_step_swap_remove "$_PRIMER_STEP_SWAP_ZSWAPINIT"
    fi
}

# Enable ($1 is 1) or disable ($1 is 0) zswap, at once and at boot.
_primer_step_swap_zswap() {
    if [ "$1" = "1" ]; then
        _sz_args="zswap.enabled=1 zswap.compressor=$PRIMER_STEP_SWAP_ALGORITHM zswap.max_pool_percent=$_swap_pool zswap.shrinker_enabled=1"
        # Recent kernels only have zsmalloc, and no zpool parameter.
        if ! _primer_step_swap_live || ! [ -d "$_PRIMER_STEP_SWAP_ZSWAPDIR" ] || [ -e "$_PRIMER_STEP_SWAP_ZSWAPDIR/zpool" ]; then
            _sz_args="$_sz_args zswap.zpool=zsmalloc"
        fi
        _primer_step_swap_cmdline "$_sz_args"
    else
        _primer_step_swap_cmdline "zswap.enabled=0"
    fi
    _primer_step_swap_compressor "$1"
    _primer_step_swap_live || return 0
    if ! [ -d "$_PRIMER_STEP_SWAP_ZSWAPDIR" ]; then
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
