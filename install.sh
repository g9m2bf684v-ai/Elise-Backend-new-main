#!/usr/bin/env bash
#
# Elise-Backend one-line installer / manager
#
#   curl -fsSL https://raw.githubusercontent.com/g9m2bf684v-ai/Elise-Backend-new-main/main/install.sh | bash -s -- install \
#     --panel-url=https://panel.example.com \
#     --api-key=xxxxx \
#     --node-id=224 \
#     --node-type=vless \
#     --panel-type=v2board \
#     --cert-mode=file \
#     --cert-file=/etc/elise/cert/cert.pem \
#     --key-file=/etc/elise/cert/key.pem
#
# Supported entry points:
#   install            install or reconfigure the node (default when no command)
#   add                add an extra node on the same VPS without touching the running ones
#   start | stop | restart | status | log | config | update | uninstall
#
# Every flag is non-interactive and idempotent, so the script can be driven by
# Ansible / Terraform / cloud-init without a TTY.
#
set -euo pipefail

# --------------------------------------------------------------------------- #
# Constants
# --------------------------------------------------------------------------- #
SCRIPT_VERSION="2.0.0"
ELISE_REPO_DEFAULT="g9m2bf684v-ai/Elise-Backend-new-main"
ELISE_REPO="${ELISE_REPO:-}"
ELISE_DIR="/usr/local/elise"
ELISE_BIN="${ELISE_DIR}/elise"
BIN_LINK="/usr/local/bin/elise"
CONF_DIR="/etc/elise"
MAIN_CONF="${CONF_DIR}/elise.conf"
NODES_DIR="${CONF_DIR}/nodes"
CERT_DIR="${CONF_DIR}/cert"
LOG_DIR="/var/log/elise"
SYSTEMD_DIR="/etc/systemd/system"
SYSTEMD_SERVICE="${SYSTEMD_DIR}/elise.service"
SYSTEMD_TEMPLATE="${SYSTEMD_DIR}/elise@.service"
OPENRC_FILE="/etc/init.d/elise"
SERVICE_NAME="elise"

# Populated by parse_args
CMD=""
PANEL_URL=""
API_KEY=""
NODE_ID=""
NODE_TYPE=""
PANEL_TYPE=""
CERT_MODE=""
CERT_FILE=""
KEY_FILE=""
CERT_DOMAIN=""
CERT_KEY_LENGTH=""
ACME_EMAIL=""
ACME_SERVER=""
DNS_PROVIDER=""
LISTEN_ADDR=""
SERVER_NAME=""
VERSION=""
FORCE=0
NO_START=0
SELF_SIGNED=0
ALLOW_MISSING_CERT=0
PURGE=0
LOCAL_BINARY=""
DOWNLOAD_URL=""
BETA=0
MACHINE_CODE=""
NODE_MODE=""
PANEL_INSECURE=0
CHECK_INTERVAL=""
SUBMIT_INTERVAL=""
DNS_ENVS=()
EXTRA_CONF=()
REST_ARGS=()

# Runtime
ARCH=""
SM=""
WORK=""
WAS_ACTIVE=0

# --------------------------------------------------------------------------- #
# Output helpers
# --------------------------------------------------------------------------- #
if [[ -t 1 ]]; then
    C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'
    C_BLUE=$'\033[36m'; C_BOLD=$'\033[1m'; C_RESET=$'\033[0m'
else
    C_RED=""; C_GREEN=""; C_YELLOW=""; C_BLUE=""; C_BOLD=""; C_RESET=""
fi

log()  { printf '%s[elise]%s %s\n' "$C_BLUE" "$C_RESET" "$*"; }
ok()   { printf '%s[elise]%s %s\n' "$C_GREEN" "$C_RESET" "$*"; }
warn() { printf '%s[elise]%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; }
err()  { printf '%s[elise]%s %s\n' "$C_RED" "$C_RESET" "$*" >&2; }
die()  { err "$*"; exit 1; }

# Resolve the release repository. Precedence:
#   1. --repo=...            (parse_args)
#   2. $ELISE_REPO           (environment)
#   3. `origin` of the git checkout this script lives in (zip / clone)
#   4. ELISE_REPO_DEFAULT
resolve_default_repo() {
    [[ -n "$ELISE_REPO" ]] && return 0
    local self_dir url
    self_dir=$(cd "$(dirname "${BASH_SOURCE[0]:-}")" 2>/dev/null && pwd || true)
    if [[ -n "$self_dir" && -d "${self_dir}/.git" ]] && command -v git >/dev/null 2>&1; then
        url=$(git -C "$self_dir" remote get-url origin 2>/dev/null || true)
        if [[ "$url" =~ github\.com[:/]+([^/]+)/([^/]+)$ ]]; then
            url="${BASH_REMATCH[1]}/${BASH_REMATCH[2]%.git}"
            ELISE_REPO="$url"
        fi
    fi
    ELISE_REPO="${ELISE_REPO:-$ELISE_REPO_DEFAULT}"
}

usage() {
    cat <<'EOF'
Elise-Backend installer / manager (non-interactive)

Usage:
  bash install.sh [command] [options]

Both invocation styles are accepted, with or without a subcommand, and both
`--flag=value` and `--flag value`:

  # Elise style
  curl -fsSL .../install.sh | bash -s -- install --panel-url=https://panel ... --node-id=122

  # v2node style (no subcommand, --api-host alias)
  curl -fsSL .../install.sh | bash -s -- --api-host=https://panel --node-id=122 --api-key=TOKEN

Commands:
  install                Install or upgrade the node backend (default)
  add                    Add another node id to the same installation
  start | stop | restart Start / stop / restart the service
  status                 Show service and node status
  log [-f] [-n N]        Show the service log (journalctl / log file)
  config                 Print the active configuration
  update [--version=X]   Upgrade the binary, keeping the configuration
  uninstall [--purge]    Remove the service (--purge also removes /etc/elise)

Panel / node options:
  --panel-url=URL        Panel base URL, e.g. https://panel.example.com
  --api-host=URL         Alias of --panel-url (v2node compatibility)
  --api-key=KEY          Node token (v2board/gvboard: server_token)
  --node-id=ID           Node id in the panel (repeat with `add` for more nodes)
  --node-type=TYPE       vless | vmess | trojan | shadowsocks | hysteria2 |
                         anytls | tuic | mieru | naive | socks | http
  --panel-type=TYPE      v2board (V3Board / Gvboard compatible API) | gvboard |
                         xboard | xiaov2board | ppanel | sspanel
  --listen=ADDR          Listen address for this node (default: 0.0.0.0)
  --server-name=NAME     Force the TLS SNI / server name for this node
  --check-interval=SEC   Config pull interval (default: 60)
  --submit-interval=SEC  Traffic push interval (default: 60)
  --set KEY=VALUE        Write an extra key into the config (repeatable)
  --node-mode=MODE       auto | classic | v2node (default: auto)
  --panel-insecure       Skip TLS verification for the panel connection
                         (panel behind a proxy with an incomplete chain)
  --machine-code=CODE    Gvboard native enroll code (one-time, 30 min);
                         --api-key is then filled with the gvm_ token

TLS / certificate options:
  --cert-mode=MODE       none | file | http | dns
                           none : no certificate (VLESS-REALITY, relay nodes)
                           file : use --cert-file / --key-file
                           http : built-in ACME HTTP-01 (needs --cert-domain)
                           dns  : ACME DNS-01 through acme.sh + --dns-provider
  --cert-file=PATH       Certificate path (default: /etc/elise/cert/cert.pem)
  --key-file=PATH        Private key path  (default: /etc/elise/cert/key.pem)
  --cert-domain=DOMAIN   Domain used for ACME / SAN
  --cert-key-length=LEN  ec-256 | ec-384 | rsa-2048 | rsa-4096 (default: ec-256)
  --acme-email=EMAIL     ACME account email
  --acme-server=NAME     letsencrypt | zerossl | buypass | google (default: letsencrypt)
  --dns-provider=NAME    acme.sh DNS provider, e.g. cloudflare/cf, aliyun, dnspod
  --dns-env KEY=VALUE    Credential for the DNS provider (repeatable)
  --self-signed          Generate a self-signed certificate when --cert-mode=file
  --allow-missing-cert   Do not fail when the certificate files are missing

Other options:
  --version=vX.Y.Z       Install a specific release instead of latest
  --beta                 Install the newest pre-release
  --local-binary=PATH    Install a local binary (offline installs)
  --download-url=URL     Install from an explicit tarball/binary URL
  --force                Overwrite the configuration instead of merging
  --no-start             Install files and services but do not start them
  --repo=OWNER/NAME      GitHub repository (default: g9m2bf684v-ai/Elise-Backend-new-main)
  -h, --help             Show this help

Examples:
  # VLESS + REALITY (no local certificate, everything comes from the panel)
  bash install.sh install --panel-url=https://p.example.com --api-key=TOKEN \
    --node-id=224 --node-type=vless --panel-type=v2board --cert-mode=none

  # Hysteria2 / Trojan with an existing certificate
  bash install.sh install --panel-url=https://p.example.com --api-key=TOKEN \
    --node-id=225 --node-type=hysteria2 --panel-type=v2board --cert-mode=file \
    --cert-file=/etc/elise/cert/cert.pem --key-file=/etc/elise/cert/key.pem

  # A second node on the same VPS
  bash install.sh add --node-id=226 --node-type=trojan \
    --cert-mode=file --cert-file=/etc/elise/cert/cert.pem \
    --key-file=/etc/elise/cert/key.pem
EOF
}

# --------------------------------------------------------------------------- #
# Small utilities
# --------------------------------------------------------------------------- #
need_root() {
    [[ "$(id -u)" == 0 ]] || die "This command must run as root (try: sudo bash install.sh ...)"
}

require_cmd() {
    local missing=()
    local c
    for c in "$@"; do
        command -v "$c" >/dev/null 2>&1 || missing+=("$c")
    done
    if (( ${#missing[@]} )); then
        die "Missing required command(s): ${missing[*]}"
    fi
}

detect_arch() {
    case "$(uname -m)" in
        x86_64|amd64)  ARCH="amd64" ;;
        aarch64|arm64) ARCH="arm64" ;;
        armv7l|armv7)  die "armv7 is not published; only linux amd64 / arm64 are supported" ;;
        *)             die "Unsupported architecture: $(uname -m) (only amd64 / arm64)" ;;
    esac
}

