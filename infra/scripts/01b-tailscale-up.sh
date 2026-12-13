#!/usr/bin/env bash
# (NETWORK_MODE=tailscale) Cài Tailscale trong VM và cho VM vào mạng của nhóm với đúng tên node.
#   sudo bash scripts/01b-tailscale-up.sh <server|worker1|worker2>
#
# Khóa tham gia (auth key): tạo ở https://login.tailscale.com/admin/settings/keys
#   - Pre-approved bật; tạo 1 khóa Reusable hết hạn sau 1 ngày để dùng cho cả 3 VM, rồi thu hồi khóa.
#   - Khóa là bí mật: không commit, không dán vào chat nhóm. Script hỏi khi chạy (không hiện khi gõ).
#   - Để trống = đăng nhập bằng trình duyệt (script in ra một đường dẫn).
#   Hoặc đặt sẵn: sudo TS_AUTHKEY='tskey-auth-...' bash scripts/01b-tailscale-up.sh worker1
#
# Trạm chuyển tiếp (Peer Relay) trên VPS đã dựng cho nhóm theo hướng dẫn của dự án phân tán được dùng
# tự động nếu quyền `tailscale.com/cap/relay` còn trong chính sách của tailnet và trạm còn hạn.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
need_root
[ "$NETWORK_MODE" = tailscale ] || die "cluster.env đang để NETWORK_MODE=$NETWORK_MODE, script này chỉ dùng cho tailscale"

role="${1:-}"
[ -n "$role" ] || die "Dùng: sudo bash $0 <server|worker1|worker2>"
name="$(node_name "$role")"
[ "$(hostname)" = "$name" ] || die "hostname phải là $name (chạy 01-prepare-node.sh $role trước)"

if ! command -v tailscale >/dev/null; then
  echo ">> Cài Tailscale"
  curl -fsSL https://tailscale.com/install.sh | sh
fi

# Peer Relay cần Tailscale >= 1.86 ở các máy tham gia
ver="$(tailscale version | head -1)"
lowest="$(printf '%s\n1.86.0\n' "$ver" | sort -V | head -1)"
[ "$lowest" = "1.86.0" ] || die "Tailscale $ver cũ hơn 1.86: chạy lại 'curl -fsSL https://tailscale.com/install.sh | sh' để cập nhật"
echo ">> Tailscale $ver"

key="${TS_AUTHKEY:-}"
if [ -z "$key" ]; then
  read -rsp "Dán khóa tham gia tskey-auth-... (để trống = đăng nhập bằng trình duyệt): " key
  echo
fi

echo ">> Vào mạng Tailscale với tên thiết bị $name"
if [ -n "$key" ]; then
  tailscale up --authkey="$key" --hostname="$name"
else
  tailscale up --hostname="$name"
fi
unset key

echo ">> Chờ IP Tailscale"
ip=""
for _ in $(seq 1 30); do
  ip="$(tailscale ip -4 2>/dev/null | head -1 || true)"
  [ -n "$ip" ] && break
  sleep 2
done
[ -n "$ip" ] || die "chưa có IP Tailscale. Xem: tailscale status"

# Nếu tailnet đã có thiết bị cũ trùng tên, Tailscale tự thêm hậu tố -1 và tên node sẽ lệch
self_dns="$(tailscale status --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["Self"]["DNSName"])')"
case "$self_dns" in
  "$name".*) ;;
  *) die "tên thiết bị trên Tailscale là '$self_dns' chứ không phải '$name'. Xóa thiết bị cũ trùng tên trong https://login.tailscale.com/admin/machines rồi chạy lại" ;;
esac

echo
tailscale status | head -20
echo
echo "Xong: $name = $ip (tên đầy đủ: $self_dns)"
echo "Khi cả 3 VM đã vào mạng: bash scripts/01c-check-tailnet.sh"
