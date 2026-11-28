#!/bin/sh
set -eu
umask 077

# Arguments run the upstream CLI directly, including one-shot commands.
if [ "$#" -gt 0 ]; then
    exec xerabora "$@"
fi

validate_port() {
    case "$2" in
        ''|*[!0-9]*) ;;
        *)
            if [ "$2" -ge 1 ] && [ "$2" -le 65535 ]; then
                return
            fi
            ;;
    esac
    printf '%s must be a port from 1 to 65535\n' "$1" >&2
    exit 2
}

validate_port XERABORA_UI_PORT "$XERABORA_UI_PORT"
validate_port XERABORA_UDP_PORT "$XERABORA_UDP_PORT"

set -- --server --no-sound --bind "$XERABORA_BIND" \
    --ui-port "$XERABORA_UI_PORT" --port "$XERABORA_UDP_PORT"

if [ -n "${XERABORA_OBS_DIR:-}" ]; then
    set -- "$@" --obs "$XERABORA_OBS_DIR"
fi
if [ -n "${XERABORA_USER:-}" ]; then
    set -- "$@" --user "$XERABORA_USER"
fi

exec xerabora "$@"
