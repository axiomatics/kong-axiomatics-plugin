#!/usr/bin/env bash
# Unit tests for the plugin's pure parts, with OpenResty's resty inside the Kong image (Docker only,
# no local Lua). KONG_VERSION picks the image (default 3.9.4).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
docker run --rm -v "$HERE:/opt/axio:ro" --entrypoint resty "kong:${KONG_VERSION:-3.9.4}" /opt/axio/spec/handler_test.lua
