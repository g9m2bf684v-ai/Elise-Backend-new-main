# Tóm tắt nâng cấp — Elise-Backend 2.0.0 (tiếng Việt)

## 0. Một lưu ý quan trọng về ngôn ngữ

`Elise-Backend` là dự án **Rust** (`Cargo.toml`, `src/**/*.rs`). Trong gói nguồn **không có** file `.go`
nào, nên "`go build`" trong yêu cầu được thực hiện tương đương bằng **`cargo`/`cross`**:

| Yêu cầu | Cách đã thực hiện |
| --- | --- |
| Build sạch Linux amd64 | `cargo check --target x86_64-unknown-linux-musl` → **0 error**; **đã build binary tĩnh thật**: `ELF 64-bit LSB pie executable, x86-64, static-pie, stripped` (18.5 MB) |
| Build sạch Linux arm64 | `cargo check --target aarch64-unknown-linux-musl` → **0 error**; **đã build binary tĩnh thật**: `ELF 64-bit LSB executable, ARM aarch64, statically linked, stripped` (15.1 MB) |
| Test | `cargo test --lib` → **271 passed, 0 failed**; `bash tests/install-sandbox.sh` → **27/27** |
| Binary release | có sẵn trong `dist/` (`elise-linux-{amd64,arm64}` + `.tar.gz` + `.sha256`), CI `.github/workflows/release.yml` tạo lại và publish release |

Cài offline ngay từ gói này (script tự dùng `dist/`):

```bash
bash install.sh install --panel-url=https://panel.example.com --api-key=TOKEN \
  --node-id=224 --node-type=vless --cert-mode=none
```

## 1. Cài đặt nhanh

```bash
curl -fsSL https://raw.githubusercontent.com/g9m2bf684v-ai/Elise-Backend-new-main/main/install.sh | bash -s -- install \
  --panel-url=https://panel.example.com \
  --api-key=YOUR_TOKEN \
  --node-id=224 \
  --node-type=vless \
  --panel-type=v2board \
  --cert-mode=none
```

Ba mẫu bắt buộc (đã để sẵn trong `samples/`):

```bash
# 1) VLESS + REALITY (không cần cert trên VPS)
bash samples/01-vless-reality.sh

# 2) Hysteria2 hoặc Trojan dùng cert file
bash samples/02-hysteria2-cert.sh     # --cert-mode=file --cert-file=... --key-file=...
bash samples/03-trojan-cert.sh

# 3) Thêm node thứ 2 trên cùng VPS (không ghi đè node đang chạy)
bash /tmp/elise-install.sh add --node-id=227 --node-type=shadowsocks --cert-mode=none
```

Các chế độ cert: `none` (REALITY/relay), `file` (cert có sẵn, có `--self-signed` để bootstrap),
`http` (ACME HTTP-01 do core tự làm), `dns` (ACME DNS-01 qua acme.sh + `--dns-provider/--dns-env`).

Gvboard native (machine API): `--panel-type=gvboard --machine-code=<code 1 lần>` → tự enroll lấy token
`gvm_...`, sau đó dùng `machine/config` (Bearer) để lấy node list, `audit_enable`, `pull_interval`.

## 2. Đồng bộ API đã sửa

| Hạng mục | Trước | Sau (đúng theo panel) |
| --- | --- | --- |
| ETag `/api/v2/server/config` | gửi nguyên văn ETag có ngoặc kép → **không bao giờ 304** | bỏ ngoặc kép → 304 đúng; V3Board trả `200 {"status":"fail"}` được nhận diện là lỗi và fallback |
| ETag `UniProxy/{config,user}` | lưu ETag nhưng 304 không có ETag → có thể mất cache | gửi nguyên văn (contains-match), 304 dùng lại payload đã parse |
| `node_type` | luôn `v2node` | `auto` (thử v2node → fallback classic theo `--node-type`), hoặc ép `classic`/`v2node` |
| `alive` | gửi IP trần | `"<ip>_<nodeType><nodeID>"`, key = subscription id → `alive_ip`/`device_limit` chuẩn |
| Audit | chưa có | Gvboard: pull rule (ETag) + enforce ở dialer + báo `{"records":[...]}`; V3Board: tự tắt polling |
| Hysteria2 | thiếu `obfs-password`, `ports` | parse đủ `up/down_mbps`, `ignore_client_bandwidth`, `obfs`+`obfs-password`/`obfs_password`, `ports`+`hop_interval` (bind nhiều port thật) |
| VLESS | thiếu `dest`, `short_id`, encryption settings | parse đủ REALITY (`public_key`, `private_key`, `short_id`, `dest`, `server_port`), Vision, WS/gRPC/XHTTP/HTTPUpgrade, `encryption_settings` |
| AnyTLS/Trojan/SS/SSR/TUIC | thiếu vài trường | `padding_scheme`, `host`→SNI, SS2022 `server_key`, `obfs`+`obfs_settings`, SSR `protocol` |

Chi tiết hợp đồng API: `docs/v3board-contract.md`, `docs/gvboard-contract.md`.

## 3. Bộ lệnh quản lý

```bash
elise start|stop|restart|status|log|config|update|uninstall
```

## 4. Kiểm thử

```bash
bash tests/install-sandbox.sh   # 25 assertion: install/add/cert/status/uninstall, không cần root
cargo test --locked --lib       # 270+ test
```

Ghi chú: test `test_ss2022_massive_users_o1_lookup` là benchmark thời gian, có thể fail trên máy đang tải
cao; chạy riêng sẽ pass.
