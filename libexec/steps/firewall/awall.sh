#!/usr/bin/env sh

# Part of the firewall step, loaded with libexec/steps/firewall.sh: only functions.
# The awall backend, on Alpine.

# Settings of libexec/steps/firewall.sh used here, all required:
#   PRIMER_STEP_FIREWALL_AWALL_DIR
#   PRIMER_STEP_FIREWALL_MARKER

# Print the name of the awall policy for port $1 and protocol $2.
_primer_step_firewall_awall_policy() {
    printf '%s-%s-%s\n' "$PRIMER_STEP_FIREWALL_MARKER" "$1" "$2"
}

# Open port $1 for protocol $2 using awall, through a dedicated policy accepting
# incoming traffic to the host from all zones. Activating the policies also
# saves the resulting rules, so they are restored at boot.
_primer_step_firewall_awall_open() {
    _policy=$(_primer_step_firewall_awall_policy "$1" "$2")
    yush_info "Opening port $1/$2 in awall with policy $_policy"
    $PRIMER_OS_SUDO mkdir -p "$PRIMER_STEP_FIREWALL_AWALL_DIR"
    $PRIMER_OS_SUDO tee "${PRIMER_STEP_FIREWALL_AWALL_DIR%/}/${_policy}.json" > /dev/null <<EOF
{
  "description": "Port $1/$2 opened by primer",
  "service": { "$_policy": { "proto": "$2", "port": $1 } },
  "filter": [ { "out": "_fw", "service": "$_policy", "action": "accept" } ]
}
EOF
    $PRIMER_OS_SUDO awall enable "$_policy"
    $PRIMER_OS_SUDO awall activate -f
}

# Close port $1 for protocol $2 using awall, i.e. disable and remove the policy
# created when opening, then activate the remaining policies.
_primer_step_firewall_awall_close() {
    _policy=$(_primer_step_firewall_awall_policy "$1" "$2")
    yush_info "Closing port $1/$2 in awall, removing policy $_policy"
    if [ -f "${PRIMER_STEP_FIREWALL_AWALL_DIR%/}/${_policy}.json" ]; then
        $PRIMER_OS_SUDO awall disable "$_policy"
        $PRIMER_OS_SUDO rm -f "${PRIMER_STEP_FIREWALL_AWALL_DIR%/}/${_policy}.json"
        $PRIMER_OS_SUDO awall activate -f
    fi
}
