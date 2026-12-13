#!/usr/bin/env sh

# Part of the firewall step, loaded with libexec/steps/firewall.sh: only functions.
# The iptables backend, with ip6tables when present.

# Settings of libexec/steps/firewall.sh used here, all required:
#   PRIMER_STEP_FIREWALL_MARKER

# Print the iptables binaries available, i.e. IPv4 and IPv6 when present.
_primer_step_firewall_iptables_bins() {
    for _bin in iptables ip6tables; do
        primer_utils_syscmd_exists "$_bin" && printf '%s\n' "$_bin"
    done
}

# Open port $1 for protocol $2 using iptables (and ip6tables), unless already
# open by this step. Rules are marked with a comment, and inserted first in the
# INPUT chain to take precedence.
_primer_step_firewall_iptables_open() {
    primer_os_dependency iptables iptables
    yush_info "Opening port $1/$2 in iptables"
    for _bin in $(_primer_step_firewall_iptables_bins); do
        if ! $PRIMER_OS_SUDO "$_bin" -C INPUT -p "$2" --dport "$1" -m comment --comment "$PRIMER_STEP_FIREWALL_MARKER" -j ACCEPT 2>/dev/null; then
            $PRIMER_OS_SUDO "$_bin" -I INPUT -p "$2" --dport "$1" -m comment --comment "$PRIMER_STEP_FIREWALL_MARKER" -j ACCEPT
        fi
    done
}

# Close port $1 for protocol $2 using iptables (and ip6tables), removing all
# matching rules created by this step, i.e. marked with its comment.
_primer_step_firewall_iptables_close() {
    yush_info "Closing port $1/$2 in iptables"
    for _bin in $(_primer_step_firewall_iptables_bins); do
        while $PRIMER_OS_SUDO "$_bin" -C INPUT -p "$2" --dport "$1" -m comment --comment "$PRIMER_STEP_FIREWALL_MARKER" -j ACCEPT 2>/dev/null; do
            $PRIMER_OS_SUDO "$_bin" -D INPUT -p "$2" --dport "$1" -m comment --comment "$PRIMER_STEP_FIREWALL_MARKER" -j ACCEPT || break
        done
    done
}

# Can iptables rules be saved and restored at boot? This is the case when the
# OpenRC service for iptables is installed, as on Alpine.
_primer_step_firewall_iptables_persistent() {
    primer_utils_syscmd_exists rc-service && [ -x /etc/init.d/iptables ]
}

# Save the current iptables (and ip6tables) rules through their OpenRC
# services. When $1 is open, also enable the services so the saved rules are
# restored at boot.
_primer_step_firewall_iptables_save() {
    for _bin in $(_primer_step_firewall_iptables_bins); do
        if [ -x "/etc/init.d/$_bin" ]; then
            yush_info "Saving $_bin rules"
            $PRIMER_OS_SUDO rc-service "$_bin" save
            if [ "$1" = "open" ]; then
                primer_os_service enable "$_bin"
            fi
        fi
    done
}
