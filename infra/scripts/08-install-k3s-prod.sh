#!/usr/bin/env bash
# Cài K3s cluster PRODUCTION riêng (1 node k3s-prod, VM trên M4). Chạy sau 01-prepare-node.sh (và 01b, 01c nếu dùng Tailscale).
#   sudo bash scripts/02-install-k3s-server.sh
#
# Lựa chọn có chủ đích cho VM 4 GB:
#   --disable traefik --disable servicelb : app dùng NodePort nên không cần ingress / LoadBalancer, đỡ tốn RAM
#   --node-ip / --flannel-iface           : ép K3s dùng đúng card mạng (IP LAN hoặc IP Tailscale), tránh chọn nhầm card khác
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
need_root

[ "$(hostname)" = "$PROD_NAME" ] || die "hostname phải là $PROD_NAME (chạy 01-prepare-node.sh prod trước)"
sip="$(node_ip prod)"
[ -n "$sip" ] || die "chưa có IP cho node server (chế độ $NETWORK_MODE). Tailscale: chạy 01b-tailscale-up.sh prod"
ip -4 addr show | grep -q "inet $sip/" || die "VM chưa có IP $sip trên card mạng"
curl -sfI --max-time 15 https://get.k3s.io >/dev/null || die "không ra Internet được (cần outbound 443 để tải K3s)"
echo ">> Chế độ mạng: $NETWORK_MODE, IP node = $sip, flannel-iface = $FLANNEL_IFACE"

echo ">> Cài K3s $K3S_VERSION (prod, 1 node)"
curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="$K3S_VERSION" K3S_KUBECONFIG_MODE=644 sh -s - server \
  --node-name "$PROD_NAME" \
  --node-ip "$sip" \
  --advertise-address "$sip" \
  --tls-san "$sip" \
  --tls-san "$PROD_NAME" \
  --flannel-iface "$FLANNEL_IFACE" \
  --disable traefik \
  --disable servicelb

echo ">> Chờ node Ready (tối đa 3 phút)"
for _ in $(seq 1 90); do
  if k3s kubectl get node "$PROD_NAME" 2>/dev/null | grep -qw Ready; then ready=1; break; fi
  sleep 2
done
[ "${ready:-0}" = 1 ] || die "node chưa Ready. Xem: sudo journalctl -u k3s -n 50"

echo ">> Gắn nhãn (1 node giữ cả web và Postgres)"
k3s kubectl label node "$PROD_NAME" product/app=true product/db=true --overwrite

# Để `kubectl` chạy không cần sudo/KUBECONFIG cho user đang dùng
user="${SUDO_USER:-root}"
home="$(getent passwd "$user" | cut -d: -f6)"
grep -q 'KUBECONFIG=/etc/rancher/k3s/k3s.yaml' "$home/.bashrc" 2>/dev/null \
  || echo 'export KUBECONFIG=/etc/rancher/k3s/k3s.yaml' >> "$home/.bashrc"

k3s kubectl get nodes -o wide
k3s --version

cat <<EOF

Xong. Ghi lại phiên bản K3s ở trên vào báo cáo và README của product-gitops.
Token để worker join KHÔNG in ở đây (là bí mật, không dán vào Git hay chat nhóm). Lấy khi cần:
  sudo cat /var/lib/rancher/k3s/server/node-token
Bước tiếp theo: trên máy quản trị chạy product-gitops/scripts/register-prod-cluster.sh, rồi install-platform.sh trên cluster này
EOF
