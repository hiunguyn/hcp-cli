# Hướng dẫn cài đặt và build `hcp`

Bản build tùy biến từ Tailscale gồm các thay đổi:
- Ghi đè `User-Agent` thành `curl/8.5.0` trên các HTTP client của daemon/CLI (control plane, `/ts2021`, `ts2021` Noise HTTP/2, DERP, netcheck, dnsfallback, DoH, captive portal, logtail, ACME, clientupdate, OAuth/identity federation, AWS IMDS, debug).
- Ép handshake WireGuard chuẩn `148` byte (`peerUsesHybridHandshakes` trả `false` tại `ipn/ipnlocal/node_backend.go`) để tương thích với các peer cũ (vd `1.98.x`) khi Headscale báo `Cap >= 152`.
- Tách riêng binary/service/state/socket (`hcp`, `hcp-cli`, `hcp.service`, `/var/lib/hcp`, `/run/hcp/hcp.sock`) để không xung đột với `tailscaled`.

## 0. Cài nhanh bằng 1 lệnh (từ GitHub Releases)

- **Linux / macOS:**
  ```bash
  curl -fsSL https://raw.githubusercontent.com/hiunguyn/hcp-cli/main/install.sh | sudo sh
  ```
- **Windows (PowerShell Run as Administrator):**
  ```powershell
  irm https://raw.githubusercontent.com/hiunguyn/hcp-cli/main/install.ps1 | iex
  ```
  *(Có thể truyền biến `HCP_LOGIN_SERVER=https://...`, `HCP_AUTHKEY=...`, `HCP_HOSTNAME=...`, `HCP_VERSION=v...` trước khi chạy để tự đăng nhập luôn.)*

> Lưu ý nếu tự build: không commit/push hai file binary `hcp`, `hcp-cli` lên GitHub.

## 1. Yêu cầu

- Linux có `systemd`, `git`, `curl` và quyền `sudo`.
- Không bắt buộc cài Go sẵn: repo có sẵn `./tool/go` để tự tải đúng phiên bản Go khớp `go.mod`.

## 2. Clone và build

```bash
git clone https://github.com/hiunguyn/hcp-cli.git hcp-tailscale
cd hcp-tailscale

./tool/go build -o hcp ./cmd/tailscaled
./tool/go build -o hcp-cli ./cmd/tailscale
./hcp --version
```

*(Tùy chọn) Cross-compile cho máy Linux ARM64:*

```bash
GOOS=linux GOARCH=arm64 ./tool/go build -o hcp ./cmd/tailscaled
GOOS=linux GOARCH=arm64 ./tool/go build -o hcp-cli ./cmd/tailscale
```

## 3. Cài đặt daemon, CLI wrapper và `hcp.service`

```bash
sudo install -m 755 ./hcp /usr/local/sbin/hcp
sudo install -m 755 ./hcp-cli /usr/local/bin/hcp-cli.bin

sudo tee /usr/local/bin/hcp-cli >/dev/null <<'EOF'
#!/bin/sh
case "${1-}" in
  --version|-version|--help|-help|-h|help)
    exec /usr/local/bin/hcp-cli.bin "$@"
    ;;
esac
for arg in "$@"; do
  case "$arg" in
    --socket|--socket=*|-socket|-socket=*)
      exec /usr/local/bin/hcp-cli.bin "$@"
      ;;
  esac
done
exec /usr/local/bin/hcp-cli.bin --socket=/run/hcp/hcp.sock "$@"
EOF
sudo chmod 755 /usr/local/bin/hcp-cli

sudo tee /etc/systemd/system/hcp.service >/dev/null <<'EOF'
[Unit]
Description=HCP node agent
Wants=network-pre.target
After=network-pre.target NetworkManager.service systemd-resolved.service

[Service]
ExecStart=/usr/local/sbin/hcp --state=/var/lib/hcp/hcp.state --socket=/run/hcp/hcp.sock
ExecStopPost=/usr/local/sbin/hcp --cleanup
Restart=on-failure

RuntimeDirectory=hcp
RuntimeDirectoryMode=0755
StateDirectory=hcp
StateDirectoryMode=0700
CacheDirectory=hcp
CacheDirectoryMode=0750
Type=notify

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl enable --now hcp
sudo systemctl status hcp
```

## 4. Đăng nhập và kiểm tra

- **Headscale / control server riêng:**
  ```bash
  sudo hcp-cli up --login-server=https://<control-server-url>
  ```
  *(Có thể thêm `--authkey=<preauth-key>` và `--hostname=<ten-may>`.)*
- **Tailscale cloud:**
  ```bash
  sudo hcp-cli up
  ```
- **Kiểm tra trạng thái & kết nối:**
  ```bash
  hcp-cli status
  hcp-cli ping <peer-ip>
  hcp-cli ping --icmp <peer-ip>
  ```

## 5. Cập nhật bản mới

```bash
cd hcp-tailscale
git pull
./tool/go build -o hcp ./cmd/tailscaled
./tool/go build -o hcp-cli ./cmd/tailscale
sudo systemctl stop hcp
sudo install -m 755 ./hcp /usr/local/sbin/hcp
sudo install -m 755 ./hcp-cli /usr/local/bin/hcp-cli.bin
sudo systemctl start hcp
```

## 6. Kiểm tra nhanh trước khi push repo

Nếu đã vô tình stage `hcp`, `hcp-cli` hoặc file cấu hình nội bộ (`AGENTS.md`):

```bash
git reset HEAD hcp hcp-cli AGENTS.md
```

## 7. Gỡ bỏ

```bash
sudo systemctl disable --now hcp
sudo rm -f /etc/systemd/system/hcp.service /usr/local/sbin/hcp /usr/local/bin/hcp-cli /usr/local/bin/hcp-cli.bin
sudo systemctl daemon-reload
# Tùy chọn xóa state/node key cục bộ:
# sudo rm -rf /var/lib/hcp /var/cache/hcp /run/hcp
```

## Lưu ý

- Không chép `/var/lib/hcp/hcp.state` sang máy khác (sẽ trùng node key).
- Khi `apt`/Tailscale chính thức cũng được cài trên cùng máy, `hcp` vẫn tách biệt nhờ `--state`, `--socket` và unit name riêng.
- Header protocol (`Upgrade: tailscale-control-protocol`, `X-Tailscale-Handshake`, `X-Tailscale-Challenge`) được giữ nguyên để tương thích Headscale/Tailscale.
