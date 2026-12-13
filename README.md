# product-gitops

Trạng thái mong muốn của ứng dụng `product-web` trên K3s. Argo CD theo dõi repo này và tự đồng bộ.
Muốn thay đổi hệ thống thì sửa Git, không `kubectl apply` bằng tay.

Sơ đồ: [docs/architecture.md](docs/architecture.md).

## Cấu trúc

```
base/                    Deployment web, Service NodePort, PDB, Postgres StatefulSet + PVC
overlays/staging/        namespace product-staging, image theo tag SHA, NodePort 30080
overlays/production/     namespace product-prod, image theo digest, NodePort 30090,
                         Rollout canary (rollout.yaml) + AnalysisTemplate (analysis.yaml)
platform/policies/       chính sách Kyverno: cấm latest, bắt buộc limits, bắt buộc chữ ký cosign
platform/monitoring/     Prometheus, Alertmanager (Discord), Grafana + dashboard, 4 cảnh báo (xem README trong thư mục)
argocd/                  4 Application (platform-policies, staging, prod, monitoring), patch argocd-cm, Notifications Discord
scripts/                 bootstrap secret DB và giám sát, cài Rollouts + Kyverno, cài Argo CD, cấu hình GitHub
.github/CODEOWNERS       overlays/production và argocd phải có Release Manager duyệt
```

| | Staging | Production |
|---|---|---|
| Application | `product-staging` | `product-prod` |
| Cách deploy | Continuous Deployment: CI commit thẳng tag mới | Continuous Delivery: PR promote, Release Manager duyệt |
| Auto Sync | Có | Có (chạy khi PR merge) |
| Self Heal | Có | Không (drift hiện OutOfSync và báo Discord) |
| Image | `:<SHA>` | `@sha256:<digest>` đã chạy trên staging |
| Cách thay Pod | Rolling update (maxSurge 1, maxUnavailable 0) | Canary bằng Argo Rollouts: 50% → kiểm tra → 100% |
| URL | `http://<IP worker>:30080` | `http://<IP worker>:30090` |

## Quy ước với các thành viên khác

- **TV2 (app):** lắng nghe cổng `8000`; có `/health/live` (không kiểm tra DB), `/health/ready` (có kiểm tra DB), `/version` (trả SHA). Đọc DB qua env `DB_HOST`, `DB_PORT`, `DB_USER`, `DB_PASSWORD`, `DB_NAME`.
- **TV3 (CI):** Pod chạy `runAsUser: 10001`, `runAsNonRoot: true`. Image `docker.io/<DOCKERHUB_USER>/product-web`, ký bằng cosign keyless từ workflow của `huynhhoang124/product-web` trên `main` (Kyverno kiểm tra). Lần đầu CI chạy `kustomize edit set image`, image mẫu trong overlay sẽ được thay bằng image thật, nên không cần sửa tay `DOCKERHUB_USER`.
- **Image mẫu:** khi chưa có image thật, 2 overlay dùng `traefik/whoami:v1.12.0` (trả 200 ở mọi đường dẫn, nghe cổng 8000 nhờ env `WHOAMI_PORT_NUMBER`). Đủ để thử Synced/Healthy, rolling update, canary, drift.
- **TV4 (hạ tầng):** script, tài liệu và số đo trong [infra/](infra/README.md). Cụm thật: `k3s-server`, `k3s-worker-02`, `k3s-prod` (thay `k3s-worker-01`, giữ Postgres). Nhãn do `infra/scripts/04-label-nodes.sh` gắn:
  ```
  kubectl label node k3s-prod product/app=true product/db=true
  kubectl label node k3s-worker-02 product/app=true
  ```
  Không dùng một key `role` cho cả app và db vì node giữ Postgres cần cả hai. K3s ≥ 1.30 (dùng `preStop.sleep`). StorageClass `local-path` có sẵn trong K3s.
  Plan B 1 node: gắn cả hai label lên node đó (`kubectl label node <tên> product/app=true product/db=true`).

### CI ghi vào repo này thế nào

