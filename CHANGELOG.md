# Changelog

## 2.0.3 — panel TLS diagnostics and native CA roots

Reported on a VPS: `curl` reached the panel fine while the node logged
`v2node API: error sending request for url (...)` and then wrongly fell back to
probing seven protocols ("cannot detect the protocol ... tuic: HTTP 500").

* Panel HTTP client now uses the **system certificate store**
  (`reqwest/rustls-tls-native-roots`) instead of the bundled webpki roots, so it
  trusts exactly what `curl` trusts (new Cloudflare/DigiCert chains included).
* New `panel_insecure` config key and `install.sh --panel-insecure` flag to skip
  certificate verification for the panel connection as a last resort.
* Transport failures are now reported with the full cause chain and classifier
  flags (`kind=connect,timeout | cause: ...`), and they **no longer trigger the
  classic-protocol probing**: the message tells you to check DNS/IPv6, firewall
  and the TLS chain instead of the misleading "cannot detect the protocol".
* Tests: transport-reset path (single request, actionable message), native-root
  build, `panel_insecure` parsing, installer flag (37 sandbox assertions).

## 2.0.2 — dual installer syntax, panel auto-detect, SS obfs

* `install.sh` accepts **both** documented invocation styles on one script and
  one binary:
  * Elise style: `install --panel-url=... --api-key=... --node-id=... --node-type=...`
  * v2node style: `--api-host=... --node-id=... --api-key=...` (no subcommand)
  * `--flag=value` **and** `--flag value`, plus snake_case aliases
    (`--panel_url`, `--api_key`, `--node_type`, ...) and a positional version.
  * `--node-type` is optional: without it the panel is asked for the protocol.
* Panel client: when no `node_type` is configured and the panel has no v2node
  row, the node probes `UniProxy/config` for
  `vless → vmess → trojan → shadowsocks → hysteria → anytls → tuic` and keeps
  the first usable answer. The discovered flavour is sticky, so later refreshes
  go straight to the classic endpoint with its ETag.
* Panel client: Shadowsocks `obfs: "http"|"tls"` + `obfs_settings{host,path}`
  (V2Board/V3Board/Gvboard) is translated into `plugin=simple-obfs` +
  `obfs=http;obfs-host=...;obfs-path=...`, so simple-obfs is actually enabled
  instead of silently ignored.
* Fixed piped install (`BASH_SOURCE[0]: unbound variable`) and the arm64 CI
  smoke test (exit 126) from 2.0.1; installer sandbox now covers 36 assertions
  including the piped path and both flag syntaxes.

## 2.0.1 — CI release fix

* `release.yml`: the arm64 build failed at the smoke test with exit code 126
  (an ARM ELF cannot be executed on an x86_64 runner). The step now executes
  only the runner's own architecture and validates the arm64 ELF header
  instead, so both artifacts are uploaded and the release is published.
* `release.yml`: the installer sandbox runs with `bash -x` and its log is
  uploaded as an artifact when the step fails, so a failure is diagnosable
  without repository secrets.
* `install.sh`: `systemctl daemon-reload` / `enable` failures are warnings
  instead of aborting the installation (containers and CI VMs without a live
  systemd, while the unit files are written correctly).
* `tests/install-sandbox.sh`: the sandbox now always exercises the systemd
  code path through a fake `systemctl` + marker directory, so macOS and CI
  both cover `write_systemd_units`.
* `install.sh`: fixed `BASH_SOURCE[0]: unbound variable` when the script is
  piped (`curl ... | bash -s -- install ...`). Every `${BASH_SOURCE[0]}` now
  has a `:-` fallback and the entry guard runs `main` both for a file and for
  stdin; a regression test covers the piped path (32 assertions).

## 2.0.0 — panel API sync, Gvboard native, one-line installer

This release re-synchronises the node backend with the panel sources
(`v3board.subweb.27.11.2026` and `gvboard.update.test05`) and adds a fully
non-interactive installer.

### Panel API (V2Board / V3Board / Gvboard)

* New shared client `src/panel/uniproxy.rs` implements the node contract exactly
  as the panels do:
  * `GET /api/v2/server/config` (v2node) — **ETag compared without quotes**;
    a V3Board soft failure (`200 {"status":"fail"}`) is treated as an error and
    triggers the classic fallback instead of being parsed as a config.
  * `GET /api/v1/server/UniProxy/{config,user}` — ETag sent back verbatim
    (contains-match), 304 reuses the cached parse (no ETag on those 304s).
  * `POST /api/v1/server/UniProxy/{push,alive}` — POST + JSON object + query
    parameters, which is the only combination Webman/Adapterman accepts.
  * `GET /api/v1/server/UniProxy/alivelist` — `{"alive":{"<uid>":count}}`.
  * `GET|POST /api/v1/server/UniProxy/audit` — Gvboard only, ETag cached,
    polling disabled automatically when the endpoint is absent (V3Board).
