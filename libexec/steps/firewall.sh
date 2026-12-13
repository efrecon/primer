#!/usr/bin/env sh

# Settings and entry point of the firewall step. Each backend is in a file of
# the firewall directory next to this file, which primer loads together with it.

# Space separated list of port definitions to open in the firewall. Each
# definition is a port number, e.g. 8080, or a port number and a protocol, e.g.
# 8080/tcp. Protocol-less definitions open both TCP and UDP.
PRIMER_STEP_FIREWALL_PORTS=${PRIMER_STEP_FIREWALL_PORTS:-}

# Firewall to operate on, one of ufw, firewalld, awall, nftables or iptables.
# When empty, the default, the firewall is detected automatically.
PRIMER_STEP_FIREWALL_TYPE=${PRIMER_STEP_FIREWALL_TYPE:-}

# Marker for the rules created by this step, so they can be found and removed
# when cleaning: only rules with the marker are ever removed. This is the
# comment of nftables and iptables rules, the start of the comment of ufw rules,
# the name of the firewalld service holding the ports, and the prefix of the
# names of awall policies. Only letters, digits and dashes are kept, as in awall
# policy names.
PRIMER_STEP_FIREWALL_MARKER=${PRIMER_STEP_FIREWALL_MARKER:-"primer"}

# Directory where to place the awall policies created by this step. This must be
# one of the directories where awall looks for optional policies.
PRIMER_STEP_FIREWALL_AWALL_DIR=${PRIMER_STEP_FIREWALL_AWALL_DIR:-"/etc/awall/optional"}

primer_step_firewall() {
    case "$1" in
        "option")
            shift;
            [ "$#" = "0" ] && echo "--port --ports --type"
            while [ $# -gt 0 ]; do
                case "$1" in
                    --port)
                        PRIMER_STEP_FIREWALL_PORTS="$PRIMER_STEP_FIREWALL_PORTS $2"; shift 2;;
                    --ports)
                        PRIMER_STEP_FIREWALL_PORTS=$2; shift 2;;
                    --type)
                        PRIMER_STEP_FIREWALL_TYPE=$2; shift 2;;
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
        "install"|"clean")
            if [ -z "$PRIMER_STEP_FIREWALL_PORTS" ]; then
                yush_warn "No firewall ports specified."
                return
            fi
            # The marker ends up in nftables rules and awall policy (file)
            # names, keep the characters accepted by awall only.
            _marker=$(printf %s "$PRIMER_STEP_FIREWALL_MARKER" | LC_ALL=C tr -cd '0-9a-zA-Z-')
            [ -z "$_marker" ] && _marker=primer
            if [ "$_marker" != "$PRIMER_STEP_FIREWALL_MARKER" ]; then
                yush_warn "Firewall marker '$PRIMER_STEP_FIREWALL_MARKER' contains unsafe characters, using '$_marker'"
                PRIMER_STEP_FIREWALL_MARKER=$_marker
            fi
            _fw=$(_primer_step_firewall_detect)
            case "$_fw" in
                ufw|firewalld|awall|nftables|iptables) ;;
                *)
                    yush_warn "Firewall $_fw is not supported"
                    return 1;;
            esac
            if [ "$1" = "install" ]; then
                _action=open
            else
                _action=close
            fi
            yush_info "Using firewall $_fw to $_action ports: $PRIMER_STEP_FIREWALL_PORTS"
            # Expand port definitions to (port, protocol) pairs and call the
            # implementation of the action for the detected firewall.
            _primer_step_firewall_rules | while read -r _port _proto; do
                "_primer_step_firewall_${_fw}_${_action}" "$_port" "$_proto" < /dev/null
            done
            if [ "$_fw" = "iptables" ]; then
                if _primer_step_firewall_iptables_persistent; then
                    _primer_step_firewall_iptables_save "$_action"
                else
                    yush_warn "iptables rules are not persistent; save them with your distribution's mechanism"
                fi
            fi
            ;;
    esac
}

# Print the name of the firewall to operate on. This is the one forced through
# PRIMER_STEP_FIREWALL_TYPE, the currently active one, awall when it manages
# the firewall on Alpine, the default firewall of the distribution when it is
# installed but inactive, or iptables as a last resort.
_primer_step_firewall_detect() {
    if [ -n "$PRIMER_STEP_FIREWALL_TYPE" ]; then
        printf '%s\n' "$PRIMER_STEP_FIREWALL_TYPE" | tr '[:upper:]' '[:lower:]'
        return
    fi

    _active=$(primer_net_active_firewall)
    if [ -n "$_active" ]; then
        printf '%s\n' "$_active"
        return
    fi

    # Both ufw and firewalld (through firewall-offline-cmd) can register rules
    # while inactive. These will be applied once the firewall is enabled.
    case "$(primer_os_distribution)" in
        *buntu|*bian)
            if primer_utils_syscmd_exists ufw; then
                printf '%s\n' ufw
                return
            fi
            ;;
        fedora*|centos*|rhel*|rocky*|almalinux*)
            if primer_utils_syscmd_exists firewall-offline-cmd; then
                printf '%s\n' firewalld
                return
            fi
            ;;
        alpine*)
            # awall generates the iptables rules from its policies, so it
            # manages the firewall as soon as one policy is enabled.
            if primer_utils_syscmd_exists awall &&
                    $PRIMER_OS_SUDO awall list 2>/dev/null |
                        awk '$2 == "enabled" { found=1 } END { exit !found }'; then
                printf '%s\n' awall
                return
            fi
            ;;
    esac

    printf '%s\n' iptables
}

# Print one line per port and protocol pair described by the port definitions
# in PRIMER_STEP_FIREWALL_PORTS. Protocol-less definitions are expanded to both
# TCP and UDP, invalid definitions are skipped with a warning.
_primer_step_firewall_rules() {
    for _def in $PRIMER_STEP_FIREWALL_PORTS; do
        _port=${_def%%/*}
        _proto=${_def#*/}
        [ "$_port" = "$_proto" ] && _proto=
        if ! printf '%s\n' "$_port" | grep -Eq '^[0-9]+$' ||
                [ "$_port" -lt 1 ] || [ "$_port" -gt 65535 ]; then
            yush_warn "Invalid port definition: $_def"
            continue
        fi
        _proto=$(printf '%s\n' "$_proto" | tr '[:upper:]' '[:lower:]')
        case "$_proto" in
            "")
                printf '%s tcp\n%s udp\n' "$_port" "$_port";;
            tcp|udp)
                printf '%s %s\n' "$_port" "$_proto";;
            *)
                yush_warn "Invalid protocol in port definition: $_def";;
        esac
    done
}
