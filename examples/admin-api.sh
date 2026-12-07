#!/usr/bin/env bash
# The same setup through Kong's Admin API, for Kong with a database (the Admin API of DB-less Kong
# is read-only). Edit the values marked EDIT. PDP_PASSWORD comes from the environment.
set -euo pipefail
ADMIN=${ADMIN:-http://localhost:8001}
: "${PDP_PASSWORD:?set PDP_PASSWORD}"

curl -sf -X POST "$ADMIN/services" \
  --data name=records --data url=http://httpbin:8080/anything --data 'tags[]=axiomatics-api'
curl -sf -X POST "$ADMIN/services/records/routes" \
  --data name=record --data 'paths[]=~/records/(?<record_id>[^/]+)$' --data strip_path=false
curl -sf -X POST "$ADMIN/plugins" \
  --data name=axiomatics-authz \
  --data config.service_tag=axiomatics \
  --data config.pdp_url=http://ads:8080 \
  --data config.pdp_auth=basic \
  --data config.pdp_username=kong \
  --data "config.pdp_password=$PDP_PASSWORD" \
  --data 'config.issuer[]=https://login.example.com/' \
  --data 'config.audiences[]=api://records' \
  --data 'config.api_query_parameters[]=id' \
  --data 'config.api_actions.GET=view'
# EDIT above: pdp_url, pdp_username, issuer, audiences. In production keep the password in a Kong
# vault and pass its reference ({vault://...}) instead of the value.
echo
echo "configured: service records, route /records/{record_id}, plugin axiomatics-authz"
