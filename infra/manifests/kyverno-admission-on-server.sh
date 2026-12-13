#!/usr/bin/env bash
# Ghim Kyverno admission controller lên k3s-server (cùng máy với API server) và chỉnh DNS cho nó.
#
# 1. Ghim lên server: webhook chữ ký có failurePolicy=Fail. Khi Pod Kyverno nằm ở worker khác, mỗi lần
#    tạo Pod API server phải gọi webhook qua Flannel trên Tailscale. Đường đó chập chờn thì Pod KHÔNG tạo
#    được (502/timeout), kể cả lúc drain cần tạo lại Pod.
# 2. dnsConfig (thêm ngày 13/12/2026): sau khi khởi động lại k3s-server, Kyverno kiểm chữ ký báo
#    "lookup index.docker.io / auth.docker.io: i/o timeout", nên image ĐÃ KÝ cũng bị chặn. Pod busybox
#    trên cùng node lại tra DNS bình thường. Nguyên nhân là resolver của Go:
#    - với ndots:5, mỗi tên ngoài bị thử ghép 6 search domain;
#    - A và AAAA gửi song song trên cùng một cổng UDP (lỗi race conntrack quen thuộc của Kubernetes);
#    - CoreDNS chỉ có 1 bản, chạy trên k3s-prod qua Tailscale.
#    Cách sửa: ndots:2 (tên như index.docker.io tra thẳng), single-request-reopen (A, AAAA lần lượt).
#    Kyverno gọi API server bằng IP (biến KUBERNETES_SERVICE_HOST), không tra tên nội bộ, nên ndots:2 an toàn.
#
# Chạy lại sau mỗi lần cài hoặc nâng cấp Kyverno (install-platform.sh).
set -euo pipefail
kubectl -n kyverno patch deploy kyverno-admission-controller --type merge -p '{
  "spec":{"template":{"spec":{
    "nodeSelector":{"kubernetes.io/hostname":"k3s-server"},
    "tolerations":[{"key":"node-role.kubernetes.io/control-plane","operator":"Exists","effect":"NoSchedule"}],
    "dnsConfig":{"options":[
      {"name":"ndots","value":"2"},
      {"name":"single-request-reopen"},
      {"name":"timeout","value":"2"},
      {"name":"attempts","value":"3"}
    ]}
  }}}}'
kubectl -n kyverno rollout status deploy/kyverno-admission-controller --timeout=180s
