# Kong Gateway (open source) with the Axiomatics plugin installed and enabled.
#   docker build -t kong-axiomatics .
# Settings go in Kong's configuration as usual (declarative kong.yml or the Admin API); see
# examples/ for a quickstart. KONG_IMAGE picks the base image (Kong Enterprise:
# --build-arg KONG_IMAGE=kong/kong-gateway:3.7.1.4).
ARG KONG_IMAGE=kong:3.9.4
FROM ${KONG_IMAGE}

USER root
COPY kong-plugin-axiomatics-authz-*.rockspec /tmp/axio/
COPY kong /tmp/axio/kong
RUN cd /tmp/axio && luarocks make kong-plugin-axiomatics-authz-*.rockspec && rm -rf /tmp/axio
USER kong

ENV KONG_PLUGINS=bundled,axiomatics-authz \
    KONG_NGINX_HTTP_CLIENT_BODY_BUFFER_SIZE=1m
