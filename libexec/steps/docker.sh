#!/usr/bin/env sh

# Settings and entry point of the docker step. Its helpers are in the files of
# the docker directory next to this file, which primer loads together with it.

# Short GPG signature (last 8 hexadecimal digits of the fingerprint) of the key
# of the Docker repository on Debian derivatives, e.g. 0EBFCD88. When set, the
# convenience script only sets up the repository, and its key is verified
# against this before any package is installed from it.
PRIMER_STEP_DOCKER_APT_GPG=${PRIMER_STEP_DOCKER_APT_GPG:-}

# Space separated list of registry login information in the form
# username:password@host
PRIMER_STEP_DOCKER_REGISTRY=${PRIMER_STEP_DOCKER_REGISTRY:-}

# The convenience script (get.docker.com) is downloaded from its repository,
# https://github.com/docker/docker-install, at this commit. get.docker.com
# changes with every commit to the repository, which has no tags: a commit is
# the only fixed reference. To move to a newer commit, see the documentation.
PRIMER_STEP_DOCKER_INSTALL_COMMIT=${PRIMER_STEP_DOCKER_INSTALL_COMMIT:-8ad27bd3ac871feabe62f1d926c4067800c1732f}

# sha256 sum of the convenience script, as downloaded. The script only runs when
# its sum matches, it never runs when this is empty.
PRIMER_STEP_DOCKER_INSTALL_SHA256=${PRIMER_STEP_DOCKER_INSTALL_SHA256:-77f623a9f23857ebc45a50e37696fc406e3a60bda4ef17399444f792ecf8895d}

# Can be native (as in: OS native packaging), docker (as in: docker.com provided
# packages) or auto (as in: pick the best one of both worlds)
PRIMER_STEP_DOCKER_PACKAGING=${PRIMER_STEP_DOCKER_PACKAGING:-auto}

# All regular users matching this regular expression will be made member of the
# docker group. In practice these users will be given root access!
PRIMER_STEP_DOCKER_ACCESS=${PRIMER_STEP_DOCKER_ACCESS:-}

# Where to get the convenience script from. When empty, the default, the script
# of the repository at PRIMER_STEP_DOCKER_INSTALL_COMMIT.
PRIMER_STEP_DOCKER_GET_URL=${PRIMER_STEP_DOCKER_GET_URL:-}

# Version of the Docker compose plugin to download when it cannot be installed
# from packages. Empty, the default, means the latest release.
# Setting a version forces installation from the binary releases.
PRIMER_STEP_DOCKER_COMPOSE_VERSION=${PRIMER_STEP_DOCKER_COMPOSE_VERSION:-}

# SHA256 of the compose plugin binary when downloading from the release
# repository. Setting a sum forces installation from the binary releases.
PRIMER_STEP_DOCKER_COMPOSE_SHA256=${PRIMER_STEP_DOCKER_COMPOSE_SHA256:-}

# Project of the Docker compose plugin at GitHub.
PRIMER_STEP_DOCKER_COMPOSE_PROJECT=${PRIMER_STEP_DOCKER_COMPOSE_PROJECT:-docker/compose}

# Version of the Docker buildx plugin to download when it cannot be installed
# from packages. Empty, the default, means the latest release.
# Setting a version forces installation from the binary releases.
PRIMER_STEP_DOCKER_BUILDX_VERSION=${PRIMER_STEP_DOCKER_BUILDX_VERSION:-}

# SHA256 of the buildx plugin binary when downloading from the release
# repository. Setting a sum forces installation from the binary releases.
PRIMER_STEP_DOCKER_BUILDX_SHA256=${PRIMER_STEP_DOCKER_BUILDX_SHA256:-}

# Project of the Docker buildx plugin at GitHub.
PRIMER_STEP_DOCKER_BUILDX_PROJECT=${PRIMER_STEP_DOCKER_BUILDX_PROJECT:-docker/buildx}

# System-wide directory where to install Docker CLI plugins downloaded from
# their releases.
PRIMER_STEP_DOCKER_PLUGINS_DIR=${PRIMER_STEP_DOCKER_PLUGINS_DIR:-/usr/local/lib/docker/cli-plugins}

