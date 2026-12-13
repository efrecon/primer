#!/usr/bin/env sh

# Part of the docker step, loaded with libexec/steps/docker.sh: only functions.
# The Docker service: starting and stopping it, at once and at boot.

# Uses no settings of libexec/steps/docker.sh.

# Start the Docker daemon, when installed and not running, and enable it at
# boot.
_primer_step_docker_start() {
    if primer_utils_syscmd_exists dockerd; then
        if ! docker info 2>/dev/null; then
            yush_info "Starting Docker daemon"
            primer_os_service start docker
        fi
        yush_info "Enabling docker daemon at start"
        primer_os_service enable docker
    fi
}

# Stop the Docker daemon, when running, and disable it at boot.
_primer_step_docker_stop() {
    if docker info >/dev/null 2>&1; then
        yush_info "Stopping Docker daemon"
        primer_os_service stop docker
    fi
    yush_info "Disabling docker daemon at start"
    primer_os_service disable docker
}
