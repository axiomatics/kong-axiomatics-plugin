# Gateway connector settings

The settings every gateway plugin (Kong, Gravitee, Azure APIM, AWS AgentCore, GCP Agent Gateway)
offers, with the same names and defaults, and the assumptions the plugins make. 2026-10-29: Kong and
Gravitee follow it (46/46 end to end, conformance 29/0/8 each); Azure APIM as named values (see its
package README; no `client_credentials` or client certificates there yet). 2026-11-06: the AWS
AgentCore interceptor and the GCP Agent Gateway bridge, written in Python, follow it through a shared
core (gateways/_python) on the SDK (conformance 30/0/7 each, in-process),
as `AXIO_*` environment variables.

Goals: nothing about a customer's setup is hard-coded (attribute names, tool names, claims), the
defaults match [attribute-model.md](attribute-model.md) so a policy written for the spec works
without configuration, and the plugins stay small enough to review by hand. What a plugin doesn't
handle is listed under [Assumptions](#assumptions) instead of coded around.

Names below are Kong's (`snake_case`); Gravitee uses the same names in `camelCase`. Where the
Axiomatics AI SDK has the same setting, the name and default follow it (see
[Aligned with the SDK](#aligned-with-the-sdk)). The connection settings are named `pdp_*`, as in
the earlier `kong-axiomatics-plugin`: ADS is the PDP.

## Settings

### ADS

| Setting | Default | Meaning |
|---|---|---|
| `pdp_url` | required | ADS base URL; the plugin calls `/authorize` and `/authorization/constraints` |
| `pdp_auth` | `basic` | how the plugin authenticates to ADS: `none`, `basic`, `header`, `client_credentials` |
| `pdp_username`, `pdp_password` | none | `basic` |
| `pdp_header_name`, `pdp_header_value` | none | `header`: one static header, e.g. an API key or a long-lived bearer token |
| `pdp_token_url`, `pdp_client_id`, `pdp_client_secret`, `pdp_scope` | none | `client_credentials`: an OAuth 2.0 token for ADS, fetched and cached until shortly before it expires |
| `pdp_client_cert`, `pdp_client_key` | none | optional client certificate (mTLS), with any `pdp_auth` |
| `timeout_ms` | 5000 | per ADS call. A timeout is a deny |
| `decision_cache_seconds` | 0 (off) | keep a decision this long for an identical request (same subject, action, resource, environment), never past the token's expiry |

Every password, secret, header value and key is a secret: a Kong vault reference, a Gravitee
secret. **TLS:** the server certificate is checked against the gateway's own trust settings (Kong
`lua_ssl_trusted_certificate`, the JVM truststore for Gravitee); add a private CA there, not in the
plugin. What ADS accepts is set on ADS (Spring Security: basic users, an OAuth 2.0 resource server,
client certificates); the plugin only needs the matching `pdp_auth`.

### What the service carries

| Setting | Default | Meaning |
|---|---|---|
| `modes` | `mcp`, `a2a`, `llm` | which kinds of traffic to authorize on this service; one or more of these and `api` (plain API calls, v1.2: Kong, Gravitee and APIM) |

Each request is recognised by its body, so one service can carry several kinds:

| Body | Kind |
|---|---|
| a JSON-RPC message whose method is MCP's (`initialize`, `ping`, `tools/…`, `resources/…`, `prompts/…`, `notifications/…`, `completion/…`, `logging/…`, `roots/…`, `sampling/…`, `elicitation/…`, `server/…` (MCP 2.x: `server/discover`), `subscriptions/…`) | MCP |
| any other JSON-RPC message | A2A |
| a JSON object that isn't JSON-RPC (with `api` in `modes` too: only one with `model` and `messages` or `input`) | LLM |
| anything else | API call, if `api` is in `modes` |
| a kind not in `modes` | denied (a POST); other methods pass without a decision unless `api` is on |

A kind that isn't in `modes` doesn't claim a request: with `modes` = `api` alone, a JSON-RPC or
model-shaped body is an API call ([attribute-model.md section 9](attribute-model.md#9-plain-api-calls-v12)).

Setting `modes` to what the service really carries is still recommended: a request of another kind
is then refused instead of being decided as that kind.

**Configure once, not per service.** Shared settings (ADS, token checks, names, logging) should be
written once:

- **Kong:** one global plugin instance with `service_tag` (e.g. `axiomatics`): only services tagged
  `axiomatics`, or `axiomatics-mcp` / `-a2a` / `-llm` (which also set `modes`), are authorized;
  other services are untouched. Kong doesn't merge plugin configurations, so a per-service instance
  replaces the global one entirely; use it only for real exceptions.
- **Gravitee:** the policy sits in each API's flow, but its ADS settings can be expressions that point
  at one environment dictionary (`{#dictionaries['axiomatics']['pdpUrl']}`), so the values live in
  one place. Shared policy groups would avoid repeating the step itself, but in our test (4.12
  open-source edition) a group referenced from an API's flow didn't run: see the assumptions.

### Identity

Where the claims come from differs per gateway:

- **Kong** validates the bearer token itself, with the SDK's settings: `issuer` (required, one or
  more), `audiences` (required, one or more), `jwks_url` (default: discovered from the issuer's
  `/.well-known/openid-configuration`), `leeway_seconds` (30), `algorithms` (`RS256`; see
  [Assumptions](#assumptions)), `require_typ` (off: few identity providers set `at+jwt` yet).
  Optional `allowed_clients`: only these agents get in. `token_header` (`Authorization`): the header
  that carries `Bearer <token>` (the old `kong-axiomatics-plugin`'s `token_header_name`).
  `token_attribute` (none): also send the verified token as this subject attribute (e.g. `user.jwt`),
  for ADS domains that read claims with ADS's JWT parser connector; redacted in the decision log.
- **Gravitee** takes the claims its plan validated (JWT plan with claims extraction). The plan does
  the signature, expiry, issuer and audience checks.
- **AWS AgentCore** reads the claims of the bearer token the gateway's inbound authorizer checked
  (passed to the interceptor with `passRequestHeaders`).
- **GCP Agent Gateway** takes the calling agent from the gateway's signed egress header
  (`iam_principal`), and the user from a separate token: the demo's verified HS256 token, or the
  bearer token's claims.

How claims become subject attributes, the same on every gateway:

| Setting | Default (`generic`) | `entra` preset | Meaning |
|---|---|---|---|
| `identity_preset` | `generic` | | `generic` uses the four settings below; `entra` replaces them with the third column |
| `user_claim` | `sub` | `oid` | the end user |
| `agent_claims` | `client_id`, `azp`, `cid` | `azp`, `appid` | the agent; the first claim present wins |
| `scope_claims` | `scope`, `scp` | `scp` | the scopes; a space-separated string or a list |
| `user_requires_claim` | none | `scp` | a user is present only if this claim is |

A user is present when the user claim is present, differs from the agent value, and
`user_requires_claim` (if set) is present. `actor_id` comes from `act.sub`, `transaction_id` from
`txn`; both fixed.

`extra_claims`: more claims to send, by dotted path, with an optional type, as the SDK's `claims`:
`{"tenant": "tenant_id", "org.department": "department"}` sends the token's `tenant` as subject
attribute `tenant_id`. Empty by default.

Covered with the defaults: Microsoft Entra (`entra`), Okta (`cid`, `scp`), Keycloak (`azp`, `scope`),
Auth0 and Ping with RFC 9068 tokens (`client_id`, `scope`), Auth0 default tokens (`azp`). See
[Assumptions](#assumptions) for daemon tokens.

### Attribute and action names

Every name the plugin sends to ADS, with the spec's names as defaults. Change them to match an
existing policy instead of changing the policy.

| Setting | Default |
|---|---|
| `attribute_names` | `user_id`, `agent_id`, `actor_id`, `scopes`, `transaction_id`, `tool_name`, `agent_name`, `method`, `skill`, `model` |
| `action_names` | `tool_visibility`, `tool_invocation`, `a2a_invocation`, `llm_invocation`, `retrieval` |
| `action_attribute` | `name` |

Given as a map of only the names to change, for example `{"user_id": "subject_id", "tool_invocation": "call_tool"}`.
The categories (subject, action, resource, environment) are fixed. A name that is an ALFA keyword
(`id`, `type`, `category`, `rule`, `policy`, `target`, `condition` and the like) can't be an
attribute's name in ALFA, so neither the defaults nor generated names use them.

### MCP

| Setting | Default | Meaning |
|---|---|---|
| `retrieval_tools` | empty | tools that get the caller's document filter (RAG). Empty: no RAG |
| `constraint_meta_key` | `axiomatics.com/constraint` | where in the tool call's `params._meta` the filter goes |
| `integer_arguments` | empty | tool arguments sent as `integer`, as `tool.argument` or `*.argument` (any tool) |

**Numbers are sent as `double`** unless listed in `integer_arguments`. JSON can't say whether `40`
means an integer or a double, and the plugins no longer learn tool schemas from `tools/list`
(state that is lost on restart and differs per gateway node). So a policy declares numeric tool
arguments as `double`, or lists them here. A mismatch is a deny (no rule matches), never a permit.

### A2A

| Setting | Default | Meaning |
|---|---|---|
| `agent_name` | the service's name (Kong) / the API's name (Gravitee) | the agent this service fronts (resource identifier) |
| `skill_keys` | `skill`, `skillId`, `skill_id` | where in `params.message.metadata` the skill is read; first present wins |

### LLM

No extra settings. The model comes from the body's `model`; tools offered to the model come from
`tools` (each tool's `name`, or `function.name` for Chat Completions).

### API calls

Plain API calls (`api` in `modes`; attribute-model.md section 9). By default only the method, the
API's name, the route and the path are sent; everything else is listed by name.

| Setting | Default | Meaning |
|---|---|---|
| `api_name` | the service's name (Kong) / the API's name (Gravitee) / the API's id (APIM) | the value of `api_name` |
| `api_actions` | none | HTTP method -> the value sent as `method`, e.g. `{"GET": "view", "POST": "create"}`; other methods are sent as they are |
| `api_query_parameters` | none | query parameters sent as `query_<name>` |
| `api_headers` | none | headers sent as `header_<name>` (lower case); `Authorization`, `Proxy-Authorization` and `Cookie` never are |
| `api_body_fields` | none | JSON body fields by dotted path (`order.total`), sent as `body_<path>` |
| `api_path_segments` | none | path segments by position, for routes without a template: `{"2": "year"}` sends `/reports/2026/q3`'s `2026` as `path_year` (Kong, Gravitee; APIM always has the template) |

Route template parameters (`{id}` in `/orders/{id}`) are sent as `path_<name>` where the gateway
knows the template: Kong from a regex route with named groups, Gravitee from a flow path with
`:name` (its route is rebuilt from those parameters: Gravitee doesn't tell a policy which flow
path matched), APIM from the operation's URL template. APIM takes these settings as named values
(`axio-api-actions`, `axio-api-query-parameters`, `axio-api-headers`, `axio-api-body-fields`). Rename any attribute with `attribute_names` (`{"query_id": "recordId"}`).

### Logging

| Setting | Default | Meaning |
|---|---|---|
| `decision_log` | `decisions` | `off`; `decisions` (action, resource identifier, decision, agent); `full` (the exact ADS requests and answers, including user ids and arguments) |

Through the gateway's own logging: Kong adds an `axiomatics` field to its log entry (shipped by
`http-log`, `file-log` and the other log plugins); Gravitee adds the custom metric `axiomatics` to
the request's metrics record (shipped by its reporters: file, Elasticsearch, and the licensed TCP
and cloud ones). The plugins send no extra response headers. `full` is for troubleshooting and
demos: it writes user ids and tool arguments to the logs.

### Python connectors

The AWS and GCP connectors add `pdp_ca_bundle` (no gateway trust store to add a CA to),
`pdp_retries` (1), `fail_open` (the SDK's; `false`) and `arguments` (which tool arguments are sent),
and settings of their own gateway (see their READMEs). `tools/list` isn't filtered on either gateway,
and neither carries LLM APIs.

## Obligations and advice

ADS can attach obligations and advice to a decision. The plugins carry out none, so, as XACML
requires of a PEP, **a Permit with an obligation counts as a deny**. Advice is ignored. (The SDK
handles obligations such as human approval; the gateway plugins don't, for now.)

## What the plugins answer

Unchanged from [attribute-model.md section 8](attribute-model.md#8-how-a-deny-is-answered): a denied
MCP tool call is a tool result with `isError: true` and `_meta["axiomatics.com/decision"]`;
`tools/list` and the tools offered to a model lose the denied tools; A2A gets a JSON-RPC error
(-32001); a denied model call gets HTTP 403 in OpenAI's error format; a denied API call gets HTTP
403 with `{"error": "forbidden", "decision": "Deny"}` (the decision as ADS gave it, or `Indeterminate`); a missing or invalid token
gets HTTP 401 (Kong; on Gravitee the plan answers).

## Assumptions

What the plugins rely on instead of handling. Each one is a deny, not a permit, when it doesn't
hold, unless said otherwise.

**Traffic**
1. Requests to authorize are `POST` with a JSON body that fits in memory (Kong: 1 MB client body
   buffer). Other methods (`GET` for MCP streams and A2A agent cards, `DELETE` for MCP sessions)
   need a valid token but get no ADS decision.
2. MCP uses streamable HTTP with one JSON-RPC message per request. JSON-RPC batches are refused.
3. `tools/list` answers come as JSON or as server-sent events. Kong fetches that answer itself (see
   its README), filters every tool list in it, whatever else the stream holds, and refuses an answer
   it can't read (502). Gravitee collects the streamed answer.
4. A2A is JSON-RPC (A2A 0.3 or 1.0); the HTTP+JSON binding isn't covered. The skill, if any, is in
   the message's metadata; without one the call is decided on agent and method only.
5. Model APIs are OpenAI-compatible (Chat Completions, Responses; Anthropic Messages works too):
   `model` and `tools` are in the body. Model names in the URL (Azure OpenAI deployments) aren't read.
6. Model answers aren't inspected: tool calls a model proposes are checked when the app makes them
   through the gateway.

**Identity**
7. One bearer token per request, issued for this API. Kong: RS256 only for now (the SDK also takes
   PS256, ES256, EdDSA), keys from one JWKS; opaque tokens (introspection) and Rich Authorization
   Requests (the SDK's `rar`) aren't supported. Gravitee: claims from a JWT plan.
8. A daemon (no user) is recognised when the user claim equals the agent claim (Okta, Entra with
   `entra`, RFC 9068). Issuers whose app-only tokens have a different `sub` (Auth0 `...@clients`,
   Keycloak service accounts) look like a user unless `user_requires_claim` names a claim only user
   tokens have. Configure it for those issuers.
9. Delegation: only the outermost `act.sub` is sent (`actor_id`).

**ADS**
10. One ADS (or a load balancer in front of several), at ADS's standard paths. ADS's queries are
    read-only, so one retry on a 5xx is safe. Fail closed: no fail-open option (the SDK has one).
11. Numbers are `double` unless configured (see MCP above).
12. RAG: the retrieval tool understands the filter in `_meta` and refuses to search without it
    ([rag-tools.md](rag-tools.md)).

**Gateway**
13. The plugin is running. Gravitee lets requests through when it can't run the policy: a policy it
    can't create ("Unable to instantiate policy", seen with a broken build) is skipped, and so is a
    shared policy group it can't find ("No Shared Policy Group found", seen 2026-10-29). Check the
    gateway log after deploying, and keep a fail-closed test in CI.

## Aligned with the SDK

| SDK (`axiomatics_ai`) | Here |
|---|---|
| `PDPConnection`: `base_url`, `timeout`, `headers`, `auth` (basic or a refreshed bearer), `verify`, `cert`, `cache_ttl_seconds` (300, never past the token's expiry), `fail_open` | `pdp_url`, `timeout_ms`, `pdp_auth` (+ fields), gateway trust, `pdp_client_cert`, `decision_cache_seconds` (0: gateways often scale out, a policy change should apply at once), no fail-open |
| `JwtVerification`: `issuer`, `audience`, `jwks_url`, `algorithms`, `leeway_seconds`, `require_typ` | the same (Kong); `require_typ` off by default |
| `AgentIdentityAttributes` (attribute ids of the standard claims), `claims` (extra claims, typed) | `attribute_names`, `extra_claims` |
| user present when `sub != client_id`; agent from `client_id` | `identity_preset` / claim lists (more issuers covered) |
| `AttributeNames.tool`, `.agent`; `Enforcer.action_name`; `RetrievalConfig.action_name` | `attribute_names`, `action_names` |
| obligations: unknown ones deny | the same, and no obligation is known |

**Open question for the SDK team:** the SDK now sends `scopes` (and `acr`, `amr`, `auth_time`,
`transaction_id`) in the **environment** category; [attribute-model.md](attribute-model.md) and the
connectors put `scopes` in the **subject**. A policy written for one doesn't match the other. One
of the two has to change before the plugins are published.

## What changed in the plugins (2026-10-29)

| | Kong | Gravitee |
|---|---|---|
| Settings above (modes, ADS auth, names, claims, retrieval tools, integer arguments, cache, logging) | new | new |
| A Permit with obligations is a deny | new | new |
| `x-axio-pdp`, `x-axio-tools-removed` headers | removed | removed |
| Tool schemas learned from `tools/list` | removed | removed |
| `issuer` or `audiences` required | new | (the plan's job) |
| JSON-RPC batches refused | already | new |
| ADS password as a secret | vault reference (already) | Gravitee secret |

The demo keeps its "PDP request / PDP response" view by reading the decision log (`full`) from a
small local collector instead of a response header.