primer_step_docker() {
    case "$1" in
        "option")
            shift;
            [ "$#" = "0" ] && echo "--registry --commit --sha256 --access --compose-version --compose-sha256 --buildx-version --buildx-sha256"
            while [ $# -gt 0 ]; do
                case "$1" in
                    --registry)
                        PRIMER_STEP_DOCKER_REGISTRY="$PRIMER_STEP_DOCKER_REGISTRY $2"; shift 2;;
                    --commit)
                        PRIMER_STEP_DOCKER_INSTALL_COMMIT="$2"; shift 2;;
                    --sha256)
                        PRIMER_STEP_DOCKER_INSTALL_SHA256="$2"; shift 2;;
                    --access)
                        PRIMER_STEP_DOCKER_ACCESS="$2"; shift 2;;
                    --compose-version)
                        PRIMER_STEP_DOCKER_COMPOSE_VERSION="$2"; shift 2;;
                    --compose-sha256)
                        PRIMER_STEP_DOCKER_COMPOSE_SHA256="$2"; shift 2;;
                    --buildx-version)
                        PRIMER_STEP_DOCKER_BUILDX_VERSION="$2"; shift 2;;
                    --buildx-sha256)
                        PRIMER_STEP_DOCKER_BUILDX_SHA256="$2"; shift 2;;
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
        "install")
            if ! primer_utils_syscmd_exists dockerd; then
                lsb_dist=$(primer_os_distribution)
                case "$lsb_dist" in
                    alpine)
                        if [ "$PRIMER_STEP_DOCKER_PACKAGING" = "auto" ] \
                                || [ "$PRIMER_STEP_DOCKER_PACKAGING" = "native" ]; then
                            primer_os_packages add docker
                        else
                            yush_error "$PRIMER_STEP_DOCKER_PACKAGING packaging not supported on Alpine"
                        fi
                        ;;
                    clear*linux*)
                        if [ "$PRIMER_STEP_DOCKER_PACKAGING" = "auto" ] \
                                || [ "$PRIMER_STEP_DOCKER_PACKAGING" = "native" ]; then
                            primer_os_packages add containers-basic
                        else
                            yush_error "$PRIMER_STEP_DOCKER_PACKAGING packaging not supported on ClearLinux"
                        fi
                        ;;
                    *buntu|*bian)
                        _primer_step_docker_install_debian;;
                    fedora*)
                        # moby-engine requires iptables, which dnf resolves
                        # to iptables-legacy when none is installed. Prefer
                        # the default of Fedora, iptables-nft: recent kernels
                        # might not have the legacy modules. An existing
                        # iptables is kept as is.
                        if ! primer_utils_syscmd_exists iptables; then
                            primer_os_packages install iptables-nft
                        fi
                        primer_os_packages install "moby-engine";;
                    *)
                        # Prefer the docker installation whenever possible, do
                        # some guesswork otherwise. This is likely to fail...
                        case "$PRIMER_STEP_DOCKER_PACKAGING" in
                            "docker")
                                _primer_step_docker_install_getdocker
                                ;;
                            "native")
                                _primer_step_docker_install_guess
                                ;;
                            "auto")
                                if ! _primer_step_docker_install_getdocker; then
                                    _primer_step_docker_install_guess
                                fi
                               ;;
                        esac
                        ;;
                esac
            fi

            # Start docker and make sure it will always start
            _primer_step_docker_start

            # Perform user operations only if we have a docker client installed.
            # Note that we cannot detect, nor call the docker client with the
            # single string "docker" since it is the name of the function
            # implemented by this module.
            if command -v docker; then
                # The docker group and its members, registry logins, and the
                # credentials of the users given access.
                _primer_step_docker_access
                _primer_step_docker_login

                # Docker compose and buildx, as Docker CLI plugins
                _primer_step_docker_install_plugin compose || return 1
                _primer_step_docker_install_plugin buildx || return 1

                # Bash completion, if necessary
                _docker_version=$(docker --version|grep -E -o '[0-9]+(\.[0-9]+)*'|head -1)
                yush_debug "Installing bash completions for Docker v $_docker_version"
                _completion_dir=$(primer_os_bash_completion_dir)
                if ! [ -f "${_completion_dir}/docker" ]; then
                    primer_net_install_file \
                        "https://raw.githubusercontent.com/docker/cli/v${_docker_version}/contrib/completion/bash/docker" \
                        "${_completion_dir}/docker" ||
                        yush_warn "Could not download bash completion for Docker"
                fi
            else
                yush_warn "No docker client installed!"
            fi

            ;;
        "clean")
            # Remove the plugins, if they had been downloaded by this step.
            for _plugin in compose buildx; do
                _primer_step_docker_plugin_clean "$_plugin"
            done

            # Stop docker and remove from autostart.
            if primer_utils_syscmd_exists dockerd; then
                _primer_step_docker_stop

                lsb_dist=$(primer_os_distribution)
                case "$lsb_dist" in
                    alpine)
                        _primer_step_docker_uninstall_packages docker-cli-compose docker-cli-buildx
                        primer_os_packages del docker;;
                    clear*linux*)
                        primer_os_packages del containers-basic;;
                    *buntu|*bian)
                        _primer_step_docker_uninstall_debian;;
                    fedora*)
                        _primer_step_docker_uninstall_packages docker-compose docker-buildx
                        primer_os_packages del "moby-engine";;
                    *)
                        yush_warn "Cannot remove docker on $lsb_dist"
                        ;;
                esac
            fi
            ;;
    esac
}
