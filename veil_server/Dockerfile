# Build stage
FROM rust:1-slim-bookworm AS builder

WORKDIR /app

# Pre-build dependencies with the tracked lockfile for fast layer caching
COPY Cargo.toml Cargo.lock ./
RUN mkdir -p src && \
    printf 'fn main() {}\n' > src/main.rs && \
    touch src/lib.rs && \
    cargo build --release --locked && \
    rm -rf src

# Copy migrations (embedded at compile time by sqlx::migrate!) and source
COPY migrations ./migrations
COPY src ./src

ARG VERSION=dev
ENV VERSION=${VERSION}
RUN touch src/main.rs src/lib.rs && cargo build --release --locked

# Runtime stage
FROM debian:bookworm-slim AS runtime

RUN apt-get update && \
    apt-get install -y --no-install-recommends ca-certificates curl && \
    rm -rf /var/lib/apt/lists/* && \
    useradd --system --uid 10001 --create-home --home-dir /app veil

WORKDIR /app

COPY --from=builder /app/target/release/veil_server /usr/local/bin/veil_server

RUN mkdir -p /app/data /app/uploads/avatars && \
    chown -R veil:veil /app

USER veil

ARG VERSION=dev

ENV PORT=8080 \
    DB_PATH=/app/data/veil.db \
    UPLOAD_DIR=/app/uploads \
    RUST_LOG=veil_server=info,tower_http=info \
    VERSION=${VERSION}

EXPOSE 8080
VOLUME ["/app/data", "/app/uploads"]

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD curl -fsS "http://127.0.0.1:${PORT}/health" || exit 1

CMD ["veil_server"]