detect_service_manager() {
    if command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]]; then
        SM="systemd"
    elif command -v rc-service >/dev/null 2>&1 && command -v rc-update >/dev/null 2>&1; then
        SM="openrc"
    else
        SM="none"
    fi
}

sha256_of() {
    local file=$1 out
    if command -v sha256sum >/dev/null 2>&1; then
        out=$(sha256sum "$file")
    elif command -v shasum >/dev/null 2>&1; then
        out=$(shasum -a 256 "$file")
    elif command -v openssl >/dev/null 2>&1; then
        out=$(openssl dgst -sha256 "$file")
        out=${out#*= }
    else
        die "No SHA-256 tool available (sha256sum / shasum / openssl)"
    fi
    printf '%s' "${out%% *}"
}

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

# normalize_node_type echoes the canonical protocol name, or fails.
normalize_node_type() {
    local t
    t=$(lower "$1")
    case "$t" in
        vless|reality|vless-reality|vision|vless-vision) echo "vless" ;;
        vmess|v2ray)                                      echo "vmess" ;;
        trojan|trojan-go)                                 echo "trojan" ;;
        shadowsocks|ss|ss2022|shadowsocks2022)            echo "shadowsocks" ;;
        hysteria2|hy2|hysteria)                           echo "hysteria2" ;;
        anytls)                                           echo "anytls" ;;
        tuic|tuic-v5)                                     echo "tuic" ;;
        mieru)                                            echo "mieru" ;;
        naive|naiveproxy)                                 echo "naive" ;;
        socks|socks5)                                     echo "socks" ;;
        http|https)                                       echo "http" ;;
        *) die "Unknown --node-type '$1' (vless|vmess|trojan|shadowsocks|hysteria2|anytls|tuic|mieru|naive|socks|http)" ;;
    esac
}

normalize_panel_type() {
    local t
    t=$(lower "$1")
    case "$t" in
        v2board|v3board|v3|v2|gvboard-compat) echo "v2board" ;;
        gvboard|gv|youyiboard)                echo "gvboard" ;;
        xboard|x)                             echo "xboard" ;;
        xiaov2board|xiaov2b)                  echo "xiaov2board" ;;
        ppanel)                               echo "ppanel" ;;
        sspanel|sspanel-uim|ssp)              echo "sspanel" ;;
        *) die "Unknown --panel-type '$1' (v2board|gvboard|xboard|xiaov2board|ppanel|sspanel)" ;;
    esac
}

normalize_cert_mode() {
    local m
    m=$(lower "$1")
    case "$m" in
        none|off|no|reality) echo "none" ;;
        file|manual|local)   echo "file" ;;
        http|http-01|webroot|acme) echo "http" ;;
        dns|dns-01|dns01)    echo "dns" ;;
        *) die "Unknown --cert-mode '$1' (none|file|http|dns)" ;;
    esac
}

