FROM swift:6.4-noble AS build
WORKDIR /src
COPY Package.swift Package.resolved ./
RUN swift package resolve --force-resolved-versions
COPY Sources Sources
COPY Tests Tests
ARG CONFIGURATION=release
ARG JOBS=2
RUN swift build --disable-automatic-resolution -c "$CONFIGURATION" -j "$JOBS" --product LineaServer \
    && cp ".build/$CONFIGURATION/LineaServer" /tmp/LineaServer

FROM swift:6.4-noble-slim
RUN apt-get update && apt-get install -y --no-install-recommends curl ca-certificates \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY --from=build /tmp/LineaServer /app/LineaServer
COPY start.sh /app/start.sh
RUN mkdir /data && chown 10001:10001 /data
USER 10001:10001
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=5s --start-period=5s --retries=3 CMD curl -fsS http://127.0.0.1:8080/healthz || exit 1
ENTRYPOINT ["/bin/sh", "/app/start.sh"]
CMD ["serve", "--env", "production", "--hostname", "0.0.0.0", "--port", "8080"]
