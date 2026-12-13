#!/usr/bin/env sh

# Part of the docker step, loaded with libexec/steps/docker.sh: only functions.
# Docker CLI plugins: compose and buildx, from packages or their releases.

# Settings of libexec/steps/docker.sh used here, all required:
#   PRIMER_STEP_DOCKER_BUILDX_PROJECT
#   PRIMER_STEP_DOCKER_BUILDX_SHA256
#   PRIMER_STEP_DOCKER_BUILDX_VERSION
#   PRIMER_STEP_DOCKER_COMPOSE_PROJECT
#   PRIMER_STEP_DOCKER_COMPOSE_SHA256
#   PRIMER_STEP_DOCKER_COMPOSE_VERSION
#   PRIMER_STEP_DOCKER_PLUGINS_DIR

# Print the list of candidate packages for the Docker CLI plugin passed as an
# argument (compose or buildx) on the current distribution, in preference order.
_primer_step_docker_plugin_packages() {
    lsb_dist=$(primer_os_distribution)
    case "$1:$lsb_dist" in
        compose:alpine*)
            echo "docker-cli-compose";;
        compose:fedora*)
            echo "docker-compose";;
        compose:*buntu|compose:*bian)
            # docker-compose-plugin comes from the Docker repositories,
            # docker-compose-v2 is the native Ubuntu package and docker-compose
            # is the native Debian package.
            echo "docker-compose-plugin docker-compose-v2 docker-compose";;
        buildx:alpine*)
            echo "docker-cli-buildx";;
        buildx:fedora*)
            echo "docker-buildx";;
        buildx:*buntu|buildx:*bian)
            # docker-buildx-plugin comes from the Docker repositories,
            # docker-buildx is the native Debian/Ubuntu package.
            echo "docker-buildx-plugin docker-buildx";;
    esac
}

# Print the name of the release asset for the Docker CLI plugin passed as a
# first argument (compose or buildx), at the version passed as a second
# argument, for the current OS and architecture.
_primer_step_docker_plugin_asset() {
    _os=$(uname -s | tr '[:upper:]' '[:lower:]')
    case "$1" in
        compose)
            # compose uses uname -m names, except for 32-bit ARM, where the
            # trailing endianness letter (armv7l, armv6l) is dropped.
            case "$(uname -m)" in
                armv7*) _arch=armv7;;
                armv6*) _arch=armv6;;
                *) _arch=$(uname -m);;
            esac
            printf %s\\n "docker-compose-${_os}-${_arch}";;
        buildx)
            # buildx uses Go architecture names.
            case "$(uname -m)" in
                x86_64|amd64) _arch=amd64;;
                aarch64|arm64) _arch=arm64;;
                armv7*) _arch=arm-v7;;
                armv6*) _arch=arm-v6;;
                *) _arch=$(uname -m);;
            esac
            printf %s\\n "buildx-${2}.${_os}-${_arch}";;
    esac
}

# Return success when the Docker CLI plugin passed as an argument (compose or
# buildx) is installed and, when a version was requested, at that version. The
# requested version matches the installed one exactly, or as a prefix ending at
# a dot boundary, e.g. 2.29 matches 2.29.7, but 2.2 does not.
_primer_step_docker_plugin_ok() {
    docker "$1" version >/dev/null 2>&1 || return 1
    _want=$(primer_utils_var_value "PRIMER_STEP_DOCKER_$(printf %s "$1" | tr '[:lower:]' '[:upper:]')_VERSION")
    [ -z "$_want" ] && return 0
    _want=${_want#v}
    # First dotted version number in the output, e.g. "Docker Compose version
    # v2.29.7" or "github.com/docker/buildx 0.12.1 ..." (distro builds may add
    # a -N suffix, which is dropped here).
    _have=$(docker "$1" version | grep -Eo '[0-9]+(\.[0-9]+)+' | head -1)
    case "$_have" in
        "$_want"|"$_want".*) return 0;;
    esac
    return 1
}

