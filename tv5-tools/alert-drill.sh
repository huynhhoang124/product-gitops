#!/usr/bin/env bash
# Làm 1 trong 4 cảnh báo bật trên STAGING, đo thời gian đến khi firing, rồi trả lại như cũ và đo đến khi hết.
# Chạy trên k3s-server, tại thư mục gốc repo product-gitops (cần argocd/app-staging.yaml để bật lại auto sync).
#
#   bash tv5-tools/alert-drill.sh error-rate      # tắt Postgres staging -> 5xx       -> WebHighErrorRate
#   bash tv5-tools/alert-drill.sh pod-down        # scale web staging còn 1 Pod        -> WebPodDown
#   bash tv5-tools/alert-drill.sh latency         # k6 trong cụm dồn tải vào staging   -> WebHighLatency
#   bash tv5-tools/alert-drill.sh memory          # Pod giữ RAM tới 90% trên 1 node    -> NodeMemoryHigh
#
# Khi cảnh báo firing, script dừng để chụp Grafana + Discord; nhấn Enter để trả lại (HOLD=<giây> để tự đi tiếp).
# Ctrl+C hoặc lỗi giữa chừng: script vẫn trả lại hiện trạng.
# Biến môi trường:
#   latency: VUS (mặc định 300), DURATION (mặc định 6m)
#   memory:  NODE (mặc định k3s-worker-02), TARGET (tỉ lệ RAM muốn đạt, mặc định 0.90)
#   chung:   TIMEOUT (giây chờ firing/hết, mặc định 420)
# Kết quả thêm vào results/alerts.csv.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
need kubectl awk

DRILL="${1:?Chọn: error-rate | pod-down | latency | memory}"
TIMEOUT="${TIMEOUT:-420}"
STAGING=product-staging
TEST_NS=tv5-test
created_ns=0
APP_STAGING="$GITOPS_REPO/argocd/app-staging.yaml"
note=""

case "$DRILL" in
  error-rate) ALERT=WebHighErrorRate; MATCH="namespace=\"$STAGING\"" ;;
  pod-down)   ALERT=WebPodDown;       MATCH="namespace=\"$STAGING\"" ;;
  latency)    ALERT=WebHighLatency;   MATCH="namespace=\"$STAGING\"" ;;
  memory)     ALERT=NodeMemoryHigh;   NODE="${NODE:-k3s-worker-02}"; MATCH="node=\"$NODE\"" ;;
  *) die "không có bài '$DRILL'. Chọn: error-rate | pod-down | latency | memory" ;;
esac

kubectl -n monitoring get deploy prometheus >/dev/null 2>&1 || die "chưa có Prometheus ở namespace monitoring"
[ -f "$APP_STAGING" ] || die "không thấy $APP_STAGING; chạy script tại repo product-gitops"

# firing | pending | none
alert_state() {
  local j
  j=$(prom_query "ALERTS{alertname=\"$ALERT\",$MATCH}" || true)
  case "$j" in
    *'"alertstate":"firing"'*) echo firing ;;
    *'"alertstate":"pending"'*) echo pending ;;
    *) echo none ;;
  esac
}
am_received() {
  kubectl -n monitoring exec deploy/alertmanager -c alertmanager -- \
    wget -qO- "http://localhost:9093/api/v2/alerts?filter=$(urlencode "alertname=\"$ALERT\"")" 2>/dev/null \
    | grep -q "\"alertname\":\"$ALERT\""
}

pause_staging_sync() {
  echo ">> Tạm dừng auto sync của Argo CD cho staging (nếu không Self Heal sẽ trả lại ngay)"
  kubectl -n argocd patch application product-staging --type merge -p '{"spec":{"syncPolicy":{"automated":null}}}' >/dev/null
}
resume_staging_sync() {
  echo ">> Bật lại auto sync staging"
  kubectl apply -f "$APP_STAGING" >/dev/null
}

create_test_namespace() {
  kubectl create namespace "$TEST_NS" >/dev/null || die "Không tạo được namespace $TEST_NS. Dừng để giữ nguyên tài nguyên hiện có."
  created_ns=1
}

