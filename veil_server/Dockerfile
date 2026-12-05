# Build stage
FROM rust:1.100.1-slim-bookworm AS builder

WORKDIR /app

# Cache dependencies first
COPY Cargo.toml Cargo.lock* ./
RUN mkdir src && echo "fn main() {}" > src/main.rs && cargo build --release && rm -rf src

# Copy real source and migrations
COPY migrations ./migrations
COPY src ./src

ARG VERSION=dev
ENV VERSION=${VERSION}
RUN cargo build --release

# Runtime stage
FROM debian:bookworm-slim

RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY --from=builder /app/target/release/veil_server /app/veil_server

RUN mkdir -p /app/data /app/uploads/avatars

ENV PORT=8080
ENV DB_PATH=/app/data/veil.db
ENV ENABLE_VOICE_CHAT=false

EXPOSE 8080
VOLUME ["/app/data"]

CMD ["./veil_server"]
