#!/usr/bin/env bash
# Ghim Kyverno admission controller lên k3s-server (cùng máy với API server).
# Lý do: webhook chữ ký có failurePolicy=Fail; khi Pod Kyverno nằm ở worker khác, mỗi lần tạo Pod API server
# phải gọi webhook qua Flannel trên Tailscale. Đường đó chập chờn thì Pod KHÔNG tạo được (502/timeout),
# kể cả lúc drain cần tạo lại Pod. Chạy lại sau mỗi lần cài/nâng cấp Kyverno (install-platform.sh).
set -euo pipefail
kubectl -n kyverno patch deploy kyverno-admission-controller --type merge -p '{
  "spec":{"template":{"spec":{
    "nodeSelector":{"kubernetes.io/hostname":"k3s-server"},
    "tolerations":[{"key":"node-role.kubernetes.io/control-plane","operator":"Exists","effect":"NoSchedule"}]
  }}}}'
kubectl -n kyverno rollout status deploy/kyverno-admission-controller --timeout=180s
