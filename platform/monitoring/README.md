# Giám sát product-web (TV5)

Prometheus, Alertmanager (báo Discord), Grafana có dashboard dựng sẵn, node-exporter và blackbox-exporter.
Argo CD quản lý thư mục này qua Application `monitoring` (`argocd/app-monitoring.yaml`), giống như staging và production.

| Thành phần | Image | Việc | Truy cập |
|---|---|---|---|
| Prometheus | `prom/prometheus:v3.5.0` | Đọc `/metrics` của từng Pod web, giữ số đo 3 ngày, tính 4 cảnh báo | Service `prometheus.monitoring.svc:9090` (trong cụm) |
| Alertmanager | `prom/alertmanager:v0.28.1` | Gửi cảnh báo và tin "đã hết" vào Discord | `alertmanager.monitoring.svc:9093` |
| Grafana | `grafana/grafana:12.0.0` | Dashboard `product-web`, mở sẵn làm trang chủ | `http://<IP node>:30300` |
| node-exporter | `prom/node-exporter:v1.9.1` | RAM, CPU của từng node (DaemonSet) | |
| blackbox-exporter | `prom/blackbox-exporter:v0.26.0` | Gọi `GET /products` qua Service web để đo độ trễ | |

Tài nguyên cả bộ: request khoảng 0,25 CPU và 520 MiB RAM, giới hạn khoảng 1,8 CPU và 1,5 GiB RAM.

## Cài đặt

Cần có trước: cụm đã cài Argo CD (`scripts/install-argocd.sh`), staging và production đang chạy.
Trên k3s-server, tại thư mục gốc của repo:

```bash
export DISCORD_WEBHOOK_URL=https://discord.com/api/webhooks/...   # nên tạo kênh riêng #alerts
bash scripts/bootstrap-monitoring-secret.sh
kubectl apply -f argocd/app-monitoring.yaml
kubectl -n monitoring get pods -w          # chờ tất cả Running
```

Script tạo 2 Secret không nằm trong Git: `grafana-admin` (user `admin`, mật khẩu ngẫu nhiên) và `alertmanager-discord`.
Muốn đổi webhook thì chạy lại script với `DISCORD_WEBHOOK_URL` mới.

Mật khẩu Grafana:

```bash
kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo
```

## Kiểm tra sau khi cài

1. Argo CD: app `monitoring` Synced + Healthy.
2. Prometheus đọc được mọi target:
   ```bash
   kubectl -n monitoring port-forward svc/prometheus 9090:9090 --address 0.0.0.0
   ```
   Mở `http://<IP k3s-server>:9090/targets`. Phải có `product-web` (mỗi Pod web một dòng, nhãn `namespace`),
   `node` (3 node), `blackbox` (2 URL), `prometheus`. Tất cả `UP`.
3. Grafana `http://<IP node>:30300`: dashboard `product-web` có số liệu. Gửi vài request để thấy biểu đồ chạy:
   ```bash
   for i in $(seq 1 100); do curl -s -o /dev/null http://<IP worker>:30080/products; done
   ```
4. Truy vấn canary production trả về số (không lỗi):
   ```bash
   curl -s http://localhost:9090/api/v1/query --data-urlencode \
     'query=sum(rate(http_requests_total{namespace="product-prod"}[1m]))'
   ```
   Khi có số, báo TV1 mở dòng `- templateName: error-rate` trong `overlays/production/rollout.yaml`.

## Dashboard `product-web`

| Hàng | Panel |
|---|---|
| Tóm tắt | Phiên bản (SHA) đang chạy ở từng namespace; số Pod web; tỉ lệ 5xx 5 phút; số cảnh báo đang bật |
| Lưu lượng | Request/giây theo namespace; theo mã HTTP |
| Lỗi, độ trễ | Tỉ lệ 5xx (vạch 5%); độ trễ `GET /products` (vạch 500 ms) |
| Chi tiết | Request/giây theo endpoint; từng Pod web và node của nó |
| Node | RAM đã dùng (vạch 85%); CPU đã dùng |
| Cảnh báo | Bảng các cảnh báo `pending` / `firing` |

Ô chọn `Namespace` ở đầu trang lọc staging hoặc production.
Dashboard sửa trong Git: sửa `dashboards/product-web.json`, commit, Argo CD tự nạp lại. Sửa trên UI không lưu được.

## 4 cảnh báo và cách làm chúng bật

| Cảnh báo | Điều kiện | Chờ |
|---|---|---|
| `WebHighErrorRate` | Hơn 5% request trả 5xx (cùng công thức canary) | 1 phút |
| `WebPodDown` | Ít hơn 2 Pod web chạy trong một namespace (kể cả 0 Pod) | 1 phút |
| `WebHighLatency` | Độ trễ trung bình 1 phút của `GET /products` trên 500 ms | 1 phút |
| `NodeMemoryHigh` | Node dùng hơn 85% RAM | 2 phút |

