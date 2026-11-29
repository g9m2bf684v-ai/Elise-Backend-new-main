#!/usr/bin/env bash
#
# Publish this checkout to GitHub (repo `g9m2bf684v-ai/Elise-Backend-new-main` by default).
#
# Two supported paths:
#
#   A) GitHub CLI (already logged in)
#        bash scripts/publish-to-github.sh
#
#   B) Personal access token (classic `repo` scope or fine-grained
#      "Administration: read/write" + "Contents: read/write")
#        GITHUB_TOKEN=ghp_xxx bash scripts/publish-to-github.sh
#
# After the tag is pushed, `.github/workflows/release.yml` builds
# `elise-linux-{amd64,arm64}.tar.gz` and publishes the GitHub release that
# `install.sh` downloads from.
set -euo pipefail

REPO="${ELISE_REPO:-g9m2bf684v-ai/Elise-Backend-new-main}"
BRANCH="${BRANCH:-main}"
VISIBILITY="public"
CREATE=1
PUSH_TAGS=1

die() { printf 'publish: %s\n' "$*" >&2; exit 1; }
info() { printf 'publish: %s\n' "$*"; }

for arg in "$@"; do
    case "$arg" in
        --private)   VISIBILITY="private" ;;
        --public)    VISIBILITY="public" ;;
        --no-create) CREATE=0 ;;
        --no-tags)   PUSH_TAGS=0 ;;
        --repo=*)    REPO="${arg#*=}" ;;
        -h|--help)
            sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *) die "unknown option: $arg" ;;
    esac
done

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

[[ -d .git ]] || die "no git repository in $ROOT"
git rev-parse --verify HEAD >/dev/null 2>&1 || die "repository has no commits"

if [[ -n "$(git status --porcelain)" ]]; then
    die "working tree is dirty; commit or stash first:
$(git status --short | head -20)"
fi

current_branch=$(git rev-parse --abbrev-ref HEAD)
if [[ "$current_branch" != "$BRANCH" ]]; then
    info "renaming branch '$current_branch' to '$BRANCH'"
    git branch -m "$BRANCH"
fi

token="${GITHUB_TOKEN:-${GH_TOKEN:-}}"
owner="${REPO%%/*}"
name="${REPO##*/}"
api="https://api.github.com"

json_escape() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'; }

repo_exists() {
    local code
    code=$(curl -s -o /dev/null -w '%{http_code}' \
        -H "Authorization: Bearer ${token}" \
        -H 'Accept: application/vnd.github+json' \
        -H 'X-GitHub-Api-Version: 2022-11-28' \
        "${api}/repos/${REPO}")
    [[ "$code" == "200" ]]
}

create_repo() {
    local description payload code
    description="Elise-Backend 2.0.0 - multi-protocol node backend (V2Board/V3Board/Gvboard) with a one-line installer"
    payload=$(printf '{"name":"%s","description":"%s","private":%s,"has_issues":true,"has_wiki":false}' \
        "$(json_escape "$name")" "$(json_escape "$description")" \
        "$([[ "$VISIBILITY" == "private" ]] && echo true || echo false)")
    if [[ "$owner" != "$(curl -s -H "Authorization: Bearer ${token}" "${api}/user" | sed -n 's/.*"login"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')" ]]; then
        # Create under an organisation.
        code=$(curl -s -o /tmp/.elise-create.json -w '%{http_code}' -X POST \
            -H "Authorization: Bearer ${token}" \
            -H 'Accept: application/vnd.github+json' \
            "${api}/orgs/${owner}/repos" -d "$payload")
    else
        code=$(curl -s -o /tmp/.elise-create.json -w '%{http_code}' -X POST \
            -H "Authorization: Bearer ${token}" \
            -H 'Accept: application/vnd.github+json' \
            "${api}/user/repos" -d "$payload")
    fi
    case "$code" in
        201) info "created ${VISIBILITY} repository ${REPO}" ;;
        422) info "repository ${REPO} already exists" ;;
        *)   die "cannot create ${REPO} (HTTP ${code}): $(cat /tmp/.elise-create.json 2>/dev/null)" ;;
    esac
    rm -f /tmp/.elise-create.json
}

has_gh() { command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; }

if [[ -n "$token" ]]; then
    info "using GITHUB_TOKEN for ${REPO}"
    if (( CREATE )) && ! repo_exists; then
        create_repo
    fi
    git remote remove origin 2>/dev/null || true
    git remote add origin "https://github.com/${REPO}.git"
    # Authenticate the push without writing the token into .git/config.
    auth_header=$(printf 'x-access-token:%s' "$token" | base64 | tr -d '\n')
    if (( PUSH_TAGS )); then
        git -c "http.extraheader=AUTHORIZATION: basic ${auth_header}" \
            push -u origin "$BRANCH" --tags
    else
        git -c "http.extraheader=AUTHORIZATION: basic ${auth_header}" \
            push -u origin "$BRANCH"
    fi
elif has_gh; then
    info "using gh CLI for ${REPO}"
    if (( CREATE )) && ! gh repo view "$REPO" >/dev/null 2>&1; then
        gh repo create "$REPO" "--${VISIBILITY}" --source=. --remote=origin --push
    else
        git remote remove origin 2>/dev/null || true
        git remote add origin "https://github.com/${REPO}.git"
        if (( PUSH_TAGS )); then
            git push -u origin "$BRANCH" --tags
        else
            git push -u origin "$BRANCH"
        fi
    fi
else
    cat >&2 <<'EOF'
publish: no credentials found.

Option A - GitHub CLI:
  brew install gh        # or: apt install gh
  gh auth login
  bash scripts/publish-to-github.sh

Option B - personal access token (no gh needed):
  # classic token with the `repo` scope, or a fine-grained token with
  # "Administration: read/write" and "Contents: read/write"
  GITHUB_TOKEN=ghp_xxx bash scripts/publish-to-github.sh

Option C - push manually:
  git remote add origin https://github.com/g9m2bf684v-ai/Elise-Backend-new-main.git
  git push -u origin main --tags
EOF
    exit 1
fi

info "pushed ${BRANCH} and tags to https://github.com/${REPO}"
cat <<EOF

Next:
  1. Actions -> "Release Elise Multi-Arch" builds both musl binaries and
     publishes the release for tag v2.0.0.
  2. Once the release is green, the one-line install works:
       curl -fsSL https://raw.githubusercontent.com/${REPO}/main/install.sh | bash -s -- install \\
         --panel-url=https://panel.example.com --api-key=TOKEN \\
         --node-id=224 --node-type=vless --panel-type=v2board --cert-mode=none
  3. Repo settings -> Actions must be enabled; if the first tag push did not
     trigger a build, run the workflow manually or push the tag again:
       git push origin v2.0.0 --force
EOF
