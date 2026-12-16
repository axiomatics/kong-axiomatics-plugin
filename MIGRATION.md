# Migrating from kong-axiomatics-plugin 0.1

Version 2 is a new plugin in the same repository: `axiomatics-authz` (LuaRocks package
`kong-plugin-axiomatics-authz`) replaces `kong-axiomatics-plugin`. It does everything 0.1 did for
plain REST APIs, adds MCP, A2A and model traffic, and verifies the caller's token. A policy written
for 0.1 keeps working by configuration alone; the plugin's settings change.

```mermaid
flowchart LR
    subgraph old["0.1: kong-axiomatics-plugin"]
        o1["token decoded,<br/>not verified"] --> o2["XACML: actionId=view (GET only),<br/>resourceType=path, recordId=?id"] --> o3["Permit or NotApplicable:<br/>allowed"]
    end
    subgraph new["2.0: axiomatics-authz, api mode"]
        n1["token verified<br/>(issuer, audience, JWKS)"] --> n2["XACML: api_invocation, method, api_name,<br/>route, path + listed values, renamed as configured"] --> n3["Permit only:<br/>allowed"]
    end
    old -. "same policy, by configuration" .-> new
```

## Steps

1. Install the new package and enable it: `luarocks install kong-plugin-axiomatics-authz`,
   `KONG_PLUGINS=bundled,axiomatics-authz`. Remove `kong-axiomatics-plugin` from `KONG_PLUGINS`.
2. Replace each `kong-axiomatics-plugin` instance with an `axiomatics-authz` one, with the settings
   below. It keeps the 0.1 attribute names, so the ALFA policy doesn't change.
3. Check that tokens pass the new verification (issuer, audience, signature, expiry) before
   switching traffic over: 0.1 accepted any token it could decode.

```yaml
plugins:
  - name: axiomatics-authz
    service: records
    config:
      modes: [api]
      # 0.1: pdp_url, basic_http_auth: true, pdp_username, pdp_password
      pdp_url: https://pdp.example.com/asm-pdp
      pdp_auth: basic                       # none, basic, header, client_credentials (+ mTLS)
      pdp_username: kong
      pdp_password: "{vault://env/pdp-password}"
      # 0.1: token_header_name
      token_header: Authorization
      # new: the token is verified
      issuer: [https://issuer.example.com]
      audiences: [records-api]
      # 0.1's request, by name
      api_actions: { GET: view }
      api_query_parameters: [id]
      attribute_names:
        method: axiomatics.demo.actionId
        path: axiomatics.demo.resourceType
        query_id: axiomatics.demo.record.recordId
      # 0.1: claims_to_include (claims sent under their own names)
      extra_claims: { department: department }
```

## Settings

| 0.1 | 2.0 |
|---|---|
| `pdp_url` | `pdp_url` (base URL; `/authorize` is appended) |
| `basic_http_auth`, `pdp_username`, `pdp_password` | `pdp_auth: basic`, `pdp_username`, `pdp_password`; also `header`, `client_credentials`, client certificates |
| `token_header_name` (`Authorization`) | `token_header` (`Authorization`), `Bearer <token>` |
| `claims_to_include` | `extra_claims`: claim path -> attribute (and type). 0.1 compared claim names exactly, so its default `.*` sent no claim. User, agent and scopes are sent as `user_id`, `agent_id`, `scopes` |
| the token itself (in the later Kong demo, as `user.jwt`, for ADS's JWT parser connector) | `token_attribute: user.jwt` |
| `url_parameter_matching`, `url_parameter_key` (never implemented) | `api_path_segments` (`{"2": "record_id"}`), or route templates (named groups in a regex route path) |

## What changes in behaviour

| | 0.1 | 2.0 |
|---|---|---|
| Token | decoded, not verified | verified: issuer, audience, RS256 signature (JWKS), expiry |
| Action | `axiomatics.demo.actionId` = `view` for GET, nothing for other methods | `name` = `api_invocation`, and the method (or its `api_actions` value) for every method |
| Resource | path without its leading slash, query `id` | `api_name`, `route`, `path` (with its leading slash) and the listed values |
| NotApplicable | allowed | denied (only Permit allows; a Permit with obligations is a deny) |
| PDP answer | `Response.Decision` | both that and ADS's `Response[0].Decision` |
| Errors | 400 bad token, 403 denied, 503 PDP unreachable | 401 bad token, 403 denied, 403 when ADS can't be reached (fail closed) |
| Response body on deny | plain message | JSON `{"error": "forbidden", "decision": "Deny"}` |

A policy that relied on NotApplicable being allowed needs a Permit rule for those requests. A policy
that compares `axiomatics.demo.resourceType` needs the leading slash in its values (`/records`
instead of `records`).
