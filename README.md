# kong-plugin-axiomatics-authz

[![ci](https://github.com/axiomatics/kong-axiomatics-plugin/actions/workflows/ci.yml/badge.svg)](https://github.com/axiomatics/kong-axiomatics-plugin/actions/workflows/ci.yml)
[![license](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
[![release](https://img.shields.io/github/v/release/axiomatics/kong-axiomatics-plugin)](https://github.com/axiomatics/kong-axiomatics-plugin/releases)

Axiomatics authorization for Kong Gateway, for AI traffic and plain REST APIs. Before every MCP tool
call, A2A call, model call and API call, the plugin asks [Axiomatics ADS](https://www.axiomatics.com/)
whether it may proceed; it removes the tools a caller may not see from MCP `tools/list` and from the
tools offered to a model, and hands retrieval (RAG) tools the caller's document filter.

Version 2 replaces `kong-axiomatics-plugin` 0.1 (plain API calls only), and covers everything it
did: [MIGRATION.md](MIGRATION.md).

```mermaid
sequenceDiagram
    participant C as Caller (app or agent)
    participant K as Kong + axiomatics-authz
    participant ADS as Axiomatics ADS (PDP)
    participant U as Upstream (API, MCP server, agent, model)
    C->>K: request + Bearer token
    K->>K: verify the token (issuer, audience, JWKS)
    K->>ADS: XACML JSON: who (user, agent, scopes), what (action), on what (API call, tool, agent, model)
    ADS-->>K: Permit / Deny
    alt Permit
        K->>U: forwarded (tools/list: only the permitted tools)
        U-->>C: answer
    else anything else
        K-->>C: deny (403, or the protocol's own deny form)
    end
```

## Try it

```bash
docker build -t kong-axiomatics .                       # Kong 3.9.4 with the plugin enabled
cd examples && cp example.env .env                       # then set your ADS and identity provider in kong.yml and .env
docker compose up --build                                # Kong on localhost:8000, a test API behind /records
./smoke-test.sh                                          # the plugin runs; calls without a valid token get 401
```

ADS isn't part of the quickstart (it needs an Axiomatics licence): point `pdp_url` at yours.
`examples/admin-api.sh` does the same setup through Kong's Admin API, for Kong with a database.

**With ADS included:** [examples/records-demo/](examples/records-demo/) is a complete demo with your
ADS jar and licence: five users, a records API, and a policy that reads the user's role from the
token and the record's owner from the API (what the earlier Kong demo showed).

- **Kong:** 3.4 and later, open source and Enterprise (two files, public PDK only). Tested end to
  end on open-source 3.4.2 and 3.9.4 and Kong Enterprise 3.7.1.4; Konnect not yet tested.
- **Needs:** an ADS (XACML JSON `/authorize`, and `/authorization/constraints` for RAG) and callers
  with a JWT (RS256) from an issuer with a JWKS.
- **Settings, defaults and assumptions:** [connector-settings.md](docs/spec/connector-settings.md),
  the same for every Axiomatics gateway plugin. What ADS receives:
  [attribute-model.md](docs/spec/attribute-model.md).

## Install

```bash
luarocks install kong-plugin-axiomatics-authz        # or copy kong/plugins/axiomatics-authz/ to Kong's Lua path
export KONG_PLUGINS=bundled,axiomatics-authz          # then restart Kong
```

## Configure

Configure it once, globally, and let services opt in by tag (declarative config):

```yaml
services:
  - name: bank-mcp                     # an MCP server
    url: http://mcp-server:8000/mcp
    tags: [axiomatics-mcp]
    routes: [{ name: bank-mcp, paths: [/mcp] }]
  - name: billing-agent                # an A2A agent: the service's name is the agent_name
    url: http://billing:8001
    tags: [axiomatics-a2a]
    routes: [{ name: billing, paths: [/billing] }]
  - name: orders                       # a plain REST API: one api_invocation decision per request
    url: http://orders:8080
    tags: [axiomatics-api]
    routes:                            # a regex path with named groups is a route template:
      - { name: order, paths: ["~/orders/(?<id>[^/]+)$"], strip_path: false }   # route /orders/{id}, path_id
  - name: status-page                  # untagged: not touched by the plugin
    url: http://status:8080

plugins:
  - name: axiomatics-authz
    config:
      service_tag: axiomatics
      pdp_url: https://ads.internal:8080
      pdp_auth: basic
      pdp_username: kong
      pdp_password: "{vault://env/ads-password}"
      issuer: [https://login.example.com/]
      audiences: [api://bank]
      retrieval_tools: [search_docs]        # tools that get the document filter (RAG)
      integer_arguments: [long_task.seconds] # other numbers are sent as double
      api_query_parameters: [region]         # API calls: sent as query_region
      api_body_fields: [order.total]         # API calls: sent as body_order_total
      api_actions: { GET: view }             # API calls: method sent as "view" for GET
```

`axiomatics-llm` tags an OpenAI-compatible model API, `axiomatics-api` a plain REST API; plain
`axiomatics` lets the plugin recognise each request's kind (MCP, A2A or model call; add `api` to
`modes` for everything else). What an API call sends to ADS: `method`, `api_name` (the service's
name), `route`, `path` and only the path, query, header and body values you list
([attribute model section 9](docs/spec/attribute-model.md#9-plain-api-calls-v12)); credentials
never. A plugin instance on one service replaces the global one entirely (Kong doesn't
merge them): use it only for exceptions. Entra ID tokens: `identity_preset: entra`.
`token_attribute: user.jwt` also sends the verified token itself, for ADS domains that read claims
with ADS's JWT parser connector (off by default; the token is redacted in the decision log).

## What callers see

| Call | Allowed | Denied |
|---|---|---|
| MCP `tools/call` | proxied (RAG tools: with the document filter in `params._meta`) | HTTP 200, a tool result with `isError: true` and `_meta["axiomatics.com/decision"]` |
| MCP `tools/list` | the permitted tools | (the tool is missing) |
| A2A | proxied | HTTP 200, JSON-RPC error -32001 |
| Model API | proxied, without the tools the caller may not offer the model | HTTP 403, OpenAI error format |
| Plain API call (`api` mode) | proxied | HTTP 403, `{"error": "forbidden", "decision": "Deny"}` (or `NotApplicable`, `Indeterminate`) |
| No or invalid token | | HTTP 401 |

Anything but Permit is a deny, including a Permit with obligations, an unreachable ADS and a
timeout.

## Logs

Each request's log entry gets an `axiomatics` field (`decision_log`: `decisions` by default, `full`
for the exact ADS requests and answers, `off`), shipped by Kong's log plugins (`http-log`,
`file-log`, ...). No extra response headers.

## Security considerations

- **Fail closed:** anything but Permit is a deny, including NotApplicable, an unreachable or slow
  ADS (`timeout_ms`, 5 s) and a Permit with obligations (the plugin carries out none).
- **Tokens are verified here** (RS256 against the issuer's JWKS, issuer, audience, expiry); set
  `allowed_clients` to accept known agents only. Other algorithms and token introspection are not
  supported.
- **ADS connection:** TLS is verified against Kong's trusted certificates
  (`lua_ssl_trusted_certificate`); use `https` for `pdp_url`, keep `pdp_password` and other secrets
  in a Kong vault (`{vault://...}`), and prefer `client_credentials` or client certificates over a
  shared password where ADS supports them.
- **What leaves Kong:** only what the attribute model and your settings list (no request bodies,
  headers or query strings unless listed; `Authorization`, `Proxy-Authorization` and `Cookie`
  never). `decision_log: full` writes ADS requests, which contain user ids, to Kong's logs: use it
  for debugging, not by default. `token_attribute` sends the caller's token to ADS: set it only
  when the ADS domain parses the token, and reach ADS over TLS.
- **Request bodies** must fit in memory to be read (`KONG_NGINX_HTTP_CLIENT_BODY_BUFFER_SIZE`, 1m
  in the Docker image). A larger body can't be read: an MCP, A2A or model request is then refused
  (400), an API call is decided without its body fields.
- The assumptions every Axiomatics connector makes are in
  [connector-settings.md](docs/spec/connector-settings.md#assumptions). Report vulnerabilities as
  [SECURITY.md](SECURITY.md) describes.

## Development

Unit tests: `./test.sh` (resty inside the Kong image; Docker only). Lint: `luacheck kong spec`.
How to contribute: [CONTRIBUTING.md](CONTRIBUTING.md) and [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
End-to-end scenarios and conformance against the shared spec run in Axiomatics' connectors
repository on a local Kong, ADS and test servers (55/55 and 40 pass, 0 fail, 8 not applicable at
2.0.0).

## Credits and license

Apache License 2.0 ([LICENSE](LICENSE)). Version 0.1 of this repository was written by Ioannis
Iordanidis, with later work by Jonas Iggbom.
More about Axiomatics: [axiomatics.com](https://www.axiomatics.com/).