# --------------------------------------------------------------------------- #
# Configuration file helpers (comment/format preserving)
# --------------------------------------------------------------------------- #
conf_get() { # conf_get <file> <key>  (global keys only, i.e. before the first [section])
    local file=$1 key=$2
    [[ -f "$file" ]] || return 1
    awk -v k="$key" '
        {
            t=$0
            sub(/^[ \t]+/, "", t)
            if (t ~ /^\[/) { exit }
            if (t ~ ("^" k "[ \t]*=")) {
                v=t
                sub(("^" k "[ \t]*=[ \t]*"), "", v)
                sub(/[ \t]+$/, "", v)
                gsub(/^"|"$/, "", v)
                print v
                found=1
                exit
            }
        }
        END { if (!found) exit 1 }
    ' "$file"
}

conf_upsert() { # conf_upsert <file> <key> <value>  (always writes into the global block)
    local file=$1 key=$2 value=$3
    [[ -f "$file" ]] || : >"$file"
    local tmp="${file}.tmp.$$"
    awk -v k="$key" -v v="$value" '
        BEGIN { done=0; sec=0 }
        {
            t=$0
            sub(/^[ \t]+/, "", t)
            if (t ~ /^\[/) {
                if (!sec) { sec=1; if (!done) { print k "=" v; done=1 } }
                print
                next
            }
            if (!sec && !done && t ~ ("^" k "[ \t]*=")) { print k "=" v; done=1; next }
            print
        }
        END { if (!done) print k "=" v }
    ' "$file" >"$tmp"
    mv -f "$tmp" "$file"
}

conf_delete() { # conf_delete <file> <key>
    local file=$1 key=$2
    [[ -f "$file" ]] || return 0
    local tmp="${file}.tmp.$$"
    awk -v k="$key" '
        BEGIN { sec=0 }
        {
            t=$0
            sub(/^[ \t]+/, "", t)
            if (t ~ /^\[/) sec=1
            if (!sec && t ~ ("^" k "[ \t]*=")) next
            print
        }
    ' "$file" >"$tmp"
    mv -f "$tmp" "$file"
}

section_upsert() { # section_upsert <file> <section> <key> <value>
    local file=$1 section=$2 key=$3 value=$4
    [[ -f "$file" ]] || : >"$file"
    # make sure the file ends with a newline before appending a section
    if [[ -s "$file" && -n "$(tail -c 1 "$file")" ]]; then printf '\n' >>"$file"; fi
    if ! grep -q "^\[${section}\]$" "$file" 2>/dev/null; then
        printf '\n[%s]\n' "$section" >>"$file"
    fi
    local tmp="${file}.tmp.$$"
    awk -v s="[$section]" -v k="$key" -v v="$value" '
        BEGIN { cur=""; done=0 }
        {
            t=$0
            sub(/^[ \t]+/, "", t)
            if (t ~ /^\[/) {
                if (cur == s && !done) { print k "=" v; done=1 }
                cur = (t == s) ? s : ""
                print
                next
            }
            if (cur == s && !done && t ~ ("^" k "[ \t]*=")) { print k "=" v; done=1; next }
            print
        }
        END { if (cur == s && !done) print k "=" v }
    ' "$file" >"$tmp"
    mv -f "$tmp" "$file"
}

# --------------------------------------------------------------------------- #
# Argument parsing
# --------------------------------------------------------------------------- #
parse_args() {
    # Accepts both ecosystems on one script:
    #   Elise style   : install --panel-url=... --api-key=... --node-id=...
    #   v2node style  : --api-host=... --node-id=... --api-key=...   (no subcommand)
    # and both `--flag=value` and `--flag value`.
    local arg key name value
    local value_flags=" panel-url api-host url host panel-key api-key token key node-id node node-type type protocol node-mode machine-code panel-type panel cert-mode cert-file key-file cert-domain domain cert-key-length acme-email email acme-server dns-provider listen listen-addr server-name sni check-interval submit-interval version repo local-binary download-url dns-env set "

    while (( $# )); do
        arg=$1
        case "$arg" in
            -h|--help|help) usage; exit 0 ;;
            --) shift; continue ;;
            -*)
                if [[ "$arg" == *=* ]]; then
                    key="${arg%%=*}"
                    value="${arg#*=}"
                    shift
                else
                    key="$arg"
                    name="${key#--}"
                    name="${name#-}"
                    name="${name//_/-}"
                    case "$name" in
                        force|no-start|purge|self-signed|allow-missing-cert|beta|yes|panel-insecure)
                            value="1"
                            shift
                            ;;
                        *)
                            if [[ "$value_flags" == *" $name "* ]]; then
                                (( $# >= 2 )) || die "Option '$arg' requires a value"
                                value="$2"
                                shift 2
                            else
                                die "Unknown option: $arg (see --help)"
                            fi
                            ;;
                    esac
                fi
                ;;
            *)
                if [[ -z "$CMD" ]]; then
                    case "$(lower "$arg")" in
                        install|setup|add|node-add|start|stop|restart|status|log|logs|config|update|uninstall|version|help)
                            CMD="$arg" ;;
                        v[0-9]*|[0-9]*)
                            VERSION="$arg"
                            CMD="install" ;;
                        *)
                            die "Unknown command '$arg' (see --help)" ;;
                    esac
                else
                    REST_ARGS+=("$arg")
                fi
                shift
                continue
                ;;
        esac

        name="${key#--}"
        name="${name//_/-}"
        case "$name" in
            panel-url|api-host|url|host)   PANEL_URL="$value" ;;
            panel-key|api-key|token|key)   API_KEY="$value" ;;
            node-id|node)                  NODE_ID="$value" ;;
            node-type|type|protocol)       NODE_TYPE="$value" ;;
            node-mode)                     NODE_MODE="$value" ;;
            machine-code)                  MACHINE_CODE="$value" ;;
            panel-type|panel)              PANEL_TYPE="$value" ;;
            cert-mode)                     CERT_MODE="$value" ;;
            cert-file)                     CERT_FILE="$value" ;;
            key-file)                      KEY_FILE="$value" ;;
            cert-domain|domain)            CERT_DOMAIN="$value" ;;
            cert-key-length)               CERT_KEY_LENGTH="$value" ;;
            acme-email|email)              ACME_EMAIL="$value" ;;
            acme-server)                   ACME_SERVER="$value" ;;
            dns-provider)                  DNS_PROVIDER="$value" ;;
            listen|listen-addr)            LISTEN_ADDR="$value" ;;
            server-name|sni)               SERVER_NAME="$value" ;;
            check-interval)                CHECK_INTERVAL="$value" ;;
            submit-interval)               SUBMIT_INTERVAL="$value" ;;
            version)                       VERSION="$value" ;;
            repo)                          ELISE_REPO="$value" ;;
            local-binary)                  LOCAL_BINARY="$value" ;;
            download-url)                  DOWNLOAD_URL="$value" ;;
            dns-env)                       DNS_ENVS+=("$value") ;;
            set)                           EXTRA_CONF+=("$value") ;;
            force)                         FORCE=1 ;;
            no-start)                      NO_START=1 ;;
            purge)                         PURGE=1 ;;
            self-signed)                   SELF_SIGNED=1 ;;
            allow-missing-cert)            ALLOW_MISSING_CERT=1 ;;
            beta)                          BETA=1 ;;
            panel-insecure)                PANEL_INSECURE=1 ;;
            *) die "Unknown option: $key (see --help)" ;;
        esac
    done

    CMD="${CMD:-install}"
    CMD=$(lower "$CMD")
    case "$CMD" in
        install|setup)              CMD="install" ;;
        add|node-add)               CMD="add" ;;
        start|stop|restart|status|log|logs|config|update|uninstall|version|help) ;;
        *) die "Unknown command '$CMD' (see --help)" ;;
    esac
    if [[ "$CMD" == "logs" ]]; then CMD="log"; fi
    return 0
}

# --------------------------------------------------------------------------- #
# Download / install the binary
# --------------------------------------------------------------------------- #
cleanup_work() {
    [[ -n "$WORK" && -d "$WORK" ]] && rm -rf -- "$WORK"
    WORK=""
}

download() { # download <url> <dest>
    local url=$1 dest=$2
    curl --fail --silent --show-error --location \
        --proto '=https' --proto-redir '=https' \
        --connect-timeout 15 --max-time 600 --retry 3 --retry-delay 2 \
        --output "$dest" "$url"
}

github_api_get() { # github_api_get <path> <dest>
    local path=$1 dest=$2
    curl --fail --silent --show-error --location \
        --proto '=https' --proto-redir '=https' \
        --connect-timeout 15 --max-time 120 --retry 2 \
        -H 'Accept: application/vnd.github+json' \
        -H 'X-GitHub-Api-Version: 2022-11-28' \
        --output "$dest" "https://api.github.com/repos/${ELISE_REPO}${path}"
}

