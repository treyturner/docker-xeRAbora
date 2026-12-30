ARG UPSTREAM_REF=v3.0.0
FROM alpine:3.24 AS build
ARG UPSTREAM_REF
ARG UPSTREAM_COMMIT
RUN apk add --no-cache build-base ca-certificates curl-dev git
WORKDIR /src
# main.c uses struct timeval, which musl declares in sys/time.h.
RUN printf '%s\n' "$UPSTREAM_REF" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$' \
    && git init --quiet \
    && git remote add origin https://github.com/hacan359/xerabora.git \
    && git fetch --depth=1 origin "refs/tags/${UPSTREAM_REF}:refs/tags/${UPSTREAM_REF}" \
    && git checkout --detach "refs/tags/${UPSTREAM_REF}" \
    && { [ -z "$UPSTREAM_COMMIT" ] || [ "$(git rev-parse HEAD)" = "$UPSTREAM_COMMIT" ] \
         || { echo "Upstream tag does not match UPSTREAM_COMMIT" >&2; exit 1; }; } \
    && git submodule update --init --depth=1 third_party/rcheevos \
    && make -C client CC='cc -include sys/time.h' VERSION="${UPSTREAM_REF#v}" \
    && strip client/xerabora \
    && mkdir -p /licenses/ui \
    && git rev-parse HEAD > /licenses/upstream-commit \
    && cp client/LICENSE /licenses/xeRAbora.txt \
    && cp third_party/rcheevos/LICENSE /licenses/rcheevos.txt \
    && cp client/ui/vendor/LICENSE.* /licenses/ui/

FROM alpine:3.24
ARG UPSTREAM_REF
LABEL org.opencontainers.image.source="https://github.com/treyturner/docker-xeRAbora" \
      org.opencontainers.image.version="${UPSTREAM_REF}" \
      org.opencontainers.image.description="Headless xeRAbora RetroAchievements client"

RUN apk add --no-cache ca-certificates curl \
    && addgroup -g 10001 xerabora \
    && adduser -D -H -u 10001 -G xerabora xerabora \
    && install -d -m 0700 -o xerabora -g xerabora /config /obs
COPY --from=build /src/client/xerabora /usr/local/bin/xerabora
COPY --from=build /licenses/ /usr/share/licenses/xerabora/
COPY --chmod=755 docker/entrypoint.sh docker/healthcheck.sh /usr/local/bin/

ENV XDG_CONFIG_HOME=/config \
    XERABORA_BIND=127.0.0.1 \
    XERABORA_UI_PORT=18280 \
    XERABORA_UDP_PORT=18194
EXPOSE 18280/tcp 18194/udp
USER 10001:10001
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 CMD ["/usr/local/bin/healthcheck.sh"]
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
