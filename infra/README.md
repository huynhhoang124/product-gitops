# Dựng cluster K3s (phần TV4 – Hạ tầng)

Bộ script và tài liệu để dựng cụm 3 node cho repo này (`product-gitops`): 1 server + 2 worker, đặt nhãn đúng quy ước, kiểm tra cluster, và đo thời gian drain node cho demo.

> **Trạng thái (13/12/2026):** cụm 3 node (`k3s-server`, `k3s-worker-02`, `k3s-prod`) chạy thật; Argo CD + app staging/production Synced/Healthy; drain đã đo bằng app thật + PDB (mục 7). `08-install-k3s-prod.sh` đã chạy được trên máy `k3s-prod` trước khi máy này chuyển sang làm node thứ 3. `00-create-vm.ps1` bản mới nhất chưa chạy thử trọn vẹn; VM `k3s-server` được tạo bằng các lần chạy trước và sửa tay.

**Chế độ mạng mặc định là `tailscale`** (`NETWORK_MODE` trong [cluster.env](cluster.env)): 3 VM nối với nhau qua Tailscale cài trong VM, K3s chạy trên IP `100.x` của Tailscale. Cách này dùng được khi 3 máy ở xa nhau và không phụ thuộc Bridged qua Wi-Fi. Chế độ `lan` (3 máy chung một router, IP tĩnh) vẫn còn làm dự phòng.

## 1. Kế hoạch

| Máy | VM | vCPU | RAM | Ổ đĩa | Vai trò |
|---|---|---|---|---|---|
| M1 | `k3s-server` | 2–4 | 4 GB | 40 GB | Control plane (+ Argo CD) |
| M2 | `k3s-worker-01` | 2 | 4 GB | 30 GB | Web + **Postgres** (nhãn `product/app`, `product/db`). **Thực tế: máy này đã bỏ, thay bằng `k3s-prod`** |
| M3 | `k3s-worker-02` | 2 | 4 GB | 30 GB | Web (nhãn `product/app`) |

Tên node và nhãn lấy từ README của `product-gitops`; đừng đổi. Chế độ `tailscale` tự lấy IP `100.x` của từng VM. Chế độ `lan` dùng IP tĩnh `192.168.50.11/12/13` và gateway `192.168.50.1` trong `cluster.env` — **sửa cho khớp router thật** trước khi chạy bước 01.

Cổng cần thông trong mạng nội bộ (không mở ra Internet):

| Cổng | Dùng cho |
|---|---|
| 22/TCP | SSH |
| 6443/TCP | Agent → server |
| 8472/UDP | Flannel VXLAN giữa các node |
| 10250/TCP | kubelet |
| 30080, 30090/TCP | NodePort staging, production |
| 8080/TCP | `port-forward` giao diện Argo CD |

Cần outbound 443 ra Internet (GitHub, Docker Hub, tải K3s).

## 2. Mạng: làm trước, vì đây là rủi ro lớn nhất

### Tailscale và trạm chuyển tiếp VPS (mặc định)

- Mỗi VM cài Tailscale (`01b-tailscale-up.sh`), vào cùng một tailnet với tên thiết bị đúng bằng tên node. K3s dùng `--node-ip <IP 100.x> --flannel-iface tailscale0`. VM chỉ cần ra Internet nên dùng được NAT, không cần Bridged.
- Nhóm đã có sẵn trạm chuyển tiếp `dms-relay` (VPS ở Việt Nam, Peer Relay) từ dự án phân tán, theo `docs/16b-tram-chuyen-tiep.md` của dự án đó. Nếu trạm còn hạn và quyền `tailscale.com/cap/relay` còn trong chính sách của tailnet, các VM **tự dùng** nó, không cần cấu hình thêm. Nhật ký của dự án đó ghi: qua trạm này còn khoảng 109–142 ms, trước đó qua trạm công cộng 449–631 ms. Trạm còn hạn hay không **chưa kiểm tra được từ máy này**: chạy `01c-check-tailnet.sh` để biết.
- Phiên bản Tailscale ở mọi VM phải ≥ 1.86 (Peer Relay). `01b` tự kiểm tra.
- K3s ở đây chỉ có **1 server dùng SQLite**, không có etcd nhiều node, nên độ trễ 100–150 ms giữa các node chấp nhận được. Giá trị này khác với CSDL đồng bộ hay etcd của dự án kia.
- Độ trễ ảnh hưởng số đo: thời gian drain và rescheduling sẽ dài hơn trên LAN. Khi ghi vào báo cáo, ghi rõ điều kiện đo (qua Tailscale, có hay không trạm VPS, độ trễ do `01c` đo được).
- Nếu cùng ngồi chung một chỗ khi demo, Tailscale tự tìm đường nối thẳng trong LAN nên cấu hình không cần đổi.

