#!/usr/bin/env bash
# Unit tests for the plugin's pure parts, with OpenResty's resty inside the Kong image (Docker only,
# no local Lua). KONG_IMAGE picks the image (default kong:3.9.4; e.g. kong/kong-gateway:3.7.1.4 for
# Kong Enterprise).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
docker run --rm -v "$HERE:/opt/axio:ro" --entrypoint resty "${KONG_IMAGE:-kong:${KONG_VERSION:-3.9.4}}" /opt/axio/spec/handler_test.lua
