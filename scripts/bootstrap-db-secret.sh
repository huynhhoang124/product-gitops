#!/usr/bin/env bash
# Tạo namespace + Secret product-db cho staging và production (bước bootstrap, không nằm trong Git).
# Chạy 1 lần trên M1 trước install-argocd.sh. Nếu TV4 dùng Sealed Secrets thì bỏ script này.
set -euo pipefail

for ns in product-staging product-prod; do
  kubectl create namespace "$ns" --dry-run=client -o yaml | kubectl apply -f -
  # Không tạo lại khi đã có: Postgres đã khởi tạo với mật khẩu cũ, đổi sẽ làm app không vào được DB
  if kubectl -n "$ns" get secret product-db >/dev/null 2>&1; then
    echo "$ns: secret product-db đã có, giữ nguyên"
    continue
  fi
  kubectl -n "$ns" create secret generic product-db \
    --from-literal=POSTGRES_USER=product \
    --from-literal=POSTGRES_PASSWORD="$(openssl rand -hex 16)" \
    --from-literal=POSTGRES_DB=product
  echo "$ns: đã tạo secret product-db"
done
