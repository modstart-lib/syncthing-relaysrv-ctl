#!/bin/bash

# Syncthing Relay Server 自动部署脚本
# 版本: v2.0.13

set -e

VERSION="v2.0.13"
INSTALL_DIR="/usr/local/bin"
SERVICE_NAME="syncthing-relaysrv"
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
CONFIG_DIR="/etc/${SERVICE_NAME}"
CONFIG_FILE="${CONFIG_DIR}/config"
LOG_DIR="/var/log/${SERVICE_NAME}"

# 颜色输出
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# 打印信息
print_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

print_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

print_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

# 检查是否为 root 用户
check_root() {
    if [ "$EUID" -ne 0 ]; then
        print_error "Please run this script with root privileges (use sudo)"
        exit 1
    fi
}

# 检测系统架构
detect_arch() {
    local arch=$(uname -m)
    case $arch in
        x86_64)
            echo "amd64"
            ;;
        aarch64|arm64)
            echo "arm64"
            ;;
        armv7l)
            echo "arm"
            ;;
        i386|i686)
            echo "386"
            ;;
        *)
            print_error "Unsupported architecture: $arch"
            exit 1
            ;;
    esac
}

# 检测操作系统
detect_os() {
    if [ -f /etc/os-release ]; then
        . /etc/os-release
        echo $ID
    else
        print_error "Unable to detect operating system"
        exit 1
    fi
}

# 安装依赖
install_dependencies() {
    local os=$(detect_os)
    print_info "Detected operating system: $os"
    
    case $os in
        ubuntu|debian)
            print_info "Updating package list..."
            apt-get update -qq || print_warning "apt-get update failed, will try to continue installation..."
            apt-get install -y wget curl tar systemd || print_error "Failed to install dependencies"
            ;;
        centos|rhel|fedora|rocky|almalinux)
            if command -v dnf &> /dev/null; then
                dnf install -y wget curl tar systemd || print_error "Failed to install dependencies"
            else
                yum install -y wget curl tar systemd || print_error "Failed to install dependencies"
            fi
            ;;
        arch|manjaro)
            pacman -Sy --noconfirm wget curl tar systemd || print_error "Failed to install dependencies"
            ;;
        opensuse*)
            zypper install -y wget curl tar systemd || print_error "Failed to install dependencies"
            ;;
        alpine)
            apk add --no-cache wget curl tar openrc || print_error "Failed to install dependencies"
            ;;
        *)
            print_warning "Unrecognized system: $os, trying to continue..."
            ;;
    esac
    
    # 验证关键工具是否可用
    if ! command -v wget &> /dev/null && ! command -v curl &> /dev/null; then
        print_error "Neither wget nor curl is available, cannot download files"
        exit 1
    fi
}

# 下载并安装 relaysrv
download_and_install() {
    local arch=$(detect_arch)
    local base_url="https://github.com/syncthing/relaysrv/releases/download/${VERSION}/strelaysrv-linux-${arch}-${VERSION}.tar.gz"
    local download_url="$base_url"
    local tmp_dir=$(mktemp -d)
    
    print_info "Detected system architecture: $arch"
    
    # 询问是否使用中国大陆加速
    echo ""
    read -p "Use China mainland acceleration mirror? (y/N): " -n 1 -r
    echo ""
    if [[ $REPLY =~ ^[Yy]$ ]]; then
        download_url="https://gh-proxy.org/${base_url}"
        print_info "Using China mainland acceleration: gh-proxy.org"
    fi
    
    print_info "Downloading relaysrv ${VERSION}..."
    print_info "Download URL: $download_url"
    echo ""
    
    cd "$tmp_dir"
    
    # 优先使用 wget，如果失败则尝试 curl
    if command -v wget &> /dev/null; then
        if ! wget --progress=bar:force "$download_url" -O relaysrv.tar.gz 2>&1; then
            print_error "Download failed, please check network connection or version number"
            rm -rf "$tmp_dir"
            exit 1
        fi
    elif command -v curl &> /dev/null; then
        if ! curl -L --progress-bar -o relaysrv.tar.gz "$download_url"; then
            print_error "Download failed, please check network connection or version number"
            rm -rf "$tmp_dir"
            exit 1
        fi
    else
        print_error "Neither wget nor curl is available, cannot download files"
        rm -rf "$tmp_dir"
        exit 1
    fi
    echo ""
    
    print_info "Extracting files..."
    tar -xzf relaysrv.tar.gz
    
    # 查找 strelaysrv 二进制文件（可能在子目录中）
    local binary=$(find . -name "strelaysrv" -type f | head -n 1)
    if [ -z "$binary" ]; then
        print_error "strelaysrv binary file not found"
        rm -rf "$tmp_dir"
        exit 1
    fi
    
    print_info "Installing to ${INSTALL_DIR}..."
    chmod +x "$binary"
    cp "$binary" "${INSTALL_DIR}/strelaysrv"
    # 创建符号链接以便使用 relaysrv 命令
    ln -sf "${INSTALL_DIR}/strelaysrv" "${INSTALL_DIR}/relaysrv"
    
    cd - > /dev/null
    rm -rf "$tmp_dir"
    
    print_info "relaysrv installation completed"
}