### Thông số mạng thật của cụm (13/12/2026)

| Thành phần | Giá trị |
|---|---|
| Tailnet | `tail48784a.ts.net` (tài khoản `phongpt2005@`, mọi node đăng ký dưới tài khoản này) |
| Trạm chuyển tiếp | thiết bị `dms-relay`, IP Tailscale `100.99.201.108` (tag `tagged-devices`) |
| VPS chạy trạm | IP công khai `125.253.114.142`, Peer Relay cổng **UDP 40000** |
| `k3s-server` | `100.68.250.114` (VM VirtualBox NAT trên máy TV4, SSH `127.0.0.1:2222`) |
| `k3s-worker-02` | `100.66.137.1` |
| `k3s-prod` | `100.101.99.44` |
| `k3s-worker-01` (đã bỏ) | `100.102.219.70` |

Đường đi đo bằng `tailscale ping` từ `k3s-server`:

| Lúc | `k3s-worker-02` | `k3s-prod` |
|---|---|---|
| 11/12 | qua relay, 146–189 ms | (chưa vào cụm) |
| 13/12, khi vừa join | trực tiếp | qua relay `125.253.114.142:40000`, ~59 ms |
| 13/12, 05:10 UTC | trực tiếp `118.71.127.79`, **22 ms** | trực tiếp `1.55.95.232`, **17 ms** |

Tailscale tự chuyển từ relay sang đường trực tiếp khi xuyên NAT được, nên cùng một cặp máy có thể lúc 17 ms, lúc 60–190 ms. Khi ghi số đo vào báo cáo, ghi kèm đường đi lúc đo (`tailscale status`).

Kiểm tra nhanh: `tailscale status | grep -E "k3s-|dms-relay"` và `tailscale ping k3s-prod` (dòng kết quả ghi `via peer-relay(...)` hay `via <IP>:<cổng>` trực tiếp).

### Chế độ `lan` (dự phòng)

- Cả 5 máy cắm chung một router riêng (dây LAN), VM dùng Bridged Adapter, IP tĩnh.
- Bridged qua **Wi-Fi hay bị chặn** (VM không nhận được IP/không thấy nhau). Thử ping giữa 3 VM ngay ngày 1.

## 3. Các bước

Chạy `scripts/00` trên máy Windows; các bước còn lại chạy **trong VM**. Copy thư mục này vào VM: `scp -r infra devops@<IP>:~/tv4-infra` (tài liệu và gói gửi thành viên gọi thư mục này là `tv4-infra`)

| # | Làm gì | Chạy ở đâu |
|---|---|---|
| 0 | Tạo VM Ubuntu 24.04 tự cài | Windows (PowerShell) |
| 1 | hostname, tắt swap (chế độ `lan`: thêm /etc/hosts, IP tĩnh) | mỗi VM |
| 1b | (`tailscale`) Cài Tailscale, vào tailnet với tên node | mỗi VM |
| 1c | (`tailscale`) Kiểm tra đường đi và độ trễ giữa 3 node | bất kỳ VM nào |
| 2 | Cài K3s server | `k3s-server` |
| 3 | Join worker | mỗi worker |
| 4 | Gắn nhãn node | `k3s-server` |
| 5 | Kiểm tra cluster | `k3s-server` |
| 6 | (TV1) bootstrap Secret DB + cài Argo CD | `k3s-server` |
| 7 | (Tùy chọn) ghim Argo CD vào server | `k3s-server` |
| 8 | Thử drain và đo thời gian | `k3s-server` |

### Bước 0 – Tạo VM (Windows)

```powershell
.\scripts\00-create-vm.ps1 -Name k3s-server                       # mạng NAT, SSH qua 127.0.0.1:2222
.\scripts\00-create-vm.ps1 -Name k3s-worker-01
.\scripts\00-create-vm.ps1 -Name k3s-worker-02
```

