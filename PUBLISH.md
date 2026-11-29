# Đưa mã nguồn lên GitHub (dz100001/elisenew)

Repo đã được khởi tạo sẵn trong thư mục này với:

```
main: 4 commit
  ci+docs: workflow release dz100001/elisenew và tài liệu v2.0.0
  feat(installer): cài 1 dòng lệnh, multi-node và 4 chế độ cert
  fix(panel): đồng bộ node API với V3Board & Gvboard
  chore: import Elise-Backend 1.0.0 upstream tree
tag: v2.0.0
```

`.gitignore` đã loại `dist/` (binary do CI tạo), `docs/` (bản audit nội bộ của
panel), `*.pem`, `*.key`, `*.dat`, `target/`.

---

## Cách 1 — GitHub CLI (nhanh nhất)

```bash
# cài gh nếu chưa có
brew install gh          # macOS
# hoặc: sudo apt install gh

gh auth login            # đăng nhập dz100001
cd /đường/dẫn/Elise-Backend-new-main
bash scripts/publish-to-github.sh
```

Script sẽ: tạo repo (public) nếu chưa có → push `main` + tag `v2.0.0`.

## Cách 2 — Personal Access Token (không cần gh)

1. GitHub → Settings → Developer settings → **Personal access tokens**
   * Classic: chọn scope `repo` (và `workflow` nếu muốn sửa file Actions).
   * Fine-grained: **Administration: Read and write** + **Contents: Read and write**.
2. Chạy:

```bash
cd /đường/dẫn/Elise-Backend-new-main
GITHUB_TOKEN=ghp_xxxxxxxx bash scripts/publish-to-github.sh
```

Token chỉ dùng cho header của lần push, **không** ghi vào `.git/config`.
Muốn repo private: `GITHUB_TOKEN=... bash scripts/publish-to-github.sh --private`.
Repo đã tồn tại: thêm `--no-create`.

> Đã có sẵn repo (tạo tay trên web) thì chỉ cần:
> ```bash
> git remote add origin https://github.com/dz100001/elisenew.git
> git push -u origin main --tags
> ```

## Cách 3 — push tay

```bash
cd /đường/dẫn/Elise-Backend-new-main
git remote add origin https://github.com/dz100001/elisenew.git
git push -u origin main
git push origin v2.0.0          # tag này kích hoạt build release
```

---

## Sau khi push

1. Vào tab **Actions** → workflow **Release Elise Multi-Arch** chạy cho tag `v2.0.0`:
   * `check`: `bash -n`, `tests/install-sandbox.sh`, `cargo check --locked`, `cargo test --locked` (skip benchmark SS2022).
   * `build`: `cross build --release` cho `x86_64-unknown-linux-musl` + `aarch64-unknown-linux-musl`,
     đóng gói `elise-linux-{amd64,arm64}.tar.gz` + `.sha256` + `SHA256SUMS` + `install.sh`.
   * `release`: tạo GitHub Release cho tag.
2. Khi release xanh, lệnh cài 1 dòng hoạt động:

```bash
curl -fsSL https://raw.githubusercontent.com/dz100001/elisenew/main/install.sh | bash -s -- install \
  --panel-url=https://panel.example.com \
  --api-key=YOUR_TOKEN \
  --node-id=224 \
  --node-type=vless \
  --panel-type=v2board \
  --cert-mode=none
```

3. Nếu tag push trước khi bật Actions (repo mới), chạy lại workflow bằng tay
   (Actions → Release Elise Multi-Arch → Run workflow) hoặc đẩy lại tag:

```bash
git push origin v2.0.0 --force
```

---

## Cập nhật phiên bản sau này

```bash
# sửa code -> bump version trong Cargo.toml (ví dụ 2.0.1) -> commit
git add -A && git commit -m "fix: ..."
git tag -a v2.0.1 -m "Elise-Backend 2.0.1"
git push origin main --tags
```

Lưu ý: workflow kiểm tra tag phải khớp `Cargo.toml` (`v2.0.1` ⇔ `version = "2.0.1"`),
nếu lệch job `check` sẽ fail ngay.

`install.sh` mặc định tải **latest release**; ghim phiên bản bằng `--version=2.0.1`,
dùng pre-release bằng `--beta`, và hỗ trợ `--repo=owner/name` nếu bạn đổi tên repo.

---

## Repo public hay private?

| | Public | Private |
| --- | --- | --- |
| `raw.githubusercontent.com/.../install.sh` | ✅ không cần auth | ❌ cần token |
| Tải release asset bằng `install.sh` | ✅ | ❌ (phải `--local-binary` hoặc tải tay) |
| Lộ mã nguồn | có (LICENSE PolyForm Noncommercial vẫn giữ) | không |

Khuyến nghị: **public** để dùng 1 dòng lệnh ở trên; nếu private, cài bằng
`bash install.sh install ... --local-binary=dist/elise-linux-amd64` (binary có sẵn trong gói zip).

## Bảo mật trước khi push

* `docs/v3board-contract.md` và `docs/gvboard-contract.md` là bản audit chi tiết
  mã nguồn panel của bạn (đường dẫn nội bộ, tên bảng, hành vi API) → **đang bị
  `.gitignore` loại khỏi repo**. Nếu muốn đưa lên, bỏ `/docs/` khỏi `.gitignore`
  và cân nhắc để repo private.
* Không có token/cert nào trong repo: `tests/install-sandbox.sh` chỉ dùng giá trị
  giả (`--api-key=k`, `secretkey`).
* Kiểm tra lại nhanh trước khi push:

```bash
git grep -nE "ghp_[A-Za-z0-9]{20,}|github_pat_|BEGIN .*PRIVATE KEY" || echo "clean"
```
