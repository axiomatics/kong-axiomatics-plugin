# Changelog: kong-plugin-axiomatics-authz

## 2.0.0 (unreleased)

A new plugin, `axiomatics-authz`, replacing `kong-axiomatics-plugin` 0.1: see
[MIGRATION.md](MIGRATION.md). Kong 3.4+, open source and Enterprise (tested on 3.4.2, 3.9.4 and
Enterprise 3.7.1.4; Konnect not yet tested).

- **Traffic:** plain REST APIs (`api` mode: an `api_invocation` decision on method, API name, route,
  path and the listed path, query, header and body values), MCP (`tools/call` decided, `tools/list`
  filtered, retrieval tools given the caller's document filter), A2A calls, and OpenAI-compatible
  model calls (the model, and the tools offered to it). One service can carry several kinds; each
  request is recognised by its body, among the service's `modes`.
- **Configure once:** one global plugin instance; services opt in by tag (`axiomatics`, or
  `axiomatics-mcp` / `-a2a` / `-llm` / `-api`, which also set the modes).
- **Identity:** the caller's JWT is verified (RS256, issuer and audiences required, keys from the
  issuer's JWKS, `leeway_seconds`, optional `require_typ` and `allowed_clients`); claim presets
  `generic` and `entra`, `extra_claims`; the token is read from `token_header`; `token_attribute`
  sends the verified token to ADS too, for domains that parse it (redacted in the decision log).
- **ADS:** `pdp_url` with `pdp_auth` `basic`, `header`, `client_credentials` or `none`, optional
  client certificate; `timeout_ms`; optional decision cache, never kept past the token's expiry.
- **Decisions:** only Permit allows; NotApplicable, Indeterminate, a Permit with obligations, a
  timeout or an unreachable ADS deny. ADS's and older PDPs' answer formats are both read.
- **Names:** every attribute and action name sent to ADS can be changed (`attribute_names`,
  `action_names`), so existing policies keep working; numbers are sent as double unless declared
  integer.
- **Logs:** decisions in Kong's log entry (`axiomatics` field, `decision_log`), shipped by Kong's
  log plugins; no extra response headers.
- **Packaging:** LuaRocks package, Docker image (`Dockerfile`), quickstart (`examples/`), a complete
  demo with ADS (`examples/records-demo/`), CI.

## kong-axiomatics-plugin 0.1 (2019)

The earlier plugin in this repository: plain API calls, an XACML request with the method (`view` for
GET), the path, the query parameter `id` and the token's claims; the token decoded, not verified.