Khi bật: bảng cảnh báo trên Grafana chuyển `pending` rồi `firing`, Discord nhận tin `[FIRING]`. Khi trả lại bình thường, Discord nhận `[RESOLVED]`.
Chụp màn hình cả hai để đưa vào báo cáo.

Staging có Self Heal nên sửa tay bị Argo CD trả lại trong vài giây. Tạm dừng đồng bộ staging trước khi thử 1 và 2, thử xong thì bật lại:

```bash
kubectl -n argocd patch application product-staging --type merge -p '{"spec":{"syncPolicy":{"automated":null}}}'
# ... thử ...
kubectl apply -f argocd/app-staging.yaml     # bật lại auto sync, Argo CD đưa staging về đúng Git
```

**1. Tỉ lệ lỗi.** Tắt Postgres của staging: `/health/ready` và `/products` trả 503.
```bash
kubectl -n product-staging scale statefulset postgres --replicas=0
```
Probe readiness của kubelet trả 503 liên tục nên cảnh báo bật sau khoảng 2 phút, không cần gửi thêm request.
Trả lại: `kubectl apply -f argocd/app-staging.yaml` (hoặc scale lại 1).

**2. Mất Pod web.**
```bash
kubectl -n product-staging scale deploy web --replicas=1
```
Bật sau khoảng 1 phút 15 giây. Khi demo drain node (TV4), cảnh báo này chỉ bật nếu Pod mất quá 1 phút mới chạy lại trên node khác.

**3. Độ trễ.** Dồn tải vào staging bằng k6 của TV2 (từ thư mục `product-web`, máy có Docker):
```bash
docker run --rm -i -e BASE_URL=http://<IP worker>:30080 -e VUS=300 -e DURATION=4m \
  grafana/k6:1.0.0 run - < loadtest/k6.js
```
Xem panel độ trễ: chưa vượt 500 ms thì tăng `VUS`. Ghi lại số VU làm app chậm, đó cũng là số liệu cho báo cáo.

**4. RAM node.** Tạo một Pod chiếm RAM trên một worker, ở namespace thử riêng (Kyverno không áp lên namespace này).
Tính dung lượng: `(0,90 - % RAM đang dùng) x RAM node`, lấy % trên panel RAM. Ví dụ node 4 GB đang dùng 55% thì cần khoảng 1,4 GB = `1400000000` byte.
```bash
kubectl create namespace tv5-test
kubectl -n tv5-test run memhog --image=busybox:1.36 --restart=Never --overrides='{
  "spec": {"nodeName": "k3s-worker-02", "containers": [{
    "name": "memhog", "image": "busybox:1.36",
    "command": ["sh", "-c", "head -c 1400000000 /dev/zero | tail"],
    "resources": {"requests": {"memory": "64Mi"}, "limits": {"memory": "2Gi"}}}]}}'
```
Bật sau khoảng 2 phút 30 giây. Dọn ngay sau khi chụp: `kubectl delete namespace tv5-test`.
Không để quá lâu: node thiếu RAM có thể làm Pod khác bị đẩy ra.

## Sửa cảnh báo

Luật nằm ở `config/alerts.yml`, có test đơn vị ở `tests/alerts_test.yml`. Sau khi sửa, chạy trước khi commit:

```bash
promtool check rules config/alerts.yml
promtool test rules tests/alerts_test.yml
```

`promtool` có trong gói Prometheus (https://github.com/prometheus/prometheus/releases).

## Giới hạn

- Prometheus và Alertmanager lưu trong `emptyDir`: Pod khởi động lại là mất số đo cũ.
  Prometheus, Alertmanager, Grafana, blackbox được ghim lên node `product/db=true` (`k3s-prod`), node không bị drain khi demo,
  nên drain `k3s-worker-02` không làm mất số đo. Số liệu cần cho báo cáo vẫn nên chụp màn hình ngay sau khi đo.
- Khi drain `k3s-worker-02`, mọi Pod web dồn về `k3s-prod` cùng với giám sát (thêm khoảng 430 MiB request): xem panel RAM node.
- 1 bản mỗi thành phần, không HA.
- App chưa có histogram độ trễ, nên độ trễ đo từ ngoài bằng blackbox (1 request mỗi 15 giây), không phải p95 của mọi request.
  Hướng phát triển: TV2 thêm `http_request_duration_seconds` vào app.
- Chưa có kube-state-metrics: số Pod tính từ việc Prometheus đọc được `/metrics` của Pod, không phải số replica Kubernetes mong muốn.
- Prometheus không mở ra ngoài cụm, xem bằng `port-forward`. Grafana mở NodePort 30300 có mật khẩu.
