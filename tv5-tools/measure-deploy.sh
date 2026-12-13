#!/usr/bin/env bash
# Đo thời gian từ một mốc (commit) đến khi /version trả đúng SHA mong muốn.
#
#   bash tv5-tools/measure-deploy.sh <URL gốc> <SHA> [mốc]
#
# Mốc bắt đầu:
#   web     (mặc định) lúc commit SHA vào main của product-web (với PR là lúc merge).
#           Dùng cho chỉ số "Commit -> chạy trên staging". Có tách 2 phần: CI (đến khi bot commit
#           "staging: product-web <sha7>" vào product-gitops) và Argo CD (từ đó đến khi app trả SHA mới).
#   gitops  lúc của commit cuối trên main của product-gitops có đổi overlay tương ứng (URL cổng 30090 là
#           overlays/production, còn lại overlays/staging; đổi bằng GITOPS_PATH). Dùng cho "Thời gian rollback":
#           merge PR git revert xong thì chạy ngay, SHA là bản cũ muốn quay về.
#   now     bấm giờ từ lúc chạy script.
#   "2026-12-15 10:00:00"  một thời điểm cụ thể.
#
# Ví dụ:
#   bash tv5-tools/measure-deploy.sh http://100.x.y.z:30080 $(git -C ../product-web rev-parse origin/main)
#   LABEL=rollback bash tv5-tools/measure-deploy.sh http://100.x.y.z:30090 <SHA bản cũ> gitops
#
# Kết quả thêm vào results/deploy.csv. Biến môi trường: WEB_REPO (mặc định ../product-web), TIMEOUT (giây, mặc định 900), LABEL.
# Mốc commit lấy từ giờ của GitHub, mốc kết thúc lấy từ giờ máy này: máy cần đồng bộ giờ (timedatectl: NTP active).
set -euo pipefail
source "$(dirname "$0")/lib.sh"
need curl git awk

URL="${1:?Cần URL gốc, ví dụ http://<IP worker>:30080}"; URL="${URL%/}"
SHA="${2:?Cần SHA mong muốn}"
FROM="${3:-web}"
TIMEOUT="${TIMEOUT:-900}"
LABEL="${LABEL:-$FROM}"
sha7="${SHA:0:7}"

case "$FROM" in
  web)
    [ -d "$WEB_REPO/.git" ] || die "không thấy repo product-web ở $WEB_REPO (đặt WEB_REPO=...)"
    t_start=$(git_commit_ms "$WEB_REPO" "$SHA") || die "không tìm thấy commit $SHA trong $WEB_REPO"
    SHA=$(git -C "$WEB_REPO" rev-parse "$SHA") ;;
  gitops)
    # Cổng 30090 là production, còn lại là staging
    case "$URL" in *:30090*) dir=overlays/production ;; *) dir=overlays/staging ;; esac
    dir="${GITOPS_PATH:-$dir}"
    change=$(gitops_last_change "$dir") || die "không đọc được lịch sử $dir trên origin/main của $GITOPS_REPO"
    t_start=${change%% *}
    echo "Mốc: commit cuối đổi $dir: ${change#* }" ;;
  now) t_start=$(now_ms) ;;
  *)
    ts=$(date -d "$FROM" +%s 2>/dev/null) || die "không hiểu mốc '$FROM' (ví dụ: \"2026-12-15 10:00:00\")"
    t_start=$(( ts * 1000 )) ;;
esac
echo "Bắt đầu tính từ $(fmt_ms "$t_start"), chờ $URL/version trả ${sha7}..."

current() { curl -s --max-time 2 "$URL/version" 2>/dev/null | json_sha || true; }
matches() { [ -n "$1" ] && { [[ "$1" == "$SHA"* ]] || [[ "$SHA" == "$1"* ]]; }; }

now=$(now_ms)
if matches "$(current)" && [ $(( now - t_start )) -gt 5000 ]; then
  die "app đã trả ${sha7} ngay lúc bắt đầu, không đo được. Chạy script trước khi Argo CD deploy xong."
fi

deadline=$(( $(now_ms) + TIMEOUT * 1000 ))
last=""
while :; do
  sha=$(current)
  t=$(now_ms)
  if [ "$sha" != "$last" ]; then echo "$(fmt_ms "$t") đang chạy: ${sha:0:7}"; last="$sha"; fi
  if matches "$sha"; then t_end=$t; break; fi
  [ "$t" -lt "$deadline" ] || die "quá ${TIMEOUT}s mà chưa thấy ${sha7}"
  sleep 1
done

total=$(secs "$t_start" "$t_end")
ci="" cd=""
if [ "$FROM" = web ]; then
  # Commit của bot CI trên product-gitops, sau khi CI build + push image xong
  git -C "$GITOPS_REPO" fetch -q origin 2>/dev/null || true
  t_bot=$(git -C "$GITOPS_REPO" log origin/main -1 --format=%ct --grep="staging: product-web $sha7" 2>/dev/null || true)
  if [ -n "$t_bot" ]; then
    t_bot=$(( t_bot * 1000 ))
    ci=$(secs "$t_start" "$t_bot"); cd=$(secs "$t_bot" "$t_end")
  fi
fi

echo
echo "===== ${sha7} chạy trên $URL sau $total giây ====="
[ -n "$ci" ] && echo "  CI đến commit GitOps: $ci s | Argo CD đến app trả SHA mới: $cd s"
csv_append "$RESULTS_DIR/deploy.csv" \
  "ngay,nhan,url,sha,moc_bat_dau,bat_dau,ket_thuc,tong_s,ci_s,argocd_s" \
  "$(fmt_ms "$t_end")" "$LABEL" "$URL" "$sha7" "$FROM" "$(fmt_ms "$t_start")" "$(fmt_ms "$t_end")" "$total" "$ci" "$cd"
echo "Đã ghi $RESULTS_DIR/deploy.csv"