* `node_mode` (`auto` | `classic` | `v2node`) and a local `node_type` override:
  `--node-type` is now authoritative for classic per-protocol nodes, whose config
  endpoint does not echo the protocol.
* Gvboard native machine API (`src/panel/gvboard.rs`):
  `POST /api/v2/server/machine/enroll`, `GET /api/v2/server/machine/config`
  (Bearer `gvm_…`, quoted `sha256[:8]` ETag), per-node `audit_enable`,
  `pull_interval` and the advertised update channel.
* Per-protocol parsing completed for VLESS (REALITY `public_key`/`private_key`/
  `short_id`/`dest`, Vision flow, WS/gRPC/XHTTP/HTTPUpgrade/TCP-HTTP),
  Hysteria 2 (`up_mbps`/`down_mbps`, `ignore_client_bandwidth`, `obfs` +
  `obfs-password`/`obfs_password`, port hopping), AnyTLS (`padding_scheme`),
  Trojan, Shadowsocks (2022 `server_key`, simple-obfs `obfs`/`obfs_settings`),
  TUIC and ShadowsocksR.
* `base_config.push_interval` / `pull_interval` from the panel are honoured
  (local `submit_interval` still wins).

### Device limit / audit

* `alive` now reports real client IPs as `ip_<nodeType><nodeID>`, keyed by the
  subscription id, which is what V3Board/Gvboard use to compute `alive_ip` for
  `device_limit`.
* `alivelist` is consumed on each user sync and fed into the device limiter.
* Panel audit rules are compiled with the same matcher as `blockList`,
  enforced in the outbound dialer (`block`/`ban`) and reported as
  `{"records":[…]}` batches (max 5000, retried from a buffer).

### Hysteria 2 port hopping

`ports` / `server_ports` (ranges or lists) are parsed and every port in the
range is bound with the node's TLS/obfs profile (capped at 64 extra ports).

### Installer (`install.sh`)

* Non-interactive flags: `--panel-url`, `--api-key`, `--node-id`, `--node-type`,
  `--panel-type`, `--cert-mode`, `--cert-file`, `--key-file`, `--cert-domain`,
  `--dns-provider`, `--dns-env`, `--machine-code`, `--node-mode`, `--listen`,
  `--check-interval`, `--submit-interval`, `--set`, `--version`, `--beta`,
  `--local-binary`, `--download-url`, `--force`, `--no-start`, `--purge`.
* Architecture detection (`amd64`/`arm64`), SHA-256 verification, systemd
  (`elise.service`, `elise@.service`) or OpenRC, enable + start in one run.
* `add` appends a node without touching the running configuration.
* Certificate modes: `none`, `file` (with `--self-signed` bootstrap), `http`
  (built-in ACME HTTP-01), `dns` (acme.sh DNS-01 with any provider).
* Quick management commands: `elise start|stop|restart|status|log|config|update|uninstall`
  (with an offline fallback CLI).
* `tests/install-sandbox.sh` exercises install/add/cert/auth/uninstall without
  root or a real init system (25 assertions).

### CI

* `.github/workflows/release.yml` for `g9m2bf684v-ai/Elise-Backend-new-main`: lint + installer
  sandbox + tests, `cross build` for `x86_64-unknown-linux-musl` and
  `aarch64-unknown-linux-musl`, packaging with `scripts/package-release.sh`,
  `.sha256` + `SHA256SUMS`, and a GitHub release containing both tarballs and
  `install.sh`.

### Build verification

* `cargo test --lib` → 271 passed, 0 failed.
* `bash tests/install-sandbox.sh` → 27 assertions, 0 failed.
* Release binaries produced for both Linux targets and embedded in `dist/`:
  * `elise-linux-amd64` — `ELF 64-bit LSB pie executable, x86-64, static-pie, stripped` (18.5 MB)
  * `elise-linux-arm64` — `ELF 64-bit LSB executable, ARM aarch64, statically linked, stripped` (15.1 MB)
* Static musl builds were cross-compiled from macOS with `clang --target=<arch>-linux-musl`,
  musl headers and `rust-lld` (no Docker/zig required); CI uses `cross` with the same targets.

### Docs

* `INSTALL.md` — flags, per-node-type samples, multi-node, API/ETag tables,
  troubleshooting.
* `samples/` — ready-to-run scripts for VLESS-REALITY, Hysteria2/Trojan with a
  certificate, adding a second node, Gvboard native enroll and ACME.
* `docs/v3board-contract.md`, `docs/gvboard-contract.md` — the audited panel
  contracts (endpoint matrix, ETag rules, per-protocol fields, alive/audit
  semantics, gotchas) that the client implementation follows.
