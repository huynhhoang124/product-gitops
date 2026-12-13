# Hướng dẫn cài worker K3s (dành cho thành viên chạy VM worker)

Mỗi bạn dựng **một** máy ảo Ubuntu trên máy của mình, cho nó vào mạng Tailscale của nhóm rồi join vào cụm K3s do TV4 (máy `k3s-server`) quản lý.

| Người | Tên node | Vai trò dòng lệnh | Cổng SSH vào VM |
|---|---|---|---|
| Thành viên A | `k3s-worker-01` | `worker1` | 2223 |
| Thành viên B | `k3s-worker-02` | `worker2` | 2224 |

**Bạn cần có:** VirtualBox 7.x, file `ubuntu-24.04.3-live-server-amd64.iso` (đặt trong thư mục Downloads), máy còn trống ít nhất 4 GB RAM và 25 GB ổ đĩa, thư mục `tv4-infra` do TV4 gửi (giải nén vào `C:\tv4-infra`).
**TV4 gửi riêng cho bạn (không dán lên nhóm chat chung):** (1) khóa tham gia Tailscale `tskey-auth-...`, (2) node-token của K3s.
**Điều kiện:** máy `k3s-server` của TV4 phải đang bật khi bạn join.

## Bước 1: Tạo máy ảo (trên Windows, PowerShell)

Thành viên A (worker-01, hãy chọn RAM lớn hơn nếu máy có 8 GB vì node này chạy Postgres):

```powershell
powershell -ExecutionPolicy Bypass -File C:\tv4-infra\scripts\00-create-vm.ps1 -Name k3s-worker-01 -Cpus 2 -RamMB 3072 -DiskGB 25 -SshPort 2223
```

Thành viên B (worker-02):

```powershell
powershell -ExecutionPolicy Bypass -File C:\tv4-infra\scripts\00-create-vm.ps1 -Name k3s-worker-02 -Cpus 2 -RamMB 3072 -DiskGB 25 -SshPort 2224
```

- Khi được hỏi mật khẩu của user `devops`: **chuyển bàn phím sang EN (Win + Space)**, dùng mật khẩu chỉ gồm chữ thường và số, ít nhất 8 ký tự, và nhớ nó.
- Ubuntu tự cài, mất khoảng 15 đến 25 phút. Dùng máy bình thường trong lúc chờ.

## Bước 2: Vào máy ảo bằng SSH

Chờ cài xong rồi chạy (đổi 2223 thành 2224 nếu bạn là B). Nếu hỏi `yes/no` thì gõ `yes`:

```powershell
ssh -p 2223 devops@127.0.0.1
```

Nếu báo `REMOTE HOST IDENTIFICATION HAS CHANGED`, chạy `ssh-keygen -R "[127.0.0.1]:2223"` rồi SSH lại.

Chép thư mục script vào VM (chạy trên Windows, một dòng):

```powershell
scp -P 2223 -r C:\tv4-infra devops@127.0.0.1:~/
```

## Bước 3: Chuẩn bị node (chạy trong VM, sau khi đã SSH vào)

```bash
cd ~/tv4-infra && sed -i 's/\r$//' cluster.env scripts/*.sh
sudo bash scripts/01-prepare-node.sh worker1      # B thay worker1 bằng worker2
```

## Bước 4: Vào mạng Tailscale

```bash
sudo bash scripts/01b-tailscale-up.sh worker1     # B dùng worker2
```

Khi script hỏi, **dán khóa `tskey-auth-...`** TV4 gửi (không hiện ký tự khi dán) rồi Enter. Tên thiết bị phải khớp tên node (`k3s-worker-01` hoặc `k3s-worker-02`). Nếu báo tên bị trùng, nhắn TV4 xóa thiết bị cũ trùng tên trong trang quản trị Tailscale.

Kiểm tra thấy được server (phải thấy `k3s-server`):

```bash
tailscale status
bash scripts/01c-check-tailnet.sh
```

## Bước 5: Join vào cụm

```bash
sudo bash scripts/03-join-agent.sh worker1        # B dùng worker2
```

Khi hỏi, dán **node-token** TV4 gửi (không hiện ký tự) rồi Enter. Thành công khi thấy dòng báo node đã join. **Nhắn TV4 ngay khi xong**, TV4 sẽ gắn nhãn node và kiểm tra cụm.

## Nếu gặp sự cố

| Hiện tượng | Cách xử lý |
|---|---|
| Màn hình VM đen mãi, SSH không vào được sau 30 phút | Mở VirtualBox Manager, chọn VM, bấm Show xem đang kẹt ở dòng nào và gửi ảnh cho TV4 |
| `Permission denied` khi SSH | Mật khẩu gõ sai (kiểm tra bàn phím EN, Caps Lock). Đừng thử quá 3 lần liên tiếp |
| `apt` báo `Temporary failure resolving` | Trong VM chạy `sudo resolvectl dns enp0s3 1.1.1.1 8.8.8.8` rồi chạy lại bước đang làm |
| `không tới được ...:6443` khi join | Máy `k3s-server` của TV4 chưa bật, hoặc bạn chưa vào Tailscale. Chạy `tailscale status` và báo TV4 |
| Cài `apt` báo `policy-rc.d denied` hoặc dịch vụ không tự chạy | Chạy `sudo rm -f /usr/sbin/policy-rc.d` rồi `sudo systemctl enable --now tailscaled` |
