#!/usr/bin/env bash
# 05 — Gvboard native machine API
#
# Instead of the shared server_token, a Gvboard machine uses its own `gvm_…`
# credential and the native endpoints:
#   POST /api/v2/server/machine/enroll   {"code","hostname","version"}
#   GET  /api/v2/server/machine/config   Authorization: Bearer gvm_…
#
# Requirements in the panel: `node_machine_enable = 1`, a node machine row with
# the node ids in `server_ids`, and this server IP allowed.
#
# The enroll code is one-time and expires after 30 minutes (panel → node machine
# page). If you already have the gvm_ token, use:
#   --panel-type=gvboard --api-key=gvm_xxx
set -euo pipefail

PANEL_URL="https://gv.example.com"
MACHINE_CODE="REPLACE_WITH_32_HEX_ENROLL_CODE"
NODE_ID="12"
NODE_TYPE="vless"

curl -fsSL https://raw.githubusercontent.com/g9m2bf684v-ai/Elise-Backend-new-main/main/install.sh -o /tmp/elise-install.sh
bash /tmp/elise-install.sh install \
  --panel-url="$PANEL_URL" \
  --panel-type=gvboard \
  --machine-code="$MACHINE_CODE" \
  --node-id="$NODE_ID" \
  --node-type="$NODE_TYPE" \
  --cert-mode=none

elise status
