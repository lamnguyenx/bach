#!/bin/bash
# ==============================================================
#                            SUDO
# ==============================================================
# Opt-in helpers to grant/revoke host sudo for the current user
# via a root container (the Docker daemon runs as root).

# Opt-in: only sourced by __init__.sh when BACH_ENABLE_SUDO=1.
# Linux only: on macOS the Docker VM never exposes the host root,
# so the helpers refuse to run there.

# Locate the compose file shipped next to this module
_sudo_module_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUDO_COMPOSE_FILE="${SUDO_COMPOSE_FILE:-"$_sudo_module_dir/sudo.compose.yml"}"
unset _sudo_module_dir

# -----------------------------------
#            internals
# -----------------------------------

function _sudo_log_info() {
    if command -v log_info >/dev/null 2>&1; then
        log_info "$@"
    else
        echo "[INFO] $*" >&2
    fi
}

function _sudo_log_ok() {
    if command -v log_ok >/dev/null 2>&1; then
        log_ok "$@"
    else
        echo "[OK] $*" >&2
    fi
}

function _sudo_log_error() {
    if command -v log_error >/dev/null 2>&1; then
        log_error "$@"
    else
        echo "[ERROR] $*" >&2
    fi
}

function _sudo_dc() {
    # Prefer the Compose v2 plugin, fall back to legacy docker-compose
    if docker compose version >/dev/null 2>&1; then
        docker compose "$@"
    else
        docker-compose "$@"
    fi
}

function _sudo_require() {
    # Refuse everywhere the root-container trick cannot reach host root
    if [ "$(uname)" != "Linux" ]; then
        _sudo_log_error "sudo_toggle is only available on Linux systems"
        return 1
    fi
    if ! command -v docker >/dev/null 2>&1; then
        _sudo_log_error "docker not found in PATH"
        return 1
    fi
    if [ ! -f "$SUDO_COMPOSE_FILE" ]; then
        _sudo_log_error "missing compose file: $SUDO_COMPOSE_FILE"
        return 1
    fi
    return 0
}

# -----------------------------------
#            operations
# -----------------------------------

function sudo_on() {
    # Grant passwordless sudo to the invoking user via a root container
    _sudo_require || return 1
    _sudo_log_info "Granting passwordless sudo to '$USER'..."
    if _sudo_dc -f "$SUDO_COMPOSE_FILE" run --rm sudo-on; then
        _sudo_log_ok "sudo ENABLED for $USER"
    else
        _sudo_log_error "failed to grant sudo for $USER"
        return 1
    fi
}

function sudo_off() {
    # Revoke sudo for the invoking user (removes the sudoers drop-in)
    _sudo_require || return 1
    _sudo_log_info "Revoking sudo for '$USER'..."
    if _sudo_dc -f "$SUDO_COMPOSE_FILE" run --rm sudo-off; then
        _sudo_log_ok "sudo DISABLED for $USER"
    else
        _sudo_log_error "failed to revoke sudo for $USER"
        return 1
    fi
}

function sudo_status() {
    # Report whether the bach-managed sudoers drop-in is present
    local user="${USER:-"$(id -un)"}"
    if [ -f "/etc/sudoers.d/90-$user" ]; then
        _sudo_log_ok "sudo is ENABLED for $user (/etc/sudoers.d/90-$user)"
    else
        _sudo_log_info "sudo is DISABLED for $user (no /etc/sudoers.d/90-$user)"
    fi
}

function sudo_toggle() {
    # Convenience dispatcher: sudo_toggle {on|off|status}
    case "${1:-}" in
    on)
        shift
        sudo_on "$@"
        ;;
    off)
        shift
        sudo_off "$@"
        ;;
    status)
        shift
        sudo_status "$@"
        ;;
    *)
        cat >&2 <<'EOF'
Usage: sudo_toggle {on|off|status}

  on      grant the current user passwordless sudo
  off     revoke it (removes the sudoers drop-in)
  status  report whether the sudoers drop-in is present

Linux only. Grants NOPASSWD sudo via a root container; intended for
disposable development hosts.
EOF
        return 1
        ;;
    esac
}

# Export public API functions
export -f sudo_on sudo_off sudo_status sudo_toggle

# Export internal helpers (needed by public functions in subshells)
export -f _sudo_dc _sudo_require _sudo_log_info _sudo_log_ok _sudo_log_error