Ruleset `protect-main` bắt mọi thay đổi trên `main` phải qua PR, trừ **deploy key** `ci-product-web`.
Private key nằm trong secret `GITOPS_DEPLOY_KEY` của `product-web`; key chỉ ghi được repo này (least privilege).
Ruleset bật ngày 2026-12-12: repo này cần PR + 1 approve + Code Owner. `product-web` cần thêm 2 check `test`, `build-scan-push` xanh (`scripts/setup-protection.sh` của repo đó).

Cập nhật staging (job trên `main` của product-web):

```yaml
- uses: actions/checkout@v5
  with:
    repository: huynhhoang124/product-gitops
    ssh-key: ${{ secrets.GITOPS_DEPLOY_KEY }}
    path: gitops
- run: |
    cd gitops/overlays/staging
    kustomize edit set image product-web=docker.io/DOCKERHUB_USER/product-web:${GITHUB_SHA}
    git config user.name "ci-bot"; git config user.email "ci-bot@users.noreply.github.com"
    git commit -am "staging: product-web ${GITHUB_SHA::7}"
    for i in 1 2 3; do git pull --rebase && git push && break; sleep 2; done
```

PR promote: tạo nhánh `promote/<SHA>`, sửa `overlays/production` bằng
`kustomize edit set image product-web=docker.io/DOCKERHUB_USER/product-web@<digest>` (digest lấy từ output `digest` của `docker/build-push-action`), push nhánh bằng deploy key, rồi
`gh pr create -R huynhhoang124/product-gitops ...` với `GH_TOKEN` = secret `GITOPS_PR_TOKEN`.
Token fine-grained chỉ tạo được cho repo của chính chủ token, nên TV3 (collaborator) dùng **classic token scope `public_repo`**; chủ repo đặt secret vì repo cá nhân không cấp quyền admin cho collaborator.
PR do token của TV3 mở, nên Release Manager duyệt được (không tự duyệt PR của chính mình).

## Dựng từ đầu (thứ tự)

1. Cluster 3 node Ready, đã gắn label (TV4): `infra/scripts/10-finish-when-ready.sh`, rồi `kubectl apply -f infra/manifests/coredns-custom.yaml` (xem [infra/README.md](infra/README.md) mục 7, 9).
2. Trên máy có `gh`: `bash scripts/setup-github.sh <user-TV2> <user-TV3> <user-TV4> <user-TV5>`.
3. Trên server K3s (M1 hoặc Plan B), clone repo này rồi:
   ```
   bash scripts/bootstrap-db-secret.sh
   bash scripts/install-platform.sh
   bash infra/manifests/kyverno-admission-on-server.sh   # TV4: webhook Kyverno cạnh API server
   export DISCORD_WEBHOOK_URL=https://discord.com/api/webhooks/...
   bash scripts/install-argocd.sh
   ```
4. Đổi mật khẩu admin theo hướng dẫn script in ra.

Phiên bản đã dùng: Argo CD `v3.6.4`, Argo Rollouts `v1.11.0`, Kyverno `v1.20.0`. K3s `v1.34.13+k3s1` (TV4).

## Vận hành

Kiểm tra nhanh:

```
kubectl -n argocd get applications
kubectl -n product-staging get pods -o wide
curl http://<IP worker>:30080/version
```

**Deploy staging:** merge vào `main` của product-web. CI commit tag mới vào `overlays/staging`; Argo CD thấy trong ≤ 60s rồi rolling update.

**Promote production:** mở PR promote do CI tạo, kiểm tra digest giống staging, approve và merge. So sánh digest:

```
kubectl -n product-staging get pods -l app=web -o jsonpath='{.items[0].status.containerStatuses[0].imageID}'; echo
kubectl -n product-prod    get pods -l app=web -o jsonpath='{.items[0].status.containerStatuses[0].imageID}'; echo
```

**Rollback:** `git revert` commit đổi image trên repo này.
- Staging: revert qua PR (`main` chỉ nhận thay đổi qua PR, trừ CI).
- Production: SRE mở PR revert, Release Manager duyệt.
Không dùng nút Rollback trên UI: Auto Sync sẽ kéo lại đúng theo Git.

