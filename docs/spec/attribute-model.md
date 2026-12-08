# Attribute model v1

What every Axiomatics connector sends to ADS, so that one ALFA policy works unchanged behind every
gateway. Machine-readable version: [attribute-model.yaml](attribute-model.yaml). Proof that an
implementation follows it: the fixtures in [fixtures/](fixtures/) (see README.md).

Status: v1.2, 2026-11-09 (v1.2: plain API calls, section 9). v1.1, 2026-10-29: numbers are double unless declared integer, section 4. v1: 2026-10-16. Derived from what the Axiomatics AI SDK (`axiomatics_ai` 0.1.0) sends, plus
what the Azure APIM spike needed. Where the two differ today, this page says which one the spec
follows and the fixtures say which implementation is out of line.

```mermaid
flowchart LR
    subgraph inputs["What a connector sees"]
        tok["Access token claims"]
        msg["Protocol message<br/>MCP · A2A · LLM"]
        sch["Tool schema<br/>(when known)"]
    end
    subgraph model["Attribute model v1"]
        subj["subject<br/>user_id · agent_id · actor_id · scopes"]
        act["action<br/>name = enforcement point"]
        res["resource<br/>identifier + arguments"]
        env["environment<br/>transaction_id"]
    end
    tok --> subj
    msg --> act & res
    sch -. "types" .-> res
    tok -. "txn" .-> env
    model --> x["XACML JSON request<br/>(single or MultiRequest)"]
    model --> c["CAQ request<br/>(retrieval)"]
```

## 1. Enforcement points

The action is always one attribute, `name`, in the action category. Its value names the point.

| Point | `name` | Resource identifier | Other resource attributes | Request |
|---|---|---|---|---|
| Tool visibility (MCP `tools/list`, tools offered to a model) | `tool_visibility` | `tool_name` | none | one decision per tool (MultiRequest when more than one) |
| Tool invocation (MCP `tools/call`, a tool call a model proposes) | `tool_invocation` | `tool_name` | the call's arguments | single (MultiRequest when a model proposes several) |
| Post-invocation (tool results) | `post_invocation` | `tool_name`, or `record_hash` per record | arguments or record fields | single or MultiRequest |
| A2A invocation (any JSON-RPC call to an agent) | `a2a_invocation` | `agent_name` | `method`; `skill` when the message names one | single |
| Model invocation (LLM API call) | `llm_invocation` | `model` | none | single |
| Retrieval (RAG) | `retrieval` | none: document attributes are left unbound | none | CAQ reverse query (section 6) |
| API call (any other HTTP request, v1.2) | `api_invocation` | `api_name` | `route`, `path`, chosen path, query, header and body values; action `method` | single (section 9) |

Where a model proposes a tool call: an SDK in the app can check it before running it; a gateway
connector checks it when the app makes the call through the gateway (MCP or A2A), not in the
model's answer (decided 2026-10-22: the call is checked where it happens, once).

`llm_invocation` is new in v1 (the APIM connector uses it; the SDK's model-level points are content
guards, `before_model` / `after_model`, which classify text and stay outside this spec for now).

## 2. Subject: who is calling

| Attribute | Meaning | When present |
|---|---|---|
| `user_id` | the end user | only when the token was issued for a user (see profiles) |
| `agent_id` | the application or agent acting | always, when the token names a client |
| `actor_id` | the current actor in a delegation chain | only when the token has an `act` claim: its outermost `sub` |
| `scopes` | the scopes granted to the client for this API | when the token has `scp` or `scope`; always a list |

Nested `act` entries (earlier actors) are not sent (RFC 8693 §4.1: informational only).

### Identity profiles

How claims become those attributes depends on who issued the token.

| Profile | User present when | `user_id` from | `agent_id` from | `scopes` from |
|---|---|---|---|---|
| `rfc9068` (default, generic OAuth) | `sub` present and `sub != client_id` | `sub` | `client_id` | `scope` (space-separated) or `scp` (list) |
| `entra` (Microsoft Entra ID v2 tokens) | `scp` present | `oid` | `azp`, else `appid` | `scp` (space-separated) |

Why Entra needs its own profile: Entra has no `client_id` claim, its `sub` is pairwise per
application, and in app-only tokens `sub == oid ==` the service principal. Under the generic rule a
daemon would look like a user.

## 3. Resource: what is being accessed

- The identifier attribute comes first and always wins: an argument with the same name as the
  identifier (`tool_name`, `agent_name`, `model`) is dropped, so a caller can't impersonate another
  tool by passing `tool_name` as an argument.