trigger() {
  case "$DRILL" in
    error-rate)
      pause_staging_sync
      echo ">> Tắt Postgres staging: /health/ready và /products trả 503"
      kubectl -n "$STAGING" scale statefulset postgres --replicas=0 ;;
    pod-down)
      pause_staging_sync
      echo ">> Scale web staging còn 1 Pod"
      kubectl -n "$STAGING" scale deploy web --replicas=1 ;;
    latency)
      [ -f "$WEB_REPO/loadtest/k6.js" ] || die "không thấy $WEB_REPO/loadtest/k6.js (đặt WEB_REPO=...)"
      local vus="${VUS:-300}" dur="${DURATION:-6m}"
      note="VUS=$vus"
      echo ">> Chạy k6 trong cụm: $vus VU trong $dur vào http://web.$STAGING.svc"
      create_test_namespace
      kubectl -n "$TEST_NS" create configmap k6-script --from-file=k6.js="$WEB_REPO/loadtest/k6.js" \
        --dry-run=client -o yaml | kubectl apply -f - >/dev/null
      kubectl -n "$TEST_NS" apply -f - >/dev/null <<EOF
apiVersion: batch/v1
kind: Job
metadata:
  name: k6-load
spec:
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: k6
          image: grafana/k6:1.0.0
          args: [run, /scripts/k6.js]
          env:
            - { name: BASE_URL, value: "http://web.$STAGING.svc.cluster.local" }
            - { name: VUS, value: "$vus" }
            - { name: DURATION, value: "$dur" }
          resources:
            requests: { cpu: 200m, memory: 128Mi }
            limits: { cpu: "1", memory: 1Gi }
          volumeMounts:
            - { name: script, mountPath: /scripts }
      volumes:
        - name: script
          configMap: { name: k6-script }
EOF
      ;;
    memory)
      local total avail mib target="${TARGET:-0.90}"
      total=$(prom_value "node_memory_MemTotal_bytes{job=\"node\",node=\"$NODE\"}")
      avail=$(prom_value "node_memory_MemAvailable_bytes{job=\"node\",node=\"$NODE\"}")
      [ -n "$total" ] && [ -n "$avail" ] || die "không có số RAM của node $NODE (kiểm tra target node trên Prometheus)"
      # Cần giữ thêm: RAM trống hiện tại - phần trống còn lại mong muốn
      mib=$(awk -v t="$total" -v a="$avail" -v g="$target" 'BEGIN { printf "%d", (a - (1 - g) * t) / 1048576 }')
      echo ">> $NODE: tổng $(( ${total%.*} / 1048576 )) MiB, trống $(( ${avail%.*} / 1048576 )) MiB; giữ thêm $mib MiB để lên $target"
      [ "$mib" -ge 64 ] || die "node đã gần ngưỡng, không cần giữ thêm (mib=$mib)"
      note="$NODE giữ ${mib}MiB"
      create_test_namespace
      # Ghi file vào emptyDir trên RAM: chiếm đúng số MiB, tính vào cgroup của Pod
      kubectl -n "$TEST_NS" apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: memhog
spec:
  nodeName: $NODE
  restartPolicy: Never
  containers:
    - name: memhog
      image: busybox:1.36
      command: [sh, -c, "dd if=/dev/zero of=/hog/fill bs=1M count=$mib && echo giữ ${mib}MiB && sleep 3600"]
      resources:
        requests: { memory: 16Mi, cpu: 10m }
        limits: { memory: $(( mib + 64 ))Mi, cpu: 200m }
      volumeMounts:
        - { name: hog, mountPath: /hog }
  volumes:
    - name: hog
      emptyDir: { medium: Memory, sizeLimit: $(( mib + 32 ))Mi }
EOF
      ;;
  esac
}

