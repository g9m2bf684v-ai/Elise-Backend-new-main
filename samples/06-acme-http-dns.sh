#!/usr/bin/env bash
# 06 — Certificate issuance
#
# (a) HTTP-01: the core obtains and renews the certificate itself.
#     Requirements: domain resolves to this VPS, TCP/80 reachable.
#
# (b) DNS-01: the installer drives acme.sh with the provider credentials and
#     installs the result to /etc/elise/cert/{cert,key}.pem, then the core runs
#     with cert_mode=file. acme.sh keeps renewing it (cron + reloadcmd).
set -euo pipefail

PANEL_URL="https://panel.example.com"
API_KEY="REPLACE_WITH_SERVER_TOKEN"
NODE_ID="228"
DOMAIN="node.example.com"
EMAIL="you@example.com"

curl -fsSL https://raw.githubusercontent.com/g9m2bf684v-ai/Elise-Backend-new-main/main/install.sh -o /tmp/elise-install.sh

case "${1:-http}" in
  http)
    bash /tmp/elise-install.sh install \
      --panel-url="$PANEL_URL" --api-key="$API_KEY" --node-id="$NODE_ID" \
      --node-type=trojan --panel-type=v2board \
      --cert-mode=http --cert-domain="$DOMAIN" --acme-email="$EMAIL"
    ;;
  dns)
    bash /tmp/elise-install.sh install \
      --panel-url="$PANEL_URL" --api-key="$API_KEY" --node-id="$NODE_ID" \
      --node-type=trojan --panel-type=v2board \
      --cert-mode=dns --cert-domain="$DOMAIN" --acme-email="$EMAIL" \
      --dns-provider=cloudflare \
      --dns-env CF_Token=REPLACE_ME \
      --dns-env CF_Account_ID=REPLACE_ME
    ;;
  *)
    echo "usage: bash 06-acme-http-dns.sh [http|dns]" >&2
    exit 1
    ;;
esac

elise status
