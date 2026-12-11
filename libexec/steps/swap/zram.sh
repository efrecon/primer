#!/usr/bin/env sh
# shellcheck disable=SC2154 # _swap_* globals come from _primer_step_swap_profile

# Part of the swap step, loaded with libexec/steps/swap.sh: only functions.
# zram swap, and the sysctl settings it needs.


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

# Print the package of zram-generator that the step installed, as recorded in
# its drop-in. Nothing when zram-generator was there before the step.
_primer_step_swap_zramgen_pkg() {
    if [ -f "$_PRIMER_STEP_SWAP_ZRAMGEN" ]; then
        sed -n 's/^# Package: //p' "$_PRIMER_STEP_SWAP_ZRAMGEN"
    fi
}

# Install the zram generator of systemd, unless present. Set _swap_zramgen to
# the package that the step installed, now or on an earlier run, so it goes
# with the zram swap: its default configuration would set up zram again.
_primer_step_swap_zramgen() {
    _swap_zramgen=$(_primer_step_swap_zramgen_pkg)
    for _zg_dir in /usr/lib/systemd/system-generators /lib/systemd/system-generators; do
        [ -x "$_zg_dir/zram-generator" ] && return 0
    done
    case "$(primer_os_distribution)" in
        *bian|*buntu)
            _swap_zramgen=systemd-zram-generator;;
        fedora*)
            _swap_zramgen=zram-generator;;
        *)
            yush_error "Do not know how to install zram-generator on $(primer_os_distribution)"
            return 1;;
    esac
    primer_os_packages add "$_swap_zramgen"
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
            {
                if [ -n "$_swap_zramgen" ]; then
                    printf '# Package: %s\n' "$_swap_zramgen"
                fi
                cat <<EOF
[zram0]
zram-size = $_zi_size
compression-algorithm = $PRIMER_STEP_SWAP_ALGORITHM
swap-priority = 100
EOF
            } | _primer_step_swap_write "$_PRIMER_STEP_SWAP_ZRAMGEN"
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
    if _primer_step_swap_live && [ -r "$_PRIMER_STEP_SWAP_SWAPS" ]; then
        awk '$1 ~ /^\/dev\/zram/ { print $1 }' "$_PRIMER_STEP_SWAP_SWAPS" | while IFS= read -r _zr_dev; do
            if [ "$1" = "all" ] || { [ "$_zr_ours" = "1" ] && [ "$_zr_dev" = /dev/zram0 ]; }; then
                yush_info "Turning off zram swap on $_zr_dev"
                if [ "$(_primer_step_swap_init)" = "systemd" ]; then
                    $PRIMER_OS_SUDO systemctl stop "systemd-zram-setup@${_zr_dev#/dev/}.service" || true
                fi
                _primer_step_swap_off "$_zr_dev"
            fi
        done
    fi

    _zr_pkg=$(_primer_step_swap_zramgen_pkg)
    _primer_step_swap_remove "$_PRIMER_STEP_SWAP_ZRAMGEN"
    _primer_step_swap_remove "$_PRIMER_STEP_SWAP_ZRAMINIT"
    if [ -n "$_zr_pkg" ]; then
        yush_notice "Removing $_zr_pkg, installed for the zram swap"
        primer_os_packages del "$_zr_pkg"
    fi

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
