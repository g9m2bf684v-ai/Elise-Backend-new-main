# Elise-Backend — Cài đặt & đồng bộ API (v2.0)

> **Lưu ý về ngôn ngữ / language note:** `Elise-Backend` là dự án **Rust** (`Cargo.toml`, `src/**/*.rs`, binary
> `elise`), **không phải Golang**. Vì vậy bước "`go build`" trong yêu cầu được thực hiện tương đương bằng
> `cargo build`/`cross build` cho **linux/amd64** và **linux/arm64** (xem mục 7). Không có file `.go` nào
> trong repo này.

---

## 1. Cài 1 dòng lệnh (non-interactive)

**Yêu cầu:** Linux `amd64`/`arm64`, root, `bash`, `curl`, `tar`, và `systemd` hoặc `OpenRC`
(`sha256sum`/`shasum`/`openssl` để verify release; **không cần python3**).

`install.sh` chấp nhận **cả 2 cú pháp** trên cùng một script (và cùng binary `elise`):

```bash
# (A) Elise style — có subcommand `install`, flag dạng --key=value
curl -fsSL https://raw.githubusercontent.com/g9m2bf684v-ai/Elise-Backend-new-main/main/install.sh \
  | bash -s -- install --panel-url=https://panel.example.com --api-key=TOKEN \
      --node-id=122 --node-type=vless --panel-type=v2board

# (B) v2node style — không subcommand, --api-host, có thể dùng --key value
curl -fsSL https://raw.githubusercontent.com/g9m2bf684v-ai/Elise-Backend-new-main/main/install.sh \
  | bash -s -- --api-host=https://panel.example.com --api-key=TOKEN --node-id=122
```

Ngoài ra chấp nhận `--flag value` (cách nhau bởi dấu cách), alias snake_case
(`--panel_url`, `--api_key`, `--node_type`, `--node_id`...), và tham số vị trí version.

**`--node-type` là tuỳ chọn.** Nếu bỏ qua, Elise tự hỏi panel: thử v2node config trước,
sau đó dò `UniProxy/config` theo thứ tự `vless → vmess → trojan → shadowsocks → hysteria →
anytls → tuic` và giữ loại đầu tiên trả về cấu hình hợp lệ; kết quả được ghi nhớ nên các
lần refresh sau chỉ còn 1 request kèm ETag.

```bash
curl -fsSL https://raw.githubusercontent.com/g9m2bf684v-ai/Elise-Backend-new-main/main/install.sh | bash -s -- install \
  --panel-url=https://panel.example.com \
  --api-key=YOUR_SERVER_TOKEN \
  --node-id=224 \
  --node-type=vless \
  --panel-type=v2board \
  --cert-mode=none
```

Script sẽ: nhận diện `amd64`/`arm64` → tải release (kiểm tra SHA-256) → cài `/usr/local/elise/elise` →
sinh `/etc/elise/elise.conf` + section riêng cho node → cài `systemd` (`elise.service`, `elise@.service`)
hoặc `OpenRC` → bật và khởi chạy ngay → cài CLI `elise`.

### 1.1 Mẫu sẵn dùng

**a) VLESS + REALITY (không cần cert trên VPS, tham số REALITY lấy từ panel)**

```bash
curl -fsSL https://raw.githubusercontent.com/g9m2bf684v-ai/Elise-Backend-new-main/main/install.sh | bash -s -- install \
  --panel-url=https://panel.example.com \
  --api-key=YOUR_TOKEN \
  --node-id=224 \
  --node-type=vless \
  --panel-type=v2board \
  --cert-mode=none
```

**b) Hysteria2 có cert file sẵn**

```bash
curl -fsSL https://raw.githubusercontent.com/g9m2bf684v-ai/Elise-Backend-new-main/main/install.sh | bash -s -- install \
  --panel-url=https://panel.example.com \
  --api-key=YOUR_TOKEN \
  --node-id=225 \
  --node-type=hysteria2 \
  --panel-type=v2board \
  --cert-mode=file \
  --cert-file=/etc/elise/cert/cert.pem \
  --key-file=/etc/elise/cert/key.pem
```

**c) Trojan có cert file (kèm nhiều node trong 1 lần cài)**

