# Build context is the repo root (see e2e/docker-compose.yml).
FROM rust:1-bookworm AS build
RUN apt-get update && apt-get install -y --no-install-recommends pkg-config libssl-dev && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY src ./src
RUN --mount=type=cache,target=/usr/local/cargo/registry \
    --mount=type=cache,target=/src/target \
    cargo build --release && cp target/release/bentorrent /bentorrent

FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates libssl3 && rm -rf /var/lib/apt/lists/*
COPY --from=build /bentorrent /usr/local/bin/bentorrent
# FileTorrentIO writes under std::env::temp_dir(), so point it at a volume.
ENV TMPDIR=/downloads RUST_LOG=info
ENTRYPOINT ["bentorrent"]
