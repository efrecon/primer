#!/usr/bin/env sh

# Part of the docker step, loaded with libexec/steps/docker.sh: only functions.
# Access to Docker: the docker group and its members, registry logins, and the
# credentials of the users given access.

# Settings of libexec/steps/docker.sh used here, all required:
#   PRIMER_STEP_DOCKER_ACCESS
#   PRIMER_STEP_DOCKER_REGISTRY

# Create the docker group, and make the regular users matching
# PRIMER_STEP_DOCKER_ACCESS members of it.
_primer_step_docker_access() {
    primer_auth_group_add docker
    if [ -n "$PRIMER_STEP_DOCKER_ACCESS" ]; then
        yush_info "Adding all users on system matching $PRIMER_STEP_DOCKER_ACCESS to group docker"
        primer_auth_user_list | while IFS= read -r _username || [ -n "$_username" ]; do
            if printf %s\\n "$_username" | grep -qE "$PRIMER_STEP_DOCKER_ACCESS" \
                    && [ "$(id -u "$_username")" != "0" ]; then
                yush_debug "Making $_username a member of the docker group"
                primer_auth_group_membership "$_username" docker
            fi
        done
    else
        yush_info "Only root has access to Docker"
    fi
}

# Log in at the registries of PRIMER_STEP_DOCKER_REGISTRY, then copy the
# credentials to the users given access to Docker, unless there were Docker
# settings before the logins. Fails, without logging in, at the first malformed
# login information.
_primer_step_docker_login() {
    _config=${PRIMER_STEP_DOCKER_CONFIG:-"$HOME/.docker"}/config.json
    _prior_settings=0; [ -f "$_config" ] && _prior_settings=1
    for _registry in $PRIMER_STEP_DOCKER_REGISTRY; do
        if ! _primer_step_docker_registry_parse "$_registry"; then
            yush_error "Registry login information must be user:password@host, not logged in"
            return 1
        fi
        yush_info "Logging in at $_host as $_user"
        printf %s\\n "$_pass" | docker login --password-stdin -u "$_user" "$_host"
    done

    if [ -n "$PRIMER_STEP_DOCKER_REGISTRY" ] && [ -n "$PRIMER_STEP_DOCKER_ACCESS" ]; then
        if [ "$_prior_settings" = "0" ]; then
            _primer_step_docker_share "$_config"
        else
            yush_warn "Will not copy private Docker settings information to other users"
        fi
    fi
}

# Copy the Docker settings at $1, with the registry credentials, to the users
# given access to Docker, and to them only: an empty access means no user.
# Users with settings of their own are skipped.
_primer_step_docker_share() {
    [ -n "$PRIMER_STEP_DOCKER_ACCESS" ] || return 0
    _me=$(id -un)
    primer_auth_user_list | while IFS= read -r _username || [ -n "$_username" ]; do
        [ "$_username" = "$_me" ] && continue
        if printf %s\\n "$_username" | grep -qE "$PRIMER_STEP_DOCKER_ACCESS"; then
            _home=$(getent passwd "$_username" | cut -d ":" -f 6)
            if ! [ -f "$_home/.docker/config.json" ]; then
                if ! [ -d "$_home/.docker" ]; then
                    $PRIMER_OS_SUDO mkdir -p "$_home/.docker"
                    primer_utils_path_ownership "$_home/.docker" --user "$_username" --perm 700
                fi
                $PRIMER_OS_SUDO cp "$1" "$_home/.docker/config.json"
                primer_utils_path_ownership "$_home/.docker/config.json" --as "$1" --user "$_username"
                yush_info "Local user $_username logged in at all Docker registries from above"
            else
                yush_warn "Skipped login for $_username, found existing settings at $_home/.docker/config.json"
            fi
        fi
    done
}

# Split the registry login information $1, user:password@host, into _user,
# _pass and _host. The host is after the last @, the user before the first :,
# so passwords can contain both, and hosts a port. Fails when any is empty.
_primer_step_docker_registry_parse() {
    _user=; _pass=; _host=
    case "$1" in
        *@*) ;;
        *) return 1;;
    esac
    _host=${1##*@}
    _creds=${1%@*}
    case "$_creds" in
        *:*) ;;
        *) return 1;;
    esac
    _user=${_creds%%:*}
    _pass=${_creds#*:}
    [ -n "$_user" ] && [ -n "$_pass" ] && [ -n "$_host" ]
}
