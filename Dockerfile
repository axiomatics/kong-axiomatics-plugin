# Kong Gateway (open source) with the Axiomatics plugin installed and enabled.
#   docker build -t kong-axiomatics .
# Settings go in Kong's configuration as usual (declarative kong.yml or the Admin API); see
# examples/ for a quickstart. KONG_VERSION picks the base image.
ARG KONG_VERSION=3.9.4
FROM kong:${KONG_VERSION}

USER root
COPY kong-plugin-axiomatics-authz-*.rockspec /tmp/axio/
COPY kong /tmp/axio/kong
RUN cd /tmp/axio && luarocks make kong-plugin-axiomatics-authz-*.rockspec && rm -rf /tmp/axio
USER kong

ENV KONG_PLUGINS=bundled,axiomatics-authz \
    KONG_NGINX_HTTP_CLIENT_BODY_BUFFER_SIZE=1m
