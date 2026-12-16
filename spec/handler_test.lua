-- Unit tests for the plugin's pure parts (no Kong running): value typing, XACML encoding, decision
-- mapping, identity mapping, request kinds and classification, plain API calls, SSE framing. Run with ./test.sh.
package.path = "/opt/axio/?.lua;" .. package.path
local h = require("kong.plugins.axiomatics-authz.handler")._test
local json = h.json

local passed, failed = 0, 0
local function check(name, cond, detail)
  if cond then passed = passed + 1 else failed = failed + 1; print("FAIL " .. name .. (detail and (": " .. detail) or "")) end
end

-- The schema's defaults (what Kong fills in), with overrides.
local function conf(over)
  local c = { attribute_names = {}, action_names = {}, action_attribute = "name", identity_preset = "generic",
              user_claim = "sub", agent_claims = { "client_id", "azp", "cid" }, scope_claims = { "scope", "scp" },
              extra_claims = {}, token_header = "Authorization", api_actions = {}, api_query_parameters = {},
              api_headers = {}, api_body_fields = {}, api_path_segments = {} }
  for k, v in pairs(over or {}) do c[k] = v end
  return c
end

-- values: numbers are double unless configured integer (docs/spec/connector-settings.md)
local t, v = h.typed(40, false)
check("a number is a double", t == "double" and v[1] == 40)
check("a configured integer", h.typed(40, true) == "integer")
check("a configured integer with a fraction is dropped", h.typed(40.5, true) == nil)
check("string list", h.typed(json.decode('["a","b"]')) == "string")
check("empty list dropped", h.typed(json.decode("[]")) == nil)
check("object dropped", h.typed(json.decode('{"a":1}')) == nil)
check("null dropped", h.typed(json.null) == nil)
check("mixed kinds dropped", h.typed(json.decode('[1,"a"]')) == nil)
check("integer and fraction are both double", h.typed(json.decode("[1,2.5]")) == "double")

-- XACML
local who = { subject = { { "user_id", "u1" }, { "agent_id", "agent-a" }, { "scopes", { "Tools.Read" } } }, environment = {} }
local one = h.xacml(conf(), who, "tool_invocation", { { { "tool_name", "transfer_funds" }, { "amount", 40 }, { "n", 3 } } }, { n = true })
local res = one.Request.Resource[1].Attribute
check("single request: no MultiRequests", one.Request.MultiRequests == nil)
check("amount is double, n configured integer", res[2].DataType:match("#double$") and res[3].DataType:match("#integer$"))
check("action attribute name", one.Request.Action[1].Attribute[1].AttributeId == "name")
local renamed = h.xacml(conf({ action_attribute = "action-id" }), who, "call_tool", { { { "tool_name", "x" } } })
check("action attribute renamed", renamed.Request.Action[1].Attribute[1].AttributeId == "action-id"
      and renamed.Request.Action[1].Attribute[1].Value[1] == "call_tool")