Mỗi máy thành viên chạy lệnh cho VM của máy mình (cần file ISO `ubuntu-24.04.3-live-server-amd64.iso` trong Downloads, hoặc truyền `-Iso`). Mặc định VM dùng mạng **NAT** với SSH qua `127.0.0.1:<SshPort>` (đổi `-SshPort` nếu một máy có nhiều VM). Chế độ `lan` thì thêm `-Network Bridged`. Script hỏi mật khẩu user `devops` trong VM. Ubuntu tự cài mất khoảng 10–20 phút. Nếu sau đó không SSH được, vào console VM chạy `sudo apt-get install -y openssh-server`.

### Bước 1 – Chuẩn bị node (mỗi VM)

```bash
sudo bash scripts/01-prepare-node.sh server    # hoặc worker1, worker2
```

**Chế độ `tailscale`:** script chỉ đặt hostname, tắt swap, cài gói; không đụng tới mạng. Sau đó sang 1b và 1c.

**Chế độ `lan`:** script ghi sẵn cấu hình IP tĩnh. Áp dụng từ **console VirtualBox** (vì IP đổi sẽ làm đứt SSH), rồi SSH lại bằng IP mới. Kiểm tra 3 VM ping được nhau trước khi sang bước 2:

```bash
sudo bash scripts/01-prepare-node.sh server --apply-network
ip -br addr; ping -c2 192.168.50.1
```

### Bước 1b và 1c – Tailscale (chế độ `tailscale`)

Tạo khóa tham gia ở <https://login.tailscale.com/admin/settings/keys>: bật **Pre-approved**, **Reusable**, hết hạn sau 1 ngày (một khóa dùng cho cả 3 VM), dùng xong thì thu hồi. Khóa là bí mật: không commit, không gửi qua nhóm chat.

```bash
sudo bash scripts/01b-tailscale-up.sh server    # hoặc worker1, worker2; script hỏi khóa, không hiện khi gõ
bash scripts/01c-check-tailnet.sh               # khi cả 3 VM đã vào tailnet
```

`01c` đạt khi đường tới từng node là nối thẳng hoặc `via peer-relay(...)` và dưới 200 ms. Nếu báo **`via DERP`** thì gói tin đang đi vòng qua trạm công cộng ở nước ngoài (chậm hàng trăm ms): xem mục "Mạng chậm" ở cuối. Nếu tailnet đã có thiết bị cũ trùng tên (ví dụ `k3s-server`), Tailscale tự đổi thành `k3s-server-1` và script sẽ dừng với hướng dẫn xóa thiết bị cũ.

Kiểm tra chính sách của tailnet cho phép 3 thiết bị này nói chuyện với nhau trên mọi cổng (K3s cần 6443/TCP, 8472/UDP, 10250/TCP). Chính sách mặc định của Tailscale cho phép; nếu nhóm đã sửa chính sách cho dự án phân tán thì cần kiểm tra lại.

### Bước 2 – K3s server

```bash
sudo bash scripts/02-install-k3s-server.sh
sudo cat /var/lib/rancher/k3s/server/node-token     # lấy token để join, đừng dán vào Git/chat
```

Ghi phiên bản K3s in ra (`k3s --version`) vào báo cáo và README của `product-gitops`. K3s tắt `traefik` và `servicelb` vì app dùng NodePort, để tiết kiệm RAM cho VM 4 GB.

### Bước 3 – Join worker

```bash
sudo bash scripts/03-join-agent.sh worker1     # trên k3s-worker-01
sudo bash scripts/03-join-agent.sh worker2     # trên k3s-worker-02
```

Script hỏi token (không hiện khi gõ).

### Bước 4 và 5 – Nhãn và kiểm tra (trên server)

```bash
bash scripts/04-label-nodes.sh
bash scripts/05-verify-cluster.sh
```

`05` kiểm tra: 3 node Ready, K3s ≥ 1.30, nhãn, StorageClass `local-path`, và chạy workload thử (nginx 2 replica cùng `nodeSelector`/`topologySpread` như manifest của TV1, cộng 1 Pod gắn PVC trên node `product/db`) rồi tự xóa. Bước này cũng chứng minh VM kéo được image từ Docker Hub. Đạt thì cluster sẵn sàng cho TV1.

