#!/usr/bin/env bash
set -euo pipefail

NAMESPACE="${1:?usage: smoke-test.sh <namespace>}"
API_PORT=18080
WEB_PORT=18081

kubectl -n "$NAMESPACE" port-forward svc/elvi-api "$API_PORT:80" > /dev/null 2>&1 &
API_PF=$!
kubectl -n "$NAMESPACE" port-forward svc/elvi-web "$WEB_PORT:80" > /dev/null 2>&1 &
WEB_PF=$!
trap 'kill $API_PF $WEB_PF 2>/dev/null || true' EXIT

for _ in $(seq 1 30); do
  curl -fs "http://127.0.0.1:$API_PORT/healthz" > /dev/null 2>&1 && curl -fs "http://127.0.0.1:$WEB_PORT/healthz" > /dev/null 2>&1 && break
  sleep 1
done

failures=0
check() {
  local name="$1" expected="$2" actual="$3"
  if [[ "$actual" == "$expected" ]]; then echo "  ok   $name"; else echo "  FAIL $name (expected $expected, got $actual)"; failures=$((failures + 1)); fi
}
status() { curl -s -o /dev/null -w '%{http_code}' "$@"; }

check "API process is up (/healthz)"              200 "$(status "http://127.0.0.1:$API_PORT/healthz")"
check "API is connected to MongoDB (/readyz)"     200 "$(status "http://127.0.0.1:$API_PORT/readyz")"
check "Unauthenticated request is rejected"       401 "$(status "http://127.0.0.1:$API_PORT/api/auth/me")"
check "POST without the CSRF header is blocked"   403 "$(status -X POST "http://127.0.0.1:$API_PORT/api/auth/logout")"
check "Web app is served"                         200 "$(status "http://127.0.0.1:$WEB_PORT/")"
check "Client-side routes fall back to the app"  200 "$(status "http://127.0.0.1:$WEB_PORT/rentals")"

headers="$(curl -sI "http://127.0.0.1:$WEB_PORT/")"
check "Web sends a Content-Security-Policy" yes "$(grep -qi '^content-security-policy:' <<<"$headers" && echo yes || echo no)"
check "Web hides the nginx version"         yes "$(grep -qi '^server: nginx$' <<<"$headers" && echo yes || echo no)"

if (( failures > 0 )); then
  echo "Smoke test failed: $failures check(s)" >&2
  exit 1
fi
echo "Smoke test passed"