```bash
curl -fsSL https://raw.githubusercontent.com/g9m2bf684v-ai/Elise-Backend-new-main/main/install.sh | bash -s -- install \
  --panel-url=https://panel.example.com \
  --api-key=YOUR_TOKEN \
  --node-id=226 \
  --node-type=trojan \
  --panel-type=v2board \
  --cert-mode=file \
  --cert-file=/etc/elise/cert/cert.pem \
  --key-file=/etc/elise/cert/key.pem \
  --listen=0.0.0.0
```

**d) Thêm node thứ 2 trên cùng VPS (không đụng node đang chạy)**

```bash
# tải lại script (hoặc dùng bản đã lưu), rồi:
bash install.sh add --node-id=227 --node-type=shadowsocks --cert-mode=none
# hoặc không cần tải file:
curl -fsSL https://raw.githubusercontent.com/g9m2bf684v-ai/Elise-Backend-new-main/main/install.sh -o /tmp/elise-install.sh
bash /tmp/elise-install.sh add --node-id=227 --node-type=shadowsocks --cert-mode=none
```

`add` chỉ **thêm** id vào `node_id=...` và tạo section `[node_227]`; cấu hình đang chạy của node khác
(bao gồm cert, `node_type`, `listen_addr`) được giữ nguyên. Sau đó service được restart để nạp node mới.

**e) Gvboard native (machine API, enroll bằng code 1 lần)**

```bash
curl -fsSL https://raw.githubusercontent.com/g9m2bf684v-ai/Elise-Backend-new-main/main/install.sh | bash -s -- install \
  --panel-url=https://gv.example.com \
  --panel-type=gvboard \
  --machine-code=0123456789abcdef0123456789abcdef \
  --node-id=12 \
  --node-type=vless \
  --cert-mode=none
```

`--machine-code` gọi `POST /api/v2/server/machine/enroll` → nhận token `gvm_...` và lưu vào `panel_key`.
Sau đó Elise dùng `GET /api/v2/server/machine/config` (Bearer) để lấy danh sách node, `audit_enable`,
`pull_interval`, `log_level` và kênh update. Nếu đã có token `gvm_...` thì dùng `--api-key=gvm_...` với
`--panel-type=gvboard`.

**f) Tự xin SSL**

```bash
# HTTP-01 do core tự làm (cần domain trỏ về VPS, port 80 mở)
... --cert-mode=http --cert-domain=node.example.com --acme-email=me@example.com

# DNS-01 qua acme.sh (hỗ trợ 100+ provider), cert được cài vào /etc/elise/cert/
... --cert-mode=dns --cert-domain=node.example.com --dns-provider=cloudflare \
    --dns-env CF_Token=xxxxx --dns-env CF_Account_ID=yyyyy
```

**g) Bootstrap nhanh khi chưa có cert**

```bash
... --cert-mode=file --self-signed          # tự sinh self-signed để test
... --cert-mode=file --allow-missing-cert   # cài trước, copy cert sau
```

### 1.2 Bảng flag

| Flag | Ý nghĩa |
| --- | --- |
| `--panel-url`, `--api-key` | URL panel và token (`server_token`, hoặc `gvm_...` cho gvboard native) |
| `--node-id` | ID node trong panel (bắt buộc) |
| `--node-type` | `vless`, `vmess`, `trojan`, `shadowsocks`, `hysteria2`, `anytls`, `tuic`, `mieru`, `naive`, `socks`, `http` |
| `--panel-type` | `v2board` (V2Board/V3Board), `gvboard`, `xboard`, `xiaov2board`, `ppanel`, `sspanel` |
| `--node-mode` | `auto` (mặc định), `classic` (API `UniProxy` theo protocol), `v2node` |
| `--cert-mode` | `none`, `file`, `http`, `dns` |
| `--cert-file`, `--key-file` | Đường dẫn cert/key (mặc định `/etc/elise/cert/cert.pem`, `key.pem`) |
| `--cert-domain`, `--acme-email`, `--acme-server`, `--cert-key-length` | Tham số ACME |
| `--dns-provider`, `--dns-env KEY=VALUE` | DNS-01 (lặp lại `--dns-env` cho nhiều credential) |
| `--listen`, `--server-name` | Ghi đè listen address / SNI cho node |
| `--check-interval`, `--submit-interval` | Chu kỳ pull/push (giây) |
| `--set KEY=VALUE` | Ghi thêm key bất kỳ vào section của node |
| `--version`, `--beta` | Ghim release / dùng pre-release |
| `--panel-insecure` | Bỏ kiểm tra chứng chỉ TLS khi nói chuyện với panel (fallback khi chain lỗi) |
| `--repo=OWNER/NAME` | Đổi repo tải release (mặc định `g9m2bf684v-ai/Elise-Backend-new-main`); cũng đọc `ELISE_REPO` hoặc `origin` của checkout |
| `--machine-code=CODE` | Gvboard native enroll (code 1 lần, 30 phút) → tự lưu token `gvm_...` |
| `--local-binary`, `--download-url` | Cài offline / từ URL riêng |
| `--force`, `--no-start`, `--purge` | Ghi đè config, không start, xoá cả `/etc/elise` |

