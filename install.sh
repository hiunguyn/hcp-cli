#!/bin/sh
set -eu

REPO="hiunguyn/hcp-cli"
VERSION="${HCP_VERSION:-latest}"

if [ "$(id -u)" -eq 0 ]; then
  SUDO=""
elif command -v sudo >/dev/null 2>&1; then
  SUDO="sudo"
else
  echo "Error: root privileges or sudo are required." >&2
  exit 1
fi

case "$(uname -s)" in
  Linux)  OS="linux" ;;
  Darwin) OS="darwin" ;;
  *)
    echo "Unsupported OS: $(uname -s)" >&2
    exit 1
    ;;
esac

case "$(uname -m)" in
  x86_64|amd64)  ARCH="amd64" ;;
  aarch64|arm64) ARCH="arm64" ;;
  *)
    echo "Unsupported architecture: $(uname -m)" >&2
    exit 1
    ;;
esac

if [ "$VERSION" = "latest" ]; then
  BASE_URL="https://github.com/${REPO}/releases/latest/download"
else
  BASE_URL="https://github.com/${REPO}/releases/download/${VERSION}"
fi

download() {
  url="$1"
  out="$2"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$url" -o "$out"
  elif command -v wget >/dev/null 2>&1; then
    wget -qO "$out" "$url"
  else
    echo "Error: curl or wget is required." >&2
    exit 1
  fi
}

TMPDIR_HCP="$(mktemp -d)"
cleanup() { rm -rf "$TMPDIR_HCP"; }
trap cleanup EXIT

HCP_BIN="hcp-${OS}-${ARCH}"
CLI_BIN="hcp-cli-${OS}-${ARCH}"

echo "Downloading ${HCP_BIN} and ${CLI_BIN} (${VERSION})..."
download "${BASE_URL}/${HCP_BIN}" "${TMPDIR_HCP}/${HCP_BIN}"
download "${BASE_URL}/${CLI_BIN}" "${TMPDIR_HCP}/${CLI_BIN}"

if download "${BASE_URL}/SHA256SUMS.txt" "${TMPDIR_HCP}/SHA256SUMS.txt" 2>/dev/null; then
  verify_sha() {
    file="$1"
    want="$(grep " ${file}\$" "${TMPDIR_HCP}/SHA256SUMS.txt" | awk '{print $1}')"
    [ -z "$want" ] && return 0
    if command -v sha256sum >/dev/null 2>&1; then
      got="$(sha256sum "${TMPDIR_HCP}/${file}" | awk '{print $1}')"
    elif command -v shasum >/dev/null 2>&1; then
      got="$(shasum -a 256 "${TMPDIR_HCP}/${file}" | awk '{print $1}')"
    else
      return 0
    fi
    if [ "$got" != "$want" ]; then
      echo "Checksum mismatch for ${file}: got ${got}, want ${want}" >&2
      exit 1
    fi
  }
  verify_sha "$HCP_BIN"
  verify_sha "$CLI_BIN"
fi

write_wrapper() {
  sock="$1"
  cat > "${TMPDIR_HCP}/hcp-cli.wrapper" <<EOF
#!/bin/sh
case "\${1-}" in
  --version|-version|--help|-help|-h|help)
    exec /usr/local/bin/hcp-cli.bin "\$@"
    ;;
esac
for arg in "\$@"; do
  case "\$arg" in
    --socket|--socket=*|-socket|-socket=*)
      exec /usr/local/bin/hcp-cli.bin "\$@"
      ;;
  esac
done
exec /usr/local/bin/hcp-cli.bin --socket=${sock} "\$@"
EOF
  $SUDO mkdir -p /usr/local/bin
  $SUDO install -m 755 "${TMPDIR_HCP}/hcp-cli.wrapper" /usr/local/bin/hcp-cli
}

if [ "$OS" = "linux" ]; then
  if ! command -v systemctl >/dev/null 2>&1; then
    echo "Error: systemd (systemctl) is required on Linux." >&2
    exit 1
  fi
  $SUDO systemctl stop hcp 2>/dev/null || true
  $SUDO mkdir -p /usr/local/sbin /usr/local/bin
  $SUDO install -m 755 "${TMPDIR_HCP}/${HCP_BIN}" /usr/local/sbin/hcp
  $SUDO install -m 755 "${TMPDIR_HCP}/${CLI_BIN}" /usr/local/bin/hcp-cli.bin
  write_wrapper "/run/hcp/hcp.sock"

  cat > "${TMPDIR_HCP}/hcp.service" <<'EOF'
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
  $SUDO install -m 644 "${TMPDIR_HCP}/hcp.service" /etc/systemd/system/hcp.service
  $SUDO systemctl daemon-reload
  $SUDO systemctl enable --now hcp
else
  # macOS (darwin)
  PLIST="/Library/LaunchDaemons/com.hcp.hcp.plist"
  $SUDO launchctl bootout system/com.hcp.hcp 2>/dev/null || $SUDO launchctl unload "$PLIST" 2>/dev/null || true
  $SUDO mkdir -p /usr/local/bin /var/lib/hcp
  $SUDO chmod 700 /var/lib/hcp
  $SUDO install -m 755 "${TMPDIR_HCP}/${HCP_BIN}" /usr/local/bin/hcp
  $SUDO install -m 755 "${TMPDIR_HCP}/${CLI_BIN}" /usr/local/bin/hcp-cli.bin
  write_wrapper "/var/run/hcp.sock"

  cat > "${TMPDIR_HCP}/com.hcp.hcp.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.hcp.hcp</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/local/bin/hcp</string>
    <string>--state=/var/lib/hcp/hcp.state</string>
    <string>--socket=/var/run/hcp.sock</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
</dict>
</plist>
EOF
  $SUDO install -m 644 -o root -g wheel "${TMPDIR_HCP}/com.hcp.hcp.plist" "$PLIST"
  $SUDO launchctl bootstrap system "$PLIST" 2>/dev/null || $SUDO launchctl load -w "$PLIST"
fi

echo "Installed hcp successfully."

if [ -n "${HCP_LOGIN_SERVER:-}" ] || [ -n "${HCP_AUTHKEY:-}" ]; then
  set -- up
  [ -n "${HCP_LOGIN_SERVER:-}" ] && set -- "$@" "--login-server=${HCP_LOGIN_SERVER}"
  [ -n "${HCP_AUTHKEY:-}" ] && set -- "$@" "--authkey=${HCP_AUTHKEY}"
  [ -n "${HCP_HOSTNAME:-}" ] && set -- "$@" "--hostname=${HCP_HOSTNAME}"
  $SUDO /usr/local/bin/hcp-cli "$@"
else
  echo "Next: sudo hcp-cli up --login-server=https://<control-server-url>"
fi
