#!/usr/bin/env sh

# Part of the docker step, loaded with libexec/steps/docker.sh: only functions.
# Debian packages and the Docker apt repository.

# Settings of libexec/steps/docker.sh used here, all required:
#   PRIMER_STEP_DOCKER_APT_GPG
#   PRIMER_STEP_DOCKER_PACKAGING

_primer_step_docker_install_debian() {
    method=${1:-$PRIMER_STEP_DOCKER_PACKAGING}
    case "$method" in
        "docker")
            lsb_dist=$(primer_os_distribution)
            case "$lsb_dist" in
                *buntu|*bian)
                    if [ -n "$PRIMER_STEP_DOCKER_APT_GPG" ]; then
                        # Only set up the repository, and verify its key
                        # before installing anything from it. The packages
                        # are the ones the script would install.
                        _primer_step_docker_install_getdocker --setup-repo
                        if ! _primer_step_docker_install_apt_verify; then
                            _primer_step_docker_apt_unsetup
                            return 1
                        fi
                        primer_os_packages add docker-ce docker-ce-cli containerd.io \
                            docker-ce-rootless-extras docker-compose-plugin docker-buildx-plugin
                    else
                        yush_notice "No key given for the Docker repository, its key is not verified"
                        _primer_step_docker_install_getdocker
                    fi
                    ;;
                *)
                    yush_warn "Cannot verify proper package provider on $lsb_dist"
                    _primer_step_docker_install_getdocker
                    ;;
            esac
            ;;
        "native")
            primer_os_packages add docker.io
            ;;
        "auto")
            lsb_dist=$(primer_os_distribution)
            case "$lsb_dist" in
                *buntu)
                    modern=$(primer_os_version | LC_ALL=c awk '{if ($1 > 19) print $1}')
                    if [ -n "$modern" ]; then
                        _primer_step_docker_install_debian "native"
                    else
                        _primer_step_docker_install_debian "docker"
                    fi
                    ;;
                *bian)
                    modern=$(primer_os_version | LC_ALL=c awk '{if ($1 > 9) print $1}')
                    if [ -n "$modern" ]; then
                        _primer_step_docker_install_debian "native"
                    else
                        _primer_step_docker_install_debian "docker"
                    fi
                    ;;
                *)
                    if ! _primer_step_docker_install_getdocker; then
                        _primer_step_docker_install_guess
                    fi
                    ;;
            esac
            ;;
    esac
}

_primer_step_docker_uninstall_debian() {
    _primer_step_docker_uninstall_packages docker-compose-plugin docker-compose-v2 docker-buildx-plugin docker-buildx
    # Only remove the native docker-compose package when it is the CLI plugin.
    if dpkg -L docker-compose 2>/dev/null | grep -q 'cli-plugins/docker-compose$'; then
        primer_os_packages del docker-compose
    fi
    # Only remove the packages that are installed, apt fails on others.
    _primer_step_docker_uninstall_packages \
        docker-ce-cli docker-ce docker-ce-rootless-extras containerd.io docker.io

    # Remove the key of the Docker repository: in a keyring file with recent
    # versions of the convenience script, through apt-key with older ones (when
    # apt-key and gpg are still around, apt-key is gone since Debian 13).
    for _keyring in /etc/apt/keyrings/docker.asc /etc/apt/keyrings/docker.gpg; do
        if [ -f "$_keyring" ]; then
            yush_info "Removing docker GPG keyring $_keyring"
            $PRIMER_OS_SUDO rm -f "$_keyring"
        fi
    done
    if command -v apt-key >/dev/null 2>&1 && command -v gpg >/dev/null 2>&1; then
        dkey_present=$(apt-key list 2>/dev/null | grep -e "Docker" -e "docker\.com" -B 1 || true)
        if [ -n "$dkey_present" ]; then
            yush_info "Removing docker GPG key"
            dkey=$(echo "$dkey_present" | head -1 | awk '{print $9$10}')
            $PRIMER_OS_SUDO apt-key del "$dkey"
        fi
    fi

    if [ -f "/etc/apt/sources.list.d/docker.list" ]; then
        yush_info "Removing repo list /etc/apt/sources.list.d/docker.list"
        $PRIMER_OS_SUDO rm -f /etc/apt/sources.list.d/docker.list
    fi

    if [ -f /etc/apt/sources.list ] && grep -q docker /etc/apt/sources.list; then
        yush_info "Removing docker from main repo list at /etc/apt/sources.list"
        primer_utils_sysfile_clip /etc/apt/sources.list docker
    fi
}

# Print the file of the key of the Docker repository: the keyring given to
# signed-by in the list of the repository, as installed by current versions of
# the convenience script, or the usual location.
_primer_step_docker_apt_keyring() {
    _keyring=
    if [ -f /etc/apt/sources.list.d/docker.list ]; then
        _keyring=$(sed -nE 's/.*signed-by=([^] ]+).*/\1/p' /etc/apt/sources.list.d/docker.list | head -n 1)
    fi
    for _k in "$_keyring" /etc/apt/keyrings/docker.asc /etc/apt/keyrings/docker.gpg; do
        if [ -n "$_k" ] && [ -f "$_k" ]; then
            printf %s\\n "$_k"
            return
        fi
    done
}

# Print the short key (last 8 hexadecimal digits of the fingerprint) of the
# Docker repository: from its keyring file, or through apt-key with older
# versions of the convenience script (apt-key is gone since Debian 13).
_primer_step_docker_apt_shortkey() {
    _keyring=$(_primer_step_docker_apt_keyring)
    if [ -n "$_keyring" ]; then
        primer_os_dependency gpg gnupg
        gpg --show-keys --with-colons "$_keyring" 2>/dev/null |
            awk -F: '$1 == "fpr" { print substr($10, length($10) - 7); exit }'
    elif command -v apt-key >/dev/null 2>&1; then
        apt-key list 2>/dev/null | grep -e "Docker" -e "docker\.com" -B 1 | head -1 | awk '{print $9$10}'
    fi
}

# Succeed when the key of the Docker repository matches the short key in
# PRIMER_STEP_DOCKER_APT_GPG.
_primer_step_docker_install_apt_verify() {
    yush_info "Verifying Docker GPG short key against: $(yush_green "$PRIMER_STEP_DOCKER_APT_GPG")"
    dkey=$(_primer_step_docker_apt_shortkey)
    if [ "$(printf %s "$dkey" | tr '[:lower:]' '[:upper:]')" != "$(printf %s "$PRIMER_STEP_DOCKER_APT_GPG" | tr '[:lower:]' '[:upper:]')" ]; then
        yush_error "Wrong key for the Docker repository: ${dkey:-none}, not $PRIMER_STEP_DOCKER_APT_GPG. Nothing installed from it."
        return 1
    fi
}

# Remove the Docker repository and its key, as just set up by the convenience
# script.
_primer_step_docker_apt_unsetup() {
    _keyring=$(_primer_step_docker_apt_keyring)
    $PRIMER_OS_SUDO rm -f /etc/apt/sources.list.d/docker.list
    if [ -n "$_keyring" ]; then
        $PRIMER_OS_SUDO rm -f "$_keyring"
    fi
}