restored=1
restore() {
  [ "$restored" = 0 ] || return 0
  restored=1
  echo ">> Trả lại hiện trạng"
  case "$DRILL" in
    error-rate)
      kubectl -n "$STAGING" scale statefulset postgres --replicas=1 >/dev/null || true
      resume_staging_sync ;;
    pod-down)
      resume_staging_sync ;;
    latency|memory)
      if [ "$created_ns" = 1 ]; then
        kubectl delete namespace "$TEST_NS" --wait=false >/dev/null || echo "Không xóa được namespace $TEST_NS" >&2
      fi ;;
  esac
}
trap 'restore' EXIT
trap 'echo; echo "Dừng giữa chừng"; exit 130' INT TERM

# wait_state <firing|none>: chạy trong shell chính (không dùng $(...)) để Ctrl+C/kill trả lại ngay.
# Đặt W_PEND (mốc pending đầu tiên, có thể rỗng) và W_AT (mốc đạt trạng thái).
wait_state() {
  local want="$1" deadline s t
  W_PEND="" W_AT=""
  deadline=$(( $(now_ms) + TIMEOUT * 1000 ))
  while :; do
    s=$(alert_state); t=$(now_ms)
    if [ "$s" = pending ] && [ -z "$W_PEND" ]; then W_PEND=$t; echo "$(fmt_ms "$t") $ALERT: pending"; fi
    if [ "$s" = "$want" ]; then W_AT=$t; return 0; fi
    [ "$t" -lt "$deadline" ] || { echo "$(fmt_ms "$t") quá ${TIMEOUT}s, trạng thái: $s"; return 1; }
    sleep 5
  done
}

before=$(alert_state)
[ "$before" = none ] || die "$ALERT{$MATCH} đang $before sẵn; chờ nó hết rồi chạy lại"

echo "== Bài $DRILL -> cảnh báo $ALERT{$MATCH}"
restored=0
t0=$(now_ms)
trigger
echo "$(fmt_ms "$t0") đã gây lỗi, chờ cảnh báo (kiểm tra mỗi 5 giây, tối đa ${TIMEOUT}s)..."

if wait_state firing; then
  t_pend="$W_PEND"; t_fire="$W_AT"
  echo "$(fmt_ms "$t_fire") $ALERT: FIRING sau $(secs "$t0" "$t_fire") giây"
  sleep 5
  if am_received; then echo "Alertmanager đã nhận cảnh báo, Discord sẽ có tin [FIRING]"; am=yes
  else echo "CHÚ Ý: Alertmanager chưa thấy cảnh báo (xem log: kubectl -n monitoring logs deploy/alertmanager)"; am=no; fi
else
  t_pend="" t_fire=""; am=""
  [ "$DRILL" = latency ] && echo "Gợi ý: tăng tải, ví dụ VUS=600 bash tv5-tools/alert-drill.sh latency"
fi

if [ -n "$t_fire" ]; then
  if [ -n "${HOLD:-}" ]; then sleep "$HOLD"
  elif [ -t 0 ]; then read -rp "Chụp màn hình Grafana và Discord, rồi nhấn Enter để trả lại... " _
  else sleep 30; fi
fi

t_restore=$(now_ms)
restore
t_res=""
echo "Chờ cảnh báo hết..."
if wait_state none; then
  t_res="$W_AT"
  echo "$(fmt_ms "$t_res") $ALERT đã hết sau $(secs "$t_restore" "$t_res") giây (Discord có tin [RESOLVED])"
fi

pend_s="" fire_s="" res_s=""
[ -n "$t_pend" ] && pend_s=$(secs "$t0" "$t_pend")
[ -n "$t_fire" ] && fire_s=$(secs "$t0" "$t_fire")
[ -n "$t_res" ] && res_s=$(secs "$t_restore" "$t_res")
csv_append "$RESULTS_DIR/alerts.csv" \
  "ngay,bai,canh_bao,doi_tuong,gay_loi_luc,den_pending_s,den_firing_s,alertmanager_nhan,tra_lai_den_het_s,ghi_chu" \
  "$(fmt_ms "$t0")" "$DRILL" "$ALERT" "${MATCH//\"/}" "$(fmt_ms "$t0")" "$pend_s" "$fire_s" "$am" "$res_s" "$note"
echo "Đã ghi $RESULTS_DIR/alerts.csv"
[ -n "$t_fire" ]