# Install the Docker CLI plugin passed as an argument (compose or buildx),
# unless it is already present at the requested version, if any (the
# convenience script installs both, for example). Packages are preferred, unless
# a specific version or sha256 sum was requested. Fall back to downloading the
# binary release from github into the system-wide CLI plugins directory, which
# takes precedence over the plugins installed by packages.
_primer_step_docker_install_plugin() {
    if _primer_step_docker_plugin_ok "$1"; then
        yush_debug "Docker $1 plugin already installed: $(docker "$1" version | head -1)"
        return 0
    elif docker "$1" version >/dev/null 2>&1; then
        yush_info "Docker $1 plugin installed at another version than requested: $(docker "$1" version | head -1)"
    fi

    _var=PRIMER_STEP_DOCKER_$(printf %s "$1" | tr '[:lower:]' '[:upper:]')
    if [ -z "$(primer_utils_var_value "${_var}_VERSION")" ] \
            && [ -z "$(primer_utils_var_value "${_var}_SHA256")" ]; then
        lsb_dist=$(primer_os_distribution)
        for _pkg in $(_primer_step_docker_plugin_packages "$1"); do
            if [ -n "$(primer_os_packages search "$_pkg"|head -1)" ]; then
                # The native Debian docker-compose package is the old python
                # version on older releases, only pick it when v2+ (the plugin).
                if [ "$_pkg" = "docker-compose" ] && yush_glob '*bian' "$lsb_dist"; then
                    _candidate=$(apt-cache policy "$_pkg" | awk '/Candidate:/ {print $2}' | sed -E 's/^[0-9]+://')
                    case "$_candidate" in
                        [01].*|"")
                            yush_debug "Skipping $_pkg package at version $_candidate, not a CLI plugin"
                            continue;;
                    esac
                fi
                yush_notice "Picked package $_pkg for Docker $1 installation"
                primer_os_packages add "$_pkg"
                break
            fi
        done
    fi

    if ! _primer_step_docker_plugin_ok "$1"; then
        if ! _primer_step_docker_plugin_download "$1"; then
            yush_error "Could not install Docker $1 plugin!"
            return 1
        fi
    fi

    if ! docker "$1" version >/dev/null 2>&1; then
        yush_error "Could not install Docker $1 plugin!"
        return 1
    elif ! _primer_step_docker_plugin_ok "$1"; then
        yush_warn "Installed Docker $1 version mismatch: $(docker "$1" version | head -1)"
    fi
}

# Print the latest version of the Docker CLI plugin passed as an argument
# (compose or buildx): the tag of its latest release, e.g. v2.29.7.
_primer_step_docker_plugin_latest() {
    primer_github_latest "$(primer_utils_var_value "PRIMER_STEP_DOCKER_$(printf %s "$1" | tr '[:lower:]' '[:upper:]')_PROJECT")"
}

# Remove the Docker CLI plugin passed as an argument (compose or buildx) from
# the plugins directory, but only when it is at the version that this step
# installs: the one requested, or the latest one. Other binaries might not have
# been installed by this step, and are kept.
_primer_step_docker_plugin_clean() {
    _want=$(primer_utils_var_value "PRIMER_STEP_DOCKER_$(printf %s "$1" | tr '[:lower:]' '[:upper:]')_VERSION")
    [ -z "$_want" ] && _want=$(_primer_step_docker_plugin_latest "$1")
    primer_utils_remove_at_version "${PRIMER_STEP_DOCKER_PLUGINS_DIR%%/}/docker-$1" "$_want" \
        _primer_step_docker_plugin_version
}

# Print the version of the Docker CLI plugin at $1, from its metadata.
_primer_step_docker_plugin_version() {
    "$1" docker-cli-plugin-metadata 2>/dev/null |
        sed -nE 's/.*"Version"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/p' || true
}

# Download the Docker CLI plugin passed as an argument (compose or buildx) from
# github, making sure we can actually execute the binary that we downloaded and
# checking it against its sha256 sum. When no sum is specified, it is read from
# the checksums.txt file of the release.
_primer_step_docker_plugin_download() {
    _var=PRIMER_STEP_DOCKER_$(printf %s "$1" | tr '[:lower:]' '[:upper:]')
    _version=$(primer_utils_var_value "${_var}_VERSION")
    if [ -z "$_version" ]; then
        _version=$(_primer_step_docker_plugin_latest "$1" || true)
        if [ -z "$_version" ]; then
            yush_error "Could not discover latest Docker $1 version"
            return 1
        fi
        # Remember the version for the verification after installation
        eval "${_var}_VERSION=\$_version"
    fi

    _project=$(primer_utils_var_value "${_var}_PROJECT")
    _asset=$(_primer_step_docker_plugin_asset "$1" "$_version")
    # The sum specified, or the one from the checksums.txt file of the release.
    _sum=$(primer_utils_var_value "${_var}_SHA256")
    yush_info "Installing Docker $1 plugin $_version from $_project"
    # All Docker CLI plugins answer to the metadata sub-command.
    primer_github_install --dest "$PRIMER_STEP_DOCKER_PLUGINS_DIR" --name "docker-$1" \
        --check docker-cli-plugin-metadata --sum "${_sum:-checksums.txt}" \
        "$_project" "$_version" "$_asset" "$_asset"
}
