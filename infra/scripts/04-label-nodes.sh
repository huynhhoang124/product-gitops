#!/usr/bin/env bash
# Gắn nhãn node theo đúng quy ước trong README của product-gitops:
#   $DB_NODE (mặc định k3s-worker-01): product/app=true product/db=true   (web + Postgres)
#   k3s-worker-02: product/app=true                   (web)
# Chạy trên server, sau khi 2 worker đã join.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

for n in "$DB_NODE" "$WORKER2_NAME"; do
  for _ in $(seq 1 60); do
    kubectl get node "$n" >/dev/null 2>&1 && break
    sleep 2
  done
  kubectl get node "$n" >/dev/null 2>&1 || die "node $n chưa join cụm"
done

kubectl label node "$DB_NODE" product/app=true product/db=true --overwrite
kubectl label node "$WORKER2_NAME" product/app=true --overwrite
# Chỉ để cột ROLES trong `kubectl get nodes` dễ đọc
kubectl label node "$DB_NODE" "$WORKER2_NAME" node-role.kubernetes.io/worker=worker --overwrite

echo
kubectl get nodes -L product/app,product/db
