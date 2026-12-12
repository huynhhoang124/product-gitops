#!/usr/bin/env bash
# Cài Argo CD và 2 Application. Chạy trên M1 (k3s-server), từ bất kỳ đâu trong repo này.
# Trước đó: cluster Ready, đã chạy scripts/bootstrap-db-secret.sh và scripts/install-platform.sh.
# Tùy chọn: export DISCORD_WEBHOOK_URL=https://discord.com/api/webhooks/...
set -euo pipefail

ARGOCD_VERSION="${ARGOCD_VERSION:-v3.6.4}"
cd "$(dirname "$0")/.."

echo ">> Cài Argo CD ${ARGOCD_VERSION}"
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
# v3 cần server-side apply vì CRD lớn hơn giới hạn annotation của client-side apply
kubectl apply -n argocd --server-side --force-conflicts \
  -f "https://raw.githubusercontent.com/argoproj/argo-cd/${ARGOCD_VERSION}/manifests/install.yaml"
kubectl -n argocd rollout status deploy/argocd-server --timeout=300s

echo ">> Poll Git mỗi 60s"
kubectl -n argocd patch configmap argocd-cm --type merge --patch-file argocd/argocd-cm-patch.yaml
kubectl -n argocd rollout restart statefulset/argocd-application-controller deploy/argocd-repo-server

echo ">> Notifications (Discord)"
if [ -n "${DISCORD_WEBHOOK_URL:-}" ]; then
  kubectl -n argocd create secret generic argocd-notifications-secret \
    --from-literal=discord-webhook-url="$DISCORD_WEBHOOK_URL" \
    --dry-run=client -o yaml | kubectl apply -f -
else
  echo "   Bỏ qua secret: chưa đặt DISCORD_WEBHOOK_URL"
fi
kubectl apply -f argocd/notifications-cm.yaml

echo ">> Application: chính sách Kyverno, staging, production"
kubectl apply -f argocd/app-platform.yaml -f argocd/app-staging.yaml -f argocd/app-production.yaml

cat <<EOF

Xong. Phiên bản Argo CD: ${ARGOCD_VERSION}
Mật khẩu admin ban đầu:
  kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
Mở UI (M5 vào được qua https://<IP M1>:8080):
  kubectl -n argocd port-forward svc/argocd-server 8080:443 --address 0.0.0.0
Đăng nhập admin -> User Info -> Update Password, rồi xóa secret ban đầu:
  kubectl -n argocd delete secret argocd-initial-admin-secret
EOF