---

## 2. Bộ lệnh quản lý `elise`

```bash
elise start | stop | restart | status
elise log -f            # journalctl -u elise -f (hoặc /var/log/elise/elise.log)
elise config            # in config (đã che panel_key)
elise config node_id=224,225 check_interval=60
elise update            # cập nhật binary, giữ nguyên config
elise uninstall [--purge]
```

Nếu `scripts/elise.sh` không tải được (offline), installer tạo CLI rút gọn với đúng các lệnh trên.

---

## 3. Cấu trúc file sau khi cài

```
/usr/local/elise/elise        # binary (musl, amd64/arm64)
/usr/local/bin/elise          # CLI quản lý
/etc/elise/elise.conf         # config chung + section [node_<id>] cho từng node
/etc/elise/routes.toml        # routing
/etc/elise/dns.yml            # DNS rules
/etc/elise/blockList          # audit local
/etc/elise/whiteList
/etc/elise/cert/              # cert.pem / key.pem
/etc/systemd/system/elise.service
/etc/systemd/system/elise@.service
```

Section theo node trong `elise.conf`:

```ini
type=v2board
panel_url=https://panel.example.com
panel_key=secret
node_id=224,225

[node_224]
node_type=vless
cert_mode=none

[node_225]
node_type=hysteria2
cert_mode=file
cert_file=/etc/elise/cert/cert.pem
key_file=/etc/elise/cert/key.pem
```

---

## 4. Đồng bộ API với V3Board & Gvboard

### 4.1 Endpoint (đã đối chiếu mã nguồn panel)

| Mục đích | Endpoint | Ghi chú |
| --- | --- | --- |
| Config node (v2node) | `GET /api/v2/server/config?node_type=v2node&node_id=&token=` | V3Board trả **HTTP 200** `{"status":"fail"}` khi sai token/node |
| Config node (classic) | `GET /api/v1/server/UniProxy/config?node_type=&node_id=&token=` | `node_type` ∈ `vless/vmess/trojan/shadowsocks/hysteria/tuic/anytls` |
| Danh sách user | `GET /api/v1/server/UniProxy/user?...` | `{"users":[...]}`; có `ETag`/304 |
| Đẩy traffic | `POST /api/v1/server/UniProxy/push?...` | body `{"<uid>":[u,d]}` (byte, **chưa** nhân rate) |
| Online IP | `POST /api/v1/server/UniProxy/alive?...` | body `{"<uid>":["ip_<nodeType><nodeID>"]}` |
| Đếm thiết bị | `GET /api/v1/server/UniProxy/alivelist?...` | `{"alive":{"<uid>":count}}` |
| Audit rules | `GET/POST /api/v1/server/UniProxy/audit?...` | **chỉ Gvboard**, V3Board không có |
| Gvboard machine | `POST /api/v2/server/machine/enroll`, `GET /api/v2/server/machine/config` | Bearer `gvm_...`, ETag `sha256[:8]` quoted |

### 4.2 ETag / 304 (byte-compatible)

| Endpoint | Hash | Gửi `If-None-Match` | 304 khi |
| --- | --- | --- | --- |
| `UniProxy/{config,user,audit}` | SHA-1 body | **nguyên văn** ETag nhận được | header **chứa** hash |
| `/api/v2/server/config` | SHA-1 body | hash **đã bỏ dấu ngoặc kép** | header **bằng** hash |
| `/api/v2/server/machine/config` | `sha256(body)[:8]` | nguyên văn (có ngoặc kép) | header bằng |

`UniProxy/*` trả 304 **không kèm** ETag → Elise giữ ETag cũ trong cache; 304 với body rỗng được xử lý
bằng cách dùng lại payload đã parse (không reset user/rule/config).

