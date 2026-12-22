#!/bin/sh
# The server reads the key shared with Asterisk from a file: write it from the environment.
set -eu
if [ -n "${LINEA_PUSH_KEY:-}" ]; then
  umask 077
  printf '%s' "$LINEA_PUSH_KEY" > /tmp/linea-key
  export LINEA_KEY_FILE=/tmp/linea-key
  unset LINEA_PUSH_KEY
fi
exec /app/LineaServer "$@"
