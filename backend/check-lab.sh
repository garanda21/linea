#!/bin/sh
# Use a dedicated project and key. Never stop an existing installation.
set -eu
cd "$(dirname "$0")"
export LINEA_PORT="${LINEA_PORT:-19882}"
export CONFIGURATION="${CONFIGURATION:-debug}"
project="linea-check-$$"
export LINEA_IMAGE="${LINEA_IMAGE:-$project:local}"
compose() {
  docker compose -p "$project" -f compose.yaml -f compose.lab.yaml "$@"
}
cleanup() {
  compose down --volumes --remove-orphans
}
trap cleanup EXIT
trap 'exit 1' INT TERM
wait_for() {
  expected=$1
  attempts=30
  while [ "$attempts" -gt 0 ]; do
    result=$(curl --silent --max-time 5 -w '%{http_code}' "http://127.0.0.1:$LINEA_PORT/readyz" || true)
    if [ "$result" = "$expected" ]; then
      printf '%s\n' "$result"
      return 0
    fi
    attempts=$((attempts - 1))
    sleep 1
  done
  printf 'Unexpected /readyz response: %s\n' "$result" >&2
  return 1
}
compose up --build -d
wait_for '{"asterisk":"connected"}200'
compose stop asterisk
wait_for '{"asterisk":"unavailable"}503'
curl -fsS "http://127.0.0.1:$LINEA_PORT/healthz"
printf '\n'
compose start asterisk
wait_for '{"asterisk":"connected"}200'