**Drift:** `kubectl -n product-staging scale deploy web --replicas=5` → Self Heal đưa về 2 replica trong vài giây.
Trên production, cùng thao tác chỉ làm app OutOfSync; sửa bằng Sync trên UI hoặc revert thay đổi tay.

**Canary production:** khi `overlays/production` đổi image, Rollout tạo 1 Pod mới cạnh 1 Pod cũ (50%), chạy AnalysisTemplate `canary-check` (Job curl gọi Service `web` 30 lần), đạt thì lên 100%.
Bản lỗi bị hủy theo 2 đường: Job curl gặp lỗi, hoặc Pod mới không Ready trong 120s (`progressDeadlineAbort`). Khi hủy, Pod cũ vẫn phục vụ, app báo Degraded lên Discord.
Thử trên Plan B: sửa digest trong `overlays/production/kustomization.yaml` thành `newName: docker.io/library/nginx`, `newTag: 1.27-alpine` (chạy root, cổng 80 nên không bao giờ Ready), xóa dòng `digest`, commit, rồi xem:
```
kubectl argo rollouts get rollout web -n product-prod --watch
```
Khoảng 2 phút sau Rollout chuyển `Degraded` (aborted), Pod cũ vẫn chạy. Revert commit để về bình thường.
Khi TV5 có Prometheus: mở dòng `templateName: error-rate` trong `rollout.yaml` (đo tỉ lệ 5xx từ `http_requests_total`, ngưỡng 5%).
Sau khi hủy, Git vẫn ghi bản lỗi: phải `git revert` để Git và cluster khớp lại (rollback vẫn là sửa Git).

**Chính sách Kyverno** (chỉ áp cho namespace `product-staging`, `product-prod`):
| Policy | Chặn |
|---|---|
| `disallow-latest-tag` | Image không có tag, hoặc tag `latest` |
| `require-limits` | Container thiếu `limits.cpu` hoặc `limits.memory` |
| `verify-product-web-signature` | Image `docker.io/*/product-web*` không có chữ ký cosign keyless từ CI của `huynhhoang124/product-web` trên `main` |

Thử (mỗi lệnh phải bị từ chối):
```
kubectl -n product-staging run t1 --image=nginx
kubectl -n product-staging run t2 --image=nginx:1.27-alpine
kubectl -n product-staging run t3 --image=docker.io/<DOCKERHUB_USER>/product-web:unsigned \
  --overrides='{"spec":{"containers":[{"name":"t3","image":"docker.io/<DOCKERHUB_USER>/product-web:unsigned","resources":{"limits":{"cpu":"100m","memory":"64Mi"}}}]}}'
```
`t1` bị chặn vì latest, `t2` vì thiếu limits, `t3` vì không có chữ ký.

**Synced và Healthy:** Synced = cluster khớp Git. Healthy = Pod qua readiness probe. Có thể Synced mà vẫn Degraded (ví dụ image lỗi).

## Kết quả thử (2026-12-12, K3s v1.37.3 1 node chạy trong Docker, image mẫu whoami)

| Việc | Kết quả |
|---|---|
| `bootstrap-db-secret.sh` → `install-platform.sh` → `install-argocd.sh` | Chạy hết, không lỗi |
| 3 Application | `platform-policies`, `product-staging`, `product-prod` đều Synced + Healthy; NodePort 30080/30090 trả 200 |
| Chính sách | Pod tag latest, Pod thiếu limits, Pod product-web không ký: cả 3 bị từ chối. Pod hợp lệ vẫn tạo được |
| Drift | `scale --replicas=5` trên staging, Self Heal đưa về 2 sau ~1s |
| Canary bản tốt (whoami v1.11.0) | 50% → AnalysisRun Successful → 100% sau ~57s |
| Canary bản lỗi (nginx chạy root) | Pod mới CrashLoopBackOff, Rollout tự hủy sau ~124s, Pod cũ vẫn trả 200 suốt quá trình |

