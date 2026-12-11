#!/usr/bin/env sh

# Part of the swap step, loaded with libexec/steps/swap.sh: only functions.
# Helpers of the swap step: changes to the running kernel, and to system files.


#### Runtime ##################################################################

# Succeed when changes can be applied to the running kernel. Swap, sysfs and
# sysctl are shared with the host in containers: they are never touched there.
_primer_step_swap_live() {
    if primer_os_in_container; then
        yush_debug "Not changing the running kernel from a container"
        return 1
    fi
}

# Succeed when the device or file $1 is an active swap area. /proc/swaps names
# devices of the device mapper after their target, e.g. /dev/dm-0.
_primer_step_swap_active() {
    [ -r "$_PRIMER_STEP_SWAP_SWAPS" ] || return 1
    _sa_real=$(readlink -f "$1" 2>/dev/null || printf %s "$1")
    awk -v d="$1" -v r="$_sa_real" '$1 == d || $1 == r { found=1 } END { exit !found }' "$_PRIMER_STEP_SWAP_SWAPS"
}

# Turn off the swap area $1 when it is active.
_primer_step_swap_off() {
    if _primer_step_swap_live && _primer_step_swap_active "$1"; then
        yush_info "Turning off swap on $1"
        $PRIMER_OS_SUDO swapoff "$1"
    fi
}

# Print the init system: systemd, openrc or nothing.
_primer_step_swap_init() {
    if primer_utils_syscmd_exists systemctl; then
        echo "systemd"
    elif primer_utils_syscmd_exists rc-update; then
        echo "openrc"
    fi
}


#### Files ####################################################################

# Replace the file $1 with the content of the file $2, and remove $2. Succeeds
# when $1 changed. A missing $1 and an empty $2 are the same.
_primer_step_swap_update() {
    _su_old=
    [ -f "$1" ] && _su_old=$($PRIMER_OS_SUDO cat "$1")
    if [ "$_su_old" = "$(cat "$2")" ]; then
        rm -f "$2"
        return 1
    fi
    primer_utils_sysfile_replace "$1" < "$2"
    rm -f "$2"
}

# Remove the lines of the table $1, e.g. /etc/fstab, whose first field is one
# of the space-separated keys $2 and, when $3 is not empty, whose third field
# is $3. Then append the line $4 when not empty, after the marker, so the step
# can find its entries again. Markers go with the lines they precede. Succeeds
# when the table changed.
_primer_step_swap_table() {
    [ -f "$1" ] || [ -n "${4:-}" ] || return 1
    _st_tmp=$(mktemp)
    if [ -f "$1" ]; then
        $PRIMER_OS_SUDO cat "$1" |
            awk -v k="$2" -v t="$3" -v m="$_PRIMER_STEP_SWAP_MARKER" '
                function gone() { return ($1 in s) && (t == "" || $3 == t) }
                BEGIN { n = split(k, a, " "); for (i = 1; i <= n; i++) s[a[i]] = 1 }
                held && !gone() { print m }
                { held = 0 }
                $0 == m { held = 1; next }
                !gone()' > "$_st_tmp"
    fi
    [ -n "${4:-}" ] && printf '%s\n%s\n' "$_PRIMER_STEP_SWAP_MARKER" "$4" >> "$_st_tmp"
    _primer_step_swap_update "$1" "$_st_tmp"
}

# Write the content of stdin, preceded by the marker, to the file $1, creating
# its directory. $2 is the mode of the file, 644 by default.
_primer_step_swap_write() {
    _sw_tmp=$(mktemp)
    { printf %s\\n "$_PRIMER_STEP_SWAP_MARKER"; cat; } > "$_sw_tmp"
    $PRIMER_OS_SUDO mkdir -p "$(dirname "$1")"
    if _primer_step_swap_update "$1" "$_sw_tmp"; then
        yush_info "Wrote $1"
    fi
    $PRIMER_OS_SUDO chmod "${2:-644}" "$1"
}

# Remove the file $1 when it starts with the marker, i.e. the step wrote it.
# Other files are kept, with a warning unless $2 is quiet.
_primer_step_swap_remove() {
    [ -f "$1" ] || return 0
    if [ "$($PRIMER_OS_SUDO head -n 1 "$1")" = "$_PRIMER_STEP_SWAP_MARKER" ]; then
        yush_info "Removing $1"
        $PRIMER_OS_SUDO rm -f "$1"
    elif [ "${2:-}" != "quiet" ]; then
        yush_warn "Keeping $1, not written by primer"
    fi
}
