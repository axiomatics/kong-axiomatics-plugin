-- luacheck settings for the Kong plugin (ci/scan-local.sh runs luacheck on kong/ and spec/).
std = "ngx_lua"
globals = { "kong" }
max_line_length = false
self = false   -- Kong's handler methods take self whether they use it or not
