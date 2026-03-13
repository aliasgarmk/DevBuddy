#!/usr/bin/env bash
# DevBuddy installer for macOS and Linux
# Usage: bash install.sh
set -e

BINARY_NAME="devbuddy"
INSTALL_DIR="/usr/local/bin"
CONFIG_DIR="$HOME/.config/devbuddy"

# ── Colours ───────────────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; BOLD='\033[1m'; NC='\033[0m'

step()    { echo -e "\n${BLUE}${BOLD}==> $1${NC}"; }
ok()      { echo -e "  ${GREEN}✓${NC}  $1"; }
warn()    { echo -e "  ${YELLOW}!${NC}  $1"; }
die()     { echo -e "  ${RED}✗${NC}  $1"; exit 1; }

echo -e "\n${BOLD}DevBuddy Installer${NC}"
echo    "────────────────────"

# ── Detect platform ───────────────────────────────────────────────────────────
OS="$(uname -s | tr '[:upper:]' '[:lower:]')"
ARCH="$(uname -m)"
case "$ARCH" in
  x86_64)       ARCH="amd64" ;;
  arm64|aarch64) ARCH="arm64" ;;
  *) die "Unsupported architecture: $ARCH" ;;
esac
echo -e "  Platform: ${BOLD}${OS}/${ARCH}${NC}"

# ── Install Go if missing ─────────────────────────────────────────────────────
install_go() {
  step "Installing Go"

  if [[ "$OS" == "darwin" ]]; then
    if command -v brew &>/dev/null; then
      brew install go
    else
      die "Homebrew not found. Install it first (https://brew.sh) then re-run."
    fi

  elif [[ "$OS" == "linux" ]]; then
    if   command -v apt-get &>/dev/null; then sudo apt-get update -qq && sudo apt-get install -y golang-go
    elif command -v dnf     &>/dev/null; then sudo dnf  install -y golang
    elif command -v yum     &>/dev/null; then sudo yum  install -y golang
    elif command -v pacman  &>/dev/null; then sudo pacman -S --noconfirm go
    elif command -v zypper  &>/dev/null; then sudo zypper install -y go
    else
      # Fallback: download directly from go.dev
      GO_VER="1.23.4"
      TARBALL="go${GO_VER}.${OS}-${ARCH}.tar.gz"
      TMPFILE="/tmp/${TARBALL}"
      step "Downloading Go ${GO_VER} from go.dev"
      curl -fsSL "https://go.dev/dl/${TARBALL}" -o "$TMPFILE"
      sudo rm -rf /usr/local/go
      sudo tar -C /usr/local -xzf "$TMPFILE"
      rm -f "$TMPFILE"
      export PATH="$PATH:/usr/local/go/bin"
      # Persist for future shells
      PROFILE="$HOME/.profile"
      grep -qF '/usr/local/go/bin' "$PROFILE" 2>/dev/null \
        || echo 'export PATH=$PATH:/usr/local/go/bin' >> "$PROFILE"
      ok "Go installed to /usr/local/go"
    fi
  else
    die "Unsupported OS: $OS"
  fi
}

step "Checking for Go"
if ! command -v go &>/dev/null; then
  # Try common install paths before giving up
  for p in /usr/local/go/bin /opt/homebrew/bin; do
    [[ -x "$p/go" ]] && export PATH="$PATH:$p" && break
  done
fi

if ! command -v go &>/dev/null; then
  warn "Go not found"
  install_go
  command -v go &>/dev/null || die "Go still not found. Install manually: https://go.dev/dl/"
fi
ok "$(go version)"

# ── Build ─────────────────────────────────────────────────────────────────────
step "Building DevBuddy"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

go build -ldflags="-s -w" -o "$BINARY_NAME" .
ok "Binary built: $SCRIPT_DIR/$BINARY_NAME"

# ── Install binary ────────────────────────────────────────────────────────────
step "Installing binary to $INSTALL_DIR"
mkdir -p "$CONFIG_DIR"

if [[ -w "$INSTALL_DIR" ]]; then
  cp "$BINARY_NAME" "$INSTALL_DIR/$BINARY_NAME"
