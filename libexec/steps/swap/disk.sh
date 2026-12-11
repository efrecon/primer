#!/usr/bin/env sh
# shellcheck disable=SC2154 # _swap_* globals come from _primer_step_swap_profile

# Part of the swap step, loaded with libexec/steps/swap.sh: only functions.
# Disk swap: the swap file, plain or encrypted.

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
        # systemd opens the device without the cryptsetup command, which is
        # often missing: its unit closes the device when stopped.
        if [ "$(_primer_step_swap_init)" = "systemd" ]; then
            $PRIMER_OS_SUDO systemctl stop "systemd-cryptsetup@$_PRIMER_STEP_SWAP_MAPPER.service" ||
                yush_warn "Cannot close $_fr_map"
        else
            $PRIMER_OS_SUDO cryptsetup close "$_PRIMER_STEP_SWAP_MAPPER" || yush_warn "Cannot close $_fr_map"
        fi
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

# Install the generator of systemd that reads /etc/crypttab, unless present. It
# has its own package since Debian 13.
_primer_step_swap_cryptgen() {
    for _cg_dir in /usr/lib/systemd/system-generators /lib/systemd/system-generators; do
        [ -x "$_cg_dir/systemd-cryptsetup-generator" ] && return 0
    done
    case "$(primer_os_distribution)" in
        *bian|*buntu)
            primer_os_packages add systemd-cryptsetup;;
        *)
            yush_error "Cannot find systemd-cryptsetup-generator, needed for encrypted swap"
            return 1;;
    esac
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
    if [ "$_fi_encrypt" = "1" ] && [ "$_fi_init" = "systemd" ]; then
        _primer_step_swap_cryptgen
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
