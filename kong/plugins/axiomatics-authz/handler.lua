-- Axiomatics authorization for MCP, A2A, LLM and plain API traffic on Kong Gateway (3.4+, open source
-- and Enterprise; public PDK only, so the same code is meant for Konnect). Settings and assumptions:
-- docs/spec/connector-settings.md. ADS requests: docs/spec/attribute-model.md.
--
--   MCP  tools/call: tool_invocation on the tool and its arguments; retrieval tools also get the
--        caller's ADS filter in params._meta. A deny is a tool result with isError.
--        tools/list: only the tools whose tool_visibility decision is Permit.
--   A2A  every JSON-RPC call: a2a_invocation on agent, method and skill. A deny is a JSON-RPC error.
--   LLM  llm_invocation on the model; the tools offered to the model are filtered by tool_visibility.
--   API  any other request (modes: api): api_invocation on method, API name, route, path and the
--        listed path, query, header and body values. A deny is HTTP 403.
--
-- The plugin validates the bearer token itself (open source Kong's jwt plugin can't read a JWKS URL).
-- Anything but Permit, including a Permit with obligations, ADS being unreachable or slow, is a deny.
-- Decisions are logged through Kong's log plugins (an "axiomatics" field in each log entry).
--
-- tools/list is the one answer that must be changed after ADS has decided. Kong can't call ADS while
-- a response streams (no cosockets in body_filter), and a plugin with a `response` handler makes Kong
-- buffer every response of the route, ending streaming for tool calls and model answers. So for
-- tools/list only, the plugin fetches the upstream answer itself, filters it and answers.

local http = require "resty.http"
local pkey = require "resty.openssl.pkey"
local b64 = require "ngx.base64"
local ssl = require "ngx.ssl"

