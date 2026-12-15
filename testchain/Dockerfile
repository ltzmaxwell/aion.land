FROM golang:1.23-bookworm AS builder
RUN apt-get update && apt-get install -y --no-install-recommends clang make git ca-certificates z3 python3 curl && rm -rf /var/lib/apt/lists/*
RUN git clone --depth 1 https://github.com/ltzmaxwell/aion.git /aion && make -C /aion aionc
WORKDIR /aion.land
COPY . .
RUN AION_ROOT=/aion make aionland-verify

FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY --from=builder /aion.land/bin/gnoland /usr/local/bin/gnoland
COPY --from=builder /aion.land/bin/gnokey  /usr/local/bin/gnokey
COPY --from=builder /aion.land/bin/gnoweb  /usr/local/bin/gnoweb
EXPOSE 26656 26657 8888
ENTRYPOINT ["gnoland"]
