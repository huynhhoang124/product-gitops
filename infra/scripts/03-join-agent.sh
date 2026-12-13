#!/usr/bin/env bash
# Cài K3s agent trên worker và join vào server. Chạy sau 01-prepare-node.sh (và 01b, 01c nếu dùng Tailscale)
# và sau khi server Ready.
#   sudo bash scripts/03-join-agent.sh <worker1|worker2|prod>
#   (prod: máy đã đặt tên k3s-prod vào cụm chính như một worker, thay cho worker1)
# Token được hỏi khi chạy (không hiện trên màn hình, không vào lịch sử lệnh).
# Hoặc đặt sẵn: sudo K3S_TOKEN='...' bash scripts/03-join-agent.sh worker1
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
need_root

role="${1:-}"
case "$role" in worker1|worker2|prod) ;; *) die "Dùng: sudo bash $0 <worker1|worker2|prod>" ;; esac
name="$(node_name "$role")"

[ "$(hostname)" = "$name" ] || die "hostname phải là $name (chạy 01-prepare-node.sh $role trước)"
ip="$(node_ip "$role")"
[ -n "$ip" ] || die "chưa có IP cho $name (chế độ $NETWORK_MODE). Tailscale: chạy 01b-tailscale-up.sh $role"
ip -4 addr show | grep -q "inet $ip/" || die "VM chưa có IP $ip trên card mạng"
sip="$(node_ip server)"
[ -n "$sip" ] || die "không tìm thấy node $SERVER_NAME trong mạng (server đã bật và vào Tailscale chưa? kiểm tra: tailscale status)"
timeout 5 bash -c "</dev/tcp/$sip/6443" 2>/dev/null \
  || die "không tới được $sip:6443. Kiểm tra: tailscale ping $SERVER_NAME (hoặc ping), server đã cài K3s chưa, firewall"
echo ">> Chế độ mạng: $NETWORK_MODE, IP node = $ip, server = $sip, flannel-iface = $FLANNEL_IFACE"

if [ -z "${K3S_TOKEN:-}" ]; then
  read -rsp "Dán node-token của server (không hiện khi gõ): " K3S_TOKEN
  echo
fi
[ -n "$K3S_TOKEN" ] || die "token rỗng"

echo ">> Cài K3s $K3S_VERSION (agent) -> https://$sip:6443"
curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="$K3S_VERSION" \
  K3S_URL="https://$sip:6443" K3S_TOKEN="$K3S_TOKEN" sh -s - agent \
  --node-ip "$ip" \
  --flannel-iface "$FLANNEL_IFACE"

echo
echo "Xong. Trên server kiểm tra: kubectl get nodes -o wide"
echo "Nhớ chạy 04-label-nodes.sh trên server sau khi cả 2 worker đã Ready."
