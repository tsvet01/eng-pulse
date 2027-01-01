FROM rust:1.101-bookworm AS builder
WORKDIR /app
COPY Cargo.toml Cargo.lock ./
COPY libs libs
COPY apps apps
RUN cargo build --release --locked -p se-daily-agent

FROM debian:bookworm-slim
LABEL org.opencontainers.image.source="https://github.com/tsvet01/eng-pulse"
LABEL org.opencontainers.image.description="Daily engineering article summarizer"
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates libssl3 && rm -rf /var/lib/apt/lists/*
RUN useradd --no-create-home --shell /bin/false appuser
COPY --from=builder /app/target/release/se-daily-agent /usr/local/bin/se-daily-agent
USER appuser
# ENTRYPOINT (not CMD) so `gcloud run jobs execute --args=...` appends to the
# binary invocation (e.g. --smoke, --date) instead of replacing the command.
ENTRYPOINT ["se-daily-agent"]
