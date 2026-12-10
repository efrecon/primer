#!/usr/bin/env sh

# Part of the swap step, loaded with libexec/steps/swap.sh: only functions.
# Userspace OOM killers, required by zram.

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