### Bước 6 – Secret DB và Argo CD (script của TV1)

Secret DB dùng script có sẵn của TV1, **không viết lại**: `product-gitops/scripts/bootstrap-db-secret.sh` (mật khẩu ngẫu nhiên, chạy lại không ghi đè Secret cũ). Không dùng Sealed Secrets (TV1 đã ghi rõ điều này trong phần Giới hạn); trong báo cáo giải thích: Secret là bước bootstrap tạo tay vì không được đưa mật khẩu vào Git.

```bash
git clone https://github.com/huynhhoang124/product-gitops.git && cd product-gitops
bash scripts/bootstrap-db-secret.sh
export DISCORD_WEBHOOK_URL=...      # webhook của TV1, đặt trong shell, không commit
bash scripts/install-argocd.sh
```

> **Làm bước này khi nào:** xem mục 5, điểm 1. `product-web` còn trống và overlay còn giá trị giữ chỗ, nên Pod sẽ chưa chạy được.

### Bước 7 (tùy chọn) – Ghim Argo CD vào server

```bash
bash scripts/07-pin-argocd-to-server.sh
```

Dành RAM của worker cho web và Postgres. Nếu `kubectl top nodes` cho thấy server (4 GB) bị thiếu RAM thì bỏ bước này.

### Bước 8 – Demo mất worker và đo thời gian

```bash
bash scripts/06-drain-test.sh                  # drain k3s-worker-02, đo, rồi uncordon
KEEP_DRAINED=1 bash scripts/06-drain-test.sh   # giữ nguyên trạng thái cordon để chỉ cho giảng viên
REBALANCE=1 bash scripts/06-drain-test.sh      # sau khi xong, dàn lại Pod đều 2 worker
```

Script từ chối drain node giữ Postgres (`DB_NODE`, hiện là `k3s-prod`). Kết quả ghi vào `results/drain.csv`; chạy **3 lần** và lấy trung bình cho báo cáo (TV5). Chỉ ghi số đo thật.

Khi chưa có app thật, tập drain bằng workload mô phỏng của bước 5 (giữ lại bằng `KEEP_TEST=1`):

```bash
KEEP_TEST=1 bash scripts/05-verify-cluster.sh
SELECTOR=app=spread-test bash scripts/06-drain-test.sh
kubectl delete ns tv4-check        # dọn khi xong
```

Số đo chính thức cho báo cáo phải lấy với app thật (`SELECTOR=app=web`, mặc định).

## 4. Đối chiếu với việc của TV4 trong kế hoạch

| Việc | Trạng thái |
|---|---|
| Router riêng, dải IP tĩnh | Cần làm trên thực tế; dải IP khai báo trong `cluster.env` |
| Tạo 3 VM Ubuntu 24.04, hostname | `00-create-vm.ps1`, `01-prepare-node.sh` |
| Cài K3s server, join, ghi phiên bản | `02`, `03` (phiên bản ghim: `v1.34.13+k3s1`) |
| 3 node Ready, cổng thông nhau | `05-verify-cluster.sh` |
| Node label, topology spread | Nhãn: `04`. Topology spread đã nằm trong manifest của TV1 (`ScheduleAnyway`) |
| requests/limits | Đã có trong manifest của TV1 |
| Secret DB | Script của TV1 (xem bước 6) |
| Thử xóa Pod, drain, kiểm tra PVC | `06-drain-test.sh`, `05` kiểm tra PVC |
| Đo thời gian rescheduling | `results/drain.csv` |
| Tài liệu dựng cluster | File này |

## 5. Phát hiện khi đọc repo của TV1 (báo cho nhóm)

