#!/usr/bin/env sh

# Part of the firewall step, loaded with libexec/steps/firewall.sh: only functions.
# The ufw backend.

# Settings of libexec/steps/firewall.sh used here, all required:
#   PRIMER_STEP_FIREWALL_MARKER

# Print the comment of the ufw rules created by this step.
_primer_step_firewall_ufw_comment() {
    printf '%s firewall\n' "$PRIMER_STEP_FIREWALL_MARKER"
}

# Open port $1 for protocol $2 using ufw, with a rule marked by its comment.
# Nothing is done when a rule for the same traffic exists, whatever its action
# or comment: adding the rule would change the comment of the existing rule,
# making it look like one of ours.
_primer_step_firewall_ufw_open() {
    if $PRIMER_OS_SUDO ufw show added |
            grep -Eq "^ufw (allow|deny|reject|limit)( in)? ${1}(/${2})?( |\$)"; then
        yush_info "A ufw rule for port $1/$2 already exists, leaving it alone"
        return
    fi
    yush_info "Opening port $1/$2 in ufw"
    $PRIMER_OS_SUDO ufw allow "${1}/${2}" comment "$(_primer_step_firewall_ufw_comment)"
}

# Close port $1 for protocol $2 using ufw, i.e. remove the rule created when
# opening, and only that one: ufw matches the comment when deleting.
_primer_step_firewall_ufw_close() {
    _comment=$(_primer_step_firewall_ufw_comment)
    if $PRIMER_OS_SUDO ufw show added | grep -qxF "ufw allow ${1}/${2} comment '${_comment}'"; then
        yush_info "Closing port $1/$2 in ufw"
        $PRIMER_OS_SUDO ufw delete allow "${1}/${2}" comment "$_comment"
    fi
}
