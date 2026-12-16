#!/usr/bin/env bash
# Checks a running quickstart (compose.yaml): Kong loaded the plugin with kong.yml's settings, and
# refuses calls without a valid token before anything reaches the API or ADS. Needs no ADS.
set -euo pipefail
KONG=${KONG:-http://localhost:8000}
ADMIN=${ADMIN:-http://localhost:8001}
fail() { echo "FAIL: $*" >&2; exit 1; }

for _ in $(seq 1 60); do curl -sf -o /dev/null "$ADMIN/status" && break; sleep 2; done
curl -sf "$ADMIN/plugins/enabled" | grep -q '"axiomatics-authz"' || fail "plugin not enabled"
curl -sf "$ADMIN/plugins" | grep -q '"name":"axiomatics-authz"' || fail "plugin not configured"
echo "ok: plugin enabled and configured"

status=$(curl -s -o /dev/null -w '%{http_code}' "$KONG/records/42")
[ "$status" = 401 ] || fail "no token: expected 401, got $status"
echo "ok: no token -> 401"
status=$(curl -s -o /dev/null -w '%{http_code}' -H 'Authorization: Bearer not.a.jwt' "$KONG/records/42")
[ "$status" = 401 ] || fail "bad token: expected 401, got $status"
echo "ok: invalid token -> 401"
echo "smoke test passed"
