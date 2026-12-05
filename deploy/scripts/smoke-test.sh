#!/usr/bin/env bash
set -euo pipefail

NAMESPACE="${1:?usage: smoke-test.sh <namespace>}"
API_PORT=18080
WEB_PORT=18081

ready_pod() {
  local component="$1" pod=""
  for _ in $(seq 1 30); do
    # shellcheck disable=SC2016
    pod="$(kubectl -n "$NAMESPACE" get pods -l "app.kubernetes.io/component=$component" -o go-template='{{range .items}}{{$p := .}}{{if not .metadata.deletionTimestamp}}{{range .status.conditions}}{{if and (eq .type "Ready") (eq .status "True")}}{{$p.metadata.name}}{{"\n"}}{{end}}{{end}}{{end}}{{end}}' | head -n 1)"
    [[ -n "$pod" ]] && { echo "$pod"; return 0; }
    sleep 2
  done
  echo "no ready $component pod in $NAMESPACE" >&2
  return 1
}

API_POD="$(ready_pod api)"
WEB_POD="$(ready_pod web)"
echo "Testing pods $API_POD and $WEB_POD"

kubectl -n "$NAMESPACE" port-forward "pod/$API_POD" "$API_PORT:8080" > /dev/null 2>&1 &
API_PF=$!
kubectl -n "$NAMESPACE" port-forward "pod/$WEB_POD" "$WEB_PORT:8080" > /dev/null 2>&1 &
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
status() { curl -s --max-time 10 -o /dev/null -w '%{http_code}' "$@"; }

check "API process is up (/healthz)"              200 "$(status "http://127.0.0.1:$API_PORT/healthz")"
check "API is connected to MongoDB (/readyz)"     200 "$(status "http://127.0.0.1:$API_PORT/readyz")"
check "Unauthenticated request is rejected"       401 "$(status "http://127.0.0.1:$API_PORT/api/auth/me")"
check "POST without the CSRF header is blocked"   403 "$(status -X POST "http://127.0.0.1:$API_PORT/api/auth/logout")"
check "Web app is served"                         200 "$(status "http://127.0.0.1:$WEB_PORT/")"
check "Client-side routes fall back to the app"  200 "$(status "http://127.0.0.1:$WEB_PORT/rentals")"

headers="$(curl -sI --max-time 10 "http://127.0.0.1:$WEB_PORT/" | tr -d '\r')"
check "Web sends a Content-Security-Policy" yes "$(grep -qi '^content-security-policy:' <<<"$headers" && echo yes || echo no)"
check "Web hides the nginx version"         yes "$(grep -qi '^server: nginx$' <<<"$headers" && echo yes || echo no)"

if (( failures > 0 )); then
  echo "Smoke test failed: $failures check(s)" >&2
  echo "--- pods" >&2
  kubectl -n "$NAMESPACE" get pods -o wide >&2 || true
  echo "--- recent events" >&2
  kubectl -n "$NAMESPACE" get events --sort-by=.lastTimestamp 2>/dev/null | tail -n 15 >&2 || true
  echo "--- api logs" >&2
  kubectl -n "$NAMESPACE" logs "pod/$API_POD" --tail=20 2>&1 | sed -E 's#mongodb(\+srv)?://[^"[:space:]]*#mongodb://***#g' >&2 || true
  exit 1
fi
echo "Smoke test passed"