### 4.3 Tự nhận diện `v2node` vs `classic`

`--node-mode=auto` (mặc định): thử `/api/v2/server/config` trước; nếu panel trả 404 (Gvboard) hoặc
`200 {"status":"fail"}` (V3Board) thì tự chuyển sang `UniProxy/config` theo `--node-type`. Vì endpoint
classic **không** trả lại protocol, `--node-type` là bắt buộc cho node kiểu classic.

### 4.4 Tham số protocol được parse

| Protocol | Trường lấy từ panel |
| --- | --- |
| VLESS | `server_port`, `network`, `networkSettings/network_settings`, `tls` (0/1/2), `flow` (`xtls-rprx-vision`), `tls_settings` (`server_name`, `public_key`, `private_key`, `short_id`/`short_ids`, `dest`, `server_port`), `encryption`, `encryption_settings` (mode/rtt/ticket/private_key/password/padding), `network_settings` cho `ws`/`grpc`/`xhttp`/`httpupgrade`/`tcp+http` (path, headers.Host, serviceName, mode, extra) |
| VMess | `server_port`, `network`, `networkSettings` (camelCase), `tls`; SNI suy ra từ `host`/`headers.Host` khi panel không gửi `tls_settings` (Gvboard) |
| Trojan | `host`, `network`, `network_settings`, `server_port`, `server_name`; TLS bật mặc định |
| Shadowsocks | `cipher`, `server_key` (SS2022), `obfs`, `obfs_settings` → plugin/plugin_opts |
| Hysteria2 | `version`, `up_mbps`/`down_mbps`, `ignore_client_bandwidth`, `obfs` + `obfs-password`/`obfs_password`, `ports`/`server_ports` + `hop_interval` (**port hopping** được bind thật), `server_name` |
| AnyTLS | `server_port`, `server_name`, `padding_scheme` (array hoặc string) |
| TUIC | `congestion_control`, `zero_rtt_handshake`, `server_name` |
| ShadowsocksR | `protocol`, `method`, `obfs`, `password` (qua `network_settings`) |

### 4.5 Alive IP & `device_limit`

* Mỗi phần tử là `"<client_ip>_<nodeType><nodeID>"` (panel chỉ dùng phần trước `_` đầu tiên để đếm IP
  duy nhất; `node_type`/`node_id` phải **ổn định** vì Redis field là `type+id`).
* Gửi mỗi chu kỳ push (mặc định 60s); panel xoá entry cũ hơn **100s**.
* `alivelist` được đọc mỗi lần sync user và nạp vào `DeviceLimiter` (giới hạn thiết bị toàn cục).
* V3Board/Gvboard **không** tự kick user theo `device_limit`; node phải tự so sánh (Elise làm trong
  `DeviceLimiter`).

### 4.6 Audit

* Chỉ Gvboard có endpoint audit; V3Board trả 404 → Elise tự tắt polling (1 lần thử).
* Rule tải về (`{"rules":[{"id","action","match"}]}`) được compile bằng cùng engine với `blockList`
  (`block`/`ban` sẽ chặn kết nối ở dialer; `log` chỉ ghi).
* Hit được buffer và gửi `POST {"records":[{user_id,rule_id,action,target,network,ip,count,time}]}`
  (tối đa 5000 record/lần); lỗi thì giữ lại cho vòng sau.
* Với gvboard machine, chỉ node có `audit_enable=true` mới pull/report audit.

---

## 5. Kiểm tra nhanh sau khi cài

```bash
elise status
elise log -n 80 | grep -iE "node|panel|synced|listening|error"
journalctl -u elise -n 120 --no-pager
```

Log mong đợi:

```
Node 224: Synced N users from panel
Hysteria v2 inbound listening on QUIC 0.0.0.0:8443
panel audit rules updated rules=6
```

---

## 6. Troubleshooting