### Thử lại với image thật (2026-12-12, sau khi CI đẩy `thanhdat1182005/product-web` commit 6962618)

| Việc | Kết quả |
|---|---|
| 3 Application | Synced + Healthy với image thật: staging `:6962618…`, production `@sha256:16a838e6…` (cùng digest) |
| App | `/version` trả đúng SHA `6962618…` ở cả 30080 và 30090; `/health/ready` 200; tạo/đọc/xóa sản phẩm qua Postgres OK; Pod chạy UID 10001 |
| Chữ ký | Kyverno `verify-product-web-signature` kiểm chữ ký cosign keyless (attestor `ci`, digest `sha256:16a83…`) và cho Pod qua |

### Vòng đầy đủ với bản mới (2026-12-12, PR #11 của TV2 thêm `/metrics`, commit 489d670)

| Chỉ số | Kết quả (1 lần đo, cụm thử 1 node) |
|---|---|
| CI trên `main` (test → build-scan-push → update-gitops) | ~3m06s |
| Merge → staging trả SHA mới | 285s (gồm CI và Argo CD poll 60s) |
| Request lỗi khi rolling update staging | 0 / 644 |
| PR promote → canary production xong | 82s: 50% → AnalysisRun `canary-check` Successful (~52s) → 100% |
| Request lỗi trên production trong canary | 0 / 53 |
| `/metrics` | `product_web_build_info{sha="489d670…"}`, `http_requests_total{method,path,status}` có số liệu |

Lần 2 (PR #12 của TV2, commit c9e48b2): CI xanh, staging Healthy, PR promote #3 → canary production 73s (AnalysisRun Successful), 0 / 42 request lỗi.

### Image thật: chặn image không ký, canary hỏng (2026-12-12)

| Thử | Kết quả |
|---|---|
| Pod dùng `docker.io/thanhdat1182005/product-web:sha256-39bf….sig` (có trên Docker Hub, không có chữ ký cosign), `--dry-run=server` | Bị chặn ở cả `product-staging` và `product-prod`: `failed to verify cosign signatures: no signatures found`. Image đã ký (digest production) đi qua |
| `kubectl -n product-prod set env deploy/web DB_HOST=postgres-wrong` (Pod canary không Ready) | Rollout `Degraded`, `RolloutAborted ... has timed out progressing` sau 133s (`progressDeadlineSeconds: 120`). Stable trả `/health/ready` 200 suốt: 0 / 93 lỗi. Trả `DB_HOST` và sync Argo CD → Synced + Healthy |

Đo thêm 2 lần cùng cách (script đo trong container K3s, poll NodePort 30090 mỗi giây, image `3bf2d3c`): hủy sau 132s và 132s, 0 / 109 và 0 / 108 lỗi trên stable. Ba lần: 133s, 132s, 132s; thời gian chủ yếu do `progressDeadlineSeconds: 120`. Đặt lại `DB_HOST=postgres` thì Rollout về Healthy sau ~5s, Argo CD Synced + Healthy.

Chưa thử: thông báo Discord (chưa có webhook), canary bị AnalysisRun đánh trượt (cần app trả lỗi mà vẫn Ready, dùng nhánh `demo/bug-logic` của TV2).
Đây là số đo trên máy thử, không phải số chính thức của cụm 3 node.

## Giới hạn

- Không HA: 1 control plane, Postgres 1 instance trên PVC `local-path` gắn với worker-01. Không drain worker-01 khi demo.
- Canary không có trafficRouting (không Ingress/service mesh): tỉ lệ chia theo số Pod, 2 replica nên chỉ có mốc 50%.
- Kyverno cần Internet (Rekor, Docker Hub) để kiểm tra chữ ký; mất mạng thì Pod product-web mới bị từ chối (`failurePolicy: Fail`).
- Staging và production chung cluster, chỉ tách bằng namespace.
- Secret DB tạo tay bằng `scripts/bootstrap-db-secret.sh` (chưa dùng Sealed Secrets).
- Argo CD poll Git mỗi 60s vì cluster trong LAN không nhận được webhook GitHub; thời gian commit → staging có phần chờ này.