-- Our own cjson instance: decoded arrays stay arrays when encoded again (Kong's shared one is untouched).
local json = require("cjson.safe").new()
json.decode_array_with_array_mt(true)
json.encode_number_precision(16)
pcall(json.encode_escape_forward_slash, false)

local kong, ngx = kong, ngx
local ARRAY = json.array_mt
local XS = "http://www.w3.org/2001/XMLSchema#"

local AxiomaticsAuthz = { PRIORITY = 950, VERSION = "2.0.0" }  -- after cors (2000) and auth plugins

local function array(t) return setmetatable(t or {}, ARRAY) end
local function encode(v) return (json.encode(v)) end
local function present(v) return v ~= nil and v ~= ngx.null and tostring(v):match("%S") ~= nil end

local function is_array(t)
  if type(t) ~= "table" then return false end
  if getmetatable(t) == ARRAY then return true end
  local n = 0
  for _ in pairs(t) do n = n + 1 end
  return n > 0 and n == #t
end

local function contains(list, v)
  for _, x in ipairs(list or {}) do if x == v then return true end end
  return false
end

-- The names sent to ADS: the spec's, unless attribute_names / action_names change them.
local function attr(conf, key) return conf.attribute_names[key] or key end
local function act(conf, key) return conf.action_names[key] or key end

----------------------------------------------------------------------- values (spec section 4)

-- A JSON value's XACML kind. Numbers are double unless the setting says integer (integer_arguments).
local function kind(v, integer)
  local t = type(v)
  if t == "boolean" or t == "string" then return t end
  if t == "number" then
    if v ~= v or v == math.huge or v == -math.huge then return nil end
    if not integer then return "double" end
    return v == math.floor(v) and "integer" or nil
  end
  return nil  -- null, objects, nested lists
end

-- (type, values) for an attribute, or nil when the value guard drops it.
local function typed(value, integer)
  local items = type(value) == "table" and value or { value }
  if type(value) == "table" and not is_array(value) then return nil end
  if #items == 0 then return nil end
  local k
  for _, v in ipairs(items) do
    local kv = kind(v, integer)
    if not kv or (k and k ~= kv) then return nil end
    k = kv
  end
  local out = array()
  for i, v in ipairs(items) do out[i] = v end
  return k, out
end

----------------------------------------------------------------------- XACML (spec section 5)

-- attrs: ordered list of { name, value }; the first one identifies a resource in a MultiRequest.
-- integers: the attribute names to send as integer.
local function category(id, attrs, integers, mark_first)
  local out, first = array(), true
  for _, a in ipairs(attrs) do
    local t, vals = typed(a[2], integers and integers[a[1]])
    if t then
      local attribute = { AttributeId = a[1], Value = vals, DataType = XS .. t }
      if mark_first and first then attribute.IncludeInResult = true end
      out[#out + 1] = attribute
    end
    first = false
  end
  return { Id = id, Attribute = out }
end

-- action_attrs: more action attributes after the action's name (an API call's method).
local function xacml(conf, who, action, resources, integers, action_attrs)
  local multi = #resources > 1
  local acts = { { conf.action_attribute, action } }
  for _, a in ipairs(action_attrs or {}) do acts[#acts + 1] = a end
  local req = {
    AccessSubject = array({ category("c0", who.subject) }),
    Action = array({ category("c1", acts) }),
    Resource = array(),
  }
  for i, r in ipairs(resources) do req.Resource[i] = category("c" .. (i + 1), r, integers, multi) end
  if #who.environment > 0 then req.Environment = array({ category("ce", who.environment) }) end
  if multi then
    local refs = array()
    for i = 1, #resources do
      local ids = array({ "c0", "c1", "c" .. (i + 1) })
      if req.Environment then ids[#ids + 1] = "ce" end
      refs[i] = { ReferenceId = ids }
    end
    req.MultiRequests = { RequestReference = refs }
  end
  return { Request = req }
end

-- The CAQ (reverse query) request for retrieval: subject and environment flattened.
local function caq(conf, who)
  local provided = array()
  for _, list in ipairs({ who.subject, who.environment }) do
    for _, a in ipairs(list) do
      local v = a[2]
      provided[#provided + 1] = { attribute = a[1], values = type(v) == "table" and array(v) or array({ v }) }
    end
  end
  provided[#provided + 1] = { attribute = conf.action_attribute, values = array({ act(conf, "retrieval") }) }
  return { providedAttributes = provided, mockedAttributes = array(), pdpDecisionSet = array({ "PERMIT" }),
           excludeIndeterminate = false, contextType = "NONE" }
end

-- A Permit with obligations is a deny: the plugin carries out none (XACML: unknown obligations deny).
local function decision(result)
  local d = type(result) == "table" and result.Decision
  if d == "Permit" and type(result.Obligations) == "table" and #result.Obligations > 0 then return "Deny" end
  if d == "Permit" or d == "Deny" or d == "NotApplicable" then return d end
  return "Indeterminate"
end

-- Results carry the IncludeInResult attribute (anywhere inside): match a resource by its identifier.
local function echoes(node, id)
  if type(node) ~= "table" then return false end
  for k, v in pairs(node) do
    if k == "Value" then
      if v == id or (type(v) == "table" and contains(v, id)) then return true end
    elseif type(v) == "table" and echoes(v, id) then
      return true
    end
  end
  return false
end

-- Decisions in the order of resources; Indeterminate where ADS gave no usable answer.
local function decisions(response, resources)
  local out = {}
  for i = 1, #resources do out[i] = "Indeterminate" end
  local results = type(response) == "table" and response.Response
  if type(results) == "table" and results.Decision then results = { results } end  -- older PDPs: one object
  if type(results) ~= "table" or #results == 0 then return out end
  if #resources == 1 then
    out[1] = decision(results[1])
    return out
  end
  for i, r in ipairs(resources) do
    local found
    for _, res in ipairs(results) do  -- an identifier listed twice: Permit only if all its results are
      if (found == nil or found == "Permit") and echoes(res, r[1] and r[1][2]) then found = decision(res) end
    end
    out[i] = found or out[i]
  end
  return out
end

----------------------------------------------------------------------- ADS

local CERTS = setmetatable({}, { __mode = "k" })  -- parsed mTLS certificate and key per settings table

local function ads_token(conf)
  local key = "axio:ads-token:" .. conf.pdp_token_url .. "|" .. conf.pdp_client_id
  return kong.cache:get(key, nil, function()
    local res, err = http.new():request_uri(conf.pdp_token_url, {
      method = "POST", headers = { ["Content-Type"] = "application/x-www-form-urlencoded" },
      body = ngx.encode_args({ grant_type = "client_credentials", client_id = conf.pdp_client_id,
                               client_secret = conf.pdp_client_secret, scope = conf.pdp_scope }) })
    local doc = res and res.status == 200 and json.decode(res.body)
    if type(doc) ~= "table" or not doc.access_token then
      return nil, "ADS token: " .. tostring(err or (res and res.status))
    end
    return doc.access_token, nil, math.max((tonumber(doc.expires_in) or 300) - 30, 10)
  end)
end

local function ads_options(conf, body)
  local headers = { ["Content-Type"] = "application/json", ["Accept"] = "application/json" }
  if conf.pdp_auth == "basic" then
    headers["Authorization"] = "Basic " .. ngx.encode_base64(conf.pdp_username .. ":" .. conf.pdp_password)
  elseif conf.pdp_auth == "header" then
    headers[conf.pdp_header_name] = conf.pdp_header_value
  elseif conf.pdp_auth == "client_credentials" then
    local token, err = ads_token(conf)
    if not token then return nil, err end
    headers["Authorization"] = "Bearer " .. token
  end
  local opts = { method = "POST", body = body, headers = headers }
  if conf.pdp_client_cert then
    local c = CERTS[conf]
    if not c then
      c = { cert = assert(ssl.parse_pem_cert(conf.pdp_client_cert)), key = assert(ssl.parse_pem_priv_key(conf.pdp_client_key)) }
      CERTS[conf] = c
    end
    opts.ssl_client_cert, opts.ssl_client_priv_key = c.cert, c.key
  end
  return opts
end

local function ads_once(conf, path, body)
  local opts, err = ads_options(conf, body)
  if not opts then kong.log.warn(err, "; denying"); return 0, nil end
  local httpc = http.new()
  httpc:set_timeout(conf.timeout_ms)
  local res
  res, err = httpc:request_uri((conf.pdp_url:gsub("/+$", "")) .. path, opts)
  if not res then
    kong.log.warn("ADS ", path, " unavailable (", err, "); denying")
    return 0, nil
  end
  local doc = res.status == 200 and json.decode(res.body) or nil
  if type(doc) ~= "table" then
    kong.log.warn("ADS ", path, " answered ", res.status)
    return res.status, nil
  end
  return 200, doc
end

-- ADS's queries are read-only, so one retry on a server error is safe (ADS 26.2.0-preview can fail
-- concurrent CAQ requests with a ConcurrentModificationException, HTTP 500).
local function ads_call(conf, path, body)
  local status, doc = ads_once(conf, path, body)
  if not doc and status >= 500 then status, doc = ads_once(conf, path, body) end
  return status, doc
end

-- One ADS call, from the decision cache when that's on (never kept past the token's expiry).
local function ads(conf, who, path, request)
  local body = encode(request)
  local ttl = math.min(conf.decision_cache_seconds, (who.exp or 0) - ngx.time())
  if ttl < 1 then return ads_call(conf, path, body) end
  local status = "cached"
  local doc = kong.cache:get("axio:decision:" .. ngx.md5(path .. body), { ttl = ttl }, function()
    local s, d = ads_call(conf, path, body)
    status = s
    if not d then return nil, "no answer" end  -- not cached
    return d
  end)
  return status, doc
end

----------------------------------------------------------------------- decision log

-- The request as logged: the token (token_attribute) replaced, in XACML and CAQ requests alike.
local function redacted(conf, request)
  if not conf.token_attribute or type(request) ~= "table" then return request end
  local copy = json.decode(json.encode(request))
  local function walk(node)
    if type(node) ~= "table" then return end
    if node.AttributeId == conf.token_attribute then node.Value = { "[redacted]" } end
    if node.attribute == conf.token_attribute then node.values = { "[redacted]" } end
    for _, v in pairs(node) do walk(v) end
  end
  walk(copy)
  return copy
end

local function log_entry(conf, entry, request, status, response)
  if conf.decision_log == "off" then return end
  if conf.decision_log == "full" then
    entry.request, entry.status, entry.response = redacted(conf, request), status, response
  end
  local entries = kong.ctx.plugin.log or {}
  entries[#entries + 1] = entry
  kong.ctx.plugin.log = entries
  kong.log.set_serialize_value("axiomatics", entries)
end

local function decide(conf, who, point, resources, integers, action_attrs)
  local action = act(conf, point)
  local request = xacml(conf, who, action, resources, integers, action_attrs)
  local status, doc = ads(conf, who, "/authorize", request)
  local out = decisions(doc, resources)
  local ids = {}
  for i, r in ipairs(resources) do ids[i] = r[1] and r[1][2] end
  log_entry(conf, { endpoint = "authorize", action = action, agent_id = who.agent, resources = ids, decisions = out },
            request, status, doc)
  return out
end

----------------------------------------------------------------------- answers

local function respond(status, doc)
  return kong.response.exit(status, encode(doc), { ["Content-Type"] = "application/json" })
end

local function unauthorized(why)
  kong.log.info("token rejected: ", why)
  return kong.response.exit(401, '{"message":"Unauthorized"}',
    { ["Content-Type"] = "application/json", ["WWW-Authenticate"] = 'Bearer error="invalid_token"' })
end

-- MCP: a denied tool call is a tool result with isError (MCP's tool execution error; the model reads it).
local function deny_tool(id, message, d)
  return respond(200, { jsonrpc = "2.0", id = id, result = {
    content = array({ { type = "text", text = message } }), isError = true,
    _meta = { ["axiomatics.com/decision"] = d or "Indeterminate" } } })
end

-- A2A, and JSON-RPC that isn't allowed here: a JSON-RPC error.
local function deny_rpc(id, message, d)
  local err = { code = -32001, message = message }
  if d then err.data = { decision = d } end
  return respond(200, { jsonrpc = "2.0", id = id, error = err })
end

local function deny_llm(status, code, message)
  return respond(status, { error = { code = code, type = "permission_error", message = message } })
end

local function deny_api(d)
  return respond(403, { error = "forbidden", decision = d or "Indeterminate" })
end

----------------------------------------------------------------------- identity

local function discover_jwks(issuer)
  return kong.cache:get("axio:jwks-url:" .. issuer, { ttl = 3600 }, function()
    local res, err = http.new():request_uri((issuer:gsub("/+$", "")) .. "/.well-known/openid-configuration")
    local doc = res and res.status == 200 and json.decode(res.body)
    if type(doc) ~= "table" or type(doc.jwks_uri) ~= "string" then return nil, "discovery failed: " .. tostring(err or (res and res.status)) end
    return doc.jwks_uri
  end)
end

local function jwks(url, refresh)
  local key = "axio:jwks:" .. url
  if refresh then kong.cache:invalidate_local(key) end
  return kong.cache:get(key, { ttl = 300, neg_ttl = 10 }, function()
    local res, err = http.new():request_uri(url, { method = "GET" })
    local doc = res and res.status == 200 and json.decode(res.body)
    if type(doc) ~= "table" or type(doc.keys) ~= "table" then return nil, "JWKS unavailable: " .. tostring(err or (res and res.status)) end
    local keys = {}
    for _, k in ipairs(doc.keys) do
      if type(k) == "table" and k.kty == "RSA" then keys[k.kid or "_"] = encode(k) end
    end
    return keys
  end)
end

local PKEYS = setmetatable({}, { __mode = "v" })  -- parsed public keys per worker

local function verify(token, conf)
  local h64, p64, s64 = token:match("^([%w_-]+)%.([%w_-]+)%.([%w_-]+)$")
  if not h64 then return nil, "malformed token" end
  local header, claims = json.decode(b64.decode_base64url(h64) or ""), json.decode(b64.decode_base64url(p64) or "")
  local sig = b64.decode_base64url(s64)
  if type(header) ~= "table" or type(claims) ~= "table" or not sig then return nil, "malformed token" end
  if not contains(conf.algorithms, header.alg) then return nil, "algorithm " .. tostring(header.alg) .. " not accepted" end
  if conf.require_typ and not (tostring(header.typ):lower():match("^at%+jwt$") or tostring(header.typ):lower() == "application/at+jwt") then
    return nil, "not an access token (typ)"
  end
  -- The issuer is checked before its keys are fetched, so a token can't point us at any JWKS.
  if not contains(conf.issuer, claims.iss) then return nil, "issuer not accepted" end

  local url, err = conf.jwks_url
  if not url then url, err = discover_jwks(claims.iss) end
  if not url then return nil, err end
  local keys
  keys, err = jwks(url)
  if not keys then return nil, err end
  local kid = header.kid or "_"
  if not keys[kid] then  -- a rotated key: fetch the JWKS again once
    keys, err = jwks(url, true)
    if not (keys and keys[kid]) then return nil, err or ("unknown key " .. kid) end
  end
  local jwk = keys[kid]
  local pk = PKEYS[jwk]
  if not pk then
    pk, err = pkey.new(jwk, { format = "JWK" })
    if not pk then return nil, "bad key: " .. tostring(err) end
    PKEYS[jwk] = pk
  end
  if not pk:verify(sig, h64 .. "." .. p64, "sha256") then return nil, "bad signature" end

  local now, leeway = ngx.time(), conf.leeway_seconds
  if type(claims.exp) ~= "number" or claims.exp + leeway < now then return nil, "expired" end
  if type(claims.nbf) == "number" and claims.nbf - leeway > now then return nil, "not yet valid" end
  local auds = type(claims.aud) == "table" and claims.aud or { claims.aud }
  for _, a in ipairs(auds) do
    if contains(conf.audiences, a) then return claims end
  end
  return nil, "audience not accepted"
end

local ENTRA = { user = "oid", agents = { "azp", "appid" }, scopes = { "scp" }, requires = "scp" }

local function claim_at(claims, path)
  local v = claims
  for part in path:gmatch("[^%.]+") do
    if type(v) ~= "table" then return nil end
    v = v[part]
  end
  return v
end

local CONVERT = { string = tostring, double = tonumber, integer = function(v) local n = tonumber(v); return n and math.floor(n) == n and n or nil end,
                  boolean = function(v) if v == true or v == "true" then return true elseif v == false or v == "false" then return false end end }

-- Token claims to subject and environment attributes, as ordered { name, value } lists.
local function subject(claims, conf, token)
  local p = conf.identity_preset == "entra" and ENTRA or
    { user = conf.user_claim, agents = conf.agent_claims, scopes = conf.scope_claims, requires = conf.user_requires_claim }
  local s, env = {}, {}
  local agent
  for _, c in ipairs(p.agents) do
    if present(claims[c]) then agent = tostring(claims[c]); break end
  end
  local user = claims[p.user]
  if present(user) and tostring(user) ~= agent and (not p.requires or present(claims[p.requires])) then
    s[#s + 1] = { attr(conf, "user_id"), tostring(user) }
  end
  if agent then s[#s + 1] = { attr(conf, "agent_id"), agent } end
  for _, c in ipairs(p.scopes) do
    local v, list = claims[c], {}
    if type(v) == "table" then
      for _, x in ipairs(v) do list[#list + 1] = tostring(x) end
    elseif present(v) then
      for x in tostring(v):gmatch("%S+") do list[#list + 1] = x end
    end
    if #list > 0 then s[#s + 1] = { attr(conf, "scopes"), list }; break end
  end
  if type(claims.act) == "table" and present(claims.act.sub) then s[#s + 1] = { attr(conf, "actor_id"), tostring(claims.act.sub) } end
  local paths = {}
  for path in pairs(conf.extra_claims) do paths[#paths + 1] = path end
  table.sort(paths)
  for _, path in ipairs(paths) do  -- target: "attribute" or "attribute:type"
    local name, ty = conf.extra_claims[path]:match("^([^:]+):?(%a*)$")
    local v = claim_at(claims, path)
    if ty ~= "" and v ~= nil then v = CONVERT[ty] and CONVERT[ty](v) end
    if v ~= nil and name then s[#s + 1] = { name, v } end
  end
  if conf.token_attribute and token then s[#s + 1] = { conf.token_attribute, token } end
  if present(claims.txn) then env[#env + 1] = { attr(conf, "transaction_id"), tostring(claims.txn) } end
  return { subject = s, environment = env, agent = agent, exp = claims.exp }
end

----------------------------------------------------------------------- MCP

-- One message of a tools/list answer with its tools filtered by keep(tools). Returns the message and
-- whether it changed, or nil when it can't be read as one (a batch, tools that aren't a list).
local function filter_message(doc, keep)
  if type(doc) ~= "table" or is_array(doc) then return nil end
  local tools = type(doc.result) == "table" and doc.result.tools
  if not tools then return doc, false end  -- a notification, a server request, an error
  if type(tools) ~= "table" or (next(tools) ~= nil and not is_array(tools)) then return nil end
  doc.result.tools = keep(tools)
  return doc, true
end

-- A tools/list answer, JSON or server-sent events, with every tool list in it filtered. An event
-- stream may hold other messages and empty events before the list, and an event's data may span
-- lines. Returns nil when any message can't be read, so no list gets through unfiltered. Event ids
-- are left out: the answer is complete, and resuming the stream (GET) would return it unfiltered.
local function filter_tools(body, keep)
  body = body:gsub("^\239\187\191", "")  -- byte order mark
  local doc = json.decode(body)
  if doc ~= nil then
    local message, changed = filter_message(doc, keep)
    return message and (changed and encode(message) or body)
  end
  local out, data, first, readable = {}, {}, nil, true
  local function dispatch()
    local text = table.concat(data, "\n")
    if text:match("%S") then
      local message, changed = filter_message(json.decode(text), keep)
      if not message then readable = false; return end
      out[first] = "data: " .. (changed and encode(message) or text:gsub("\n", "\ndata: ")) .. "\n"
    elseif first then
      out[first] = "data:\n"
    end
    data, first = {}, nil
  end
  for line, eol in body:gmatch("([^\r\n]*)(\r?\n?)") do
    local field, value = line:match("^([^:]*):? ?(.*)$")
    if line == "" then
      dispatch()
      if not readable then return nil end
      out[#out + 1] = eol
    elseif field == "data" then
      data[#data + 1] = value
      if not first then out[#out + 1] = ""; first = #out end
    elseif field == "" or field == "event" or field == "retry" then
      out[#out + 1] = line .. eol
    elseif field ~= "id" then
      return nil  -- neither JSON nor server-sent events
    end
  end
  return table.concat(out)
end

local HOP = { ["host"] = true, ["content-length"] = true, ["connection"] = true, ["keep-alive"] = true,
              ["transfer-encoding"] = true, ["upgrade"] = true, ["te"] = true, ["trailer"] = true,
              ["accept-encoding"] = true, ["proxy-connection"] = true }

-- tools/list: fetch the upstream answer here (see the top of the file), keep the permitted tools.
local function tools_list(conf, who, raw)
  local svc = kong.router.get_service()
  local headers = {}
  for k, v in pairs(kong.request.get_headers()) do
    if not HOP[k:lower()] then headers[k] = v end
  end
  local default = (svc.protocol == "https" and 443 or 80)
  headers["Host"] = svc.port == default and svc.host or (svc.host .. ":" .. svc.port)
  local httpc = http.new()
  httpc:set_timeout(conf.upstream_timeout_ms)
  local res, err = httpc:request_uri(svc.protocol .. "://" .. svc.host .. ":" .. svc.port .. (ngx.var.upstream_uri or svc.path or "/"),
    { method = "POST", body = raw, headers = headers })
  if not res then
    kong.log.err("tools/list upstream failed: ", err)
    return respond(502, { message = "An invalid response was received from the upstream server" })
  end
  local out = {}
  for k, v in pairs(res.headers) do
    if not HOP[k:lower()] then out[k] = v end
  end
  local body = res.body or ""
  if res.status < 200 or res.status > 299 or not body:match("%S") then
    return kong.response.exit(res.status, body, out)  -- an error or nothing: no list
  end
  body = filter_tools(body, function(tools)
    local named, resources, kept = {}, {}, array()
    for _, t in ipairs(tools) do  -- a tool without a name can't be decided on: left out
      if type(t) == "table" and type(t.name) == "string" then
        named[#named + 1], resources[#resources + 1] = t, { { attr(conf, "tool_name"), t.name } }
      end
    end
    local d = #named > 0 and decide(conf, who, "tool_visibility", resources)
    for i, t in ipairs(named) do
      if d[i] == "Permit" then kept[#kept + 1] = t end
    end
    return kept
  end)
  if not body then
    kong.log.err("tools/list: the MCP server's answer can't be read, so it can't be filtered; refused")
    return respond(502, { message = "An invalid response was received from the upstream server" })
  end
  return kong.response.exit(res.status, body, out)
end

local function mcp(conf, who, rpc, raw)
  if rpc.method == "tools/list" then return tools_list(conf, who, raw) end
  if rpc.method ~= "tools/call" then return end  -- initialize, ping, notifications...: no decision
  local params = type(rpc.params) == "table" and rpc.params or {}
  local tool, id_name = params.name, attr(conf, "tool_name")
  local resource, integers = { { id_name, tool } }, {}
  if type(params.arguments) == "table" and not is_array(params.arguments) then
    local names = {}
    for k in pairs(params.arguments) do
      if k ~= id_name then names[#names + 1] = k end  -- no impersonating the identifier
    end
    table.sort(names)
    for _, k in ipairs(names) do
      resource[#resource + 1] = { k, params.arguments[k] }
      integers[k] = contains(conf.integer_arguments, tostring(tool) .. "." .. k) or contains(conf.integer_arguments, "*." .. k)
    end
  end
  local d = decide(conf, who, "tool_invocation", { resource }, integers)[1]
  if d ~= "Permit" then return deny_tool(rpc.id, "Not authorized to call tool " .. tostring(tool), d) end
  if not contains(conf.retrieval_tools, tool) then return end

  -- RAG: ask ADS which documents this caller may read, and hand the filter to the MCP server.
  local request = caq(conf, who)
  local status, constraint = ads(conf, who, "/authorization/constraints", request)
  log_entry(conf, { endpoint = "authorization/constraints", action = act(conf, "retrieval"), agent_id = who.agent,
                    resources = { tool }, constraint = constraint ~= nil },
            request, status, constraint)
  if not constraint then return deny_tool(rpc.id, "Retrieval constraint unavailable", nil) end
  params._meta = type(params._meta) == "table" and params._meta or {}
  params._meta[conf.constraint_meta_key] = constraint
  rpc.params = params
  kong.service.request.set_raw_body(encode(rpc))
end

----------------------------------------------------------------------- A2A

local function a2a(conf, who, rpc)
  local agent = conf.agent_name or (kong.router.get_service() or {}).name or ""
  local resource = { { attr(conf, "agent_name"), agent }, { attr(conf, "method"), rpc.method or "" } }
  local msg = type(rpc.params) == "table" and rpc.params.message
  local meta = type(msg) == "table" and msg.metadata
  if type(meta) == "table" then
    for _, k in ipairs(conf.skill_keys) do
      if type(meta[k]) == "string" then resource[#resource + 1] = { attr(conf, "skill"), meta[k] }; break end
    end
  end
  local d = decide(conf, who, "a2a_invocation", { resource })[1]
  if d ~= "Permit" then return deny_rpc(rpc.id, "Not authorized to call " .. agent, d) end
end

----------------------------------------------------------------------- LLM

local function llm(conf, who, req)
  local d = decide(conf, who, "llm_invocation", { { { attr(conf, "model"), req.model or "" } } })[1]
  if d ~= "Permit" then return deny_llm(403, "axio_denied", "Not authorized to use this model") end
  local tools = req.tools
  if type(tools) ~= "table" or #tools == 0 then return end
  -- Which tools may the model be offered? (Chat Completions nests the name in "function".)
  local resources = {}
  for i, t in ipairs(tools) do
    local fn = type(t["function"]) == "table" and t["function"] or t
    resources[i] = { { attr(conf, "tool_name"), fn.name or "" } }
  end
  local visible = decide(conf, who, "tool_visibility", resources)
  local kept = array()
  for i, t in ipairs(tools) do
    if visible[i] == "Permit" then kept[#kept + 1] = t end
  end
  if #kept == #tools then return end
  if #kept == 0 then
    req.tools, req.tool_choice = nil, nil
  else
    req.tools = kept
  end
  kong.service.request.set_raw_body(encode(req))
end

----------------------------------------------------------------------- API (spec section 9)

local CREDENTIALS = { authorization = true, ["proxy-authorization"] = true, cookie = true }

-- An attribute name from a name the API chose: a prefix, and any character but a letter, a digit or
-- _ becomes _ (one _ per character, also for a multi-byte UTF-8 one).
local function api_attr(prefix, raw)
  return prefix .. (tostring(raw):gsub("[%z\1-\127\194-\244][\128-\191]*", function(c)
    return (#c == 1 and c:match("^[%w_]$")) and c or "_"
  end))
end

-- A path's segments, without leading and trailing slashes ("/a/b/" is { "a", "b" }).
local function segments(path)
  local out = {}
  for seg in ((path:gsub("^/+", ""):gsub("/+$", "")) .. "/"):gmatch("([^/]*)/") do out[#out + 1] = seg end
  return out
end

-- Kong routes have no templates, but a regex path made of literal text and named groups is one in
-- disguise: "~/orders/(?<id>[^/]+)$" is "/orders/{id}". Anything else regex has none.
local function template(p)
  local t = p:sub(2):gsub("^%^", ""):gsub("%$$", "")
  t = t:gsub("%(%?P?<([%a_][%w_]*)>[^()]*%)", "{%1}")
  if t:gsub("{[%a_][%w_]*}", ""):find("[%^%$%.%*%+%?%(%)%[%]{}|\\]") then return nil end
  return t
end

-- The matched route path, as Kong matches it (regex paths first, anchored; then the longest prefix):
-- its template (regex paths), and the API's path: without the route's prefix when the route strips
-- it, as the upstream sees it relative to the service. A regex path's match is never stripped here.
local function route_of(paths, strip, path)
  local base = ""
  for _, p in ipairs(paths or {}) do
    if p:sub(1, 1) == "~" then
      if ngx.re.find(path, p:sub(2), "ajo") then return template(p), path end
    elseif #p > #base and path:sub(1, #p) == p then
      base = p
    end
  end
  if not strip or base == "" then return nil, path end
  local rest = path:sub(#base + 1)
  return nil, rest:sub(1, 1) == "/" and rest or "/" .. rest
end

local function body_field(body, dotted)
  for part in dotted:gmatch("[^%.]+") do
    if type(body) ~= "table" or is_array(body) or body[part] == nil then return nil end
    body = body[part]
  end
  return body
end

-- The resource of an API call. req: method, path (the API's), query, headers (lower-case names),
-- body (decoded JSON or nil), captures (named route captures); api: name, route.
-- Later values of a name replace earlier ones (a configured segment wins over a route capture).
local function api_resource(conf, req, api)
  local res, at = {}, {}
  local function put(name, value)
    if value == nil then return end
    if at[name] then res[at[name]][2] = value else res[#res + 1] = { name, value }; at[name] = #res end
  end
  put(attr(conf, "api_name"), conf.api_name or api.name or "")
  put(attr(conf, "route"), api.route)
  put(attr(conf, "path"), req.path)
  local names = {}
  for k in pairs(req.captures or {}) do if type(k) == "string" then names[#names + 1] = k end end
  table.sort(names)
  for _, k in ipairs(names) do put(attr(conf, api_attr("path_", k)), req.captures[k]) end
  local segs, positions = segments(req.path), {}
  for pos in pairs(conf.api_path_segments or {}) do positions[#positions + 1] = pos end
  table.sort(positions)
  for _, pos in ipairs(positions) do
    local n = tonumber(pos)
    if n and n >= 1 and n <= #segs then put(attr(conf, api_attr("path_", conf.api_path_segments[pos])), segs[n]) end
  end
  for _, k in ipairs(conf.api_query_parameters or {}) do
    local v = (req.query or {})[k]
    if type(v) == "table" then  -- repeated: a list; a parameter without a value is ""
      local list = {}
      for i, x in ipairs(v) do list[i] = x == true and "" or tostring(x) end
      v = list
    elseif v ~= nil then
      v = v == true and "" or tostring(v)
    end
    put(attr(conf, api_attr("query_", k)), v)
  end
  local token_header = (conf.token_header or "Authorization"):lower()
  for _, k in ipairs(conf.api_headers or {}) do
    local name = k:lower()
    if not CREDENTIALS[name] and name ~= token_header then put(attr(conf, api_attr("header_", name)), (req.headers or {})[name]) end
  end
  for _, k in ipairs(conf.api_body_fields or {}) do put(attr(conf, api_attr("body_", k)), body_field(req.body, k)) end
  return res
end

local function api(conf, who, body)
  local route = kong.router.get_route() or {}
  local tmpl, path = route_of(route.paths, route.strip_path, kong.request.get_path())
  local method = kong.request.get_method()
  local headers = {}
  for k, v in pairs(kong.request.get_headers()) do headers[k:lower()] = v end
  local req = { path = path, query = kong.request.get_query(), headers = headers, body = body,
                captures = kong.request.get_uri_captures().named }
  local resource = api_resource(conf, req, { name = (kong.router.get_service() or {}).name, route = tmpl })
  local d = decide(conf, who, "api_invocation", { resource }, nil,
                   { { attr(conf, "method"), conf.api_actions[method] or method } })[1]
  if d ~= "Permit" then return deny_api(d) end
end

----------------------------------------------------------------------- phases

local MCP_METHODS = { initialize = true, ping = true }
-- MCP 2.x clients also send server/discover and subscriptions/listen.
local MCP_PREFIXES = { "tools/", "resources/", "prompts/", "notifications/", "completion/", "logging/",
                       "roots/", "sampling/", "elicitation/", "server/", "subscriptions/" }

-- Which modes apply to this service: conf.modes, or nil when service_tag is set and the service
-- doesn't carry it (the plugin then does nothing). "<tag>-mcp", "-a2a", "-llm", "-api" narrow the modes.
local function modes_for(conf, tags)
  if not conf.service_tag then return conf.modes end
  local on, tagged, prefix = false, {}, conf.service_tag .. "-"
  for _, t in ipairs(tags or {}) do
    if t == conf.service_tag then
      on = true
    elseif t:sub(1, #prefix) == prefix and contains({ "mcp", "a2a", "llm", "api" }, t:sub(#prefix + 1)) then
      on = true
      tagged[#tagged + 1] = t:sub(#prefix + 1)
    end
  end
  if not on then return nil end
  return #tagged > 0 and tagged or conf.modes
end

-- Which kind of traffic a request body is (docs/spec/connector-settings.md, "What the service carries").
local function kind_of(body)
  if type(body) ~= "table" or is_array(body) then return nil end
  if body.jsonrpc == nil then return "llm" end
  local m = body.method
  if m == nil then return "mcp" end  -- a client's answer to a server request (MCP sampling, elicitation)
  if type(m) ~= "string" then return nil end
  if MCP_METHODS[m] then return "mcp" end
  for _, p in ipairs(MCP_PREFIXES) do
    if m:sub(1, #p) == p then return "mcp" end
  end
  return "a2a"
end

-- Which point a request is, among the service's modes (spec section 9); nil: not one of them.
-- With api on too, only a JSON object with model and messages or input is a model call.
local function classify(body, modes)
  local k = kind_of(body)
  if (k == "mcp" or k == "a2a") and contains(modes, k) then return k end
  local api_on = contains(modes, "api")
  if k == "llm" and contains(modes, "llm") and
     (not api_on or (body.model ~= nil and (body.messages ~= nil or body.input ~= nil))) then
    return "llm"
  end
  return api_on and "api" or nil
end

function AxiomaticsAuthz:access(conf)
  local method = kong.request.get_method()
  if method == "OPTIONS" then return end  -- CORS preflight (the cors plugin answers it)
  local modes = modes_for(conf, (kong.router.get_service() or {}).tags)
  if not modes then return end  -- service_tag set, and this service doesn't opt in
  local auth = kong.request.get_header(conf.token_header)
  local token = type(auth) == "string" and auth:match("^[Bb]earer%s+(%S+)$")
  if not token then return unauthorized("no bearer token") end
  local claims, err = verify(token, conf)
  if not claims then return unauthorized(err) end
  local who = subject(claims, conf, token)
  if #conf.allowed_clients > 0 and not contains(conf.allowed_clients, who.agent) then
    return unauthorized("client " .. tostring(who.agent) .. " not allowed")
  end
  -- Without api mode, other methods get no decision (MCP streams, agent cards, session deletes).
  if method ~= "POST" and not contains(modes, "api") then return end

  local raw = kong.request.get_raw_body()
  local body = raw and json.decode(raw)
  local point = classify(body, modes)
  if not point then
    if is_array(body) then return deny_rpc(ngx.null, "JSON-RPC batches are not supported", nil) end
    local k = kind_of(body)
    if not k then return respond(400, { message = "The request body is not JSON" }) end
    if k == "llm" then return deny_llm(403, "axio_denied", "This kind of request is not allowed here") end
    return deny_rpc(body.id, "This kind of request is not allowed here", nil)
  end
  if point == "mcp" then return mcp(conf, who, body, raw) end
  if point == "a2a" then return a2a(conf, who, body) end
  if point == "llm" then return llm(conf, who, body) end
  return api(conf, who, body)
end

-- For unit tests (spec/handler_test.lua): the pure parts.
AxiomaticsAuthz._test = { typed = typed, xacml = xacml, caq = caq, decisions = decisions, subject = subject,
                          kind_of = kind_of, modes_for = modes_for, filter_tools = filter_tools, json = json,
                          classify = classify, api_attr = api_attr, template = template, route_of = route_of,
                          api_resource = api_resource, redacted = redacted }

return AxiomaticsAuthz
