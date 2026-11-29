#!/usr/bin/env bash
#
# Compatibility shim: the canonical installer lives at the repository root
# (`install.sh`). Older documentation and `elise update` call this path, often
# with a positional version (`scripts/install.sh v1.0.0`) or `--beta`.
#
# It maps those legacy arguments onto the flag-based root installer and keeps
# working when executed straight from raw.githubusercontent.com.
set -euo pipefail

REPO="${ELISE_REPO:-g9m2bf684v-ai/Elise-Backend-new-main}"
args=()
for arg in "$@"; do
    case "$arg" in
        --beta)     args+=("update" "--beta") ;;
        v[0-9]*|[0-9]*) args+=("update" "--version=$arg") ;;
        *)          args+=("$arg") ;;
    esac
done
if (( ${#args[@]} == 0 )); then
    args=(update)
fi

# Prefer a sibling install.sh (git checkout / release tarball).
self_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd || true)
if [[ -n "$self_dir" && -f "${self_dir}/../install.sh" ]]; then
    exec bash "${self_dir}/../install.sh" "${args[@]}" --repo="$REPO"
fi

tmp=$(mktemp)
trap 'rm -f -- "$tmp"' EXIT
curl -fsSL --proto '=https' --proto-redir '=https' \
    "https://raw.githubusercontent.com/${REPO}/main/install.sh" -o "$tmp"
exec bash "$tmp" "${args[@]}" --repo="$REPO"
