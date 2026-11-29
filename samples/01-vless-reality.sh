#!/usr/bin/env bash
# 01 — VLESS + REALITY (no local certificate)
#
# REALITY keys, SNI, short_id and the target (dest) all come from the panel
# node configuration, so nothing has to exist on the VPS beforehand.
#
# Edit the four variables, then run:  bash 01-vless-reality.sh
set -euo pipefail

PANEL_URL="https://panel.example.com"
API_KEY="REPLACE_WITH_SERVER_TOKEN"
NODE_ID="224"
PANEL_TYPE="v2board"          # v2board (V2Board/V3Board) | gvboard | xboard
NODE_TYPE="vless"

curl -fsSL https://raw.githubusercontent.com/g9m2bf684v-ai/Elise-Backend-new-main/main/install.sh -o /tmp/elise-install.sh
bash /tmp/elise-install.sh install \
  --panel-url="$PANEL_URL" \
  --api-key="$API_KEY" \
  --node-id="$NODE_ID" \
  --node-type="$NODE_TYPE" \
  --panel-type="$PANEL_TYPE" \
  --cert-mode=none

elise status
elise log -n 60
