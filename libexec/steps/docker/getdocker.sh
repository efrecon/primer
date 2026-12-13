#!/usr/bin/env sh

# Part of the docker step, loaded with libexec/steps/docker.sh: only functions.
# The convenience script (get.docker.com), and the fallbacks when it cannot run.

# Settings of libexec/steps/docker.sh used here, all required:
#   PRIMER_STEP_DOCKER_GET_URL
#   PRIMER_STEP_DOCKER_INSTALL_COMMIT
#   PRIMER_STEP_DOCKER_INSTALL_SHA256

# Download the convenience script, from the docker-install repository at the
# pinned commit unless another URL is given, and run it, with the arguments
# passed to this function, when its sha256 sum matches. The script runs with LOAD_SCRIPT_COMMIT_SHA set to the commit: the
# repository version of the script uses it for the commit it prints, a value
# that the upload to get.docker.com substitutes in the script.
_primer_step_docker_install_getdocker() {
    _url=${PRIMER_STEP_DOCKER_GET_URL:-"https://raw.githubusercontent.com/docker/docker-install/${PRIMER_STEP_DOCKER_INSTALL_COMMIT}/install.sh"}
    if [ -z "$PRIMER_STEP_DOCKER_INSTALL_SHA256" ]; then
        yush_error "No sha256 sum for the Docker installation script, refusing to run it unverified!"
        yush_error "Unable to verify Docker installation script!!"
        return 1
    fi
    if printf %s\\n "$PRIMER_STEP_DOCKER_INSTALL_SHA256" | grep -qE '^[0-9a-fA-F]{40}$'; then
        yush_error "$PRIMER_STEP_DOCKER_INSTALL_SHA256 is a git commit, not a sha256 sum: pass the commit with --commit, and the sum of the script with --sha256"
        yush_error "Unable to verify Docker installation script!!"
        return 1
    fi

    yush_info "Downloading Docker installation script from $(yush_yellow "$_url")"
    _get=$(mktemp)
    if ! primer_net_curl "$_url" -o "$_get"; then
        rm -f "$_get"
        yush_error "Could not download Docker installation script from $_url"
        return 1
    fi
    if ! _primer_step_docker_sha256_ok "$_get" "$PRIMER_STEP_DOCKER_INSTALL_SHA256"; then
        rm -f "$_get"
        yush_warn "The sha256 sum of the script differs from $PRIMER_STEP_DOCKER_INSTALL_SHA256. Verify the script and run again with --docker:sha256 (and --docker:commit)"
        yush_error "Unable to verify Docker installation script!!"
        return 1
    fi

    yush_info "Verified Docker installation script, running it now"
    _rc=0
    LOAD_SCRIPT_COMMIT_SHA=$PRIMER_STEP_DOCKER_INSTALL_COMMIT sh "$_get" "$@" || _rc=$?
    rm -f "$_get"
    if [ "$_rc" != "0" ]; then
        yush_error "Docker installation script failed. The script at commit $PRIMER_STEP_DOCKER_INSTALL_COMMIT might not support this distribution: try a newer --docker:commit, with its --docker:sha256"
        return "$_rc"
    fi
}

# Succeed when the sha256 sum of the file $1 is exactly $2 (in any case).
_primer_step_docker_sha256_ok() {
    [ -n "$2" ] || return 1
    _sum=$(sha256sum < "$1" | cut -d " " -f 1)
    [ "$_sum" = "$(printf %s "$2" | tr '[:upper:]' '[:lower:]')" ]
}

_primer_step_docker_install_guess() {
    for pkg in docker.io docker-ce docker-engine docker moby-engine; do
        yush_trace "Looking for package $pkg for Docker installation"
        candidate=$(primer_os_packages search "$pkg"|head -1)
        if [ -n "$candidate" ]; then
            yush_notice "Picked package $candidate for Docker installation"
            primer_os_packages install "$candidate"
            break
        fi
    done
}

# Remove the packages passed as arguments, but only those that are installed.
# Some package managers (apk) list installed packages with their version
# appended, e.g. docker-cli-compose-2.40.3-r6, so accept an optional version
# suffix, which always starts with a digit.
_primer_step_docker_uninstall_packages() {
    for _pkg in "$@"; do
        if primer_os_packages list | grep -qE "^${_pkg}(-[0-9].*)?\$"; then
            primer_os_packages del "$_pkg"
        fi
    done
}
