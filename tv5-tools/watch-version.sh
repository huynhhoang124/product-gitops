#!/usr/bin/env bash
# Gọi /version liên tục, đếm request lỗi trong lúc rolling update hoặc canary.
#
#   bash tv5-tools/watch-version.sh <URL gốc> [số giây]
#   bash tv5-tools/watch-version.sh http://100.x.y.z:30080          # chạy tới khi Ctrl+C
#   bash tv5-tools/watch-version.sh http://100.x.y.z:30090 300      # production, 5 phút
#
# Mỗi request ghi 1 dòng vào results/watch-<giờ>.csv; khi dừng in tóm tắt và thêm 1 dòng vào results/watch-summary.csv.
# Lỗi = mã khác 200, hoặc không kết nối được / quá 2 giây (mã 000).
# Biến môi trường: INTERVAL (giây giữa 2 request, mặc định 0.2), LABEL (ghi chú, ví dụ "rolling-staging lần 1").
set -euo pipefail
source "$(dirname "$0")/lib.sh"
need curl awk

URL="${1:?Cần URL gốc, ví dụ http://<IP worker>:30080}"
URL="${URL%/}"
DURATION="${2:-0}"
INTERVAL="${INTERVAL:-0.2}"
LABEL="${LABEL:-}"
OUT="$RESULTS_DIR/watch-$(date +%Y%m%d-%H%M%S).csv"
echo "thoi_diem_ms,gio,ma_http,thoi_gian_s,sha" > "$OUT"

total=0 errors=0 first_err="" last_err="" last_sha="" first_sha=""
declare -A first_seen last_seen
start=$(now_ms)

summary() {
  trap - INT TERM
  local end pct mix="" order=() s
  end=$(now_ms)
  pct=$(awk -v e="$errors" -v t="$total" 'BEGIN { printf "%.2f", t ? 100 * e / t : 0 }')
  echo
  echo "===== Tóm tắt ($(secs "$start" "$end") giây) ====="
  echo "Request: $total, lỗi: $errors ($pct%)"
  [ -n "$first_err" ] && echo "Lỗi đầu: $(fmt_ms "$first_err"), lỗi cuối: $(fmt_ms "$last_err")"
  for s in "${!first_seen[@]}"; do order+=("${first_seen[$s]} $s"); done
  if [ "${#order[@]}" -gt 0 ]; then
    echo "Các phiên bản đã thấy:"
    printf '%s\n' "${order[@]}" | sort -n | while read -r t s; do
      echo "  ${s:0:12}  từ $(fmt_ms "$t") đến $(fmt_ms "${last_seen[$s]}")"
    done
  fi
  # Khoảng trộn: từ lúc thấy bản mới lần đầu tới lúc thấy bản cũ lần cuối (cả 2 bản cùng phục vụ)
  if [ -n "$first_sha" ] && [ -n "$last_sha" ] && [ "$first_sha" != "$last_sha" ]; then
    mix=$(secs "${first_seen[$last_sha]}" "${last_seen[$first_sha]}")
    echo "Đổi ${first_sha:0:7} -> ${last_sha:0:7}; 2 bản cùng phục vụ trong $mix giây"
  fi
  echo "Chi tiết: $OUT"
  csv_append "$RESULTS_DIR/watch-summary.csv" \
    "ngay,nhan,url,so_giay,request,loi,ti_le_loi_pct,sha_dau,sha_cuoi,khoang_tron_s,file" \
    "$(fmt_ms "$start")" "$LABEL" "$URL" "$(secs "$start" "$end")" "$total" "$errors" "$pct" \
    "${first_sha:0:7}" "${last_sha:0:7}" "$mix" "$(basename "$OUT")"
  exit 0
}
trap summary INT TERM

echo "Gọi $URL/version mỗi ${INTERVAL}s. Ctrl+C để dừng."
while :; do
  t=$(now_ms)
  if [ "$DURATION" != 0 ] && [ $(( t - start )) -ge $(( DURATION * 1000 )) ]; then summary; fi
  resp=$(curl -s --max-time 2 -w $'\n%{http_code} %{time_total}' "$URL/version" 2>/dev/null || true)
  meta="${resp##*$'\n'}"
  code="${meta%% *}"; took="${meta#* }"
  sha=""
  if [ "$code" = 200 ] && [[ "${resp%$'\n'*}" =~ \"sha\"\ *:\ *\"([^\"]*)\" ]]; then sha="${BASH_REMATCH[1]}"; fi
  total=$(( total + 1 ))
  if [ "$code" != 200 ]; then
    errors=$(( errors + 1 )); last_err=$t; [ -n "$first_err" ] || first_err=$t
    echo "$(fmt_ms "$t") LỖI mã $code"
  fi
  if [ -n "$sha" ]; then
    [ -n "${first_seen[$sha]:-}" ] || first_seen[$sha]=$t
    last_seen[$sha]=$t
    [ -n "$first_sha" ] || first_sha=$sha
    if [ "$sha" != "$last_sha" ]; then
      echo "$(fmt_ms "$t") phiên bản ${last_sha:0:7}${last_sha:+ -> }${sha:0:7}"
      last_sha=$sha
    fi
  fi
  echo "$t,$(fmt_ms "$t"),$code,$took,$sha" >> "$OUT"
  sleep "$INTERVAL"
done