1. **`product-web` đang trống và overlay còn giá trị giữ chỗ**: `DOCKERHUB_USER`, `newTag: CHANGE_ME_SHA`, `digest: sha256:CHANGE_ME_DIGEST`. Nếu chạy `install-argocd.sh` lúc này, Argo CD vẫn sync nhưng Pod web báo lỗi image và Discord nhận cảnh báo Degraded. Nên dựng cluster và chạy `05-verify-cluster.sh` trước; cài Argo CD sau khi TV3 đã push được image thật và TV1 điền tên Docker Hub.
2. **Sau khi drain rồi uncordon, Pod không tự dàn lại**: `ScheduleAnyway` chỉ có tác dụng lúc xếp Pod mới. Muốn 2 web về lại 2 worker, chạy `REBALANCE=1` hoặc `kubectl rollout restart` từng Deployment.
3. **RAM node giữ Postgres là chỗ chật nhất** (kế hoạch ban đầu là worker-01, thực tế là `k3s-prod`). Theo manifest, bình thường worker-01 có 2 web + 2 Postgres; khi drain worker-02 thì có 4 web + 2 Postgres (request tổng khoảng 1 GiB, limit tổng khoảng 2 GiB, chưa tính Pod surge lúc rolling update). Đây là ước lượng từ manifest, **không phải số đo**: đo thật bằng `kubectl top nodes`. Nếu thiếu RAM, tăng VM worker-01 lên 5 GB hoặc chỉ chạy Postgres staging khi demo.
4. **Không drain node giữ Postgres** (hiện là `k3s-prod`) khi demo: Postgres dùng PVC `local-path` gắn với node đó (TV1 cũng đã ghi trong README). Đây là giới hạn cần nói thẳng với giảng viên, không phải lỗi.

## 6. Xử lý sự cố thường gặp

| Hiện tượng | Kiểm tra |
|---|---|
| Worker không join được | `tailscale ping k3s-server` (chế độ lan: `ping <IP server>`); trên worker: `sudo journalctl -u k3s-agent -n 50`; port 6443 qua firewall; token đúng chưa |
| Node Ready nhưng Pod giữa các node không thông | Chế độ tailscale: `tailscale0` phải lên và 8472/UDP phải được chính sách tailnet cho phép; chế độ lan: sai `NET_IFACE` (xem `ip -br link`). Cả hai: ufw đang bật, MTU; thử `sudo ufw disable` trong lab |
| `01b` báo tên thiết bị là `k3s-server-1` | Tailnet có thiết bị cũ trùng tên: xóa ở <https://login.tailscale.com/admin/machines> rồi chạy lại |
| `01c` báo `via DERP` hoặc trên 200 ms | Xem mục "Mạng chậm" ngay dưới bảng này |
| VM không ra Internet (chế độ NAT) | `ping 1.1.1.1` trong VM; thử `VBoxManage controlvm <tên> setlinkstate1 on`; kiểm tra máy chủ có mạng |
| VM không nhận IP / không thấy nhau (chế độ lan) | Bridged qua Wi-Fi bị chặn: đổi sang dây LAN + router riêng, hoặc chuyển sang chế độ tailscale |
| Pod `Pending` | `kubectl describe pod`: thiếu nhãn node, hoặc hết RAM (`kubectl top nodes`) |
| Pod `ImagePullBackOff` | Chưa có image thật / sai tên Docker Hub (mục 5, điểm 1); hoặc VM không ra Internet |
| `kubectl top` báo chưa có số liệu | metrics-server cần 1–2 phút sau khi cài |
| Cài lại K3s | Server: `/usr/local/bin/k3s-uninstall.sh`; agent: `/usr/local/bin/k3s-agent-uninstall.sh` |

### Mạng chậm (`01c` báo `via DERP` hoặc trên 200 ms)

`via DERP` nghĩa là hai VM không nối thẳng được (router hai đầu không cho) và đang đi vòng qua trạm công cộng ở nước ngoài. Tailscale mới nối vẫn có thể đi DERP vài giây đầu rồi tự chuyển sang đường tốt hơn, nên chạy `01c` lại sau 1 phút trước khi kết luận. Nếu vẫn là DERP:

