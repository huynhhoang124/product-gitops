#!/usr/bin/env bash
# Chạy trên VM k3s-prod sau 08-install-k3s-prod.sh. Tạo file kubeconfig ~/prod-kubeconfig.yaml
# (server = IP Tailscale của k3s-prod) để TV4 đăng ký cụm này vào Argo CD.
# File này là QUYỀN QUẢN TRỊ cụm production: gửi riêng cho TV4, không đưa lên nhóm chat hoặc Git, gửi xong thì xóa.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
ip="$(node_ip prod)"
[ -n "$ip" ] || die "chưa có IP Tailscale (chạy 01b-tailscale-up.sh prod trước)"
out="$HOME/prod-kubeconfig.yaml"
sed "s#https://127.0.0.1:6443#https://$ip:6443#" /etc/rancher/k3s/k3s.yaml > "$out"
chmod 600 "$out"
echo "Đã tạo $out (API: https://$ip:6443)"
echo "Gửi riêng cho TV4. Ví dụ lấy về Windows:  scp devops@<địa chỉ VM>:prod-kubeconfig.yaml ."
echo "Sau khi TV4 xác nhận đã đăng ký: rm $out"
