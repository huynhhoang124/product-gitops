#!/usr/bin/env bash
# Đo canary production: từ lúc đẩy bản mới (commit trên product-gitops) đến khi Rollout
#   - tự hủy và chỉ còn Pod bản cũ (bản lỗi), hoặc
#   - lên 100% (bản tốt).
# Chạy trên k3s-server, TRƯỚC khi merge PR đổi image production. Script chờ Rollout bắt đầu bản mới.
#
#   bash tv5-tools/measure-canary.sh [namespace] [rollout]      # mặc định product-prod web
#
# Kết quả thêm vào results/canary.csv. Biến môi trường: TIMEOUT (giây, mặc định 900), LABEL.
# Song song nên chạy watch-version.sh với URL production (30090) để đếm request lỗi trong lúc canary.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
need kubectl git awk

NS="${1:-product-prod}"
RO="${2:-web}"
TIMEOUT="${TIMEOUT:-900}"
LABEL="${LABEL:-}"

field() { kubectl -n "$NS" get rollout "$RO" -o jsonpath="{$1}" 2>/dev/null || true; }
pods_of() { kubectl -n "$NS" get pods -l "rollouts-pod-template-hash=$1" --no-headers 2>/dev/null | grep -vc Terminating || true; }

stable=$(field .status.stableRS)
[ -n "$stable" ] || die "không đọc được rollout $RO ở namespace $NS"
echo "Bản ổn định hiện tại: $stable. Hãy merge PR đổi image production, script đang chờ..."

deadline=$(( $(now_ms) + TIMEOUT * 1000 ))
t_canary="" t_abort="" t_back="" t_done="" result="" new=""
while :; do
  t=$(now_ms)
  [ "$t" -lt "$deadline" ] || die "quá ${TIMEOUT}s"
  cur=$(field .status.currentPodHash)
  if [ -z "$t_canary" ]; then
    if [ -n "$cur" ] && [ "$cur" != "$stable" ]; then
      t_canary=$t; new=$cur
      echo "$(fmt_ms "$t") canary bắt đầu: Pod bản mới $new"
    fi
    sleep 1; continue
  fi
  abort=$(field .status.abort)
  phase=$(field .status.phase)
  if [ "$abort" = true ] && [ -z "$t_abort" ]; then
    t_abort=$t
    echo "$(fmt_ms "$t") Rollout HỦY: $(field .status.message)"
  fi
  if [ -n "$t_abort" ] && [ "$(pods_of "$new")" = 0 ]; then
    t_back=$t; result=aborted
    echo "$(fmt_ms "$t") không còn Pod bản mới, chỉ bản cũ $stable phục vụ"
    break
  fi
  if [ "$abort" != true ] && [ "$phase" = Healthy ] && [ "$(field .status.stableRS)" = "$new" ]; then
    t_done=$t; result=promoted
    echo "$(fmt_ms "$t") canary thành công, bản mới lên 100%"
    break
  fi
  sleep 1
done

# Mốc đẩy bản: commit cuối trên main có đổi overlays/production (merge PR promote)
change=$(gitops_last_change overlays/production || true)
t_commit="${change%% *}"
commit_msg="${change#* }"
t_end="${t_back:-$t_done}"
if [ -n "$t_commit" ] && [ $(( t_canary - t_commit )) -gt 600000 ]; then
  echo "CHÚ Ý: commit cuối đổi overlays/production cách lúc canary bắt đầu hơn 10 phút;"
  echo "       có thể máy này chưa fetch được commit mới, cột thời gian tính từ commit không dùng được."
fi
analysis=$(kubectl -n "$NS" get analysisrun --sort-by=.metadata.creationTimestamp --no-headers 2>/dev/null | tail -1 | awk '{print $1" "$2}' || true)

echo
echo "===== Canary: $result ====="
echo "Commit GitOps: $commit_msg ($( [ -n "$t_commit" ] && fmt_ms "$t_commit"))"
echo "AnalysisRun cuối: ${analysis:-không có}"
from_commit="" canary_abort="" commit_abort=""
if [ -n "$t_commit" ]; then
  from_commit=$(secs "$t_commit" "$t_end")
  echo "Commit -> $( [ "$result" = aborted ] && echo 'về bản cũ' || echo 'lên 100%'): $from_commit s"
fi
if [ "$result" = aborted ]; then
  canary_abort=$(secs "$t_canary" "$t_abort")
  echo "Canary bắt đầu -> hủy: $canary_abort s"
  [ -n "$t_commit" ] && commit_abort=$(secs "$t_commit" "$t_abort") && echo "Commit -> hủy: $commit_abort s"
else
  echo "Canary bắt đầu -> 100%: $(secs "$t_canary" "$t_done") s"
fi

csv_append "$RESULTS_DIR/canary.csv" \
  "ngay,nhan,ket_qua,commit_gitops,gio_commit,canary_bat_dau,huy_luc,ket_thuc,commit_den_ket_thuc_s,canary_den_huy_s,commit_den_huy_s,canary_den_ket_thuc_s,analysisrun" \
  "$(fmt_ms "$t_end")" "$LABEL" "$result" "${commit_msg%% *}" "$( [ -n "$t_commit" ] && fmt_ms "$t_commit")" \
  "$(fmt_ms "$t_canary")" "$( [ -n "$t_abort" ] && fmt_ms "$t_abort")" "$(fmt_ms "$t_end")" \
  "$from_commit" "$canary_abort" "$commit_abort" "$(secs "$t_canary" "$t_end")" "${analysis// /:}"
echo "Đã ghi $RESULTS_DIR/canary.csv"