# Pick the first matching tag out of a GitHub release payload (a single object
# for /releases/latest, or a list for --beta) without requiring python3.
release_tag_from() {
    local json=$1 kind=$2
    local -a tags=() drafts=() pres=()
    local line i
    while IFS= read -r line; do tags+=("$line"); done \
        < <(sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$json")
    while IFS= read -r line; do drafts+=("$line"); done \
        < <(sed -n 's/.*"draft"[[:space:]]*:[[:space:]]*\([a-z]*\).*/\1/p' "$json")
    while IFS= read -r line; do pres+=("$line"); done \
        < <(sed -n 's/.*"prerelease"[[:space:]]*:[[:space:]]*\([a-z]*\).*/\1/p' "$json")

    for ((i = 0; i < ${#tags[@]}; i++)); do
        if [[ "${drafts[$i]:-false}" == "true" ]]; then
            continue
        fi
        if [[ "$kind" == "prerelease" && "${pres[$i]:-false}" != "true" ]]; then
            continue
        fi
        printf '%s\n' "${tags[$i]#v}"
        return 0
    done
    return 1
}

resolve_release_tag() {
    if [[ -n "$VERSION" ]]; then
        printf '%s' "${VERSION#v}"
        return
    fi
    local json="${WORK}/release.json"
    if (( BETA )); then
        github_api_get "/releases?per_page=30" "$json" \
            || die "Cannot query GitHub releases for ${ELISE_REPO}"
        release_tag_from "$json" prerelease || die "No published pre-release for ${ELISE_REPO}"
    else
        github_api_get "/releases/latest" "$json" \
            || die "Cannot query GitHub releases for ${ELISE_REPO}"
        release_tag_from "$json" any || die "Cannot parse the GitHub release response"
    fi
}

stage_binary() { # stage_binary -> prints path of the staged binary
    # NOTE: must not collide with the `elise/` directory that release tarballs
    # extract into $WORK.
    local out="${WORK}/elise-bin"

    if [[ -n "$LOCAL_BINARY" ]]; then
        [[ -f "$LOCAL_BINARY" ]] || die "Local binary not found: $LOCAL_BINARY"
        cp -f "$LOCAL_BINARY" "$out"
        chmod 755 "$out"
        printf '%s' "$out"
        return
    fi

    # Offline mode: a dist/ directory shipped next to this script (bare binary
    # or the release tarball produced by scripts/package-release.sh).
    local self_dir
    self_dir=$(cd "$(dirname "${BASH_SOURCE[0]:-}")" 2>/dev/null && pwd || true)
    if [[ -n "$self_dir" && -f "${self_dir}/dist/elise-linux-${ARCH}" ]]; then
        log "Using local build: ${self_dir}/dist/elise-linux-${ARCH}" >&2
        cp -f "${self_dir}/dist/elise-linux-${ARCH}" "$out"
        chmod 755 "$out"
        printf '%s' "$out"
        return
    fi
    if [[ -n "$self_dir" && -f "${self_dir}/dist/elise-linux-${ARCH}.tar.gz" ]]; then
        log "Using local release tarball: ${self_dir}/dist/elise-linux-${ARCH}.tar.gz" >&2
        mkdir -p "${WORK}/localpkg"
        tar -xzf "${self_dir}/dist/elise-linux-${ARCH}.tar.gz" -C "${WORK}/localpkg"
        if [[ -f "${WORK}/localpkg/elise/elise" ]]; then
            cp -f "${WORK}/localpkg/elise/elise" "$out"
            chmod 755 "$out"
            printf '%s' "$out"
            return
        fi
        if [[ -f "${WORK}/elise/elise" ]]; then
            cp -f "${WORK}/elise/elise" "$out"
            chmod 755 "$out"
            printf '%s' "$out"
            return
        fi
    fi

    local base_url=""
    if [[ -n "$DOWNLOAD_URL" ]]; then
        case "$DOWNLOAD_URL" in
            *.tar.gz|*.tgz)
                download "$DOWNLOAD_URL" "${WORK}/pkg.tar.gz"
                tar -xzf "${WORK}/pkg.tar.gz" -C "$WORK"
                ;;
            *)
                download "$DOWNLOAD_URL" "$out"
                ;;
        esac
    else
        local tag
        tag=$(resolve_release_tag)
        base_url="https://github.com/${ELISE_REPO}/releases/download/v${tag}"
        log "Downloading Elise v${tag} for linux/${ARCH}" >&2
        local asset="elise-linux-${ARCH}"
        if download "${base_url}/${asset}.tar.gz" "${WORK}/pkg.tar.gz"; then
            if download "${base_url}/${asset}.tar.gz.sha256" "${WORK}/pkg.sha256" 2>/dev/null; then
                local expected actual
                expected=$(awk '{print $1}' "${WORK}/pkg.sha256")
                actual=$(sha256_of "${WORK}/pkg.tar.gz")
                [[ "$expected" == "$actual" ]] || die "SHA-256 mismatch for ${asset}.tar.gz"
                ok "SHA-256 verified" >&2
            else
                warn "No .sha256 asset published for v${tag}; skipping integrity check"
            fi
            tar -xzf "${WORK}/pkg.tar.gz" -C "$WORK"
        elif download "${base_url}/${asset}" "$out"; then
            warn "No release tarball for v${tag}; using the bare binary asset"
        else
            die "Cannot download Elise v${tag} for linux/${ARCH} from ${ELISE_REPO}"
        fi
    fi

    if [[ ! -f "$out" ]]; then
        # tarball layout: elise/elise or ./elise
        if [[ -f "${WORK}/elise/elise" ]]; then
            cp -f "${WORK}/elise/elise" "$out"
        else
            local found
            found=$(find "$WORK" -maxdepth 3 -type f -name 'elise*' ! -name '*.tar.gz' ! -name '*.sha256' | head -n1)
            [[ -n "$found" ]] || die "The downloaded archive does not contain the elise binary"
            cp -f "$found" "$out"
        fi
    fi
    chmod 755 "$out"
    printf '%s' "$out"
}

install_binary() {
    local staged=$1
    mkdir -p "$ELISE_DIR"
    install -m 755 "$staged" "${ELISE_DIR}/.elise.new"
    mv -f "${ELISE_DIR}/.elise.new" "$ELISE_BIN"
    ln -sf "$ELISE_BIN" "${ELISE_DIR}/elise-core" 2>/dev/null || true
    ok "Binary installed: ${ELISE_BIN}"
}

# --------------------------------------------------------------------------- #
# Service management
# --------------------------------------------------------------------------- #
service_active() {
    case "$SM" in
        systemd) systemctl is-active --quiet "${SERVICE_NAME}.service" ;;
        openrc)  rc-service "$SERVICE_NAME" status >/dev/null 2>&1 ;;
        *)       return 1 ;;
    esac
}

service_do() { # service_do start|stop|restart
    case "$SM" in
        systemd) systemctl "$1" "${SERVICE_NAME}.service" ;;
        openrc)  rc-service "$SERVICE_NAME" "$1" ;;
        *)       die "No supported service manager detected (systemd/OpenRC)" ;;
    esac
}

write_systemd_units() {
    mkdir -p "$SYSTEMD_DIR"
    cat >"${SYSTEMD_SERVICE}.new" <<EOF
[Unit]
Description=Elise Node Backend
Documentation=https://github.com/${ELISE_REPO}
After=network-online.target nss-lookup.target
Wants=network-online.target

[Service]
Type=simple
User=root
WorkingDirectory=${CONF_DIR}
ExecStart=${ELISE_BIN} run -c ${MAIN_CONF}
Restart=always
RestartSec=5s
LimitNOFILE=1048576
LimitNPROC=infinity
TasksMax=infinity
AmbientCapabilities=CAP_NET_BIND_SERVICE CAP_NET_ADMIN
CapabilityBoundingSet=CAP_NET_BIND_SERVICE CAP_NET_ADMIN
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF
    cat >"${SYSTEMD_TEMPLATE}.new" <<EOF
[Unit]
Description=Elise Node Backend (instance %i)
Documentation=https://github.com/${ELISE_REPO}
After=network-online.target nss-lookup.target
Wants=network-online.target

[Service]
Type=simple
User=root
WorkingDirectory=${CONF_DIR}/%i
ExecStart=${ELISE_BIN} run -c ${CONF_DIR}/%i/elise.conf
Restart=always
RestartSec=5s
LimitNOFILE=1048576
LimitNPROC=infinity
TasksMax=infinity
AmbientCapabilities=CAP_NET_BIND_SERVICE CAP_NET_ADMIN
CapabilityBoundingSet=CAP_NET_BIND_SERVICE CAP_NET_ADMIN
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF
    mv -f "${SYSTEMD_SERVICE}.new" "$SYSTEMD_SERVICE"
    mv -f "${SYSTEMD_TEMPLATE}.new" "$SYSTEMD_TEMPLATE"
    # `daemon-reload` can fail in containers/VMs without a live systemd even
    # though the unit files are fine; never abort an install for it.
    if ! systemctl daemon-reload 2>/dev/null; then
        warn "systemctl daemon-reload failed; units written but not reloaded"
    fi
    systemctl enable "${SERVICE_NAME}.service" >/dev/null 2>&1 \
        || warn "systemctl enable failed; enable it manually: systemctl enable elise"
    ok "systemd units installed (elise.service, elise@.service)"
}

write_openrc_script() {
    cat >"${OPENRC_FILE}.new" <<EOF
#!/sbin/openrc-run
name="elise"
description="Elise Node Backend"
command="${ELISE_BIN}"
command_args="run -c ${MAIN_CONF}"
command_background=true
pidfile="/run/\${RC_SVCNAME}.pid"
output_log="${LOG_DIR}/elise.log"
error_log="${LOG_DIR}/elise.log"

depend() {
    need net
    after firewall
}
EOF
    chmod 755 "${OPENRC_FILE}.new"
    mv -f "${OPENRC_FILE}.new" "$OPENRC_FILE"
    rc-update add "$SERVICE_NAME" default >/dev/null 2>&1 || true
    ok "OpenRC service installed (/etc/init.d/elise)"
}

write_fallback_cli() { # write_fallback_cli <path>
    local dest=$1
    cat >"$dest" <<'WRAPPER'
#!/usr/bin/env bash
set -uo pipefail
CORE=/usr/local/elise/elise
CONF=/etc/elise/elise.conf
REPO=${ELISE_REPO:-g9m2bf684v-ai/Elise-Backend-new-main}

manager() {
    if command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]]; then echo systemd
    elif command -v rc-service >/dev/null 2>&1; then echo openrc
    else echo none; fi
}

