#!/usr/bin/env bash
# (NETWORK_MODE=tailscale) Kiểm tra đường đi giữa các node trước khi cài K3s.
#   bash scripts/01c-check-tailnet.sh        (chạy trên bất kỳ VM nào, các VM kia phải đang bật)
#
# Đạt khi đường tới mỗi node là nối thẳng hoặc `via peer-relay(...)` và độ trễ thấp.
# Nếu là `via DERP(...)`: gói tin đang đi vòng qua trạm công cộng ở nước ngoài (chậm hàng trăm ms),
# xem mục "Mạng chậm" trong README để sửa bằng trạm chuyển tiếp VPS.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
[ "$NETWORK_MODE" = tailscale ] || die "cluster.env đang để NETWORK_MODE=$NETWORK_MODE"
command -v tailscale >/dev/null || die "chưa cài Tailscale"

me="$(hostname)"
fail=0
echo "Thiết bị trong tailnet:"
tailscale status | awk '{print "  " $0}'
echo
tailscale status 2>/dev/null | grep -qi 'relay' \
  && echo "Có thiết bị tên chứa 'relay' (trạm chuyển tiếp VPS) trong tailnet." \
  || echo "CHÚ Ý: không thấy thiết bị 'relay' nào. Trạm VPS chưa dựng, hết hạn hoặc đang tắt: nếu ping đi vòng DERP thì cần dựng lại."
echo

for n in "$SERVER_NAME" "$WORKER1_NAME" "$WORKER2_NAME"; do
  [ "$n" = "$me" ] && continue
  echo "== tailscale ping $n"
  out="$(tailscale ping -c 10 --timeout 5s "$n" 2>&1)"
  echo "$out" | tail -4 | awk '{print "   " $0}'
  last="$(echo "$out" | grep '^pong' | tail -1)"
  if [ -z "$last" ]; then
    echo "   [LỖI] không ping được $n (máy đó đã bật và vào Tailscale chưa?)"; fail=1; continue
  fi
  ms="$(echo "$last" | sed -n 's/.* in \([0-9.]*\)ms.*/\1/p')"
  if echo "$last" | grep -q 'DERP'; then
    echo "   [CHẬM] đang đi vòng qua DERP công cộng (${ms:-?} ms). K3s vẫn chạy nhưng chậm, xem README mục Mạng chậm."; fail=1
  elif [ -n "$ms" ] && [ "${ms%.*}" -gt 200 ]; then
    echo "   [CHÚ Ý] nối được nhưng ${ms} ms, cao."; fail=1
  else
    echo "   [OK] ${ms:-?} ms"
  fi
done

echo
[ "$fail" -eq 0 ] && echo "KẾT QUẢ: mạng giữa các node đạt." || echo "KẾT QUẢ: còn vấn đề, xem các dòng [LỖI]/[CHẬM]/[CHÚ Ý]."
exit "$fail"