1. Trạm chuyển tiếp VPS `dms-relay` còn bật không: `tailscale status` phải thấy thiết bị `dms-relay`. Hết hạn thuê thì gia hạn, hoặc thuê máy khác rồi làm lại bước 3 của `docs/16b-tram-chuyen-tiep.md` trong dự án phân tán (phần chính sách ở bước 2 của tài liệu đó giữ nguyên).
2. Chính sách tailnet còn dòng `"tag:relay"` trong `tagOwners` và quyền `tailscale.com/cap/relay` trong `grants` không (<https://login.tailscale.com/admin/acls/file>).
3. Tailscale ≥ 1.86 ở cả VM lẫn trạm: `tailscale version`.
4. Trên VPS thử `tailscale set --relay-server-static-endpoints=<IP VPS>:40000`; tường lửa của nhà cung cấp phải mở UDP 40000 và 41641.
5. Vẫn không được: ngồi chung một mạng LAN thì Tailscale tự nối thẳng, hoặc chuyển sang chế độ `lan`.

Những điểm trên lấy từ tài liệu của dự án phân tán, chưa kiểm chứng trong dự án này.

## 7. Kết quả thực tế đã đo (cụm đang chạy)

**Môi trường (13/12/2026):** K3s `v1.34.13+k3s1`, 3 node nối qua Tailscale: `k3s-server` (VM VirtualBox 2 vCPU / 4 GB, máy TV4), `k3s-worker-02` (máy thành viên, Ubuntu 22.04, đường Tailscale trực tiếp), `k3s-prod` (máy thành viên, Ubuntu 24.04; lúc đo drain qua Peer Relay `dms-relay` ~59 ms, sau đó Tailscale chuyển sang đường trực tiếp ~17 ms). `k3s-worker-01` đã bỏ khỏi cụm (máy không còn dùng); `k3s-prod` thay vai node thứ 3 và giữ Postgres. Trên cụm: Argo CD v3.6.4, Argo Rollouts v1.11.0, Kyverno v1.20.0 (đúng bản repo TV1 ghim), app `product-staging` + `product-prod` + `platform-policies` đều **Synced / Healthy**.

| Hạng mục | Kết quả |
|---|---|
| `05-verify-cluster.sh` | **Đạt**: 3 node Ready, K3s đồng nhất, nhãn đúng (`k3s-prod`: app+db, `k3s-worker-02`: app), `local-path`, 2 Pod web trải 2 worker, PVC + Pod DB chạy trên `k3s-prod` |
| App thật qua NodePort | `/version` trả `{"sha":"23a0353…"}` trên cả 3 IP node, cổng 30080 (staging) và 30090 (production); `/health/ready` 200 |
| Drain worker-02, **app thật + PDB** (3 lần, mỗi lần 2 Pod bị đuổi: 1 staging + 1 production) | drain xong: 10,7 / 8,5 / 9,4 s (**TB 9,5 s**); Pod Ready lại trên node còn lại: 42,2 / 15,2 / 57,9 s (**TB 38,4 s**) |
| Drain worker-02, nginx mô phỏng (11/12, trước khi có app) | drain 14,2 / 20,8 / 15,8 s (TB 16,9 s); Ready lại 26,4 / 30,0 / 28,0 s (TB 28,1 s) |
| Sao lưu Postgres (`pg-backup` thử thật) | Bản `.sql` 2.032 byte từ CronJob chạy tay; `DROP TABLE` rồi nạp lại thấy đủ 3 dòng |
| Khởi động `k3s-server` | 80 giây (trước khi sửa đồng hồ: ~25 phút) |

**Đọc số đo cho đúng:**
- Thời gian Ready lại dao động mạnh (15–58 s) vì mỗi Pod mới phải qua webhook Kyverno kiểm chữ ký cosign (gọi Docker Hub/Sigstore qua Internet), kéo image nếu node chưa có, rồi chờ readiness probe; đường mạng giữa các nhà cũng dao động.
- Script chờ đến khi mọi Deployment `app=web` đủ Pod Ready; production dùng Argo Rollouts (Deployment `replicas: 0`, Pod do Rollout quản lý), nên điều kiện Ready đo theo staging, còn Pod production chỉ được kiểm là đã rời node bị drain.
- Trước mỗi lần đo, Pod được dàn lại để mỗi namespace có 1 Pod trên worker-02 (`REBALANCE_ONLY=1`); lần nào không đạt điều kiện thì bỏ, không ghi.
- NetworkPolicy chưa thử thực tế; node chết đột ngột (không drain) chưa đo.

### Sự cố gặp khi dựng và cách xử lý (đã áp dụng trên cụm)

| Triệu chứng | Nguyên nhân | Xử lý |
|---|---|---|
| `k3s-server` CPU ~88% ở nhân, API `ServiceUnavailable`, worker không join được, VM khởi động 25 phút | Nguồn đồng hồ của VM là `acpi_pm` (chậm, mỗi lần đọc giờ phải ra VirtualBox) do `--paravirt-provider none` | GRUB `tsc=reliable clocksource=tsc` + `paravirt-provider kvm` (sao lưu `/etc/default/grub.bak-tv4`) |
| Argo CD `ComparisonError: x509: certificate is valid for localhost, not github.com`; Kyverno không lấy được dữ liệu image | VirtualBox NAT đẩy search domain rác `DHCP HOST` vào Pod (`ndots:5`), DNS nhà mạng trả IP lạ cho `github.com.HOST` (45.11.104.33, chứng chỉ tự ký) | `manifests/coredns-custom.yaml`: CoreDNS trả NXDOMAIN cho vùng `HOST` và `DHCP` |
| Tạo Pod lỗi `failed calling webhook ... 502 Bad Gateway` khi drain | Webhook kiểm chữ ký `failurePolicy: Fail`, Pod Kyverno nằm ở worker xa, API server gọi qua Flannel trên Tailscale | `manifests/kyverno-admission-on-server.sh`: ghim Kyverno admission controller lên `k3s-server` (chạy lại sau mỗi lần cài Kyverno) |
| Production `RolloutAborted` sau khi đo drain | `REBALANCE=1` cũ dùng `kubectl rollout restart`, sửa pod template nên Argo Rollouts chạy canary mới | Bỏ `rollout restart`; dàn lại Pod bằng cách tạm cordon node kia và xóa Pod (không đổi template) |

## 8. `k3s-prod`: từ cụm riêng thành node thứ 3

Kế hoạch ban đầu là cụm production riêng 1 node (`08-install-k3s-prod.sh`, `09-export-prod-access.sh`, vẫn giữ trong repo làm phương án mở rộng). Repo GitOps của TV1 chọn production **cùng cụm** (namespace `product-prod`, Rollout canary), và `k3s-worker-01` không còn dùng được, nên máy `k3s-prod` được gỡ K3s server cũ và join cụm chính bằng `03-join-agent.sh prod`. Node giữ Postgres mặc định là `k3s-prod` (`DB_NODE` trong `lib.sh`).

## 9. Chạy lại toàn bộ từ đầu (thứ tự)

Thư mục này nằm trong repo `product-gitops` (`infra/`). Trên `k3s-server`, sau khi 2 worker đã join:

```bash
git clone https://github.com/huynhhoang124/product-gitops.git ~/product-gitops && cd ~/product-gitops
bash infra/scripts/10-finish-when-ready.sh                       # nhãn + verify (+ drain nếu app đã chạy)
kubectl apply -f infra/manifests/coredns-custom.yaml && kubectl -n kube-system rollout restart deploy/coredns
bash scripts/bootstrap-db-secret.sh && bash scripts/install-platform.sh
bash infra/manifests/kyverno-admission-on-server.sh
bash scripts/install-argocd.sh                                   # tạo Application staging/prod/policies
for ns in product-staging product-prod; do kubectl -n $ns apply -f infra/manifests/pg-backup.yaml; done
# đo drain với app thật (3 lần, mỗi lần dàn lại Pod trước)
SELECTOR=app=web REBALANCE_ONLY=1 bash infra/scripts/06-drain-test.sh && SELECTOR=app=web bash infra/scripts/06-drain-test.sh
```

### Bằng chứng trong `results/`

| File | Nội dung |
|---|---|
| `results/cluster-status.txt` | Node, nhãn, tài nguyên, Argo CD, Pod, PDB/PVC/CronJob, phiên bản nền tảng, `/version` qua NodePort trên cả 3 node |
| `results/drain.csv` | 3 lần drain với app thật (2026-12-13) và 3 lần với nginx mô phỏng (2026-12-11, cột selector có `standin=true`) |
| `results/backup/product-staging-*.sql` | Bản `pg_dump` do CronJob `pg-backup` tạo từ Postgres staging (3 sản phẩm thử) |
| `results/backup/restore-check.log` | Khôi phục bản trên vào DB tạm `restore_check`: đủ 3 dòng, rồi xóa DB tạm |

**Việc còn lại (ghi rõ trong báo cáo là giới hạn):** thử NetworkPolicy, đo node chết đột ngột, kịch bản SRE (drift, rollback bằng `git revert`) cùng TV1, giám sát Prometheus/Grafana (TV5).