- Every other argument becomes a resource attribute with the argument's name, after the value
  rules in section 4.
- `skill` (A2A) is read from the message's `metadata.skill`, `metadata.skillId` or `metadata.skill_id`.

## 4. Values and types

Every attribute value is sent as a list (`"Value": [...]`) with an explicit `DataType`.

| JSON value | XACML DataType |
|---|---|
| string | `http://www.w3.org/2001/XMLSchema#string` |
| number (`40`, `40.0`, `2.5`) | `...#double`, unless the argument is declared integer (below) |
| `true` / `false` | `...#boolean` |
| list of one of the above (all strings, all numbers or all booleans) | that type, one value per element |

**Integers are declared (v1.1).** JSON can't tell an integer from a whole double (a model may write
`40` or `40.0` for the same amount), and a rule on a `double` attribute never matches an `integer`
value (ADS returns Indeterminate, found in the APIM spike, 2026-10-16). So every number is sent as
`double`, unless the argument is **declared integer**: by the tool's input schema where the
implementation has it in hand (an SDK in the app, the `tools` array of an LLM request), or by a
gateway plugin's settings (`integer_arguments`, see [connector-settings.md](connector-settings.md);
gateways no longer learn schemas from `tools/list`). A declared integer is sent as `integer` (a
whole `3.0` becomes `3`); with a fraction it is dropped. Policies declare numeric tool arguments
as `double` unless they're declared integer here.

v1 typed numbers by their JSON form without a schema (`40` integer, `40.0` double); v1.1 changed
that so the same call gives the same request whichever way the number is written.

**Dropped values (the value guard).** These are left out of the request, with one warning per
attribute:

- `null`;
- objects;
- nested lists, and lists mixing kinds (integers and doubles are both numbers: sent as doubles);
- empty lists;
- non-finite numbers.

## 5. XACML JSON encoding

- **Single request:** one `Request` with the four categories. Either the `Category` array with full
  category URNs or the shorthand keys (`AccessSubject`, `Action`, `Resource`, `Environment`) is
  valid; conformance compares meaning, not layout.
- **MultiRequest:** shared `AccessSubject` and `Action` (and `Environment` when not empty), one
  `Resource` per item, and `MultiRequests.RequestReference` listing one combination per item. The
  identifier attribute of each resource carries `IncludeInResult: true` so results can be matched
  back by value, not by position.
- Empty categories may be left out.
- Category URNs: `urn:oasis:names:tc:xacml:1.0:subject-category:access-subject`,
  `urn:oasis:names:tc:xacml:3.0:attribute-category:action`,
  `urn:oasis:names:tc:xacml:3.0:attribute-category:resource`,
  `urn:oasis:names:tc:xacml:3.0:attribute-category:environment`.

## 6. Retrieval (CAQ)

Retrieval asks ADS for a condition, not a decision:

```json
{
  "providedAttributes": [
    { "attribute": "user_id", "values": ["..."] },
    { "attribute": "scopes",  "values": ["Tools.Read", "Funds.Transfer"] },
    { "attribute": "name",    "values": ["retrieval"] }
  ],
  "mockedAttributes": [],
  "pdpDecisionSet": ["PERMIT"],
  "excludeIndeterminate": false,
  "contextType": "NONE"
}
```

- Provided attributes are the subject and environment attributes from sections 2 and 4, plus the
  action `name`, flattened by id (CAQ has no categories).
- Document attributes are left unbound. ADS answers with a constraint tree over them (attribute ids
  like `resource.department`).
