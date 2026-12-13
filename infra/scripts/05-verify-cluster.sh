#!/usr/bin/env bash
# Kiểm tra cluster đủ điều kiện cho manifest của TV1 TRƯỚC khi có image thật của app.
# Tạo namespace tạm tv4-check với workload mô phỏng: cùng nodeSelector, topologySpread và PVC local-path
# như product-gitops, rồi xóa đi. Chạy trên server:  bash scripts/05-verify-cluster.sh
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fail=0
ok()   { echo "  [OK]   $*"; }
bad()  { echo "  [LỖI]  $*"; fail=1; }
warn() { echo "  [CHÚ Ý] $*"; }
NS=tv4-check
# KEEP_TEST=1 giữ lại namespace tv4-check để tập drain khi chưa có app thật:
#   KEEP_TEST=1 bash scripts/05-verify-cluster.sh && SELECTOR=app=spread-test bash scripts/06-drain-test.sh
# Xong thì dọn: kubectl delete ns tv4-check
trap '[ "${KEEP_TEST:-0}" = 1 ] || kubectl delete ns "$NS" --wait=false >/dev/null 2>&1' EXIT

echo "1. Node"
ready="$(kubectl get nodes --no-headers 2>/dev/null | awk '$2=="Ready"{c++} END{print c+0}')"
[ "$ready" -eq 3 ] && ok "3 node Ready" || bad "chỉ $ready/3 node Ready"
kubectl get nodes -o wide

echo "2. Phiên bản K3s >= v1.30 (cần cho preStop.sleep)"
while read -r n v; do
  lowest="$(printf '%s\nv1.30.0\n' "$v" | sort -V | head -1)"
  [ "$lowest" = "v1.30.0" ] && ok "$n $v" || bad "$n $v quá cũ"
done < <(kubectl get nodes --no-headers -o custom-columns='N:.metadata.name,V:.status.nodeInfo.kubeletVersion')

echo "3. Nhãn node"
kubectl get nodes -l product/app=true,product/db=true -o name 2>/dev/null | grep -qx "node/$DB_NODE" \
  && ok "$DB_NODE có product/app và product/db" || bad "$DB_NODE thiếu nhãn (chạy 04-label-nodes.sh)"
kubectl get nodes -l product/app=true -o name 2>/dev/null | grep -qx "node/$WORKER2_NAME" \
  && ok "$WORKER2_NAME có product/app" || bad "$WORKER2_NAME thiếu nhãn product/app"

echo "4. StorageClass local-path"
kubectl get sc local-path >/dev/null 2>&1 && ok "local-path có sẵn" || bad "không có StorageClass local-path"

echo "5. Workload thử: 2 web trải đều 2 worker, Pod DB gắn PVC trên node product/db"
kubectl create ns "$NS" >/dev/null 2>&1 || true
kubectl -n "$NS" apply -f - >/dev/null <<EOF
apiVersion: apps/v1
kind: Deployment
metadata: { name: spread-test, labels: { app: spread-test } }
spec:
  replicas: 2
  selector: { matchLabels: { app: spread-test } }
  template:
    metadata: { labels: { app: spread-test } }
    spec:
      nodeSelector: { product/app: "true" }
      topologySpreadConstraints:
        - maxSkew: 1
          topologyKey: kubernetes.io/hostname
          whenUnsatisfiable: ScheduleAnyway
          labelSelector: { matchLabels: { app: spread-test } }
      containers:
        - name: nginx
          image: nginx:alpine
          resources: { requests: { cpu: 10m, memory: 16Mi }, limits: { memory: 64Mi } }
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata: { name: db-test }
spec:
  accessModes: [ReadWriteOnce]
  storageClassName: local-path
  resources: { requests: { storage: 64Mi } }
---
apiVersion: v1
kind: Pod
metadata: { name: db-test }
spec:
  nodeSelector: { product/db: "true" }
  containers:
    - name: sh
      image: busybox:1.36
      command: ["sh", "-c", "echo ok > /data/probe && sleep 3600"]
      volumeMounts: [{ name: data, mountPath: /data }]
  volumes:
    - name: data
      persistentVolumeClaim: { claimName: db-test }
EOF
if kubectl -n "$NS" rollout status deploy/spread-test --timeout=180s >/dev/null 2>&1; then
  ok "Deployment thử đã Ready (kéo được image từ Docker Hub, tức outbound 443 hoạt động)"
  nodes="$(kubectl -n "$NS" get pods -l app=spread-test -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' | sort -u | wc -l)"
  [ "$nodes" -ge 2 ] && ok "2 Pod nằm trên 2 node khác nhau" || warn "2 Pod dồn vào 1 node (kiểm tra tài nguyên node)"
else
  bad "Deployment thử không Ready sau 180s: kubectl -n $NS describe pods"
fi
if kubectl -n "$NS" wait --for=condition=Ready pod/db-test --timeout=120s >/dev/null 2>&1; then
  node="$(kubectl -n "$NS" get pod db-test -o jsonpath='{.spec.nodeName}')"
  [ "$node" = "$DB_NODE" ] && ok "PVC local-path bind và Pod DB chạy trên $node" || bad "Pod DB chạy trên $node, đáng lẽ $DB_NODE"
else
  bad "Pod DB thử không Ready: kubectl -n $NS describe pod db-test"
fi

echo "6. Tài nguyên (cần metrics-server, có thể mất ~1 phút sau khi cài)"
kubectl top nodes 2>/dev/null || warn "chưa có số liệu kubectl top, thử lại sau 1-2 phút"

echo
[ "$fail" -eq 0 ] && echo "KẾT QUẢ: cluster đạt." || echo "KẾT QUẢ: còn lỗi, xem các dòng [LỖI]."
exit "$fail"
