#!/usr/bin/env bash
# Chạy 1 lần trên k3s-server khi các máy đã bật: chờ node, gắn nhãn, kiểm tra cụm, (nếu app đã deploy) đo drain 3 lần.
#   bash scripts/10-finish-when-ready.sh
# Tùy chọn: WAIT_MIN=15 (phút chờ node, mặc định 15)  SELECTOR=app=web  RUNS=3
# Node giữ Postgres (DB_NODE) là k3s-prod (worker-01 đã bỏ).
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WAIT_MIN="${WAIT_MIN:-15}"; RUNS="${RUNS:-3}"; SEL="${SELECTOR:-app=web}"

ready() { kubectl get node "$1" --no-headers 2>/dev/null | awk '{print $2}' | grep -qx Ready; }

echo "== Chờ node (tối đa $WAIT_MIN phút) =="
end=$(( $(date +%s) + WAIT_MIN*60 )); DBN=""
while [ "$(date +%s)" -lt "$end" ]; do
  DBN=""
  for c in "$PROD_NAME"; do ready "$c" && { DBN="$c"; break; }; done
  if [ -n "$DBN" ] && ready "$WORKER2_NAME"; then break; fi
  printf '  chưa đủ: worker-02=%s, node DB=%s\n' "$(ready "$WORKER2_NAME" && echo Ready || echo no)" "${DBN:-chưa có}"
  sleep 20
done
[ -n "$DBN" ] && ready "$WORKER2_NAME" || die "hết thời gian chờ: cần $WORKER2_NAME và ($WORKER1_NAME hoặc $PROD_NAME) ở trạng thái Ready"
export DB_NODE="$DBN"; echo "Node giữ Postgres: $DB_NODE"

echo; echo "== Gắn nhãn =="; bash "$HERE/04-label-nodes.sh" || exit 1
echo; echo "== Kiểm tra cụm =="; bash "$HERE/05-verify-cluster.sh" || exit 1

echo; echo "== Drain thử =="
if kubectl get deploy -A -l "$SEL" --no-headers 2>/dev/null | grep -q .; then
  for i in $(seq 1 "$RUNS"); do echo "-- lần $i/$RUNS"; SELECTOR="$SEL" bash "$HERE/06-drain-test.sh" "$WORKER2_NAME" || exit 1; done
  echo "Kết quả: $(cd "$HERE/.." && pwd)/results/drain.csv"
else
  echo "Chưa có Deployment '$SEL' (app chưa deploy): bỏ qua drain. Khi app chạy: SELECTOR=$SEL bash scripts/06-drain-test.sh"
fi
echo; kubectl get nodes -o wide
