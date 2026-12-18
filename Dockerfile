# syntax=docker/dockerfile:1
# Muninn production image.
# Build context is the Garden root so the sibling Huginn, Runes and Andvari
# checkouts are available:
#   docker build -f muninn/Dockerfile -t muninn:local ..
# or from this directory:
#   docker compose up -d --build
FROM debian:bookworm-slim AS build
ARG TARGETARCH
ARG ODIN_VERSION=dev-2026-12
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl xz-utils clang lld build-essential \
    libsqlite3-dev libcurl4-openssl-dev zlib1g-dev pkg-config \
    && rm -rf /var/lib/apt/lists/*
RUN set -eu; \
    BUILD_ARCH="${TARGETARCH:-$(dpkg --print-architecture)}"; \
    case "${BUILD_ARCH}" in \
      amd64) ODIN_ARCH=amd64 ;; \
      arm64) ODIN_ARCH=arm64 ;; \
      *) echo "unsupported architecture: ${BUILD_ARCH}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL -o /tmp/odin.tar.gz "https://github.com/odin-lang/Odin/releases/download/${ODIN_VERSION}/odin-linux-${ODIN_ARCH}-${ODIN_VERSION}.tar.gz"; \
    mkdir -p /opt/odin; \
    tar -xzf /tmp/odin.tar.gz -C /opt/odin --strip-components=1; \
    rm /tmp/odin.tar.gz
RUN sh /opt/odin/vendor/stb/src/build_stb.sh unix
ENV PATH="/opt/odin:${PATH}"
WORKDIR /src
COPY huginn huginn
COPY runes runes
COPY andvari andvari
COPY muninn muninn
RUN set -eu; \
    cd /src/runes; \
    mkdir -p bin; \
    odin build cli -out:bin/rune; \
    cd /src/huginn; \
    odin build compiler/huginc -out:/usr/local/bin/huginc; \
    cd /src/muninn; \
    rm -rf gen build; \
    huginc build .

FROM debian:bookworm-slim AS runtime
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl sqlite3 libsqlite3-0 libcurl4 zlib1g tzdata \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --system --uid 10001 --home-dir /data --create-home --shell /usr/sbin/nologin muninn
WORKDIR /data
COPY --from=build /src/muninn/build/app /usr/local/bin/muninn
COPY muninn/scripts/backup.sh muninn/scripts/restore.sh /usr/local/lib/muninn/
RUN chmod +x /usr/local/bin/muninn /usr/local/lib/muninn/backup.sh /usr/local/lib/muninn/restore.sh \
    && mkdir -p /data/uploads /backups \
    && chown -R muninn:muninn /data /backups
ENV HUGINN_HOST=0.0.0.0 \
    HUGINN_PORT=8085 \
    MUNINN_CONFIG=/data/muninn.toml \
    MUNINN_DB=/data/muninn.db \
    MUNINN_UPLOADS=/data/uploads \
    MUNINN_SESSION_FILE=/data/muninn_sessions.tsv
EXPOSE 8085
VOLUME ["/data", "/backups"]
USER muninn
HEALTHCHECK --interval=30s --timeout=3s --start-period=10s --retries=3 \
  CMD curl -fsS "http://127.0.0.1:${HUGINN_PORT:-8085}/healthz" || exit 1
CMD ["/usr/local/bin/muninn"]
