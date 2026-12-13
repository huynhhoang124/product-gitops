#!/usr/bin/env bash
# Demo "mất worker": drain 1 worker, đo thời gian Pod web được tạo lại trên node còn lại.
#   bash scripts/06-drain-test.sh [tên-node]          mặc định k3s-worker-02
#
# Biến môi trường (tùy chọn):
#   SELECTOR=app=web   nhãn Pod/Deployment cần theo dõi (mặc định app=web, theo product-gitops)
#   KEEP_DRAINED=1     giữ node ở trạng thái cordon sau khi đo (để chỉ cho giảng viên xem), nhớ uncordon sau
#   REBALANCE=1        sau khi uncordon, dàn lại Pod về node vừa drain (tạm cordon node kia, xóa 1 Pod; không đổi template)
#   REBALANCE_ONLY=1   chỉ dàn lại Pod rồi thoát (chạy trước lần đo đầu tiên)
#                      (ScheduleAnyway không tự di chuyển Pod đã chạy sang node vừa quay lại)
#
# KHÔNG drain node giữ Postgres (DB_NODE, hiện là k3s-prod): PVC local-path gắn với node đó nên không di chuyển được.
# Số liệu được ghi vào results/drain.csv để TV5 đưa vào báo cáo.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

NODE="${1:-$WORKER2_NAME}"
SEL="${SELECTOR:-app=web}"
if [ "$NODE" = "$DB_NODE" ] && [ "${FORCE_DB_NODE:-0}" != 1 ]; then
  die "$NODE đang giữ Postgres (PVC local). Drain node này làm DB mất. Đặt FORCE_DB_NODE=1 nếu thật sự muốn."
fi
kubectl get node "$NODE" >/dev/null 2>&1 || die "không có node $NODE"

now()     { date +%s.%N; }
elapsed() { awk -v a="$1" -v b="$2" 'BEGIN{printf "%.1f", b-a}'; }
pods_on_node() { kubectl get pods -A -l "$SEL" --field-selector "spec.nodeName=$NODE" --no-headers 2>/dev/null | wc -l; }
deploy_count() { kubectl get deploy -A -l "$SEL" --no-headers 2>/dev/null | wc -l; }
all_available() {
  # số Deployment có availableReplicas != replicas (availableReplicas rỗng = 0)
  kubectl get deploy -A -l "$SEL" --no-headers \
    -o custom-columns='D:.spec.replicas,A:.status.availableReplicas' \
    | awk '{ a = ($2 == "<none>") ? 0 : $2; if ($1 != a) c++ } END { exit (c > 0) }'
}

# Dàn lại để mỗi namespace có 1 Pod trên $NODE. Không dùng `rollout restart`: nó sửa pod template,
# Argo CD (selfHeal) và Argo Rollouts coi đó là bản mới (production còn chạy canary + phân tích).
# Cách làm: tạm cordon các node app khác, xóa 1 Pod ở đó để ReplicaSet tạo lại trên $NODE, rồi uncordon.
rebalance() {
  local others ns p ok
  others="$(kubectl get nodes -l product/app=true -o name | grep -vx "node/$NODE" || true)"
  [ -n "$others" ] || return 0
  kubectl cordon $others >/dev/null
  for ns in $(kubectl get pods -A -l "$SEL" --no-headers -o custom-columns='N:.metadata.namespace' | sort -u); do
    if [ "$(kubectl -n "$ns" get pods -l "$SEL" --field-selector "spec.nodeName=$NODE" --no-headers 2>/dev/null | wc -l)" -eq 0 ]; then
      p="$(kubectl -n "$ns" get pods -l "$SEL" --field-selector "spec.nodeName!=$NODE" -o name 2>/dev/null | head -1 || true)"
      if [ -n "$p" ]; then kubectl -n "$ns" delete "$p" --wait=false >/dev/null; fi
    fi
  done
  for _ in $(seq 1 90); do
    ok=1
    for ns in $(kubectl get pods -A -l "$SEL" --no-headers -o custom-columns='N:.metadata.namespace' | sort -u); do
      kubectl -n "$ns" get pods -l "$SEL" --field-selector "spec.nodeName=$NODE" --no-headers 2>/dev/null \
        | awk '{split($2,a,"/"); if ($3=="Running" && a[1]==a[2]) f=1} END{exit !f}' || ok=0
    done
    [ "$ok" = 1 ] && break
    sleep 2
  done
  kubectl uncordon $others >/dev/null
  echo ">> Đã dàn lại: mỗi namespace có Pod Ready trên $NODE (không đổi template)"
}
if [ "${REBALANCE_ONLY:-0}" = 1 ]; then rebalance; exit 0; fi

[ "$(deploy_count)" -gt 0 ] || die "không có Deployment nào khớp '$SEL'. App đã deploy chưa? (hoặc đặt SELECTOR=...)"
evicted="$(pods_on_node)"
[ "$evicted" -gt 0 ] || echo "CHÚ Ý: $NODE không chạy Pod '$SEL' nào, phép đo sẽ không có ý nghĩa."

restore() {
  if [ "${KEEP_DRAINED:-0}" = 1 ]; then
    echo "Giữ $NODE ở trạng thái cordon. Khôi phục: kubectl uncordon $NODE"
  else
    kubectl uncordon "$NODE" >/dev/null 2>&1 || true
    echo ">> Đã uncordon $NODE"
  fi
}
trap restore EXIT

echo ">> Trước khi drain:"
kubectl get pods -A -l "$SEL" -o wide
echo
echo ">> drain $NODE ($evicted Pod '$SEL' trên node này)"
t0="$(now)"
kubectl drain "$NODE" --ignore-daemonsets --delete-emptydir-data --timeout=180s
t1="$(now)"

echo ">> Chờ mọi Deployment '$SEL' đủ Pod Ready trên node khác"
good=0
while :; do
  if all_available && [ "$(pods_on_node)" -eq 0 ]; then good=$((good + 1)); else good=0; fi
  [ "$good" -ge 2 ] && break      # đạt 2 lần liên tiếp để tránh trạng thái cũ chưa kịp cập nhật
  [ "$(awk -v a="$t0" -v b="$(now)" 'BEGIN{print (b-a > 300)}')" = 1 ] && die "quá 300s mà Pod chưa Ready lại"
  sleep 1
done
t2="$(now)"

drain_s="$(elapsed "$t0" "$t1")"
ready_s="$(elapsed "$t0" "$t2")"
echo
echo ">> Sau khi drain:"
kubectl get pods -A -l "$SEL" -o wide
echo
echo "KẾT QUẢ: drain xong sau ${drain_s}s; mọi Pod '$SEL' Ready lại trên node còn lại sau ${ready_s}s"

mkdir -p "$HERE/../results"
csv="$HERE/../results/drain.csv"
[ -f "$csv" ] || echo "time,node,selector,pods_evicted,drain_seconds,all_ready_seconds" > "$csv"
echo "$(date -Iseconds),$NODE,\"$SEL\",$evicted,$drain_s,$ready_s" >> "$csv"
echo "Đã ghi $csv (chạy 3 lần, lấy trung bình)"

if [ "${REBALANCE:-0}" = 1 ] && [ "${KEEP_DRAINED:-0}" != 1 ]; then
  restore; trap - EXIT
  rebalance
fi
