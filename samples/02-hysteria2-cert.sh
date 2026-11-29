#!/usr/bin/env bash
# 02 — Hysteria 2 with an existing certificate (UDP, QUIC)
#
# The panel supplies version=2, up/down Mbps, obfs type + password and, when
# configured, a port-hopping range (`ports`/`server_ports` + `hop_interval`);
# every port in the range is bound by the core.
#
# Upload the certificate first, e.g.:
#   install -d -m 700 /etc/elise/cert
#   install -m 644 fullchain.pem /etc/elise/cert/cert.pem
#   install -m 600 privkey.pem   /etc/elise/cert/key.pem
set -euo pipefail

PANEL_URL="https://panel.example.com"
API_KEY="REPLACE_WITH_SERVER_TOKEN"
NODE_ID="225"
PANEL_TYPE="v2board"
NODE_TYPE="hysteria2"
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

# Firewall: Hysteria2 is UDP.
#   ufw allow 443/udp    (or your node port / hop range)
elise status
