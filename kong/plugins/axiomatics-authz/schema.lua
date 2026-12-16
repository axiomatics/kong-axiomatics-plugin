-- Settings of the axiomatics-authz plugin. The same settings, names and defaults as every Axiomatics
-- gateway plugin: docs/spec/connector-settings.md.
local typedefs = require "kong.db.schema.typedefs"

local function strings(default) return { type = "array", elements = { type = "string" }, default = default or {} } end
local function secret() return { type = "string", encrypted = true, referenceable = true } end
local function one_of(default, values) return { type = "string", default = default, one_of = values } end
local function when(field, value, required)
  return { conditional = { if_field = field, if_match = { eq = value },
                           then_field = required, then_match = { required = true } } }
end

return {
  name = "axiomatics-authz",
  fields = {
    { consumer = typedefs.no_consumer },
    { protocols = typedefs.protocols_http },
    { config = {
        type = "record",
        fields = {
          -- Which kinds of traffic to authorize; each request is recognised by its body. "api": any
          -- other request is a plain API call (not on by default).
          { modes = { type = "set", elements = { type = "string", one_of = { "mcp", "a2a", "llm", "api" } },
                      default = { "mcp", "a2a", "llm" }, len_min = 1 } },
          -- Opt-in by service tag (for one global plugin instance): only services tagged with this,
          -- or with "<tag>-mcp", "-a2a", "-llm", "-api" (which also narrow modes), are authorized.
          { service_tag = { type = "string" } },

          -- ADS: where, how to authenticate, how long to wait, how long to keep a decision.
          { pdp_url = { type = "string", required = true } },
          { pdp_auth = one_of("basic", { "none", "basic", "header", "client_credentials" }) },
          { pdp_username = { type = "string" } },
          { pdp_password = secret() },
          { pdp_header_name = { type = "string" } },
          { pdp_header_value = secret() },
          { pdp_token_url = { type = "string" } },
          { pdp_client_id = { type = "string" } },
          { pdp_client_secret = secret() },
          { pdp_scope = { type = "string" } },
          { pdp_client_cert = secret() },   -- PEM, optional mTLS
          { pdp_client_key = secret() },    -- PEM
          { timeout_ms = { type = "integer", default = 5000, gt = 0 } },
          { decision_cache_seconds = { type = "integer", default = 0, between = { 0, 3600 } } },

          -- The caller's token, validated here (as the SDK's JwtVerification).
          { token_header = { type = "string", default = "Authorization" } },  -- "Bearer <token>"
          { issuer = { type = "array", elements = { type = "string" }, required = true, len_min = 1 } },
          { audiences = { type = "array", elements = { type = "string" }, required = true, len_min = 1 } },
          { jwks_url = { type = "string" } },    -- default: discovered from the issuer
          { leeway_seconds = { type = "integer", default = 30, between = { 0, 300 } } },
          { algorithms = { type = "set", elements = { type = "string", one_of = { "RS256" } }, default = { "RS256" } } },
          { require_typ = { type = "boolean", default = false } },  -- only "at+jwt" access tokens
          { allowed_clients = strings() },

          -- Claims to subject attributes: "generic" uses the four claim settings below (their defaults
          -- are the generic mapping); "entra" replaces them with Entra's (oid, azp/appid, scp, scp).
          { identity_preset = one_of("generic", { "generic", "entra" }) },
          { user_claim = { type = "string", default = "sub" } },
          { agent_claims = strings({ "client_id", "azp", "cid" }) },
          { scope_claims = strings({ "scope", "scp" }) },
          { user_requires_claim = { type = "string" } },
          { extra_claims = { type = "map", keys = { type = "string" }, values = { type = "string" }, default = {} } },
          -- Also send the verified token itself as this subject attribute (e.g. "user.jwt"), for ADS
          -- domains that read claims with ADS's JWT parser connector. Off by default: it is a credential.
          { token_attribute = { type = "string" } },

          -- Names sent to ADS: only the ones to change (defaults: docs/spec/attribute-model.md).
          { attribute_names = { type = "map", keys = { type = "string" }, values = { type = "string" }, default = {} } },
          { action_names = { type = "map", keys = { type = "string" }, values = { type = "string" }, default = {} } },
          { action_attribute = { type = "string", default = "name" } },

          -- MCP
          { retrieval_tools = strings() },
          { constraint_meta_key = { type = "string", default = "axiomatics.com/constraint" } },
          { integer_arguments = strings() },     -- "tool.argument" or "*.argument"
          { upstream_timeout_ms = { type = "integer", default = 60000, gt = 0 } },

          -- A2A
          { agent_name = { type = "string" } },  -- default: the service's name
          { skill_keys = strings({ "skill", "skillId", "skill_id" }) },

          -- Plain API calls: what is sent besides method, API name, route and path.
          { api_name = { type = "string" } },    -- default: the service's name
          { api_actions = { type = "map", keys = { type = "string" }, values = { type = "string" }, default = {} } },  -- GET -> view
          { api_query_parameters = strings() },
          { api_headers = strings() },           -- never Authorization, Proxy-Authorization, Cookie
          { api_body_fields = strings() },       -- dotted paths into a JSON body
          { api_path_segments = { type = "map", keys = { type = "string", match = "^[1-9]%d*$" },  -- "2" -> name
                                  values = { type = "string" }, default = {} } },

          -- Logging, through Kong's log plugins (an "axiomatics" field in each log entry).
          { decision_log = one_of("decisions", { "off", "decisions", "full" }) },
        },
        entity_checks = {
          when("pdp_auth", "basic", "pdp_username"),
          when("pdp_auth", "basic", "pdp_password"),
          when("pdp_auth", "header", "pdp_header_name"),
          when("pdp_auth", "header", "pdp_header_value"),
          when("pdp_auth", "client_credentials", "pdp_token_url"),
          when("pdp_auth", "client_credentials", "pdp_client_id"),
          when("pdp_auth", "client_credentials", "pdp_client_secret"),
          { mutually_required = { "pdp_client_cert", "pdp_client_key" } },
        },
    } },
  },
}