- **Delivering the constraint through a gateway:** the connector puts ADS's response, unchanged, in
  the tool call's `params._meta["axiomatics.com/constraint"]`. The MCP server applies it; see
  the Axiomatics AI SDK (`axiomatics_ai.rag`: `caq_to_ir` then `ir_to_filter_kwargs`, with the
  tree in ADS's `response` field). Sample answers: [fixtures/caq/](fixtures/caq/).
- If ADS can't be asked or answers with an error, the call is denied: no unfiltered search.
- **Only document attributes may become filter fields.** Any subject attribute the connector doesn't
  provide (a daemon has no `user_id`) is left unbound by ADS, and the constraint tree then contains
  conditions on it (seen with ADS 26.2). The MCP server must refuse such a tree, not translate it:
  only `resource.*` / `doc.*` attributes map to document fields.

## 7. Fail closed

NotApplicable, Indeterminate, a timeout or an unreachable ADS all mean deny, unless an
implementation is explicitly configured to fail open (and its docs say so).

## 8. How a deny is answered

| Call | Answer (HTTP 200) |
|---|---|
| MCP `tools/call` | A tool result: `{"content": [{"type": "text", "text": "Not authorized to call tool <name>"}], "isError": true, "_meta": {"axiomatics.com/decision": "Deny"}}` (`Indeterminate` when ADS couldn't decide) |
| MCP `tools/list` | The list without the denied tools |
| A2A | A JSON-RPC error, code -32001, `data.decision` |
| LLM | The provider's error format (HTTP 403) |
| API call | HTTP 403, `{"error": "forbidden", "decision": "<decision>"}`: ADS's decision as given (`Deny`, `NotApplicable`), or `Indeterminate` when ADS couldn't decide |

MCP denies are tool results, not JSON-RPC errors: MCP's spec reports a failed tool execution as a
result the model reads, so an agent can tell the user it isn't allowed. The `_meta` field keeps the
decision machine-readable. Microsoft Foundry agents still end the whole run on either form
(`tool_user_error`, seen 2026-10-23), so a Foundry agent can't explain a deny.

## 9. Plain API calls (v1.2)

API gateways front ordinary REST APIs too. A request that isn't MCP, A2A or a model call is one
`api_invocation` decision. Agreed in proposals/api-mode.md (which also
compares it with the old `kong-axiomatics-plugin`); settings in
[connector-settings.md](connector-settings.md#api-calls).

```mermaid
flowchart LR
    req["GET /orders/42?status=open<br/>Bearer token"] --> c["connector, api mode"]
    c -- "action: name=api_invocation, method=GET<br/>resource: api_name=orders, route=/orders/{id},<br/>path=/orders/42, path_id=42, query_status=open" --> ads["ADS"]
```

| Category | Attribute | Value | Sent |
|---|---|---|---|
| action | `name` | `api_invocation` | always |
| action | `method` | the HTTP method, upper case, or what `api_actions` maps it to (`GET` -> `view`) | always |
| resource | `api_name` | the gateway's name for the API (Kong service, Gravitee API, APIM API), or `api_name` | always |
| resource | `route` | the matched route template (`/orders/{id}`) | when the gateway has one |
| resource | `path` | the request path, without the gateway's base path | always |
| resource | `path_<name>` | `{name}` of the route template, or a segment named by `api_path_segments` | when known / configured |
| resource | `query_<name>` | a query parameter listed in `api_query_parameters` | when listed and present |
| resource | `header_<name>` | a header listed in `api_headers`, name in lower case | when listed and present |
| resource | `body_<path>` | a JSON body field listed in `api_body_fields` (dotted path, `.` becomes `_`) | when listed and present |

- **Names from the API get a prefix.** They are the API's, not ours: the prefix keeps them apart from
  each other and from the fixed attributes (a query parameter `method`), and clear of ALFA keywords
  (`id`, `type`, ...), which can't be attribute names. Any character other than a letter, a digit
  or `_` becomes `_` (`page[size]` -> `query_page_size_`). `attribute_names` renames any of them.
- **Values:** path, query and header values are strings (a repeated query parameter is a list);
  body fields follow section 4 (numbers double, objects dropped). Nothing is sent that isn't
  listed: no query string, headers or body by default.
- **Credentials are never sent:** `Authorization`, `Proxy-Authorization` and `Cookie`, even when
  listed.
- **Classification**, among the service's modes only:
  1. a JSON-RPC body is MCP or A2A (by its method, as before), if that mode is on;
  2. a JSON object is a model call if `llm` is on and, when `api` is on too, it has `model` and
     `messages` or `input` (with `llm` alone any such body stays a model call, as before v1.2);
  3. anything else is an API call if `api` is on. Otherwise nothing is asked: a POST body is
     refused as before (400 when it isn't JSON, a deny in the kind's own form when it is), and other
     methods (MCP's GET stream, an agent card, a session DELETE) pass without a decision, as they did
     before v1.2.

## Known differences today (2026-10-16)

| Rule | Axiomatics SDK 0.1.0 | APIM connector (spike) |
|---|---|---|
| Entra identity profile | not available: always uses the generic rule (`sub != client_id`) | follows the spec |
| Numbers (v1.1: double unless declared integer) | v1: JSON type | follows v1.1 (`axio-integer-arguments`), as Kong and Gravitee |
| Empty lists | sent, typed as string | dropped, as the spec says |
| `IncludeInResult: false` on other batch attributes | written | left out (both are fine) |
| `actor_id`, `transaction_id` | sent | not sent (no `act`/`txn` in the tokens used so far) |
| `llm_invocation` | not a point (content guards instead) | follows the spec |
