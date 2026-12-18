FROM debian:trixie-slim
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends \
    iproute2 iputils-ping tcpdump netcat-openbsd wireguard-tools \
    openssl procps traceroute \
 && rm -rf /var/lib/apt/lists/*
