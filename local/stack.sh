#!/usr/bin/env bash
# Local stage only: runs the IKIGAI ATLAS full stack in Docker (local/compose.yaml) and imports the demo data.
#
#   local/stack.sh up       build and start, wait until healthy, import the demo data, print the result
#   local/stack.sh status   health of every service and the local user's goals
#   local/stack.sh logs     follow the backend logs
#   local/stack.sh down     stop; keeps the database (and the demo data)
#   local/stack.sh reset    stop and DELETE the local database; the next `up` imports the demo data again
#
# The demo data is one sample goal. The backend creates it itself, through its normal use cases, when the first API
# request registers the local development user. That only happens with the Spring profile `local`
# (ATLAS_DEMO_DATA_ENABLED, on by default there); the backend refuses to start with demo data in `test` or `prod`,
# so this script and the demo data never touch a deployed stage. ATLAS_DEMO_DATA_ENABLED=false gives an empty account.
#
# Environment: local/.env (see local/.env.example) or the shell; ATLAS_EDGE_PORT (default 8000),
# ATLAS_STACK_TIMEOUT (seconds to wait for health, default 300). Requires docker (Compose v2) and curl.
set -euo pipefail

LOCAL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE_FILE="$LOCAL_DIR/compose.yaml"
EDGE_URL="http://127.0.0.1:${ATLAS_EDGE_PORT:-8000}"
TIMEOUT="${ATLAS_STACK_TIMEOUT:-300}"

compose() { docker compose -f "$COMPOSE_FILE" "$@"; }

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

usage() {
  sed -n '2,8p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
  exit "${1:-0}"
}

# The stack is the local stage. Refuse anything that would run the backend with another profile.
check_local_stage() {
  local profile
  profile="$(compose config --format json | sed -nE 's/.*"SPRING_PROFILES_ACTIVE": *"([^"]*)".*/\1/p' | head -n 1)"
  [[ "$profile" == "local" ]] || die "the backend must run with SPRING_PROFILES_ACTIVE=local here (found '${profile:-none}')"
}

wait_healthy() {
  local deadline=$((SECONDS + TIMEOUT))
  printf 'Waiting for the stack to become healthy (up to %ss)' "$TIMEOUT"
  until curl -fsS -o /dev/null "$EDGE_URL/actuator/health/readiness" 2>/dev/null \
    && curl -fsS -o /dev/null "$EDGE_URL/" 2>/dev/null; do
    if ((SECONDS >= deadline)); then
      printf '\n'
      compose ps >&2
      die "the stack is not healthy after ${TIMEOUT}s; see 'local/stack.sh logs'"
    fi
    printf '.'
    sleep 3
  done
  printf ' ok\n'
}

# The first request registers the local development user; with demo data on, the backend seeds its sample goal
# right after that registration commits.
show_goals() {
  local body titles
  body="$(curl -fsS -H 'Accept: application/json' "$EDGE_URL/api/v1/goals")" \
    || die "GET /api/v1/goals failed; see 'local/stack.sh logs'"
  titles="$(printf '%s' "$body" | grep -oE '"title":"[^"]*"' | sed -E 's/"title":"(.*)"/  - \1/' || true)"
  if [[ -n "$titles" ]]; then
    printf 'Goals of the local user:\n%s\n' "$titles"
  else
    printf 'The local user has no goals (demo data off, or the user existed before; reset with: local/stack.sh reset).\n'
  fi
}

cmd="${1:-}"
case "$cmd" in
  up)
    check_local_stage
    compose up --build -d
    wait_healthy
    show_goals
    printf 'Open %s\n' "$EDGE_URL"
    ;;
  status)
    compose ps
    show_goals
    ;;
  logs) compose logs -f backend ;;
  down) compose down ;;
  reset) compose down -v ;;
  -h | --help | help) usage 0 ;;
  *) usage 1 ;;
esac
