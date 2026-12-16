-- luacheck settings for the plugin: luacheck kong spec (CI runs the same).
std = "ngx_lua"
globals = { "kong" }
max_line_length = false
self = false   -- Kong's handler methods take self whether they use it or not