# 创建配置文件
create_config() {
    local token=$1
    local port=$2
    
    mkdir -p "$CONFIG_DIR"
    mkdir -p "$LOG_DIR"
    
    cat > "$CONFIG_FILE" <<EOF
# Syncthing Relay Server Configuration
# Token: $token
# Listen Port: $port
TOKEN="$token"
PORT="$port"
EOF
    
    chmod 600 "$CONFIG_FILE"
    print_info "Configuration file created: $CONFIG_FILE"
}

# 创建 systemd 服务
create_systemd_service() {
    print_info "Creating systemd service..."
    
    cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=Syncthing Relay Server
Documentation=https://github.com/syncthing/relaysrv
After=network.target

[Service]
Type=simple
User=root
WorkingDirectory=${CONFIG_DIR}
EnvironmentFile=$CONFIG_FILE
ExecStart=${INSTALL_DIR}/strelaysrv -pools="" -provided-by="syncthing-relaysrv" -listen=:\${PORT} \${TOKEN:+-token=\$TOKEN}
Restart=always
RestartSec=10
StandardOutput=journal
StandardError=journal

# 安全设置
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=${CONFIG_DIR}

[Install]
WantedBy=multi-user.target
EOF
    
    chmod 644 "$SERVICE_FILE"
    print_info "systemd service file created: $SERVICE_FILE"
}

# 创建 OpenRC 服务（Alpine Linux）
create_openrc_service() {
    print_info "Creating OpenRC service..."
    
    cat > "/etc/init.d/${SERVICE_NAME}" <<EOF
#!/sbin/openrc-run

name="Syncthing Relay Server"
description="Syncthing Relay Server"
command="${INSTALL_DIR}/strelaysrv"
command_args="-pools=\"\" -provided-by=\"syncthing-relaysrv\""
command_background=true
pidfile="/run/${SERVICE_NAME}.pid"

depend() {
    need net
    after firewall
}

start_pre() {
    if [ -f "$CONFIG_FILE" ]; then
        . "$CONFIG_FILE"
        if [ -n "\$PORT" ]; then
            command_args="\$command_args -listen=:\$PORT"
        fi
        if [ -n "\$TOKEN" ]; then
            command_args="\$command_args -token=\$TOKEN"
        fi
    fi
    mkdir -p "$LOG_DIR"
}
EOF
    
    chmod +x "/etc/init.d/${SERVICE_NAME}"
    print_info "OpenRC service file created"
}

# 启动服务
start_service() {
    if command -v systemctl &> /dev/null; then
        print_info "Reloading systemd configuration..."
        systemctl daemon-reload
        
        print_info "Enabling service auto-start..."
        systemctl enable "$SERVICE_NAME"
        
        print_info "Starting service..."
        systemctl start "$SERVICE_NAME"
        
        sleep 2
        
        if systemctl is-active --quiet "$SERVICE_NAME"; then
            print_info "Service started successfully!"
            systemctl status "$SERVICE_NAME" --no-pager
        else
            print_error "Service failed to start, check logs: journalctl -u $SERVICE_NAME -n 50"
            exit 1
        fi
    elif command -v rc-service &> /dev/null; then
        print_info "Enabling service auto-start..."
        rc-update add "$SERVICE_NAME" default
        
        print_info "Starting service..."
        rc-service "$SERVICE_NAME" start
        
        print_info "Service started successfully!"
    else
        print_error "No supported service manager found (systemd or OpenRC)"
        exit 1
    fi
}

