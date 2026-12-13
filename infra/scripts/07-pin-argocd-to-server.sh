#!/usr/bin/env bash
# (Tùy chọn) Ghim các thành phần Argo CD vào k3s-server để RAM của 2 worker dành cho web và Postgres.
# Chạy SAU scripts/install-argocd.sh của TV1:   bash scripts/07-pin-argocd-to-server.sh
# Đây là patch trực tiếp trên cluster, cài lại Argo CD thì phải chạy lại.
# Nếu server (4 GB) bị thiếu RAM khi Argo CD chạy, bỏ qua bước này (xem kubectl top nodes).
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

patch="{\"spec\":{\"template\":{\"spec\":{\"nodeSelector\":{\"kubernetes.io/hostname\":\"$SERVER_NAME\"}}}}}"
for kind in deployment statefulset; do
  for obj in $(kubectl -n argocd get "$kind" -o name); do
    kubectl -n argocd patch "$obj" --type merge -p "$patch"
  done
done
kubectl -n argocd rollout status deploy/argocd-server --timeout=300s
kubectl -n argocd get pods -o wide