act() {
    case "$(manager)" in
        systemd) systemctl "$1" elise.service ;;
        openrc)  rc-service elise "$1" ;;
        *)       echo "no service manager; run: $CORE run -c $CONF" >&2; return 1 ;;
    esac
}

remote_install() {
    curl -fsSL "https://raw.githubusercontent.com/${REPO}/main/install.sh" -o /tmp/.elise-install.$$ \
        && bash /tmp/.elise-install.$$ "$@"
    local rc=$?
    rm -f /tmp/.elise-install.$$
    return $rc
}

case "${1:-help}" in
    start)   act start ;;
    stop)    act stop ;;
    restart) act restart ;;
    status)
        echo "core : ${CORE}"
        "${CORE}" --version 2>/dev/null || echo "core : missing"
        echo "nodes: $(awk -F= '/^node_id=/{print $2}' "$CONF" 2>/dev/null || echo none)"
        case "$(manager)" in
            systemd) systemctl status elise.service --no-pager -l 2>/dev/null | sed -n '1,12p' ;;
            openrc)  rc-service elise status ;;
            *)       echo "state: no service manager detected" ;;
        esac
        ;;
    log|logs)
        case "$(manager)" in
            systemd) journalctl -u elise -f -n "${2:-100}" ;;
            *)       tail -n "${2:-100}" -f /var/log/elise/elise.log ;;
        esac
        ;;
    config | configs)
        sed -e 's/^\(panel_key=\).*/\1********/' "$CONF"
        ;;
    update)
        shift || true
        remote_install update "$@"
        ;;
    uninstall)
        shift || true
        remote_install uninstall "$@"
        ;;
    run)     exec "${CORE}" run -c "$CONF" ;;
    version|-v|--version) "${CORE}" --version ;;
    help|-h|--help|"")
        cat <<'EOT'
elise: Elise-Backend management
  elise start | stop | restart | status
  elise log [-f] [-n N]
  elise config
  elise update [--version=vX.Y.Z]
  elise uninstall [--purge]
EOT
        ;;
    *) echo "unknown command: $1 (try: elise help)" >&2; exit 1 ;;
esac
WRAPPER
}

install_management_cli() {
    mkdir -p "$(dirname "$BIN_LINK")"
    local staged_cli=""
    if [[ -f "${WORK}/elise/elise.sh" ]]; then
        staged_cli="${WORK}/elise/elise.sh"
    elif [[ -f "${WORK}/elise.sh" ]]; then
        staged_cli="${WORK}/elise.sh"
    fi
    if [[ -z "$staged_cli" ]]; then
        # Try the repository copy; never fail the whole installation over it.
        if curl --fail --silent --show-error --location --max-time 60 \
            --output "${WORK}/elise.sh" \
            "https://raw.githubusercontent.com/${ELISE_REPO}/main/scripts/elise.sh" 2>/dev/null; then
            staged_cli="${WORK}/elise.sh"
        fi
    fi
    if [[ -n "$staged_cli" ]]; then
        install -m 755 "$staged_cli" "${BIN_LINK}.new"
        sed -i 's/\r$//' "${BIN_LINK}.new" 2>/dev/null || true
        mv -f "${BIN_LINK}.new" "$BIN_LINK"
        ok "Management CLI installed: elise start|stop|restart|status|log|config|update|uninstall"
    else
        # Offline fallback: a self-contained CLI with the same quick commands.
        write_fallback_cli "${BIN_LINK}.new"
        chmod 755 "${BIN_LINK}.new"
        mv -f "${BIN_LINK}.new" "$BIN_LINK"
        ok "Management CLI installed: elise start|stop|restart|status|log|config|update|uninstall"
    fi
    ln -sf "$BIN_LINK" /usr/bin/elise 2>/dev/null || true
}

# --------------------------------------------------------------------------- #
# Certificates
# --------------------------------------------------------------------------- #
ensure_cert_dir() {
    mkdir -p "$CERT_DIR"
    chmod 700 "$CERT_DIR"
}

generate_self_signed() { # generate_self_signed <domain> <cert> <key>
    local domain=$1 cert=$2 key=$3
    require_cmd openssl
    mkdir -p "$(dirname "$cert")" "$(dirname "$key")"
    local cnf="${cert}.openssl.cnf"
    cat >"$cnf" <<EOF
[req]
default_bits = 2048
prompt = no
default_md = sha256
distinguished_name = dn
x509_extensions = v3_req

[dn]
CN = ${domain}

[v3_req]
subjectAltName = DNS:${domain}
basicConstraints = CA:FALSE
keyUsage = digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
EOF
    if ! openssl req -x509 -nodes -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
        -days 3650 -config "$cnf" -keyout "$key" -out "$cert" >/dev/null 2>&1; then
        # Older LibreSSL builds cannot use `-pkeyopt`; fall back to RSA.
        openssl req -x509 -nodes -newkey rsa:2048 -days 3650 -config "$cnf" \
            -keyout "$key" -out "$cert" >/dev/null 2>&1 \
            || die "openssl failed to generate a self-signed certificate"
    fi
    rm -f "$cnf"
    chmod 600 "$key"
    chmod 644 "$cert"
    ok "Self-signed certificate generated for ${domain}"
}

# acme.sh provider aliases -> acme.sh dnsapi names
acme_dns_provider() {
    local p
    p=$(lower "$1")
    case "$p" in
        cf|cloudflare)        echo "dns_cf" ;;
        aliyun|ali)           echo "dns_ali" ;;
        dnspod|dp|tencent)    echo "dns_dp" ;;
        route53|aws)          echo "dns_aws" ;;
        gd|godaddy)           echo "dns_gd" ;;
        namecheap)            echo "dns_namecheap" ;;
        duckdns)              echo "dns_duckdns" ;;
        dns_*)                echo "$p" ;;
        *" "*|"")             die "Invalid --dns-provider '$1'" ;;
        *)                    echo "dns_$p" ;;
    esac
}

