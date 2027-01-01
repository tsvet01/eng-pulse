FROM rust:1.101-bookworm AS builder
WORKDIR /app
COPY Cargo.toml Cargo.lock ./
COPY libs libs
COPY apps apps
RUN cargo build --release --locked -p se-explorer-agent

FROM debian:bookworm-slim
LABEL org.opencontainers.image.source="https://github.com/tsvet01/eng-pulse"
LABEL org.opencontainers.image.description="RSS/blog source discovery agent"
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates libssl3 && rm -rf /var/lib/apt/lists/*
RUN useradd --no-create-home --shell /bin/false appuser
COPY --from=builder /app/target/release/se-explorer-agent /usr/local/bin/se-explorer-agent
USER appuser
CMD ["se-explorer-agent"]
