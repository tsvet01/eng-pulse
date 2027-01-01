FROM rust:1.101-bookworm AS builder
WORKDIR /app
COPY Cargo.toml Cargo.lock ./
COPY libs libs
COPY apps apps
RUN cargo build --release --locked -p pulse-api

FROM debian:bookworm-slim
LABEL org.opencontainers.image.source="https://github.com/tsvet01/eng-pulse"
LABEL org.opencontainers.image.description="Eng Pulse API service"
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates && rm -rf /var/lib/apt/lists/*
RUN useradd --no-create-home --shell /bin/false appuser
COPY --from=builder /app/target/release/pulse-api /usr/local/bin/pulse-api
USER appuser
EXPOSE 8080
ENTRYPOINT ["pulse-api"]
