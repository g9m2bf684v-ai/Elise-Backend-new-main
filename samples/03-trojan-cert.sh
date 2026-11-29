#!/usr/bin/env bash
# 03 — Trojan with an existing certificate
#
# Trojan is always TLS. The panel's `server_name` is used as SNI; when it is
# missing the node's `host` is used instead.
set -euo pipefail

PANEL_URL="https://panel.example.com"
API_KEY="REPLACE_WITH_SERVER_TOKEN"
NODE_ID="226"
PANEL_TYPE="v2board"
NODE_TYPE="trojan"
CERT_FILE="/etc/elise/cert/cert.pem"
KEY_FILE="/etc/elise/cert/key.pem"

curl -fsSL https://raw.githubusercontent.com/g9m2bf684v-ai/Elise-Backend-new-main/main/install.sh -o /tmp/elise-install.sh
bash /tmp/elise-install.sh install \
  --panel-url="$PANEL_URL" \
  --api-key="$API_KEY" \
  --node-id="$NODE_ID" \
  --node-type="$NODE_TYPE" \
  --panel-type="$PANEL_TYPE" \
  --cert-mode=file \
  --cert-file="$CERT_FILE" \
  --key-file="$KEY_FILE"

elise status
