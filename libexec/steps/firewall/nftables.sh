#!/usr/bin/env sh

# Part of the firewall step, loaded with libexec/steps/firewall.sh: only functions.
# The nftables backend.

# Settings of libexec/steps/firewall.sh used here, all required:
#   PRIMER_STEP_FIREWALL_MARKER

# Print the handles of the rules matching port $1 and protocol $2 that were
# created by this step in the input chain of the inet filter table.
_primer_step_firewall_nftables_handles() {
    $PRIMER_OS_SUDO nft -a list chain inet filter input 2>/dev/null |
        grep -F "$2 dport $1 accept comment \"$PRIMER_STEP_FIREWALL_MARKER\"" |
        sed -E 's/.*#[[:space:]]*handle[[:space:]]+([0-9]+).*/\1/'
}

# Open port $1 for protocol $2 using nftables, unless already open.
_primer_step_firewall_nftables_open() {
    if [ -n "$(_primer_step_firewall_nftables_handles "$1" "$2")" ]; then
        yush_debug "Port $1/$2 already open in nftables"
        return
    fi
    yush_info "Opening port $1/$2 in nftables"
    $PRIMER_OS_SUDO nft add rule inet filter input "$2" dport "$1" accept comment "\"$PRIMER_STEP_FIREWALL_MARKER\""
}

# Close port $1 for protocol $2 using nftables, i.e. remove all rules created by
# this step for that port.
_primer_step_firewall_nftables_close() {
    yush_info "Closing port $1/$2 in nftables"
    for _handle in $(_primer_step_firewall_nftables_handles "$1" "$2"); do
        $PRIMER_OS_SUDO nft delete rule inet filter input handle "$_handle"
    done
}
