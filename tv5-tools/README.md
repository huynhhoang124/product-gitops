# tv5-tools: script đo và thử cảnh báo (TV5)

Chạy trên `k3s-server` (Linux, có `kubectl`, `git`, `curl`), tại thư mục gốc repo `product-gitops`.
`watch-version.sh` và `measure-deploy.sh` không cần `kubectl`, chạy được trên máy bất kỳ có mạng Tailscale tới cụm.
Kết quả ghi vào `tv5-tools/results/*.csv`: commit các file này để làm bằng chứng cho bảng số liệu.

Cần clone `product-web` cạnh `product-gitops` (`../product-web`), hoặc đặt `WEB_REPO=<đường dẫn>`.
Mốc commit lấy giờ của GitHub, mốc kết thúc lấy giờ máy chạy script: kiểm tra `timedatectl` báo `System clock synchronized: yes`.

URL dưới đây dùng IP Tailscale của `k3s-server` (`100.68.250.114`); IP node nào cũng được.

| Script | Chỉ số (mục 6) | File kết quả |
|---|---|---|
| `measure-deploy.sh` | Commit -> chạy trên staging; Thời gian rollback | `deploy.csv` |
| `watch-version.sh` | Request lỗi khi rolling update / canary | `watch-summary.csv`, `watch-<giờ>.csv` |
| `measure-canary.sh` | Thời gian canary tự hủy khi lỗi | `canary.csv` |
| `alert-drill.sh` | Kiểm tra 4 cảnh báo (Task 3) | `alerts.csv` |

## 1. Commit -> chạy trên staging (+ request lỗi khi rolling update)

Mở 2 terminal **trước khi** merge PR vào `main` của product-web:

```bash
# Terminal 1: đếm lỗi suốt quá trình (Ctrl+C khi staging đã lên bản mới)
LABEL="rolling lần 1" bash tv5-tools/watch-version.sh http://100.68.250.114:30080
```

Merge PR, chờ commit merge xuất hiện, rồi:

```bash
# Terminal 2: SHA là commit merge trên main của product-web
git -C ../product-web fetch -q && SHA=$(git -C ../product-web rev-parse origin/main)
LABEL="lần 1" bash tv5-tools/measure-deploy.sh http://100.68.250.114:30080 "$SHA"
```

Kết quả tách 2 phần: CI (đến khi bot commit `staging: product-web <sha7>`) và Argo CD (từ commit đó đến khi `/version` trả SHA mới).

## 2. Canary production tự hủy

Cần một bản lỗi cho production, TV1 mở PR đổi image (ví dụ bản `demo/bug-logic`, hoặc theo README chính:
`newName: docker.io/library/nginx`, `newTag: 1.27-alpine`, Pod không bao giờ Ready). Trên `k3s-server`, **trước khi merge**:

```bash
LABEL="canary lỗi lần 1" bash tv5-tools/measure-canary.sh                 # terminal 1
LABEL="canary lần 1" bash tv5-tools/watch-version.sh http://100.68.250.114:30090   # terminal 2
```

Merge PR. Script in các mốc: canary bắt đầu, Rollout hủy, không còn Pod bản mới.
Ba cột chính: `commit_den_huy_s` (từ lúc đẩy bản lỗi đến khi hủy), `commit_den_ket_thuc_s` (đến khi chỉ còn bản cũ), `canary_den_huy_s`.
Sau đó revert commit để Git khớp lại cluster. Bản tốt cũng đo được: kết quả là `promoted`.

## 3. Thời gian rollback (git revert)

Sau khi merge PR revert trên product-gitops, chạy **ngay** (Argo CD poll 60s nên còn thời gian):

```bash
LABEL="rollback lần 1" bash tv5-tools/measure-deploy.sh http://100.68.250.114:30090 <SHA bản cũ> gitops
```

Mốc bắt đầu là commit cuối đổi `overlays/production` (cổng 30090) hoặc `overlays/staging` (cổng khác).
Nếu app đã trả bản cũ ngay lúc chạy, script báo lỗi thay vì ghi số sai.

## 4. Thử 4 cảnh báo (Task 3)

Cần đã cài `platform/monitoring` (xem README trong đó). Mỗi bài làm trên **staging**, tự trả lại khi xong hoặc khi Ctrl+C:

```bash
bash tv5-tools/alert-drill.sh pod-down      # scale web staging còn 1 Pod      (~1-2 phút)
bash tv5-tools/alert-drill.sh error-rate    # tắt Postgres staging, 503        (~2 phút)
bash tv5-tools/alert-drill.sh latency       # k6 300 VU trong cụm              (~2-3 phút)
bash tv5-tools/alert-drill.sh memory        # Pod giữ RAM tới 90% trên k3s-worker-02 (~3 phút)
```

Khi `FIRING`, script kiểm tra Alertmanager đã nhận rồi dừng chờ: chụp Grafana (`http://100.68.250.114:30300`) và Discord, nhấn Enter.
Script trả lại, đo đến khi cảnh báo hết (`[RESOLVED]`), ghi `alerts.csv`.

- `pod-down`, `error-rate` tạm tắt auto sync của app `product-staging` và bật lại bằng `kubectl apply -f argocd/app-staging.yaml`.
- `latency` không bật: tăng tải `VUS=600 bash tv5-tools/alert-drill.sh latency`. Số VU làm app chậm cũng là số liệu cho báo cáo.
- `memory` mặc định dùng `k3s-worker-02`; **không** đặt `NODE=k3s-prod` (node giữ Postgres và giám sát).
- `latency`, `memory` tạo namespace `tv5-test` rồi xóa; chạy bài kế tiếp sau khi namespace xóa xong (`kubectl get ns tv5-test`).

Không chạy các bài này trong lúc đo bài khác (canary, drain): số liệu sẽ lẫn vào nhau.
