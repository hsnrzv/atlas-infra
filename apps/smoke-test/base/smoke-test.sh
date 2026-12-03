#!/bin/sh
# Post-sync smoke test of an Atlas stage (INF-4.3, PLAN-INFRASTRUCTURE-CICD § Testing). Runs as the Argo CD PostSync
# hook Job `atlas-smoke-test` (job.yaml next to this file) and, unchanged, from an allow-listed workstation:
#
#   PUBLIC_URL=https://test.myatlas.dev apps/smoke-test/base/smoke-test.sh
#   PUBLIC_URL=https://test.myatlas.dev ATLAS_TOKEN="$(scripts/test-token.sh)" apps/smoke-test/base/smoke-test.sh
#
# Environment:
#   PUBLIC_URL          public base URL of the stage, https (required)
#   INGRESS_CONNECT_TO  <host>:<port> of the ingress controller to connect to instead of the public address. The
#                       public host name is still used for SNI, the certificate check and Ingress routing. In the
#                       cluster this is the Traefik Service: the test NSG admits only allow-listed IPs, so the
#                       node's own public address is not reachable from a pod.
#   FRONTEND_URL        frontend Service, e.g. http://atlas-frontend:8080 (unset or empty: check skipped)
#   BACKEND_URL         backend Service, e.g. http://atlas-backend:8080 (unset or empty: check skipped)
#   ATLAS_TOKEN         optional access token of the stage's issuer; adds an authenticated API check
#   ATTEMPTS            attempts per check (default 10); DELAY_SECONDS between attempts (default 3)
#
# Exit status: 0 when every check passed, 1 otherwise. Prints one line per check; never prints the token.
set -eu

PUBLIC_URL="${PUBLIC_URL:?PUBLIC_URL is required, e.g. https://test.myatlas.dev}"
PUBLIC_URL="${PUBLIC_URL%/}"
INGRESS_CONNECT_TO="${INGRESS_CONNECT_TO:-}"
FRONTEND_URL="${FRONTEND_URL:-}"
BACKEND_URL="${BACKEND_URL:-}"
ATLAS_TOKEN="${ATLAS_TOKEN:-}"
ATTEMPTS="${ATTEMPTS:-10}"
DELAY_SECONDS="${DELAY_SECONDS:-3}"
TIMEOUT_SECONDS=10

# A well-formed RS256 JWT with an unknown key ID and a dummy signature; not a credential. The backend resolves its
# issuer (OIDC discovery) on the first token and then looks the key ID up in the issuer's JWKS: `401` proves both are
# reachable from the backend pod (egress NetworkPolicy, DNS, TLS); `500` means they are not (backend README).
FORGED_JWT="eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCIsImtpZCI6ImF0bGFzLXNtb2tlLXRlc3QifQ.eyJzdWIiOiJhdGxhcy1zbW9rZS10ZXN0In0.c21va2U"

case "$PUBLIC_URL" in
  https://*) ;;
  *)
    echo "PUBLIC_URL must start with https://" >&2
    exit 2
    ;;
esac
public_host="${PUBLIC_URL#https://}"
public_host="${public_host%%/*}"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

failures=0
reason=""
status=""

log() { printf '%s\n' "$*"; }

# request <url> [curl options...]: sets $status; body and headers land in $work.
request() {
  url="$1"
  shift
  : >"$work/body"
  : >"$work/headers"
  : >"$work/error"
  status="$(curl --silent --show-error --max-time "$TIMEOUT_SECONDS" --proto '=http,https' \
    --output "$work/body" --dump-header "$work/headers" --write-out '%{http_code}' \
    "$@" "$url" 2>"$work/error")" || true
  [ -n "$status" ] || status="000"
}

# Requests through the Ingress, with the certificate checked against the public host name.
request_public() {
  if [ -n "$INGRESS_CONNECT_TO" ]; then
    request "$@" --connect-to "${public_host}:443:${INGRESS_CONNECT_TO}"
  else
    request "$@"
  fi
}

# expect <status> <body ERE or -> <content-type ERE or ->
expect() {
  if [ "$status" != "$1" ]; then
    reason="HTTP $status, expected $1"
    if [ "$status" = "000" ]; then
      reason="$reason: $(head -c 300 "$work/error" | tr '\n' ' ')"
    fi
    return 1
  fi
  if [ "$2" != "-" ] && ! grep -Eq "$2" "$work/body"; then
    reason="body does not match /$2/: $(head -c 200 "$work/body" | tr '\n' ' ')"
    return 1
  fi
  if [ "$3" != "-" ] && ! grep -Eiq "^content-type:[[:space:]]*$3" "$work/headers"; then
    reason="content type is not $3"
    return 1
  fi
}

expect_header() {
  if ! grep -Eiq "^$1:" "$work/headers"; then
    reason="response has no $1 header"
    return 1
  fi
}

# run <description> <check function>: retries, because Endpoints and the Ingress can lag a rollout by seconds.
run() {
  name="$1"
  check="$2"
  attempt=1
  while :; do
    reason=""
    if "$check"; then
      log "ok    $name"
      return 0
    fi
    if [ "$attempt" -ge "$ATTEMPTS" ]; then
      log "FAIL  $name ($reason; $attempt attempts)"
      failures=$((failures + 1))
      return 0
    fi
    attempt=$((attempt + 1))
    sleep "$DELAY_SECONDS"
  done
}

frontend_health() {
  request "$FRONTEND_URL/healthz"
  expect 200 - -
}

backend_readiness() {
  request "$BACKEND_URL/actuator/health/readiness"
  expect 200 '"status"[[:space:]]*:[[:space:]]*"UP"' -
}

public_app() {
  request_public "$PUBLIC_URL/"
  expect 200 '<html' 'text/html' && expect_header content-security-policy
}

api_requires_token() {
  request_public "$PUBLIC_URL/api/v1/profile"
  expect 401 '"code"[[:space:]]*:[[:space:]]*"UNAUTHENTICATED"' 'application/problem\+json'
}

api_rejects_forged_token() {
  request_public "$PUBLIC_URL/api/v1/profile" --header "Authorization: Bearer $FORGED_JWT"
  expect 401 '"code"[[:space:]]*:[[:space:]]*"UNAUTHENTICATED"' 'application/problem\+json'
}

api_accepts_token() {
  request_public "$PUBLIC_URL/api/v1/profile" --header "Authorization: Bearer $ATLAS_TOKEN"
  expect 200 - 'application/json'
}

log "smoke test of $PUBLIC_URL${INGRESS_CONNECT_TO:+ via $INGRESS_CONNECT_TO}"
if [ -n "$FRONTEND_URL" ]; then
  run "frontend Service: GET /healthz is 200" frontend_health
fi
if [ -n "$BACKEND_URL" ]; then
  run "backend Service: readiness is UP" backend_readiness
fi
run "Ingress + TLS: GET / serves the app with its CSP" public_app
run "Ingress -> backend: GET /api/v1/profile without a token is 401 problem JSON" api_requires_token
run "backend -> issuer: a forged token is 401, not 500 (discovery and JWKS reachable)" api_rejects_forged_token
if [ -n "$ATLAS_TOKEN" ]; then
  run "backend accepts a token of the stage's issuer: GET /api/v1/profile is 200" api_accepts_token
fi

if [ "$failures" -gt 0 ]; then
  log "$failures check(s) failed"
  exit 1
fi
log "all checks passed"
