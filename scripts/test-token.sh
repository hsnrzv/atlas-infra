#!/usr/bin/env bash
# Print an access token for the test stage's API, for e2e tests and the authenticated smoke check (backend R-2).
#
#   export ATLAS_E2E_CLIENT_ID=<application (client) ID of atlas-e2e-test>
#   export ATLAS_E2E_CLIENT_SECRET=<its client secret>     # or leave unset to be prompted
#   ATLAS_TOKEN="$(scripts/test-token.sh)"
#   PUBLIC_URL=https://test.myatlas.dev ATLAS_TOKEN="$ATLAS_TOKEN" apps/smoke-test/base/smoke-test.sh
#
# The OAuth 2.0 client credentials flow of the test external tenant ("Atlas Test") with the confidential client
# `atlas-e2e-test` (docs/runbooks/azure-environments.md §2 step 14). The token's subject is that client's service
# principal: every e2e run acts as the same Atlas user, so tests create and delete their own data.
#
# Prints only the token on stdout. Checks that its issuer and audience are the ones the test overlay configures
# (environments/test/kustomization.yaml), so a mismatch fails here and not as a bare 401 later. The secret is
# never passed on a command line and never printed. Requires curl and base64.
set -euo pipefail

# Public identifiers, the same values as in environments/test/kustomization.yaml.
TENANT_ID="${ATLAS_TENANT_ID:-69347185-eb0e-43dd-b420-a7a40d1b090c}"
API_CLIENT_ID="${ATLAS_API_CLIENT_ID:-0dfa6e38-fbe1-4377-a575-e09e83ddb785}"
AUTHORITY="https://${TENANT_ID}.ciamlogin.com/${TENANT_ID}"
EXPECTED_ISSUER="${AUTHORITY}/v2.0"

die() {
  printf 'test-token: %s\n' "$*" >&2
  exit 1
}

command -v curl >/dev/null || die "curl is required"

CLIENT_ID="${ATLAS_E2E_CLIENT_ID:-}"
[[ -n "$CLIENT_ID" ]] || die "set ATLAS_E2E_CLIENT_ID to the client ID of atlas-e2e-test"
CLIENT_SECRET="${ATLAS_E2E_CLIENT_SECRET:-}"
if [[ -z "$CLIENT_SECRET" ]]; then
  [[ -t 0 ]] || die "set ATLAS_E2E_CLIENT_SECRET (no terminal to prompt on)"
  read -r -s -p "client secret of atlas-e2e-test: " CLIENT_SECRET </dev/tty
  printf '\n' >&2
  [[ -n "$CLIENT_SECRET" ]] || die "empty client secret"
fi

# The secret goes to curl on stdin, not as an argument (visible in `ps`).
response="$(
  printf '%s' "$CLIENT_SECRET" | curl --silent --show-error --max-time 20 \
    --data-urlencode "grant_type=client_credentials" \
    --data-urlencode "client_id=${CLIENT_ID}" \
    --data-urlencode "scope=api://${API_CLIENT_ID}/.default" \
    --data-urlencode "client_secret@-" \
    "${AUTHORITY}/oauth2/v2.0/token"
)" || die "token request to ${AUTHORITY} failed"

json_string() { # <name>: the string value of that member (escapes dropped); enough for the flat token and claims
  printf '%s' "$response" | tr -d '\134' | sed -n "s/.*\"$1\":\"\\([^\"]*\\)\".*/\\1/p"
}

token="$(json_string access_token)"
if [[ -z "$token" ]]; then
  error="$(json_string error)"
  description="$(json_string error_description)"
  die "no token: ${error:-unexpected response} ${description%%Trace ID*}"
fi

# Payload = second JWT segment, base64url without padding.
payload="$(printf '%s' "$token" | cut -d. -f2 | tr '_-' '/+')"
case $((${#payload} % 4)) in
  2) payload="${payload}==" ;;
  3) payload="${payload}=" ;;
esac
response="$(printf '%s' "$payload" | base64 -d 2>/dev/null)" || die "token payload is not base64url"

issuer="$(json_string iss)"
audience="$(json_string aud)"
[[ "$issuer" == "$EXPECTED_ISSUER" ]] ||
  die "token issuer '${issuer}' is not '${EXPECTED_ISSUER}': set \"requestedAccessTokenVersion\": 2 in the manifest of atlas-api-test"
[[ "$audience" == "$API_CLIENT_ID" ]] || die "token audience '${audience}' is not '${API_CLIENT_ID}'"

printf '%s\n' "$token"