issue_dns_cert() { # issue_dns_cert <domain> <provider> <cert> <key>
    local domain=$1 provider=$2 cert=$3 key=$4
    require_cmd curl
    local provider_norm
    provider_norm=$(acme_dns_provider "$provider")

    if [[ ! -x "${HOME}/.acme.sh/acme.sh" ]]; then
        log "Installing acme.sh for DNS-01 validation"
        curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
            https://get.acme.sh | sh -s -- --nocron >/dev/null 2>&1 \
            || die "Cannot install acme.sh (needed for --cert-mode=dns)"
    fi
    local acme="${HOME}/.acme.sh/acme.sh"
    [[ -x "$acme" ]] || die "acme.sh is not available at ${acme}"

    if [[ -n "$ACME_EMAIL" ]]; then
        "$acme" --register-account -m "$ACME_EMAIL" >/dev/null 2>&1 || \
            warn "acme.sh account registration returned an error; continuing"
    fi
    case "${ACME_SERVER:-letsencrypt}" in
        letsencrypt) "$acme" --set-default-ca --server letsencrypt >/dev/null 2>&1 ;;
        zerossl)     "$acme" --set-default-ca --server zerossl >/dev/null 2>&1 ;;
        buypass)     "$acme" --set-default-ca --server buypass >/dev/null 2>&1 ;;
        google)      "$acme" --set-default-ca --server google >/dev/null 2>&1 ;;
    esac

    mkdir -p "$(dirname "$cert")" "$(dirname "$key")"
    log "Issuing a certificate for ${domain} via ${provider_norm} (DNS-01)"
    local -a issue_cmd=("$acme" --issue --dns "$provider_norm" -d "$domain" --keylength "${CERT_KEY_LENGTH:-ec-256}")
    local issued=0
    if (( ${#DNS_ENVS[@]} )); then
        env "${DNS_ENVS[@]}" "${issue_cmd[@]}" >/dev/null 2>&1 && issued=1
    else
        "${issue_cmd[@]}" >/dev/null 2>&1 && issued=1
    fi
    if (( ! issued )); then
        err "acme.sh failed to issue the certificate."
        err "Re-run manually to see details:  ${acme} --issue --dns ${provider_norm} -d ${domain} --debug"
        die "DNS-01 certificate issuance failed"
    fi
    "$acme" --install-cert -d "$domain" \
        --key-file "$key" \
        --fullchain-file "$cert" \
        --reloadcmd "systemctl restart ${SERVICE_NAME} 2>/dev/null || rc-service ${SERVICE_NAME} restart" >/dev/null 2>&1 \
        || die "acme.sh issued the certificate but could not install it to ${cert}/${key}"
    chmod 600 "$key"; chmod 644 "$cert"
    ok "Certificate installed: ${cert} / ${key} (auto-renewed by acme.sh)"
}

# --------------------------------------------------------------------------- #
# Config generation
# --------------------------------------------------------------------------- #
validate_inputs() {
    [[ -n "$PANEL_URL" ]] || die "--panel-url is required"
    [[ "$PANEL_URL" =~ ^https?:// ]] || die "--panel-url must start with http:// or https://"
    if [[ -z "$API_KEY" && -z "$MACHINE_CODE" ]]; then
        die "--api-key is required (or --machine-code for a gvboard machine)"
    fi
    if [[ -z "$PANEL_TYPE" && -n "$MACHINE_CODE" ]]; then
        PANEL_TYPE="gvboard"
    fi
    if [[ -n "$NODE_MODE" ]]; then
        case "$(lower "$NODE_MODE")" in
            auto|classic|v2node) NODE_MODE=$(lower "$NODE_MODE") ;;
            *) die "--node-mode must be auto, classic or v2node" ;;
        esac
    fi
    [[ -n "$NODE_ID" ]]   || die "--node-id is required"
    [[ "$NODE_ID" =~ ^[0-9]+$ ]] || die "--node-id must be numeric"
    if [[ -n "$PANEL_TYPE" ]]; then PANEL_TYPE=$(normalize_panel_type "$PANEL_TYPE"); fi
    if [[ -n "$NODE_TYPE" ]]; then  NODE_TYPE=$(normalize_node_type "$NODE_TYPE"); fi
    if [[ -n "$CERT_MODE" ]]; then
        CERT_MODE=$(normalize_cert_mode "$CERT_MODE")
    elif [[ -n "$CERT_FILE" || -n "$KEY_FILE" ]]; then
        CERT_MODE="file"
    elif [[ -n "$CERT_DOMAIN" ]]; then
        CERT_MODE="http"
    else
        CERT_MODE="none"
    fi

    case "$CERT_MODE" in
        file)
            CERT_FILE="${CERT_FILE:-${CERT_DIR}/cert.pem}"
            KEY_FILE="${KEY_FILE:-${CERT_DIR}/key.pem}"
            ;;
        http)
            [[ -n "$CERT_DOMAIN" ]] || die "--cert-mode=http requires --cert-domain"
            CERT_FILE="${CERT_FILE:-${CERT_DIR}/cert.pem}"
            KEY_FILE="${KEY_FILE:-${CERT_DIR}/key.pem}"
            ;;
        dns)
            [[ -n "$CERT_DOMAIN" ]]  || die "--cert-mode=dns requires --cert-domain"
            [[ -n "$DNS_PROVIDER" ]] || die "--cert-mode=dns requires --dns-provider"
            CERT_FILE="${CERT_FILE:-${CERT_DIR}/cert.pem}"
            KEY_FILE="${KEY_FILE:-${CERT_DIR}/key.pem}"
            ;;
        none) ;;
    esac

    if [[ -n "$CHECK_INTERVAL" && ! "$CHECK_INTERVAL" =~ ^[0-9]+$ ]]; then die "--check-interval must be numeric"; fi
    if [[ -n "$SUBMIT_INTERVAL" && ! "$SUBMIT_INTERVAL" =~ ^[0-9]+$ ]]; then die "--submit-interval must be numeric"; fi
}

certificate_preflight() {
    [[ "$CERT_MODE" == "file" ]] || return 0
    ensure_cert_dir
    mkdir -p "$(dirname "$CERT_FILE")" "$(dirname "$KEY_FILE")"
    local missing=0
    [[ -f "$CERT_FILE" ]] || missing=1
    [[ -f "$KEY_FILE" ]]  || missing=1
    if (( missing )); then
        if (( SELF_SIGNED )); then
            local domain="${CERT_DOMAIN:-${SERVER_NAME:-$(hostname -f 2>/dev/null || hostname)}}"
            generate_self_signed "$domain" "$CERT_FILE" "$KEY_FILE"
        elif (( ALLOW_MISSING_CERT )); then
            warn "Certificate files are missing: ${CERT_FILE} / ${KEY_FILE}"
            warn "Elise will fail to start TLS listeners until they exist"
        else
            die "Certificate files not found: ${CERT_FILE} / ${KEY_FILE}
  * copy them first, or
  * use --self-signed to bootstrap, or
  * use --allow-missing-cert to install anyway"
        fi
    fi
}

write_base_config() {
    mkdir -p "$CONF_DIR" "$NODES_DIR" "$LOG_DIR"
    chmod 700 "$CONF_DIR"
    if [[ ! -f "$MAIN_CONF" ]]; then
        cat >"$MAIN_CONF" <<EOF
# Elise-Backend configuration
# Generated by install.sh v${SCRIPT_VERSION}. Keep this file at chmod 600.
type=${PANEL_TYPE:-v2board}
panel_url=${PANEL_URL}
panel_key=${API_KEY}

# Comma separated node ids handled by this process.
node_id=${NODE_ID}

check_interval=${CHECK_INTERVAL:-60}
submit_interval=${SUBMIT_INTERVAL:-60}

listen=0.0.0.0
multi_node_listen_strategy=auto

auto_tls=true
fake_sni=localhost

proxy_protocol=off
force_proxy_protocol=false

routes_file=${CONF_DIR}/routes.toml
dns_file=${CONF_DIR}/dns.yml
block_list_file=${CONF_DIR}/blockList
white_list_file=${CONF_DIR}/whiteList

dns_strategy=prefer_ipv4
auto_out_ip=false
out_ip_ipv4=
out_ip_ipv6=

device_limit_window=300
device_limit_prefix_ipv4=32
device_limit_prefix_ipv6=64

domain_sniff=true
sniff_redirect=false
forbidden_bit_torrent=true
forbidden_ports=
ban_private_ip=false

submit_traffic_min_traffic=0
submit_alive_ip_min_traffic=0

# Set to true when the panel enables audit rules (V3Board/Gvboard /audit).
panel_audit_enable=true

log_level=info
log_file=
audit_log_file=
EOF
        chmod 600 "$MAIN_CONF"
        ok "Configuration created: ${MAIN_CONF}"
    else
        log "Existing configuration kept, updating panel/node keys"
    fi

    # Panel connection is always safe to refresh.
    conf_upsert "$MAIN_CONF" "type" "${PANEL_TYPE:-$(conf_get "$MAIN_CONF" type || echo v2board)}"
    conf_upsert "$MAIN_CONF" "panel_url" "$PANEL_URL"
    conf_upsert "$MAIN_CONF" "panel_key" "$API_KEY"
    if [[ -n "$NODE_MODE" ]]; then conf_upsert "$MAIN_CONF" "node_mode" "$NODE_MODE"; fi
    if (( PANEL_INSECURE )); then conf_upsert "$MAIN_CONF" "panel_insecure" "true"; fi
    if [[ -n "$CHECK_INTERVAL" ]]; then
        conf_upsert "$MAIN_CONF" "check_interval" "$CHECK_INTERVAL"
    fi
    if [[ -n "$SUBMIT_INTERVAL" ]]; then
        conf_upsert "$MAIN_CONF" "submit_interval" "$SUBMIT_INTERVAL"
    fi
    return 0
}

