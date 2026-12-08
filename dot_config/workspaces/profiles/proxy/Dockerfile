# Base image pinned by manifest-list (index) digest = ubuntu:24.04.
# Dockerfile has no inline comments on instruction lines, so the tag note lives here.
# Refresh procedure: workspace-cli docs/proxy-runbook.md
FROM ubuntu:24.04@sha256:786a8b558f7be160c6c8c4a54f9a57274f3b4fb1491cf65146521ae77ff1dc54 AS proxy-base

LABEL ws.proxy.fixed-egress="1"
LABEL ws.proxy.separate-uplink="1"

# Only fixed-egress mode reads this setting; the legacy datapath is unchanged.
# Its client network must be supplied explicitly as WS_PROXY_CLIENT_SUBNET.
ENV WS_PROXY_REQUIRE_SEPARATE_UPLINK=1

ARG XRAY_VERSION=v26.2.6
LABEL ws.egress.xray-version=$XRAY_VERSION

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       ca-certificates curl jq unzip iptables libcap2-bin iproute2 bind9-dnsutils \
    && rm -rf /var/lib/apt/lists/* \
    && useradd -r -s /usr/sbin/nologin xray \
    && ARCH=$(dpkg --print-architecture) \
    && case "$ARCH" in \
         amd64)  XRAY_ARCH="64" ;; \
         arm64)  XRAY_ARCH="arm64-v8a" ;; \
         *)      echo "Unsupported architecture: $ARCH" && exit 1 ;; \
       esac \
    && curl -fsSL \
       "https://github.com/XTLS/Xray-core/releases/download/${XRAY_VERSION}/Xray-linux-${XRAY_ARCH}.zip" \
       -o /tmp/xray.zip \
    && curl -fsSL \
       "https://github.com/XTLS/Xray-core/releases/download/${XRAY_VERSION}/Xray-linux-${XRAY_ARCH}.zip.dgst" \
       -o /tmp/xray.zip.dgst \
    && EXPECT=$(grep -ioE 'sha2-256[^0-9a-f]*[0-9a-f]{64}' /tmp/xray.zip.dgst | grep -oiE '[0-9a-f]{64}' | head -1) \
    && ACTUAL=$(sha256sum /tmp/xray.zip | awk '{print $1}') \
    && [ -n "$EXPECT" ] && [ "$EXPECT" = "$ACTUAL" ] \
       || { echo "xray-core checksum mismatch: expected=$EXPECT actual=$ACTUAL" >&2; exit 1; } \
    && unzip /tmp/xray.zip -d /tmp/xray \
    && mv /tmp/xray/xray /usr/local/bin/xray \
    && chmod +x /usr/local/bin/xray \
    && setcap cap_net_admin+ep /usr/local/bin/xray \
    && getcap /usr/local/bin/xray | grep -q cap_net_admin \
       || { echo "setcap failed: xray has no cap_net_admin (nosuid/no-xattr fs?)" >&2; exit 1; } \
    && rm -rf /tmp/xray /tmp/xray.zip /tmp/xray.zip.dgst

COPY proxy-runtime.sh /proxy-runtime.sh

FROM proxy-base AS primary
COPY --chmod=0755 entrypoint.sh /entrypoint.sh
ENV WS_PROXY_FIXED_EGRESS=1 WS_PROXY_GUARD_REQUIRED=1
LABEL ws.egress.component="primary-proxy"
HEALTHCHECK --interval=5s --timeout=3s --start-period=30s --retries=3 CMD ["/entrypoint.sh", "--health"]
ENTRYPOINT ["/entrypoint.sh"]

FROM proxy-base AS residential
COPY --chmod=0755 residential-entrypoint.sh /entrypoint.sh
ENV WS_PROXY_FIXED_EGRESS=1 WS_PROXY_GUARD_REQUIRED=1
LABEL ws.egress.component="residential-proxy"
HEALTHCHECK --interval=5s --timeout=3s --start-period=30s --retries=3 CMD ["/entrypoint.sh", "--health"]
ENTRYPOINT ["/entrypoint.sh"]

FROM ubuntu:24.04@sha256:786a8b558f7be160c6c8c4a54f9a57274f3b4fb1491cf65146521ae77ff1dc54 AS guard-base
RUN apt-get update \
    && apt-get install -y --no-install-recommends curl jq iptables util-linux \
    && rm -rf /var/lib/apt/lists/*
HEALTHCHECK --interval=5s --timeout=3s --start-period=30s --retries=3 CMD ["/guard.sh", "--health"]
COPY guard-runtime.sh /guard-runtime.sh
ENTRYPOINT ["/guard.sh"]

FROM guard-base AS primary-guard
COPY --chmod=0755 guard.sh /guard.sh
LABEL ws.egress.component="primary-guard"

FROM guard-base AS residential-guard
COPY --chmod=0755 residential-guard.sh /guard.sh
LABEL ws.egress.component="residential-guard"

FROM primary AS default