# 安装函数
install() {
    print_info "Starting installation of Syncthing Relay Server ${VERSION}..."
    
    check_root
    
    # 检查是否已安装
    if systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
        print_warning "Service is already running"
        read -p "Do you want to reinstall? (y/N): " -n 1 -r
        echo
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            print_info "Installation cancelled"
            exit 0
        fi
        print_info "Stopping existing service..."
        systemctl stop "$SERVICE_NAME" || true
    fi
    
    # 获取 token
    read -p "Enter relay token (leave empty to auto-generate): " token
    
    # 如果 token 为空，生成随机 token
    if [ -z "$token" ]; then
        token=$(openssl rand -hex 16 2>/dev/null || cat /dev/urandom | tr -dc 'a-zA-Z0-9' | fold -w 32 | head -n 1)
        print_info "Auto-generated token: $token"
    fi
    
    # 获取端口
    read -p "Enter listen port (default: 22067): " port
    
    # 如果端口为空，使用默认值
    if [ -z "$port" ]; then
        port="22067"
        print_info "Using default port: $port"
    fi
    
    # 安装依赖
    install_dependencies
    
    # 下载并安装
    download_and_install
    
    # 创建配置
    create_config "$token" "$port"
    
    # 创建服务
    if command -v systemctl &> /dev/null; then
        create_systemd_service
    elif command -v rc-service &> /dev/null; then
        create_openrc_service
    else
        print_error "No supported service manager found (systemd or OpenRC)"
        exit 1
    fi
    
    # 启动服务
    start_service
    
    print_info "=========================================="
    print_info "Installation completed!"
    print_info "=========================================="
    print_info "Service name: $SERVICE_NAME"
    print_info "Binary file: ${INSTALL_DIR}/strelaysrv"
    print_info "Config directory: $CONFIG_DIR"
    print_info "Log directory: $LOG_DIR"
    print_info "Listen port: $port"
    print_info "Token: $token"
    print_info ""
    print_info "Common commands:"
    if command -v systemctl &> /dev/null; then
        print_info "  Check status: systemctl status $SERVICE_NAME"
        print_info "  View logs: journalctl -u $SERVICE_NAME -f"
        print_info "  Restart service: systemctl restart $SERVICE_NAME"
        print_info "  Stop service: systemctl stop $SERVICE_NAME"
    else
        print_info "  Check status: rc-service $SERVICE_NAME status"
        print_info "  Restart service: rc-service $SERVICE_NAME restart"
        print_info "  Stop service: rc-service $SERVICE_NAME stop"
    fi
    print_info "=========================================="
}

# 卸载函数
uninstall() {
    print_info "Starting uninstallation of Syncthing Relay Server..."
    
    check_root
    
    # 停止服务
    if command -v systemctl &> /dev/null; then
        if systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
            print_info "Stopping service..."
            systemctl stop "$SERVICE_NAME"
        fi
        
        if systemctl is-enabled --quiet "$SERVICE_NAME" 2>/dev/null; then
            print_info "Disabling service..."
            systemctl disable "$SERVICE_NAME"
        fi
        
        if [ -f "$SERVICE_FILE" ]; then
            print_info "Removing systemd service file..."
            rm -f "$SERVICE_FILE"
            systemctl daemon-reload
        fi
    elif command -v rc-service &> /dev/null; then
        print_info "Stopping service..."
        rc-service "$SERVICE_NAME" stop 2>/dev/null || true
        
        print_info "Disabling service..."
        rc-update del "$SERVICE_NAME" default 2>/dev/null || true
        
        if [ -f "/etc/init.d/${SERVICE_NAME}" ]; then
            print_info "Removing OpenRC service file..."
            rm -f "/etc/init.d/${SERVICE_NAME}"
        fi
    fi
    
    # 删除二进制文件
    if [ -f "${INSTALL_DIR}/strelaysrv" ]; then
        print_info "Removing binary files..."
        rm -f "${INSTALL_DIR}/strelaysrv"
        rm -f "${INSTALL_DIR}/relaysrv"  # 删除符号链接
    fi
    
    # 删除配置文件和日志
    read -p "Delete configuration files and logs? (y/N): " -n 1 -r
    echo
    if [[ $REPLY =~ ^[Yy]$ ]]; then
        if [ -d "$CONFIG_DIR" ]; then
            print_info "Removing configuration directory..."
            rm -rf "$CONFIG_DIR"
        fi
        
        if [ -d "$LOG_DIR" ]; then
            print_info "Removing log directory..."
            rm -rf "$LOG_DIR"
        fi
    else
        print_info "Keeping configuration files and logs"
    fi
    
    print_info "=========================================="
    print_info "Uninstallation completed!"
    print_info "=========================================="
    print_info "Script itself not deleted: $0"
    print_info "To delete the script, run manually: rm $0"
    print_info "=========================================="
}

# 显示使用说明
show_usage() {
    cat <<EOF
Syncthing Relay Server 部署脚本 ${VERSION}

用法: $0 [命令]

命令:
  install     安装并启动 Syncthing Relay Server
  uninstall   卸载 Syncthing Relay Server（保留脚本本身）
  help        显示此帮助信息

示例:
  sudo $0 install
  sudo $0 uninstall

EOF
}

# 主函数
main() {
    case "${1:-}" in
        install)
            install
            ;;
        uninstall)
            uninstall
            ;;
        help|--help|-h)
            show_usage
            ;;
        *)
            show_usage
            exit 1
            ;;
    esac
}

main "$@"
