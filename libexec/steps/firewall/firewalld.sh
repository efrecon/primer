#!/usr/bin/env sh

# Part of the firewall step, loaded with libexec/steps/firewall.sh: only functions.
# The firewalld backend.

# Settings of libexec/steps/firewall.sh used here, all required:
#   PRIMER_STEP_FIREWALL_MARKER

# Run firewalld configuration commands on the permanent configuration: through
# firewall-cmd when the daemon is running, firewall-offline-cmd otherwise.
_primer_step_firewall_firewalld_cmd() {
    if $PRIMER_OS_SUDO firewall-cmd --state 2>/dev/null | grep -qx running; then
        $PRIMER_OS_SUDO firewall-cmd --permanent "$@"
    else
        $PRIMER_OS_SUDO firewall-offline-cmd "$@"
    fi
}

# Apply the permanent configuration when the daemon is running.
_primer_step_firewall_firewalld_reload() {
    if $PRIMER_OS_SUDO firewall-cmd --state 2>/dev/null | grep -qx running; then
        $PRIMER_OS_SUDO firewall-cmd --reload
    fi
}

# Open port $1 for protocol $2 using firewalld. Ports are added to a dedicated
# service, named after the marker, enabled in the default zone. Ports opened
# otherwise are never touched.
_primer_step_firewall_firewalld_open() {
    yush_info "Opening port $1/$2 in firewalld service $PRIMER_STEP_FIREWALL_MARKER"
    if ! _primer_step_firewall_firewalld_cmd --get-services | tr ' ' '\n' | grep -qxF "$PRIMER_STEP_FIREWALL_MARKER"; then
        _primer_step_firewall_firewalld_cmd --new-service="$PRIMER_STEP_FIREWALL_MARKER"
    fi
    _primer_step_firewall_firewalld_cmd --service="$PRIMER_STEP_FIREWALL_MARKER" --add-port="${1}/${2}"
    if ! _primer_step_firewall_firewalld_cmd --list-services | tr ' ' '\n' | grep -qxF "$PRIMER_STEP_FIREWALL_MARKER"; then
        _primer_step_firewall_firewalld_cmd --add-service="$PRIMER_STEP_FIREWALL_MARKER"
    fi
    _primer_step_firewall_firewalld_reload
}

# Close port $1 for protocol $2 using firewalld, i.e. remove it from the
# dedicated service. The service is removed with its last port.
_primer_step_firewall_firewalld_close() {
    if ! _primer_step_firewall_firewalld_cmd --get-services | tr ' ' '\n' | grep -qxF "$PRIMER_STEP_FIREWALL_MARKER"; then
        return
    fi
    yush_info "Closing port $1/$2 in firewalld service $PRIMER_STEP_FIREWALL_MARKER"
    _primer_step_firewall_firewalld_cmd --service="$PRIMER_STEP_FIREWALL_MARKER" --remove-port="${1}/${2}"
    if [ -z "$(_primer_step_firewall_firewalld_cmd --service="$PRIMER_STEP_FIREWALL_MARKER" --get-ports)" ]; then
        yush_info "Removing firewalld service $PRIMER_STEP_FIREWALL_MARKER"
        if _primer_step_firewall_firewalld_cmd --list-services | tr ' ' '\n' | grep -qxF "$PRIMER_STEP_FIREWALL_MARKER"; then
            _primer_step_firewall_firewalld_cmd --remove-service="$PRIMER_STEP_FIREWALL_MARKER"
        fi
        _primer_step_firewall_firewalld_cmd --delete-service="$PRIMER_STEP_FIREWALL_MARKER"
    fi
    _primer_step_firewall_firewalld_reload
}
