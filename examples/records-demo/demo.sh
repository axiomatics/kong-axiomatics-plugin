#!/usr/bin/env bash
# Every demo user asks for some records through Kong; prints who may read what.
# Policy: managers read all records; employees their department's and their own.
set -euo pipefail
cd "$(dirname "$0")"
KONG=${KONG:-http://localhost:8000}
for _ in $(seq 1 30); do [ -s tokens/alice.jwt ] && break; sleep 1; done

call() {  # user record -> status
  curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $(cat "tokens/$1.jwt")" "$KONG/protected/record?id=$2"
}
printf '%-8s %-12s %-11s' user role department
for r in 123 124 131 132; do printf ' %s' "$r"; done; echo
for u in alice bob carol dan elena; do
  p=$(cut -d. -f2 "tokens/$u.jwt" | tr '_-' '/+'); while [ $(( ${#p} % 4 )) -ne 0 ]; do p="$p="; done
  claims=$(echo "$p" | base64 -d 2>/dev/null || true)
  role=$(echo "$claims" | sed -n 's/.*"role": *"\([^"]*\)".*/\1/p')
  dept=$(echo "$claims" | sed -n 's/.*"department": *"\([^"]*\)".*/\1/p')
  printf '%-8s %-12s %-11s' "$u" "$role" "$dept"
  for r in 123 124 131 132; do
    case $(call "$u" "$r") in 200) printf '  ok' ;; 403) printf '  --' ;; *) printf '  ??' ;; esac
  done
  echo
done
echo "(records: 123 Sales/Alice, 124 Engineering/Bob, 131 Finance/Dan, 132 Finance/Elena; ok = 200, -- = 403)"
echo "no token: $(curl -s -o /dev/null -w '%{http_code}' "$KONG/protected/record?id=123")  unprotected route: $(curl -s -o /dev/null -w '%{http_code}' "$KONG/unprotected/record?id=123")"
