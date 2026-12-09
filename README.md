# product-gitops

Trạng thái mong muốn của ứng dụng `product-web` trên K3s. Argo CD theo dõi repo này và tự đồng bộ.
Muốn thay đổi hệ thống thì sửa Git, không `kubectl apply` bằng tay.

Sơ đồ: [docs/architecture.md](docs/architecture.md).

## Cấu trúc

```
base/                    Deployment web, Service NodePort, Postgres StatefulSet + PVC
overlays/staging/        namespace product-staging, image theo tag SHA, NodePort 30080
overlays/production/     namespace product-prod, image theo digest, NodePort 30090
argocd/                  2 Application, patch argocd-cm, cấu hình Notifications Discord
scripts/                 bootstrap secret DB, cài Argo CD, cấu hình GitHub
.github/CODEOWNERS       overlays/production và argocd phải có Release Manager duyệt
```

| | Staging | Production |
|---|---|---|
| Application | `product-staging` | `product-prod` |
| Cách deploy | Continuous Deployment: CI commit thẳng tag mới | Continuous Delivery: PR promote, Release Manager duyệt |
| Auto Sync | Có | Có (chạy khi PR merge) |
| Self Heal | Có | Không (drift hiện OutOfSync và báo Discord) |
| Image | `:<SHA>` | `@sha256:<digest>` đã chạy trên staging |
| URL | `http://<IP worker>:30080` | `http://<IP worker>:30090` |

## Quy ước với các thành viên khác

- **TV2 (app):** lắng nghe cổng `8000`; có `/health/live` (không kiểm tra DB), `/health/ready` (có kiểm tra DB), `/version` (trả SHA). Đọc DB qua env `DB_HOST`, `DB_PORT`, `DB_USER`, `DB_PASSWORD`, `DB_NAME`.
- **TV3 (CI):** image chạy user non-root (manifest đặt `runAsNonRoot: true`, nên Dockerfile cần `USER` dạng số, ví dụ `USER 10001`). Image `docker.io/DOCKERHUB_USER/product-web` – thay `DOCKERHUB_USER` trong 2 file `overlays/*/kustomization.yaml` khi có tên thật.
- **TV4 (hạ tầng):** gắn label
  ```
  kubectl label node k3s-worker-01 product/app=true product/db=true
  kubectl label node k3s-worker-02 product/app=true
  ```
  Không dùng một key `role` cho cả app và db vì worker-01 cần cả hai. K3s ≥ 1.30 (dùng `preStop.sleep`). StorageClass `local-path` có sẵn trong K3s.

### CI ghi vào repo này thế nào

Ruleset `protect-main` bắt mọi thay đổi trên `main` phải qua PR, trừ **deploy key** `ci-product-web`.
Private key nằm trong secret `GITOPS_DEPLOY_KEY` của `product-web`; key chỉ ghi được repo này (least privilege).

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
`gh pr create -R huynhhoang124/product-gitops ...` với `GH_TOKEN` là fine-grained token chỉ có quyền **Pull requests: write** trên repo này.
PR do token của TV3 mở, nên Release Manager duyệt được (không tự duyệt PR của chính mình).

## Dựng từ đầu (thứ tự)

1. Cluster 3 node Ready, đã gắn label (TV4).
2. Trên máy có `gh`: `bash scripts/setup-github.sh <user-TV2> <user-TV3> <user-TV4> <user-TV5>`.
3. Trên M1, clone repo này rồi:
   ```
   bash scripts/bootstrap-db-secret.sh
   export DISCORD_WEBHOOK_URL=https://discord.com/api/webhooks/...
   bash scripts/install-argocd.sh
   ```
4. Đổi mật khẩu admin theo hướng dẫn script in ra.

Phiên bản đã dùng: Argo CD `v3.6.4`. K3s: ghi lại sau khi TV4 cài (`k3s --version`).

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

**Synced và Healthy:** Synced = cluster khớp Git. Healthy = Pod qua readiness probe. Có thể Synced mà vẫn Degraded (ví dụ image lỗi).

## Giới hạn

- Không HA: 1 control plane, Postgres 1 instance trên PVC `local-path` gắn với worker-01. Không drain worker-01 khi demo.
- Staging và production chung cluster, chỉ tách bằng namespace.
- Secret DB tạo tay bằng `scripts/bootstrap-db-secret.sh` (chưa dùng Sealed Secrets).
- Argo CD poll Git mỗi 60s vì cluster trong LAN không nhận được webhook GitHub; thời gian commit → staging có phần chờ này.