else
  sudo cp "$BINARY_NAME" "$INSTALL_DIR/$BINARY_NAME"
fi
ok "Installed: $INSTALL_DIR/$BINARY_NAME"

# ── Optional: run as a background service ────────────────────────────────────
echo ""
read -r -p "  Set up DevBuddy as a background service (starts on login)? [y/N] " WANT_SERVICE
WANT_SERVICE="${WANT_SERVICE,,}"

if [[ "$WANT_SERVICE" == "y" || "$WANT_SERVICE" == "yes" ]]; then

  if [[ "$OS" == "darwin" ]]; then
    # ── macOS launchd ──────────────────────────────────────────────────────
    PLIST_DIR="$HOME/Library/LaunchAgents"
    PLIST_FILE="$PLIST_DIR/com.devbuddy.plist"
    mkdir -p "$PLIST_DIR"

    cat > "$PLIST_FILE" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>             <string>com.devbuddy</string>
  <key>ProgramArguments</key>
  <array>
    <string>${INSTALL_DIR}/${BINARY_NAME}</string>
  </array>
  <key>WorkingDirectory</key>  <string>${CONFIG_DIR}</string>
  <key>RunAtLoad</key>         <true/>
  <key>KeepAlive</key>         <true/>
  <key>StandardOutPath</key>   <string>${CONFIG_DIR}/devbuddy.log</string>
  <key>StandardErrorPath</key> <string>${CONFIG_DIR}/devbuddy.log</string>
</dict>
</plist>
EOF
    # Unload any previous version, then load
    launchctl unload "$PLIST_FILE" 2>/dev/null || true
    launchctl load   "$PLIST_FILE"
    ok "LaunchAgent installed — DevBuddy will start at login"
    ok "Logs: $CONFIG_DIR/devbuddy.log"

  elif [[ "$OS" == "linux" ]]; then
    # ── Linux systemd (user) ───────────────────────────────────────────────
    if systemctl --user status &>/dev/null 2>&1 || systemctl --user list-units &>/dev/null 2>&1; then
      SERVICE_DIR="$HOME/.config/systemd/user"
      mkdir -p "$SERVICE_DIR"

      cat > "$SERVICE_DIR/devbuddy.service" <<EOF
[Unit]
Description=DevBuddy Local Port Router
After=network.target

[Service]
ExecStart=${INSTALL_DIR}/${BINARY_NAME}
WorkingDirectory=${CONFIG_DIR}
Restart=always
RestartSec=5

[Install]
WantedBy=default.target
EOF
      systemctl --user daemon-reload
      systemctl --user enable devbuddy
      systemctl --user start  devbuddy
      ok "systemd user service enabled — DevBuddy will start at login"
      ok "Status: systemctl --user status devbuddy"
    else
      warn "systemd user session unavailable. Run 'devbuddy' manually or configure your init system."
    fi
  fi

  # Start immediately if service setup succeeded
  echo ""
  read -r -p "  Start DevBuddy now? [Y/n] " START_NOW
  START_NOW="${START_NOW,,}"
  if [[ "$START_NOW" != "n" && "$START_NOW" != "no" ]]; then
    "$INSTALL_DIR/$BINARY_NAME" &
    disown
    ok "DevBuddy started (PID $!)"
  fi

else
  echo ""
  read -r -p "  Start DevBuddy now? [Y/n] " START_NOW
  START_NOW="${START_NOW,,}"
  if [[ "$START_NOW" != "n" && "$START_NOW" != "no" ]]; then
    "$INSTALL_DIR/$BINARY_NAME" &
    disown
    ok "DevBuddy started (PID $!)"
  fi
fi

# ── Done ──────────────────────────────────────────────────────────────────────
echo ""
echo -e "${GREEN}${BOLD}  DevBuddy installed successfully!${NC}"
echo ""
echo "  Run:        devbuddy"
echo "  Custom port: devbuddy -port 9000"
echo "  Web UI:     http://localhost:7000/__devbuddy__/"
echo "  Config:     $CONFIG_DIR/devbuddy.json"
echo ""