install_support_files() {
    mkdir -p "$CONF_DIR"
    local src_dir="" name
    if [[ -d "${WORK}/elise/example" ]]; then
        src_dir="${WORK}/elise/example"
    elif [[ -d "$(dirname "${BASH_SOURCE[0]:-}")/example" ]]; then
        src_dir="$(cd "$(dirname "${BASH_SOURCE[0]:-}")" && pwd)/example"
    fi
    if [[ -n "$src_dir" ]]; then
        for name in routes.toml dns.yml blockList whiteList; do
            if [[ -f "${src_dir}/${name}" && ! -e "${CONF_DIR}/${name}" ]]; then
                install -m 600 "${src_dir}/${name}" "${CONF_DIR}/${name}"
            fi
        done
    else
        : >"${CONF_DIR}/blockList"
        : >"${CONF_DIR}/whiteList"
        [[ -f "${CONF_DIR}/routes.toml" ]] || printf '# Elise routes\n' >"${CONF_DIR}/routes.toml"
        [[ -f "${CONF_DIR}/dns.yml" ]] || printf '# Elise dns\n' >"${CONF_DIR}/dns.yml"
    fi
}

write_node_section() { # write_node_section <node_id>
    local id=$1
    if [[ -n "$NODE_TYPE" ]]; then
        section_upsert "$MAIN_CONF" "node_${id}" "node_type" "$NODE_TYPE"
    fi
    if [[ -n "$LISTEN_ADDR" ]]; then
        section_upsert "$MAIN_CONF" "node_${id}" "listen_addr" "$LISTEN_ADDR"
    fi
    if [[ -n "$SERVER_NAME" ]]; then
        section_upsert "$MAIN_CONF" "node_${id}" "cert_domain" "$SERVER_NAME"
    fi
    section_upsert "$MAIN_CONF" "node_${id}" "cert_mode" "$CERT_MODE"
    case "$CERT_MODE" in
        file)
            section_upsert "$MAIN_CONF" "node_${id}" "cert_file" "$CERT_FILE"
            section_upsert "$MAIN_CONF" "node_${id}" "key_file" "$KEY_FILE"
            ;;
        http)
            section_upsert "$MAIN_CONF" "node_${id}" "cert_domain" "$CERT_DOMAIN"
            section_upsert "$MAIN_CONF" "node_${id}" "cert_file" "$CERT_FILE"
            section_upsert "$MAIN_CONF" "node_${id}" "key_file" "$KEY_FILE"
            if [[ -n "$CERT_KEY_LENGTH" ]]; then
                section_upsert "$MAIN_CONF" "node_${id}" "cert_key_length" "$CERT_KEY_LENGTH"
            fi
            if [[ -n "$ACME_EMAIL" ]]; then
                section_upsert "$MAIN_CONF" "node_${id}" "acme_email" "$ACME_EMAIL"
            fi
            if [[ -n "$ACME_SERVER" ]]; then
                section_upsert "$MAIN_CONF" "node_${id}" "acme_server" "$ACME_SERVER"
            fi
            ;;
        dns)
            # DNS-01 is completed by acme.sh; the core consumes the resulting files.
            section_upsert "$MAIN_CONF" "node_${id}" "cert_mode" "file"
            section_upsert "$MAIN_CONF" "node_${id}" "cert_file" "$CERT_FILE"
            section_upsert "$MAIN_CONF" "node_${id}" "key_file" "$KEY_FILE"
            if [[ -n "$CERT_DOMAIN" ]]; then
                section_upsert "$MAIN_CONF" "node_${id}" "cert_domain" "$CERT_DOMAIN"
            fi
            ;;
    esac
    local pair
    for pair in ${EXTRA_CONF[@]+"${EXTRA_CONF[@]}"}; do
        if [[ -n "$pair" && "$pair" == *=* ]]; then
            section_upsert "$MAIN_CONF" "node_${id}" "${pair%%=*}" "${pair#*=}"
        fi
    done
    return 0
}

node_id_list() {
    conf_get "$MAIN_CONF" node_id 2>/dev/null || true
}

# --------------------------------------------------------------------------- #
# Gvboard native enroll
# --------------------------------------------------------------------------- #
enroll_machine() {
    local url="${PANEL_URL%/}/api/v2/server/machine/enroll"
    local version host body resp token status
    version=$("$ELISE_BIN" --version 2>/dev/null | awk '{print $NF}' || true)
    version="${version:-unknown}"
    host=$(hostname -f 2>/dev/null || hostname 2>/dev/null || echo elise-node)
    body=$(printf '{"code":"%s","hostname":"%s","version":"%s"}' \
        "$MACHINE_CODE" "$host" "$version")
    log "Enrolling this machine with the Gvboard panel"
    resp=$(curl --silent --show-error --location --proto '=https' --proto-redir '=https' \
        --connect-timeout 15 --max-time 60 --retry 2 \
        -H 'Content-Type: application/json' -H 'Accept: application/json' \
        -X POST --data "$body" --write-out '\n%{http_code}' "$url") \
        || die "machine enroll request failed"
    status=$(printf '%s' "$resp" | tail -n1)
    resp=$(printf '%s' "$resp" | sed '$d')
    [[ "$status" == 200 ]] || die "machine enroll returned HTTP ${status}: ${resp}
  * the code is single-use and expires after 30 minutes
  * node_machine_enable must be enabled in the panel
  * this server IP must be allowed"
    token=$(printf '%s' "$resp" | sed -n 's/.*"token"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
    [[ -n "$token" ]] || die "machine enroll response has no token: ${resp}"
    API_KEY="$token"
    ok "Machine enrolled; credential stored as panel_key"
}

# --------------------------------------------------------------------------- #
# Commands
# --------------------------------------------------------------------------- #
cmd_install() {
    validate_inputs
    detect_arch
    detect_service_manager
    require_cmd curl
    mkdir -p "$CONF_DIR" "$NODES_DIR" "$LOG_DIR"

    if [[ "$CERT_MODE" == "dns" ]]; then
        issue_dns_cert "$CERT_DOMAIN" "$DNS_PROVIDER" "$CERT_FILE" "$KEY_FILE"
    else
        certificate_preflight
    fi

    WORK=$(mktemp -d)
    trap cleanup_work EXIT
    local staged
    staged=$(stage_binary)
    [[ -f "$staged" ]] || die "Binary staging failed (no executable at ${staged})"
    install_binary "$staged"

    if [[ -n "$MACHINE_CODE" ]]; then
        enroll_machine
    fi

    write_base_config
    install_support_files
    if (( FORCE )); then
        conf_upsert "$MAIN_CONF" "node_id" "$NODE_ID"
    else
        # merge with the existing node id list instead of replacing it
        local existing
        existing=$(node_id_list)
        local merged=""
        local id
        local -a ids=()
        IFS=',' read -r -a ids <<<"${existing//[[:space:]]/}"
        for id in "${ids[@]}"; do
            [[ -z "$id" ]] && continue
            [[ "$id" == "$NODE_ID" ]] && continue
            merged+="${merged:+,}${id}"
        done
        merged+="${merged:+,}${NODE_ID}"
        conf_upsert "$MAIN_CONF" "node_id" "$merged"
    fi
    write_node_section "$NODE_ID"
    chmod 600 "$MAIN_CONF"

    # Validate what we just wrote before touching the service.
    if ! "$ELISE_BIN" --version >/dev/null 2>&1; then
        warn "The installed binary did not report a version; continuing"
    fi

    case "$SM" in
        systemd) write_systemd_units ;;
        openrc)  write_openrc_script ;;
        *)       warn "No systemd/OpenRC detected: run ${ELISE_BIN} run -c ${MAIN_CONF} manually" ;;
    esac
    install_management_cli

    if (( NO_START )) || [[ "$SM" == "none" ]]; then
        ok "Installed. Start it with: elise start"
    else
        if service_active; then
            service_do restart
        else
            service_do start
        fi
        sleep 1
        if service_active; then
            ok "Elise is running (node ${NODE_ID}, ${PANEL_TYPE:-auto} panel, ${CERT_MODE} certificate)"
        else
            err "The service did not stay up; check: elise log"
        fi
    fi

    printf '\n'
    ok "Panel : ${PANEL_URL}"
    ok "Node  : ${NODE_ID} (${NODE_TYPE:-auto from panel})"
    ok "Config: ${MAIN_CONF}"
    printf '  elise status | elise log -f | elise config\n'
}

