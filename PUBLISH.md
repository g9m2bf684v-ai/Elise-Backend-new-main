# Đưa mã nguồn lên GitHub (g9m2bf684v-ai/Elise-Backend-new-main)

Repo đã được publish tại **`g9m2bf684v-ai/Elise-Backend-new-main`** (nhánh `main`),
và trong thư mục này đang có thêm các commit + tag `v2.0.0` **chưa push**:

```
git log --oneline
  docs+installer: rà soát toàn diện README/installer, bỏ phụ thuộc python3
  chore: trỏ mặc định về repo g9m2bf684v-ai/Elise-Backend-new-main
  docs: hướng dẫn publish bằng GitHub Desktop (macOS)
  chore(release): script publish lên GitHub + hướng dẫn
  ci+docs: workflow release ... và tài liệu v2.0.0
  feat(installer): cài 1 dòng lệnh, multi-node và 4 chế độ cert
  fix(panel): đồng bộ node API với V3Board & Gvboard
  chore: import Elise-Backend 1.0.0 upstream tree
```

`.gitignore` đã loại `dist/` (binary do CI tạo), `docs/` (bản audit nội bộ của
panel), `*.pem`, `*.key`, `*.dat`, `target/`.

---

## Cách 0 — GitHub Desktop trên macOS (tiện nhất, không cần token)

Repo trong thư mục này **đã có `.git`** (5 commit + tag `v2.0.0`), nên chỉ cần
"Add Local Repository" rồi "Publish repository".

### 0.1 Thêm repo vào GitHub Desktop

1. Mở **GitHub Desktop**.
2. Menu **File → Add Local Repository…** (⌘O).
3. Chọn thư mục:
   `/Users/Zhuanz/Documents/elise/work/elise/Elise-Backend-new-main`
   → **Add Repository**.
   (Nếu Desktop hỏi "This directory does not appear to be a Git repository" thì bạn
   đang trỏ sai thư mục — phải là thư mục có file `Cargo.toml` và `install.sh`.)
4. Repo xuất hiện ở cột trái với nhánh `main`, **"No local changes"** là đúng
   (mọi thứ đã commit sẵn).

### 0.2 Tạo repo trên GitHub và push (1 click)

1. Menu **Repository → Publish repository…**
2. Điền:
   * **Name:** giữ mặc định **`Elise-Backend-new-main`** (Desktop lấy theo tên thư mục).
     Nếu muốn URL gọn: đặt `elisenew` và nhớ dùng `--repo` tương ứng.
   * **Description:** `Elise-Backend 2.0.0 - node backend cho V2Board/V3Board/Gvboard`
   * **Keep this code private:** ❌ **bỏ tick** (repo public thì `install.sh` 1 dòng
     lệnh và tải release mới chạy được)
3. Bấm **Publish repository**.

Desktop sẽ tạo `https://github.com/g9m2bf684v-ai/Elise-Backend-new-main` và push
nhánh `main`. Repo này **đã publish** (commit `839e148`), nên từ giờ chỉ cần
**Push origin** mỗi khi có commit mới.

> Tên repo hiện tại đã là mặc định của `install.sh`
> (`ELISE_REPO_DEFAULT="g9m2bf684v-ai/Elise-Backend-new-main"`). Nếu đổi tên repo
> sang `elisenew` (Settings → Repository name, GitHub tự redirect), chỉ cần thêm
> `--repo=g9m2bf684v-ai/elisenew` khi cài. Với tài khoản/tên khác:
> ```bash
> curl -fsSL https://raw.githubusercontent.com/<user>/<name>/main/install.sh -o /tmp/e.sh
> bash /tmp/e.sh install ... --repo=<user>/<name>
> ```

### 0.3 Push tag `v2.0.0` (Desktop không có nút tạo tag)

Tag là thứ kích hoạt Actions build ra bản release để `install.sh` tải về.
Chỉ cần 1 lệnh trong terminal của repo:

**Repository → Open in Terminal** (hoặc ⌥⌘T), rồi:

```bash
git push origin v2.0.0
```

Lần push này dùng đúng tài khoản Desktop vừa đăng nhập nên **không hỏi token**.
Nếu có hỏi mật khẩu: dùng PAT (xem Cách 2) hoặc `gh auth login`.

Kiểm tra đã lên chưa:

```bash
git ls-remote --tags origin | grep v2.0.0
```

### 0.4 Theo dõi build

1. Mở **Repository → View on GitHub** (⌘⇧G) → tab **Actions**.
2. Workflow **Release Elise Multi-Arch** phải chạy cho tag `v2.0.0`
   (nếu repo mới tạo mà Actions chưa bật: **Settings → Actions → General →
   Allow all actions**, rồi push lại tag: `git push origin v2.0.0 --force`).
3. Khi job **release** xanh → tab **Releases** có `v2.0.0` kèm
   `elise-linux-amd64.tar.gz`, `elise-linux-arm64.tar.gz`, `.sha256`, `SHA256SUMS`,
   `install.sh`.

### 0.5 Vòng làm việc sau này với Desktop

```
sửa file → Desktop thấy "Changes" → viết Summary → Commit to main → Push origin
→ bump version trong Cargo.toml + tag mới (1 lệnh dưới) → Actions build release
```

```bash
# ví dụ phát hành 2.0.1
git tag -a v2.0.1 -m "Elise-Backend 2.0.1"
git push origin v2.0.1
```

> Nhớ: tag phải khớp `version` trong `Cargo.toml` (`v2.0.1` ⇔ `version = "2.0.1"`),
> nếu lệch workflow sẽ fail ở bước "Verify tag matches Cargo version".

---

## Cách 1 — GitHub CLI (nhanh nhất)

```bash
# cài gh nếu chưa có
brew install gh          # macOS
# hoặc: sudo apt install gh

gh auth login            # đăng nhập tài khoản của bạn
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
> git remote add origin https://github.com/g9m2bf684v-ai/Elise-Backend-new-main.git
> git push -u origin main --tags
> ```

## Cách 3 — push tay

```bash
cd /đường/dẫn/Elise-Backend-new-main
git remote add origin https://github.com/g9m2bf684v-ai/Elise-Backend-new-main.git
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
curl -fsSL https://raw.githubusercontent.com/g9m2bf684v-ai/Elise-Backend-new-main/main/install.sh | bash -s -- install \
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
