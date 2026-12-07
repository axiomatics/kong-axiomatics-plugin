-- LuaRocks package of the plugin. Install with:  luarocks install kong-plugin-axiomatics-authz
-- (once published), or from a checkout:           luarocks make kong-plugin-axiomatics-authz-2.0.0-1.rockspec
package = "kong-plugin-axiomatics-authz"
version = "2.0.0-1"

source = {
  url = "git+https://github.com/axiomatics/kong-axiomatics-plugin.git",
  tag = "v2.0.0",
}

description = {
  summary = "Axiomatics ADS authorization for MCP, A2A, LLM and plain API traffic on Kong Gateway",
  detailed = [[
    Asks Axiomatics ADS before every MCP tool call, A2A call, model call and plain API call; filters MCP tools/list
    and the tools offered to a model; hands retrieval (RAG) tools the caller's document filter.
    Validates the caller's JWT itself (JWKS). Open-source Kong 3.9+, Kong Enterprise, Konnect.
  ]],
  homepage = "https://github.com/axiomatics/kong-axiomatics-plugin",
  license = "Apache-2.0",
}

dependencies = {}  -- resty.http, lua-resty-openssl and cjson ship with Kong

build = {
  type = "builtin",
  modules = {
    ["kong.plugins.axiomatics-authz.handler"] = "kong/plugins/axiomatics-authz/handler.lua",
    ["kong.plugins.axiomatics-authz.schema"] = "kong/plugins/axiomatics-authz/schema.lua",
  },
}
