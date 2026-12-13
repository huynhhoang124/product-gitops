#!/usr/bin/env bash
# Chuẩn bị 1 VM Ubuntu Server 24.04 trước khi cài K3s:
#   đặt hostname, tắt swap, cài gói cần thiết, mở cổng nếu ufw đang bật.
#   Riêng NETWORK_MODE=lan: ghi /etc/hosts cho cả cụm và cấu hình IP tĩnh (chỉ áp dụng khi có --apply-network).
#
#   sudo bash scripts/01-prepare-node.sh <server|worker1|worker2> [--apply-network]
#
# Chế độ tailscale: không đặt IP tĩnh, bước tiếp theo là 01b-tailscale-up.sh.
# Áp dụng IP tĩnh (chế độ lan) sẽ đổi địa chỉ của VM: nếu đang SSH vào IP cũ thì mất kết nối.
# Hãy chạy --apply-network từ cửa sổ console của VirtualBox, rồi SSH lại bằng IP mới.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
need_root

role="${1:-}"
[ -n "$role" ] || die "thiếu vai trò. Dùng: sudo bash $0 <server|worker1|worker2> [--apply-network]"
apply_net=0
[ "${2:-}" = "--apply-network" ] && apply_net=1
name="$(node_name "$role")"

echo ">> Hostname = $name (NETWORK_MODE=$NETWORK_MODE)"
hostnamectl set-hostname "$name"
# Tránh cảnh báo "unable to resolve host" của sudo khi hostname vừa đổi
grep -q "[[:space:]]$name\$" /etc/hosts || echo "127.0.1.1 $name" >> /etc/hosts

echo ">> Tắt swap (kubelet cần swap tắt)"
swapoff -a
sed -i '/\sswap\s/ s/^#*/#/' /etc/fstab

echo ">> Cài gói cần thiết"
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y curl ca-certificates openssh-server
systemctl enable --now ssh

if ufw status 2>/dev/null | grep -q "Status: active"; then
  echo ">> ufw đang bật: mở cổng cần thiết"
  ufw allow 22/tcp
  if [ "$NETWORK_MODE" = tailscale ]; then
    ufw allow in on tailscale0
  else
    net="${GATEWAY%.*}.0/$NETMASK_CIDR"
    for p in 6443/tcp 10250/tcp 8472/udp 30080/tcp 30090/tcp 8080/tcp; do
      ufw allow from "$net" to any port "${p%/*}" proto "${p#*/}"
    done
  fi
  echo "   Nếu Pod không thông nhau, tài liệu K3s khuyến nghị tắt ufw: sudo ufw disable"
else
  echo ">> ufw không bật, bỏ qua"
fi

if [ "$NETWORK_MODE" = lan ]; then
  ip="$(node_ip "$role")"

  echo ">> /etc/hosts cho cả cụm"
  sed -i '/# k3s-lab-begin/,/# k3s-lab-end/d' /etc/hosts
  cat >> /etc/hosts <<EOF
# k3s-lab-begin
$SERVER_IP $SERVER_NAME
$WORKER1_IP $WORKER1_NAME
$WORKER2_IP $WORKER2_NAME
# k3s-lab-end
EOF

  echo ">> Viết cấu hình IP tĩnh $ip/$NETMASK_CIDR trên $NET_IFACE (gateway $GATEWAY)"
  dns_yaml="$(echo "$DNS" | sed 's/ /, /g')"
  mkdir -p /etc/cloud/cloud.cfg.d
  echo 'network: {config: disabled}' > /etc/cloud/cloud.cfg.d/99-disable-network-config.cfg
  for f in /etc/netplan/*.yaml; do
    [ -e "$f" ] || continue
    [ "$f" = /etc/netplan/60-k3s-static.yaml ] && continue
    mv "$f" "$f.bak"
  done
  cat > /etc/netplan/60-k3s-static.yaml <<EOF
network:
  version: 2
  ethernets:
    $NET_IFACE:
      dhcp4: false
      addresses: [$ip/$NETMASK_CIDR]
      routes:
        - to: default
          via: $GATEWAY
      nameservers:
        addresses: [$dns_yaml]
EOF
  chmod 600 /etc/netplan/60-k3s-static.yaml

  if [ "$apply_net" -eq 1 ]; then
    echo ">> Áp dụng mạng (kết nối SSH hiện tại sẽ đứt nếu IP đổi)"
    netplan apply
  else
    echo "   Chưa áp dụng. Chạy: sudo netplan apply (từ console VirtualBox), hoặc chạy lại với --apply-network"
  fi
  echo
  echo "Xong. Kiểm tra: hostname; ip -br addr; ping -c2 $GATEWAY; ping -c2 deb.debian.org"
else
  echo
  echo "Xong. VM giữ mạng hiện tại (chỉ cần ra Internet). Kiểm tra: ping -c2 1.1.1.1"
  echo "Bước tiếp theo: sudo bash scripts/01b-tailscale-up.sh $role"
fi
