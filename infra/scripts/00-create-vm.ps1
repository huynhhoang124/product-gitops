<#
.SYNOPSIS
  Tạo 1 VM Ubuntu Server 24.04 trong VirtualBox (NAT hoặc Bridged, cài tự động) cho cụm K3s.

.EXAMPLE
  .\00-create-vm.ps1 -Name k3s-server                      # NAT, SSH qua 127.0.0.1:2222
  .\00-create-vm.ps1 -Name k3s-worker-01 -SshPort 2223     # VM thứ hai trên cùng máy: đổi cổng
  .\00-create-vm.ps1 -Name k3s-worker-02 -Network Bridged  # chế độ lan (NETWORK_MODE=lan)

.NOTES
  - Mật khẩu của user trong VM được hỏi khi chạy (không lưu trong script).
  - -Network Nat (mặc định, dùng cho NETWORK_MODE=tailscale): VM ra Internet qua máy chủ, Tailscale cài trong VM lo phần nối
    các máy với nhau. Vào VM từ Windows bằng SSH tới 127.0.0.1:<SshPort> (mỗi VM trên cùng một máy chọn cổng khác nhau).
  - -Network Bridged (dùng cho NETWORK_MODE=lan): VM nhận IP thật trong mạng LAN. Card mạng tự chọn card đang Up và có IP;
    nhiều card thì truyền -BridgeAdapter "<tên đúng như VBoxManage list bridgedifs>". Bridged qua Wi-Fi thường bị chặn:
    ở buổi demo hãy cắm dây LAN vào router riêng.
#>
param(
  [Parameter(Mandatory)][string]$Name,
  [int]$Cpus = 2,
  [int]$RamMB = 4096,
  [int]$DiskGB = 30,
  [string]$Iso = "$env:USERPROFILE\Downloads\ubuntu-24.04.3-live-server-amd64.iso",
  [ValidateSet('Nat', 'Bridged')][string]$Network = 'Nat',
  [int]$SshPort = 2222,
  [string]$BridgeAdapter,
  [string]$User = "devops",
  [securestring]$Password,
  [switch]$NoStart
)
$ErrorActionPreference = 'Stop'
$vb = "C:\Program Files\Oracle\VirtualBox\VBoxManage.exe"
if (-not (Test-Path $vb)) { throw "Không thấy VirtualBox tại $vb" }
if (-not (Test-Path $Iso)) { throw "Không thấy file ISO: $Iso" }
if (& $vb list vms | Select-String -SimpleMatch "`"$Name`"") { throw "Đã có VM tên $Name" }

if ($Network -eq 'Bridged' -and -not $BridgeAdapter) {
  # Mỗi card là một khối văn bản cách nhau bằng dòng trống
  $blocks = (& $vb list bridgedifs | Out-String) -split "(\r?\n){2,}" | Where-Object { $_ -match 'Name:' }
  foreach ($b in $blocks) {
    $n = [regex]::Match($b, 'Name:\s+(.+)').Groups[1].Value.Trim()
    $ip = [regex]::Match($b, 'IPAddress:\s+(\S+)').Groups[1].Value
    if ($b -match 'Status:\s+Up' -and $ip -and $ip -ne '0.0.0.0' -and $ip -notlike '169.254.*') { $BridgeAdapter = $n; break }
  }
  if (-not $BridgeAdapter) { throw "Không tự chọn được card mạng. Truyền -BridgeAdapter." }
}
if ($Network -eq 'Bridged') { Write-Host "Card Bridged: $BridgeAdapter" } else { Write-Host "Mạng NAT, SSH qua 127.0.0.1:$SshPort" }

if (-not $Password) { $Password = Read-Host "Mật khẩu cho user '$User' trong VM" -AsSecureString }
$plain = [System.Net.NetworkCredential]::new('', $Password).Password
if ($plain.Length -lt 8) { throw "Mật khẩu nên từ 8 ký tự." }

$vmFolder = ((& $vb list systemproperties | Select-String 'Default machine folder:').ToString() -replace '.*Default machine folder:\s+', '').Trim()
$vdi = Join-Path $vmFolder "$Name\$Name.vdi"
$pwFile = Join-Path $env:TEMP "vbox-$Name.pw"

try {
  & $vb createvm --name $Name --ostype Ubuntu_64 --register | Out-Null
  & $vb modifyvm $Name --memory $RamMB --cpus $Cpus `
      --graphicscontroller vmsvga --vram 16 --audio-driver none --boot1 disk --boot2 dvd --paravirt-provider none
  if ($Network -eq 'Bridged') {
    & $vb modifyvm $Name --nic1 bridged --bridgeadapter1 $BridgeAdapter
  } else {
    & $vb modifyvm $Name --nic1 nat --natpf1 "ssh,tcp,127.0.0.1,$SshPort,,22"
  }
  & $vb createmedium disk --filename $vdi --size ($DiskGB * 1024) --variant Standard | Out-Null
  & $vb storagectl $Name --name SATA --add sata --controller IntelAhci
  & $vb storageattach $Name --storagectl SATA --port 0 --device 0 --type hdd --medium $vdi

  Set-Content -Path $pwFile -Value $plain -NoNewline
  $args2 = @('unattended', 'install', $Name, "--iso=$Iso", "--user=$User", "--user-password-file=$pwFile",
             "--hostname=$Name.lab", '--time-zone=Asia/Ho_Chi_Minh', '--no-install-additions')
  # VBoxManage in cả mật khẩu ra màn hình: lọc các dòng đó đi.
  # Nó ghi thông tin ra stderr; ở PowerShell 5.1, 2>&1 cùng 'Stop' biến mỗi dòng thành lỗi nên tạm đặt Continue.
  $ErrorActionPreference = 'Continue'
  & $vb @args2 2>&1 | ForEach-Object { "$_" } | Where-Object { $_ -notmatch 'password' }
  $code = $LASTEXITCODE
  $ErrorActionPreference = 'Stop'
  if ($code -ne 0) { throw "VBoxManage unattended install lỗi (mã $code)" }
  # unattended install không tự gắn ISO cài: gắn vào ổ quang thứ hai, nếu không VM sẽ khởi động ra màn hình đen
  & $vb storageattach $Name --storagectl IDE --port 0 --device 1 --type dvddrive --medium $Iso
  if ($LASTEXITCODE -ne 0) { throw "Không gắn được ISO $Iso" }
  if (-not $NoStart) { & $vb startvm $Name --type headless }
}
finally {
  if (Test-Path $pwFile) { Remove-Item $pwFile -Force }
}

Write-Host ""
Write-Host "Đã tạo VM $Name ($Cpus vCPU, $RamMB MB RAM, $DiskGB GB)."
if ($NoStart) { Write-Host "Chưa khởi động (-NoStart). Chạy: VBoxManage startvm $Name --type headless" }
else { Write-Host "Ubuntu đang tự cài (khoảng 10-20 phút). Xem tiến độ: VBoxManage startvm $Name --type gui" }
if ($Network -eq 'Nat') { Write-Host "Sau khi cài xong: ssh -p $SshPort $User@127.0.0.1, rồi chạy scripts/01-prepare-node.sh (chế độ tailscale)." }
else { Write-Host "Sau khi cài xong: xem IP trong VM (ip -br addr), SSH vào, rồi chạy scripts/01-prepare-node.sh." }
