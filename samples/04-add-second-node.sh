#!/usr/bin/env bash
# 04 — Add a second (third, ...) node on the same VPS
#
# `add` appends the node id to `node_id=` and writes its own `[node_<id>]`
# section. The configuration of the nodes already running is left untouched;
# the service is restarted afterwards so the new node is picked up.
#
# A node without certificates (Shadowsocks here) can share the installation
# with a TLS node because cert settings are per node section.
set -euo pipefail

NODE_ID="227"
NODE_TYPE="shadowsocks"      # vless | vmess | trojan | shadowsocks | hysteria2 | anytls | tuic
CERT_MODE="none"

curl -fsSL https://raw.githubusercontent.com/g9m2bf684v-ai/Elise-Backend-new-main/main/install.sh -o /tmp/elise-install.sh
bash /tmp/elise-install.sh add \
  --node-id="$NODE_ID" \
  --node-type="$NODE_TYPE" \
  --cert-mode="$CERT_MODE"

# Inspect the result:
#   elise config
#   grep -E '^(node_id|\[node_)' /etc/elise/elise.conf
elise status
elise log -n 40