| Triệu chứng | Nguyên nhân / cách xử lý |
| --- | --- |
| `HTTP 404` + HTML (Gvboard) | Sai `token`, IP không nằm trong `node.ip_whitelist`, node không tồn tại, hoặc token `server_token` chưa set trong panel |
| `HTTP 500 {"message":"token is error"}` (V3Board) | `--api-key` không khớp `server_token` |
| `v2 node config rejected: server is not exist` | Node là kiểu **classic** → thêm `--node-type=vless` (hoặc `--node-mode=classic`) |
| `cannot reach the panel for node ...: ... (kind=connect ...)` | Lỗi mạng/TLS phía node: kiểm tra DNS/IPv6 (`curl -4` vs `curl -6`), firewall, và chain TLS. Thử `panel_insecure=true` hoặc `--panel-insecure` |
| Không thấy traffic | Bắt buộc `POST` + `Content-Type: application/json` + query `token`; V3Board/Adapterman bỏ body nếu dùng PUT |
| `device_limit` không chặn | Kiểm tra log `alive`; panel chỉ đếm, node phải tự chặn (`user_conn_limit`/`device_limit`) |
| Audit không hoạt động | Panel phải là Gvboard + rule `enabled=1` + `panel_audit_enable=true` |
| TLS lỗi | `--cert-mode=file` kiểm tra đường dẫn; `--self-signed` để test; REALITY thì cần `--cert-mode=none` |
| Cài lại mất node cũ | Dùng `add` cho node mới; `install` giữ danh sách `node_id` trừ khi `--force` |

---

## 7. Build (thay cho `go build`)

`Elise-Backend` là Rust, nên bước "`go build`" được thay bằng `cargo build` / `cross build`.

```bash
# 1) Kiểm tra biên dịch (0 error) cho cả 2 target Linux — đã chạy trong gói này
cargo check --locked --target x86_64-unknown-linux-musl
cargo check --locked --target aarch64-unknown-linux-musl

# 2) Build binary tĩnh thật (cross, cần Docker)
cargo install cross --locked --version 0.2.5
cross build --locked --release --target x86_64-unknown-linux-musl
cross build --locked --release --target aarch64-unknown-linux-musl
bash scripts/package-release.sh target/x86_64-unknown-linux-musl/release/elise amd64
bash scripts/package-release.sh target/aarch64-unknown-linux-musl/release/elise arm64
```

### 7.1 Kết quả build trong gói bàn giao

| Target | Kết quả | Loại file |
| --- | --- | --- |
| `x86_64-unknown-linux-musl` | ✅ 0 error, 18.5 MB | `ELF 64-bit LSB pie executable, x86-64, static-pie, stripped` |
| `aarch64-unknown-linux-musl` | ✅ 0 error, 15.1 MB | `ELF 64-bit LSB executable, ARM aarch64, statically linked, stripped` |

Hai artifact nằm trong `dist/`:

```
dist/elise-linux-amd64              (binary)
dist/elise-linux-amd64.tar.gz(.sha256)
dist/elise-linux-arm64              (binary)
dist/elise-linux-arm64.tar.gz(.sha256)
```

Cài offline từ chính gói này (script tự tìm `dist/` cùng thư mục):

```bash
bash install.sh install --panel-url=https://panel.example.com --api-key=TOKEN \
  --node-id=224 --node-type=vless --cert-mode=none
# hoặc chọn file cụ thể
bash install.sh install ... --local-binary=./dist/elise-linux-amd64
```

> Ghi chú kỹ thuật: nếu máy build không có Docker/zig, có thể cross-build từ macOS bằng
> `clang --target=<arch>-linux-musl` + headers musl (`make ARCH=<arch> install-headers`) +
> `rust-lld` của Rust toolchain (đặt `CARGO_TARGET_<TRIPLE>_LINKER=<rust-lld>`,
> `CC_<triple>=.../cc-<arch>`, `AR_<triple>=ar`). Đây chính là cách tạo binary trong `dist/`.

CI: `.github/workflows/release.yml` (repo `g9m2bf684v-ai/Elise-Backend-new-main`) chạy check → installer sandbox →
`cargo test` → `cross build` 2 arch → `package-release.sh` → release asset
`elise-linux-{amd64,arm64}.tar.gz`, `.sha256`, `SHA256SUMS`, `install.sh`.

Test installer không cần root (27 assertion):

```bash
bash tests/install-sandbox.sh
```

---

## 8. Đưa lên GitHub

Repo đã có sẵn 4 commit + tag `v2.0.0`, `.gitignore` loại `dist/`, `docs/`, cert.
Chạy `bash scripts/publish-to-github.sh` (cần `gh` đã đăng nhập) hoặc
`GITHUB_TOKEN=ghp_... bash scripts/publish-to-github.sh`. Chi tiết + cách push tay:
xem [PUBLISH.md](PUBLISH.md).
