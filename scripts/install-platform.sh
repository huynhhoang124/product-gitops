#!/usr/bin/env bash
# Cài nền tảng cho canary và chính sách: Argo Rollouts + Kyverno.
# Chạy trên server K3s (cụm chính hoặc Plan B), TRƯỚC install-argocd.sh
# vì Argo CD cần CRD Rollout và CRD policy của Kyverno để sync.
set -euo pipefail

ROLLOUTS_VERSION="${ROLLOUTS_VERSION:-v1.11.0}"
KYVERNO_VERSION="${KYVERNO_VERSION:-v1.20.0}"

echo ">> Argo Rollouts ${ROLLOUTS_VERSION}"
kubectl create namespace argo-rollouts --dry-run=client -o yaml | kubectl apply -f -
# CRD Rollouts cũng vượt giới hạn annotation của client-side apply
kubectl apply -n argo-rollouts --server-side --force-conflicts \
  -f "https://github.com/argoproj/argo-rollouts/releases/download/${ROLLOUTS_VERSION}/install.yaml"

echo ">> Kyverno ${KYVERNO_VERSION}"
kubectl apply --server-side --force-conflicts \
  -f "https://github.com/kyverno/kyverno/releases/download/${KYVERNO_VERSION}/install.yaml"

kubectl -n argo-rollouts rollout status deploy/argo-rollouts --timeout=300s
kubectl -n kyverno rollout status deploy/kyverno-admission-controller --timeout=300s

cat <<EOF

Xong. Argo Rollouts ${ROLLOUTS_VERSION}, Kyverno ${KYVERNO_VERSION}.
Plugin xem canary (tùy chọn):
  curl -LO https://github.com/argoproj/argo-rollouts/releases/download/${ROLLOUTS_VERSION}/kubectl-argo-rollouts-linux-amd64
  sudo install kubectl-argo-rollouts-linux-amd64 /usr/local/bin/kubectl-argo-rollouts
  kubectl argo rollouts get rollout web -n product-prod --watch
Tiếp theo: bash scripts/install-argocd.sh
EOF
