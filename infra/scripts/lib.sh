#!/usr/bin/env bash
# Hàm dùng chung. Không chạy trực tiếp, các script khác `source` file này.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../cluster.env
. "$HERE/../cluster.env"

die() { echo "LỖI: $*" >&2; exit 1; }
need_root() { [ "$(id -u)" -eq 0 ] || die "Chạy bằng sudo"; }

# Node giữ Postgres (PVC local-path). worker-01 đã bỏ; mặc định là k3s-prod (node thứ 3). Đổi bằng DB_NODE=...
DB_NODE="${DB_NODE:-$PROD_NAME}"

case "$NETWORK_MODE" in
  tailscale) FLANNEL_IFACE=tailscale0 ;;
  lan)       FLANNEL_IFACE="$NET_IFACE" ;;
  *)         die "NETWORK_MODE trong cluster.env phải là tailscale hoặc lan (đang là '$NETWORK_MODE')" ;;
esac

# server | worker1 | worker2  ->  tên node
node_name() {
  case "$1" in
    server) echo "$SERVER_NAME" ;;
    worker1) echo "$WORKER1_NAME" ;;
    worker2) echo "$WORKER2_NAME" ;;
    prod) echo "$PROD_NAME" ;;
    *) die "vai trò phải là server, worker1, worker2 hoặc prod (nhận: '$1')" ;;
  esac
}

# server | worker1 | worker2  ->  IP mà K3s dùng cho node đó
#   lan       : IP tĩnh trong cluster.env
#   tailscale : IP 100.x lấy từ Tailscale (của máy này, hoặc của máy kia theo tên thiết bị)
node_ip() {
  local name
  name="$(node_name "$1")"
  if [ "$NETWORK_MODE" = lan ]; then
    case "$1" in
      server) echo "$SERVER_IP" ;;
      worker1) echo "$WORKER1_IP" ;;
      worker2) echo "$WORKER2_IP" ;;
      prod) echo "${PROD_IP:-}" ;;
    esac
    return
  fi
  command -v tailscale >/dev/null || die "chưa cài Tailscale (chạy 01b-tailscale-up.sh trước)"
  if [ "$(hostname)" = "$name" ]; then
    tailscale ip -4 2>/dev/null | head -1
  else
    tailscale ip -4 "$name" 2>/dev/null | head -1
  fi
}

# kubectl trên server: K3s cài sẵn, kubeconfig nằm ở /etc/rancher/k3s/k3s.yaml
export KUBECONFIG="${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}"