cmd_add() {
    [[ -f "$MAIN_CONF" ]] || die "No installation found (${MAIN_CONF}). Run: bash install.sh install ..."
    [[ -n "$NODE_ID" ]] || die "add requires --node-id"
    [[ "$NODE_ID" =~ ^[0-9]+$ ]] || die "--node-id must be numeric"
    detect_arch
    detect_service_manager

    if [[ -n "$PANEL_URL" ]]; then conf_upsert "$MAIN_CONF" "panel_url" "$PANEL_URL"; fi
    if [[ -n "$API_KEY" ]]; then   conf_upsert "$MAIN_CONF" "panel_key" "$API_KEY"; fi
    if [[ -n "$PANEL_TYPE" ]]; then
        conf_upsert "$MAIN_CONF" "type" "$(normalize_panel_type "$PANEL_TYPE")"
    fi
    [[ -n "$NODE_TYPE" ]] && NODE_TYPE=$(normalize_node_type "$NODE_TYPE")
    if [[ -n "$CERT_MODE" ]]; then CERT_MODE=$(normalize_cert_mode "$CERT_MODE"); else CERT_MODE="file"; fi
    CERT_FILE="${CERT_FILE:-${CERT_DIR}/cert.pem}"
    KEY_FILE="${KEY_FILE:-${CERT_DIR}/key.pem}"

    local existing merged=""
    existing=$(node_id_list)
    local -a ids=()
    local id
    IFS=',' read -r -a ids <<<"${existing//[[:space:]]/}"
    for id in "${ids[@]}"; do
        [[ -z "$id" ]] && continue
        [[ "$id" == "$NODE_ID" ]] && { die "Node ${NODE_ID} is already configured"; }
        merged+="${merged:+,}${id}"
    done
    merged+="${merged:+,}${NODE_ID}"

    local backup="${MAIN_CONF}.bak.$(date +%Y%m%d%H%M%S)"
    cp -p "$MAIN_CONF" "$backup"

    if [[ "$CERT_MODE" == "dns" ]]; then
        issue_dns_cert "$CERT_DOMAIN" "$DNS_PROVIDER" "$CERT_FILE" "$KEY_FILE"
    elif [[ "$CERT_MODE" == "file" ]]; then
        ensure_cert_dir
        if [[ ! -f "$CERT_FILE" || ! -f "$KEY_FILE" ]]; then
            if (( SELF_SIGNED )); then
                generate_self_signed "${CERT_DOMAIN:-${SERVER_NAME:-node}}" "$CERT_FILE" "$KEY_FILE"
            elif (( ! ALLOW_MISSING_CERT )); then
                mv -f "$backup" "$MAIN_CONF"
                die "Certificate files not found: ${CERT_FILE} / ${KEY_FILE}"
            fi
        fi
    fi

    conf_upsert "$MAIN_CONF" "node_id" "$merged"
    write_node_section "$NODE_ID"
    chmod 600 "$MAIN_CONF"

    ok "Node ${NODE_ID} appended (ids: ${merged}); previous nodes untouched"
    if [[ "$SM" != "none" && $NO_START -eq 0 ]]; then
        service_do restart
        ok "Service restarted with the new node"
    else
        warn "Restart to activate: elise restart"
    fi
}

cmd_start()   { detect_service_manager; service_do start;   ok "started"; }
cmd_stop()    { detect_service_manager; service_do stop;    ok "stopped"; }
cmd_restart() { detect_service_manager; service_do restart; ok "restarted"; }

cmd_status() {
    detect_service_manager
    echo "Elise-Backend ${SCRIPT_VERSION}"
    echo "binary : ${ELISE_BIN}"
    [[ -x "$ELISE_BIN" ]] && echo "version: $("$ELISE_BIN" --version 2>/dev/null || echo unknown)"
    echo "config : ${MAIN_CONF}"
    local ids
    ids=$(node_id_list)
    echo "nodes  : ${ids:-<none>}"
    if [[ "$SM" != "none" ]]; then
        echo "state  : $(service_active && echo running || echo stopped)"
        case "$SM" in
            systemd) systemctl status "${SERVICE_NAME}.service" --no-pager -l 2>/dev/null | sed -n '1,12p' ;;
            openrc)  rc-service "$SERVICE_NAME" status ;;
        esac
    else
        echo "state  : no service manager (run manually)"
    fi
}

cmd_log() {
    detect_service_manager
    local follow=0 lines=100
    while (( $# )); do
        case "$1" in
            -f|--follow) follow=1 ;;
            -n|--lines)  lines="${2:-100}"; shift ;;
        esac
        shift
    done
    case "$SM" in
        systemd)
            if (( follow )); then journalctl -u "${SERVICE_NAME}" -f -n "$lines"; else journalctl -u "${SERVICE_NAME}" -n "$lines" --no-pager; fi
            ;;
        *)
            local file="${LOG_DIR}/elise.log"
            [[ -f "$file" ]] || die "No log file at ${file}"
            if (( follow )); then tail -n "$lines" -f "$file"; else tail -n "$lines" "$file"; fi
            ;;
    esac
}

cmd_config() {
    [[ -f "$MAIN_CONF" ]] || die "No configuration at ${MAIN_CONF}"
    if (( $# )); then
        local pair
        for pair in "$@"; do
            [[ "$pair" == *=* ]] || die "config expects key=value pairs"
            conf_upsert "$MAIN_CONF" "${pair%%=*}" "${pair#*=}"
            ok "set ${pair%%=*}"
        done
        return
    fi
    sed -e 's/^\(panel_key=\).*/\1********/' -e 's/^\(api_key=\).*/\1********/' "$MAIN_CONF"
}

cmd_update() {
    detect_arch
    WORK=$(mktemp -d)
    trap cleanup_work EXIT
    detect_service_manager
    require_cmd curl
    local staged
    staged=$(stage_binary)
    [[ -f "$staged" ]] || die "Binary staging failed (no executable at ${staged})"
    install_binary "$staged"
    if [[ "$SM" != "none" ]]; then
        write_systemd_units 2>/dev/null || true
        service_do restart
    fi
    ok "binary updated; configuration preserved"
}

cmd_uninstall() {
    detect_service_manager
    if (( ! PURGE )); then
        printf 'This removes the Elise service and binary. Configuration in %s is kept.\n' "$CONF_DIR"
        printf 'Use --purge to also delete %s.\n' "$CONF_DIR"
    fi
    if [[ "$SM" == "systemd" ]]; then
        systemctl stop "${SERVICE_NAME}.service" 2>/dev/null || true
        systemctl disable "${SERVICE_NAME}.service" 2>/dev/null || true
        rm -f "$SYSTEMD_SERVICE" "$SYSTEMD_TEMPLATE"
        systemctl daemon-reload 2>/dev/null || true
    elif [[ "$SM" == "openrc" ]]; then
        rc-service "$SERVICE_NAME" stop 2>/dev/null || true
        rc-update del "$SERVICE_NAME" default 2>/dev/null || true
        rm -f "$OPENRC_FILE"
    fi
    rm -f "$BIN_LINK" /usr/bin/elise
    rm -rf "$ELISE_DIR"
    if (( PURGE )); then
        rm -rf "$CONF_DIR" "$LOG_DIR"
        ok "Elise removed, including ${CONF_DIR}"
    else
        ok "Elise removed; configuration kept in ${CONF_DIR}"
    fi
}

# --------------------------------------------------------------------------- #
# Entry point
# --------------------------------------------------------------------------- #
main() {
    resolve_default_repo
    parse_args "$@"
    case "$CMD" in
        help)      usage ;;
        version)   printf 'install.sh %s (repo %s)\n' "$SCRIPT_VERSION" "$ELISE_REPO" ;;
        install)   need_root; cmd_install ;;
        add)       need_root; cmd_add ;;
        start|stop|restart) need_root; "cmd_${CMD}" ;;
        status)    cmd_status ;;
        log)       cmd_log ${REST_ARGS[@]+"${REST_ARGS[@]}"} ;;
        config)    need_root; cmd_config ${REST_ARGS[@]+"${REST_ARGS[@]}"} ;;
        update)    need_root; cmd_update ;;
        uninstall) need_root; cmd_uninstall ;;
    esac
}

# Run the script when executed (`bash install.sh ...`) or piped
# (`curl ... | bash -s -- ...`); skip when sourced for testing.
if [[ -z "${BASH_SOURCE[0]:-}" || "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