local multi = h.xacml(conf(), who, "tool_visibility", { { { "tool_name", "a" } }, { { "tool_name", "b" } } })
check("batch: two references", #multi.Request.MultiRequests.RequestReference == 2)
check("batch: identifier echoed", multi.Request.Resource[2].Attribute[1].IncludeInResult == true)
check("empty environment omitted", not json.encode(multi):find("Environment"))

-- decisions
local resources = { { { "tool_name", "a" } }, { { "tool_name", "b" } } }
local answer = json.decode([[{"Response":[
  {"Decision":"Deny","Category":[{"CategoryId":"x","Attribute":[{"AttributeId":"tool_name","Value":["b"]}]}]},
  {"Decision":"Permit","Category":[{"CategoryId":"x","Attribute":[{"AttributeId":"tool_name","Value":["a"]}]}]}]}]])
local d = h.decisions(answer, resources)
check("batch decisions map back by identifier", d[1] == "Permit" and d[2] == "Deny")
local twice = { { { "tool_name", "x" } }, { { "tool_name", "x" } } }
local function both(a, b) return h.decisions({ Response = {
  { Decision = a, Category = { { Attribute = { { AttributeId = "tool_name", Value = "x" } } } } },
  { Decision = b, Category = { { Attribute = { { AttributeId = "tool_name", Value = "x" } } } } } } }, twice) end
check("an identifier listed twice needs a Permit for both", both("Permit", "Deny")[1] == "Deny" and both("Permit", "Deny")[2] == "Deny"
      and both("Deny", "Permit")[2] == "Deny" and both("Permit", "Permit")[2] == "Permit")
check("no answer is Indeterminate", h.decisions(nil, resources)[2] == "Indeterminate")
check("unknown decision is Indeterminate", h.decisions({ Response = { { Decision = "Maybe" } } }, { resources[1] })[1] == "Indeterminate")
check("a Permit with obligations is a deny",
      h.decisions(json.decode('{"Response":[{"Decision":"Permit","Obligations":[{"Id":"approve"}]}]}'), { resources[1] })[1] == "Deny")

-- identity mapping
local s = h.subject({ sub = "u1", client_id = "agent-a", scope = "Tools.Read Funds.Transfer", txn = "t1", act = { sub = "planner" }, exp = 9 }, conf())
check("generic: user, agent, scopes", s.subject[1][2] == "u1" and s.subject[2][2] == "agent-a" and #s.subject[3][2] == 2)
check("actor and transaction", s.subject[4][1] == "actor_id" and s.environment[1][2] == "t1" and s.exp == 9)
check("daemon (sub == client) has no user", h.subject({ sub = "agent-a", client_id = "agent-a" }, conf()).subject[1][1] == "agent_id")
s = h.subject({ sub = "u1", azp = "kc-client", scope = "a" }, conf())
check("Keycloak/Auth0 agent from azp", s.subject[2][2] == "kc-client")
s = h.subject({ sub = "u1", cid = "okta-client", scp = { "a", "b" } }, conf())
check("Okta agent from cid, scopes as a list", s.subject[2][2] == "okta-client" and #s.subject[3][2] == 2)
s = h.subject({ sub = "x@clients", azp = "app" }, conf({ user_requires_claim = "scope" }))
check("user_requires_claim: an app-only token has no user", s.subject[1][1] == "agent_id")
check("no token attribute unless configured", #h.subject({ sub = "u1", client_id = "a" }, conf(), "tok").subject == 2)
s = h.subject({ sub = "u1", client_id = "a" }, conf({ token_attribute = "user.jwt" }), "header.payload.sig")
check("token_attribute sends the token", s.subject[3][1] == "user.jwt" and s.subject[3][2] == "header.payload.sig")
local logged = h.redacted(conf({ token_attribute = "user.jwt" }),
  { Request = { AccessSubject = { { Attribute = { { AttributeId = "user.jwt", Value = { "header.payload.sig" } },
                                                 { AttributeId = "user_id", Value = { "u1" } } } } } } })
check("the token is redacted in the decision log", logged.Request.AccessSubject[1].Attribute[1].Value[1] == "[redacted]"
      and logged.Request.AccessSubject[1].Attribute[2].Value[1] == "u1")
check("and in a CAQ request", h.redacted(conf({ token_attribute = "user.jwt" }),
  { providedAttributes = { { attribute = "user.jwt", values = { "t" } } } }).providedAttributes[1].values[1] == "[redacted]")
s = h.subject({ oid = "o1", azp = "app-1", scp = "Tools.Read", sub = "pairwise" }, conf({ identity_preset = "entra" }))
check("entra: user is oid", s.subject[1][2] == "o1" and s.subject[2][2] == "app-1")
check("entra: app-only has no user", h.subject({ oid = "sp1", appid = "app-1" }, conf({ identity_preset = "entra" })).subject[1][1] == "agent_id")
s = h.subject({ sub = "u1", client_id = "a" }, conf({ attribute_names = { user_id = "subject_id" } }))
check("attribute renamed", s.subject[1][1] == "subject_id")
s = h.subject({ sub = "u1", client_id = "a", org = { dept = "finance" }, limit = "250" },
              conf({ extra_claims = { ["org.dept"] = "department", limit = "approved_amount:double" } }))
local extra = {}
for _, a in ipairs(s.subject) do extra[a[1]] = a[2] end
check("extra claims by path, typed", extra.department == "finance" and extra.approved_amount == 250)

-- CAQ
local q = h.caq(conf(), who)
check("CAQ ends with the action", q.providedAttributes[#q.providedAttributes].values[1] == "retrieval")

-- request kinds
check("MCP tools/call", h.kind_of(json.decode('{"jsonrpc":"2.0","id":1,"method":"tools/call"}')) == "mcp")
check("MCP notification", h.kind_of(json.decode('{"jsonrpc":"2.0","method":"notifications/initialized"}')) == "mcp")
check("MCP client answer", h.kind_of(json.decode('{"jsonrpc":"2.0","id":3,"result":{}}')) == "mcp")
check("A2A message/send", h.kind_of(json.decode('{"jsonrpc":"2.0","id":1,"method":"message/send"}')) == "a2a")
check("LLM request", h.kind_of(json.decode('{"model":"x","input":"hi"}')) == "llm")
check("not JSON", h.kind_of(nil) == nil)

-- opt-in by service tag
local all = { "mcp", "a2a", "llm" }
check("no service_tag: the configured modes", #h.modes_for({ modes = all }, nil) == 3)
check("service_tag: untagged service skipped", h.modes_for({ modes = all, service_tag = "axiomatics" }, { "other" }) == nil)
check("service_tag: tagged service, all modes", #h.modes_for({ modes = all, service_tag = "axiomatics" }, { "axiomatics" }) == 3)
local m = h.modes_for({ modes = all, service_tag = "axiomatics" }, { "x", "axiomatics-mcp" })
check("service_tag: <tag>-mcp narrows to mcp", #m == 1 and m[1] == "mcp")
check("service_tag: unknown suffix ignored", h.modes_for({ modes = all, service_tag = "axiomatics" }, { "axiomatics-foo" }) == nil)

-- classification among the service's modes (attribute model section 9; the fixtures in docs/spec/fixtures/api.yaml)
local function cls(body, modes) return h.classify(body and json.decode(body), modes) end
check("llm + api: JSON without model and messages is an API call", cls('{"customer":"c1","model":"x-200"}', { "llm", "api" }) == "api")
check("llm + api: model and messages is a model call", cls('{"model":"m","messages":[]}', { "llm", "api" }) == "llm")
check("llm + api: model and input is a model call", cls('{"model":"m","input":"hi"}', { "llm", "api" }) == "llm")
check("mcp + api: JSON-RPC tools/call is MCP", cls('{"jsonrpc":"2.0","id":1,"method":"tools/call"}', { "mcp", "api" }) == "mcp")
check("llm only: a GET (no body) is denied", cls(nil, { "llm" }) == nil)
check("llm only: any JSON object is a model call", cls('{"customer":"c1"}', { "llm" }) == "llm")
check("api only: JSON-RPC is an API call", cls('{"jsonrpc":"2.0","id":1,"method":"tools/call"}', { "api" }) == "api")
check("api only: no body is an API call", cls(nil, { "api" }) == "api")
check("mcp only: A2A is not claimed", cls('{"jsonrpc":"2.0","id":1,"method":"message/send"}', { "mcp" }) == nil)
check("api: a JSON array is an API call", cls('[1,2]', { "mcp", "api" }) == "api")
local mt = h.modes_for({ modes = all, service_tag = "axiomatics" }, { "axiomatics-api", "axiomatics-llm" })
check("service_tag: <tag>-api", #mt == 2 and mt[1] == "api" and mt[2] == "llm")

-- plain API calls: names, routes, values
check("API names: prefixed, other characters _", h.api_attr("query_", "page[size]") == "query_page_size_"
      and h.api_attr("header_", "x-tenant") == "header_x_tenant" and h.api_attr("body_", "order.total") == "body_order_total")
check("API names: a multi-byte character is one _", h.api_attr("query_", "caf\195\169") == "query_caf_")
check("regex route with named groups is a template", h.template("~/orders/(?<id>[^/]+)$") == "/orders/{id}")
check("plain regex route is a template", h.template("~/orders$") == "/orders")
check("other regex has no template", h.template("~/orders/\\d+$") == nil and h.template("~/a.*") == nil
      and h.template("~/a/(?<x>[^/]+)/(b|c)") == nil and h.template("~/a{2}") == nil)
local tm, pth = h.route_of({ "/shop", "~/orders/(?<id>[^/]+)$" }, true, "/orders/42")
check("regex route matched: template, whole path", tm == "/orders/{id}" and pth == "/orders/42")
tm, pth = h.route_of({ "/shop", "/shop/api" }, true, "/shop/api/orders/42")
check("prefix route stripped: longest prefix, no template", tm == nil and pth == "/orders/42")
check("prefix route not stripped", select(2, h.route_of({ "/shop" }, false, "/shop/orders")) == "/shop/orders")
check("route prefix equal to the path", select(2, h.route_of({ "/shop" }, true, "/shop")) == "/")
check("no route paths (hosts only)", select(2, h.route_of(nil, true, "/x/y")) == "/x/y")

local function api_req(c, req, api, method)
  local r = h.api_resource(conf(c), req, api)
  local cc = conf(c)
  local x = h.xacml(cc, who, "api_invocation", { r }, nil, { { cc.attribute_names.method or "method", (cc.api_actions[method or "GET"] or method or "GET") } })
  local out = {}
  for _, cat in ipairs({ "Action", "Resource" }) do
    for _, a in ipairs(x.Request[cat][1].Attribute) do out[a.AttributeId] = { a.DataType:match("#(%a+)$"), a.Value } end
  end
  return out
end
local a = api_req({}, { path = "/orders/42", captures = { id = "42" } }, { name = "orders", route = "/orders/{id}" })
check("api-get-path-params", a.method[2][1] == "GET" and a.api_name[2][1] == "orders" and a.route[2][1] == "/orders/{id}"
      and a.path[2][1] == "/orders/42" and a.path_id[2][1] == "42")
a = api_req({ api_path_segments = { ["2"] = "year", ["9"] = "missing" } }, { path = "/reports/2026/q3" }, { name = "reports" })
check("api-path-segments", a.path_year[2][1] == "2026" and a.path_missing == nil and a.route == nil)
a = api_req({ api_path_segments = { ["1"] = "id" } }, { path = "/a/b", captures = { id = "b" } }, { name = "x" })
check("a configured segment wins over a route capture", a.path_id[2][1] == "a")
a = api_req({ api_query_parameters = { "status", "limit", "page[size]", "region", "flag" } },
            { path = "/orders", query = { status = { "open", "late" }, limit = "10", ["page[size]"] = "50", secret = "x", flag = true } },
            { name = "orders" })
check("api-query-parameters", #a.query_status[2] == 2 and a.query_limit[1] == "string" and a.query_limit[2][1] == "10"
      and a.query_page_size_[2][1] == "50" and a.query_region == nil and a.query_secret == nil and a.query_flag[2][1] == "")
a = api_req({ api_headers = { "X-Tenant", "Authorization", "Cookie", "Proxy-Authorization", "X-Token" }, token_header = "X-Token" },
            { path = "/orders", headers = { ["x-tenant"] = "acme", authorization = "Bearer abc", cookie = "s=1",
                                            ["proxy-authorization"] = "Basic x", ["x-token"] = "Bearer t", ["x-other"] = "no" } },
            { name = "orders" })
check("api-headers-no-credentials", a.header_x_tenant[2][1] == "acme" and a.header_authorization == nil and a.header_cookie == nil
      and a.header_proxy_authorization == nil and a.header_x_token == nil and a.header_x_other == nil)
a = api_req({ api_body_fields = { "order.total", "order.currency", "priority", "tags", "customer", "missing.field" } },
            { path = "/orders", body = json.decode('{"order":{"total":250,"currency":"EUR"},"priority":true,"tags":["eu","b2b"],"customer":{"id":"c1"}}') },
            { name = "orders", route = "/orders" }, "POST")
check("api-post-body-fields", a.body_order_total[1] == "double" and a.body_order_total[2][1] == 250 and a.body_order_currency[2][1] == "EUR"
      and a.body_priority[1] == "boolean" and #a.body_tags[2] == 2 and a.body_customer == nil and a.body_missing_field == nil)
a = api_req({ api_actions = { GET = "view", DELETE = "delete" }, api_name = "orders" },
            { path = "/orders/42", captures = { id = "42" } }, { name = "orders-v2", route = "/orders/{id}" }, "DELETE")
check("api-actions-mapping", a.method[2][1] == "delete" and a.api_name[2][1] == "orders")
check("an unmapped method is sent as is", api_req({ api_actions = { GET = "view" } }, { path = "/" }, { name = "x" }, "PATCH").method[2][1] == "PATCH")
a = api_req({ api_actions = { GET = "view" }, api_query_parameters = { "id" },
              attribute_names = { method = "axiomatics.demo.actionId", path = "axiomatics.demo.resourceType", query_id = "axiomatics.demo.record.recordId" } },
            { path = "/records", query = { id = "7" } }, { name = "records" })
check("api-names-old-kong", a["axiomatics.demo.actionId"][2][1] == "view" and a["axiomatics.demo.resourceType"][2][1] == "/records"
      and a["axiomatics.demo.record.recordId"][2][1] == "7" and a.path == nil and a.query_id == nil)
check("older PDP answer format (Response.Decision)", h.decisions({ Response = { Decision = "Permit" } }, { resources[1] })[1] == "Permit")

-- tools/list answers: every list in the answer is filtered, and what can't be read is refused
local function keep(tools)  -- permits everything but "secret"
  local kept = {}
  for _, x in ipairs(tools) do if x.name ~= "secret" then kept[#kept + 1] = x end end
  return setmetatable(kept, json.array_mt)
end
local LIST = '{"jsonrpc":"2.0","id":1,"result":{"tools":[{"name":"ok"},{"name":"secret"}]}}'
local function hidden(body) local out = h.filter_tools(body, keep); return out and out:find('"ok"', 1, true) and not out:find("secret", 1, true) end
check("JSON list filtered", hidden(LIST) and json.decode(h.filter_tools(LIST, keep)).id == 1)
check("SSE list filtered, framing kept", hidden("event: message\ndata: " .. LIST .. "\n\n")
      and h.filter_tools("event: message\ndata: " .. LIST .. "\n\n", keep):match("^event: message\ndata: {[^\n]*}\n\n$"))
local note = '{"jsonrpc":"2.0","method":"notifications/message","params":{"n":12345678901234567890}}'
local out = h.filter_tools("data: " .. note .. "\n\ndata: " .. LIST .. "\n\n", keep)
check("SSE: a notification before the list", hidden("data: " .. note .. "\n\ndata: " .. LIST .. "\n\n") and out:find(note, 1, true))
out = h.filter_tools("id: 7\nretry: 10\ndata:\n\nid: 8\ndata: " .. LIST .. "\n\n", keep)
check("SSE: an empty event before the list; event ids left out", out and out:find('"ok"', 1, true) and not out:find("secret", 1, true)
      and not out:find("id: ", 1, true) and out:find("retry: 10", 1, true))
check("SSE: a list in each of two events", hidden("data: " .. LIST .. "\n\ndata: " .. LIST .. "\n\n"))
check("SSE: a list over several data lines", hidden("data: " .. LIST:gsub('"result":', '\ndata: "result":') .. "\n\n"))
check("SSE: CRLF, CR, a comment, no space, no final blank line", hidden(": hi\r\ndata:" .. LIST .. "\r\n\r\n")
      and hidden("data: " .. LIST .. "\r\r") and hidden("data: " .. LIST))
check("a byte order mark", hidden("\239\187\191" .. LIST))
for name, bad in pairs({ ["a batch"] = "[" .. LIST .. "]", ["not JSON"] = "data: {oops\n\n", ["HTML"] = "<html>secret</html>",
                         ["a good list, then not JSON"] = "data: " .. LIST .. "\n\ndata: {oops\n\n", ["compressed"] = "\31\139\8secret",
                         ["tools as an object"] = '{"id":1,"result":{"tools":{"a":{"name":"secret"}}}}', ["null"] = "null" }) do
  check("refused: " .. name, h.filter_tools(bad, keep) == nil)
end
local err = '{"jsonrpc":"2.0","id":1,"error":{"code":-32603,"message":"x"}}'
check("a JSON-RPC error passes unchanged", h.filter_tools(err, keep) == err)
check("an empty list stays a list", h.filter_tools('{"id":1,"result":{"tools":[]}}', keep):find('"tools":[]', 1, true))
check("decoded empty array stays an array", json.encode(json.decode('{"a":[]}')) == '{"a":[]}')

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
