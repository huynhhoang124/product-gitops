#!/usr/bin/env bash
# Tạo namespace monitoring và 2 Secret cho phần giám sát (bước bootstrap, không nằm trong Git):
#   grafana-admin         tài khoản admin Grafana
#   alertmanager-discord  webhook Discord để Alertmanager gửi cảnh báo
# Chạy 1 lần trên k3s-server, TRƯỚC khi apply argocd/app-monitoring.yaml.
# Tùy chọn:
#   export GRAFANA_ADMIN_PASSWORD=...   (mặc định: sinh ngẫu nhiên, in ra cuối script)
#   export DISCORD_WEBHOOK_URL=https://discord.com/api/webhooks/...   (nên dùng kênh riêng cho cảnh báo)
set -euo pipefail

NS=monitoring
kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -

# Grafana: không ghi đè nếu đã có, để mật khẩu nhóm đang dùng không bị đổi
if kubectl -n "$NS" get secret grafana-admin >/dev/null 2>&1; then
  echo "grafana-admin đã có, giữ nguyên (xem mật khẩu bằng lệnh ở cuối)"
else
  password="${GRAFANA_ADMIN_PASSWORD:-$(openssl rand -hex 12)}"
  kubectl -n "$NS" create secret generic grafana-admin \
    --from-literal=admin-user=admin \
    --from-literal=admin-password="$password"
  echo "Đã tạo grafana-admin"
fi

# Discord: chạy lại script với DISCORD_WEBHOOK_URL mới là cập nhật được
if [ -n "${DISCORD_WEBHOOK_URL:-}" ]; then
  webhook="$DISCORD_WEBHOOK_URL"
elif kubectl -n "$NS" get secret alertmanager-discord >/dev/null 2>&1; then
  webhook=""
  echo "alertmanager-discord đã có, giữ nguyên"
else
  # Alertmanager cần file webhook để khởi động; địa chỉ giả chỉ làm việc gửi Discord thất bại
  webhook="http://127.0.0.1:9/discord-chua-cau-hinh"
  echo "CHÚ Ý: chưa đặt DISCORD_WEBHOOK_URL, cảnh báo chỉ xem được trên Grafana/Prometheus"
fi
if [ -n "$webhook" ]; then
  kubectl -n "$NS" create secret generic alertmanager-discord \
    --from-literal=discord-webhook-url="$webhook" \
    --dry-run=client -o yaml | kubectl apply -f -
  # Alertmanager đọc file lúc gửi, nhưng khởi động lại để chắc chắn dùng webhook mới
  kubectl -n "$NS" rollout restart deploy/alertmanager >/dev/null 2>&1 || true
  echo "Đã đặt alertmanager-discord"
fi

cat <<'EOF'

Xong. Tiếp theo (cần Argo CD đã cài):
  kubectl apply -f argocd/app-monitoring.yaml
  kubectl -n monitoring get pods -w
Mật khẩu Grafana (user admin):
  kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo
Mở Grafana: http://<IP node bất kỳ>:30300
EOF
