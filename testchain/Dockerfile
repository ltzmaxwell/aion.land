FROM golang:1.23-bookworm AS builder
RUN apt-get update && apt-get install -y --no-install-recommends clang make ca-certificates && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY . .
RUN make aionc && bash scripts/verify_aionland.sh

FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY --from=builder /src/bin/gnoland /usr/local/bin/gnoland
COPY --from=builder /src/bin/gnokey  /usr/local/bin/gnokey
COPY --from=builder /src/bin/gnoweb  /usr/local/bin/gnoweb
EXPOSE 26656 26657 8888
ENTRYPOINT ["gnoland"]
