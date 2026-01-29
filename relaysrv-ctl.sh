#!/bin/bash

# Syncthing Relay Server 自动部署脚本
# 版本: v2.0.13

set -e

VERSION="v2.0.13"
INSTALL_DIR="/usr/local/bin"
SERVICE_NAME="rsyncthing-relaysrv"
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
        print_error "请使用 root 权限运行此脚本（使用 sudo）"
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
            print_error "不支持的架构: $arch"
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
        print_error "无法检测操作系统"
        exit 1
    fi
}

# 安装依赖
install_dependencies() {
    local os=$(detect_os)
    print_info "检测到操作系统: $os"
    
    case $os in
        ubuntu|debian)
            print_info "更新软件包列表..."
            apt-get update -qq || print_warning "apt-get update 失败，将尝试继续安装..."
            apt-get install -y wget curl tar systemd || print_error "依赖安装失败"
            ;;
        centos|rhel|fedora|rocky|almalinux)
            if command -v dnf &> /dev/null; then
                dnf install -y wget curl tar systemd || print_error "依赖安装失败"
            else
                yum install -y wget curl tar systemd || print_error "依赖安装失败"
            fi
            ;;
        arch|manjaro)
            pacman -Sy --noconfirm wget curl tar systemd || print_error "依赖安装失败"
            ;;
        opensuse*)
            zypper install -y wget curl tar systemd || print_error "依赖安装失败"
            ;;
        alpine)
            apk add --no-cache wget curl tar openrc || print_error "依赖安装失败"
            ;;
        *)
            print_warning "未识别的系统: $os，尝试继续..."
            ;;
    esac
    
    # 验证关键工具是否可用
    if ! command -v wget &> /dev/null && ! command -v curl &> /dev/null; then
        print_error "wget 和 curl 都不可用，无法下载文件"
        exit 1
    fi
}

# 下载并安装 relaysrv
download_and_install() {
    local arch=$(detect_arch)
    local download_url="https://github.com/syncthing/relaysrv/releases/download/${VERSION}/strelaysrv-linux-${arch}-${VERSION}.tar.gz"
    local tmp_dir=$(mktemp -d)
    
    print_info "检测到系统架构: $arch"
    print_info "开始下载 relaysrv ${VERSION}..."
    print_info "下载地址: $download_url"
    
    cd "$tmp_dir"
    
    # 优先使用 wget，如果失败则尝试 curl
    if command -v wget &> /dev/null; then
        if ! wget -q --show-progress "$download_url" -O relaysrv.tar.gz; then
            print_error "下载失败，请检查网络连接或版本号"
            rm -rf "$tmp_dir"
            exit 1
        fi
    elif command -v curl &> /dev/null; then
        if ! curl -L -o relaysrv.tar.gz "$download_url"; then
            print_error "下载失败，请检查网络连接或版本号"
            rm -rf "$tmp_dir"
            exit 1
        fi
    else
        print_error "wget 和 curl 都不可用，无法下载文件"
        rm -rf "$tmp_dir"
        exit 1
    fi
    
    print_info "解压文件..."
    tar -xzf relaysrv.tar.gz
    
    # 查找 strelaysrv 二进制文件（可能在子目录中）
    local binary=$(find . -name "strelaysrv" -type f | head -n 1)
    if [ -z "$binary" ]; then
        print_error "未找到 strelaysrv 二进制文件"
        rm -rf "$tmp_dir"
        exit 1
    fi
    
    print_info "安装到 ${INSTALL_DIR}..."
    chmod +x "$binary"
    cp "$binary" "${INSTALL_DIR}/strelaysrv"
    # 创建符号链接以便使用 relaysrv 命令
    ln -sf "${INSTALL_DIR}/strelaysrv" "${INSTALL_DIR}/relaysrv"
    
    cd - > /dev/null
    rm -rf "$tmp_dir"
    
    print_info "relaysrv 安装完成"
}

# 创建配置文件
create_config() {
    local token=$1
    
    mkdir -p "$CONFIG_DIR"
    mkdir -p "$LOG_DIR"
    
    cat > "$CONFIG_FILE" <<EOF
# Syncthing Relay Server Configuration
# Token: $token
TOKEN="$token"
EOF
    
    chmod 600 "$CONFIG_FILE"
    print_info "配置文件已创建: $CONFIG_FILE"
}

# 创建 systemd 服务
create_systemd_service() {
    print_info "创建 systemd 服务..."
    
    cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=Syncthing Relay Server
Documentation=https://github.com/syncthing/relaysrv
After=network.target

[Service]
Type=simple
User=root
EnvironmentFile=$CONFIG_FILE
ExecStart=${INSTALL_DIR}/strelaysrv -pools="" -provided-by="rsyncthing-relaysrv" \${TOKEN:+-token=\$TOKEN}
Restart=always
RestartSec=10
StandardOutput=append:${LOG_DIR}/relaysrv.log
StandardError=append:${LOG_DIR}/relaysrv-error.log

# 安全设置
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=${LOG_DIR}

[Install]
WantedBy=multi-user.target
EOF
    
    chmod 644 "$SERVICE_FILE"
    print_info "systemd 服务文件已创建: $SERVICE_FILE"
}

# 创建 OpenRC 服务（Alpine Linux）
create_openrc_service() {
    print_info "创建 OpenRC 服务..."
    
    cat > "/etc/init.d/${SERVICE_NAME}" <<EOF
#!/sbin/openrc-run

name="Syncthing Relay Server"
description="Syncthing Relay Server"
command="${INSTALL_DIR}/strelaysrv"
command_args="-pools=\"\" -provided-by=\"rsyncthing-relaysrv\""
command_background=true
pidfile="/run/${SERVICE_NAME}.pid"

depend() {
    need net
    after firewall
}

start_pre() {
    if [ -f "$CONFIG_FILE" ]; then
        . "$CONFIG_FILE"
        if [ -n "\$TOKEN" ]; then
            command_args="\$command_args -token=\$TOKEN"
        fi
    fi
    mkdir -p "$LOG_DIR"
}
EOF
    
    chmod +x "/etc/init.d/${SERVICE_NAME}"
    print_info "OpenRC 服务文件已创建"
}

# 启动服务
start_service() {
    if command -v systemctl &> /dev/null; then
        print_info "重载 systemd 配置..."
        systemctl daemon-reload
        
        print_info "启用服务开机自启..."
        systemctl enable "$SERVICE_NAME"
        
        print_info "启动服务..."
        systemctl start "$SERVICE_NAME"
        
        sleep 2
        
        if systemctl is-active --quiet "$SERVICE_NAME"; then
            print_info "服务启动成功！"
            systemctl status "$SERVICE_NAME" --no-pager
        else
            print_error "服务启动失败，请查看日志: journalctl -u $SERVICE_NAME -n 50"
            exit 1
        fi
    elif command -v rc-service &> /dev/null; then
        print_info "启用服务开机自启..."
        rc-update add "$SERVICE_NAME" default
        
        print_info "启动服务..."
        rc-service "$SERVICE_NAME" start
        
        print_info "服务启动成功！"
    else
        print_error "未找到支持的服务管理器（systemd 或 OpenRC）"
        exit 1
    fi
}

# 安装函数
install() {
    print_info "开始安装 Syncthing Relay Server ${VERSION}..."
    
    check_root
    
    # 检查是否已安装
    if systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
        print_warning "服务已在运行中"
        read -p "是否要重新安装？(y/N): " -n 1 -r
        echo
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            print_info "取消安装"
            exit 0
        fi
        print_info "停止现有服务..."
        systemctl stop "$SERVICE_NAME" || true
    fi
    
    # 获取 token
    read -p "请输入 relay token (留空则不使用 token): " token
    
    # 安装依赖
    install_dependencies
    
    # 下载并安装
    download_and_install
    
    # 创建配置
    create_config "$token"
    
    # 创建服务
    if command -v systemctl &> /dev/null; then
        create_systemd_service
    elif command -v rc-service &> /dev/null; then
        create_openrc_service
    else
        print_error "未找到支持的服务管理器（systemd 或 OpenRC）"
        exit 1
    fi
    
    # 启动服务
    start_service
    
    print_info "=========================================="
    print_info "安装完成！"
    print_info "=========================================="
    print_info "服务名称: $SERVICE_NAME"
    print_info "二进制文件: ${INSTALL_DIR}/strelaysrv"
    print_info "配置目录: $CONFIG_DIR"
    print_info "日志目录: $LOG_DIR"
    print_info ""
    print_info "常用命令:"
    if command -v systemctl &> /dev/null; then
        print_info "  查看状态: systemctl status $SERVICE_NAME"
        print_info "  查看日志: journalctl -u $SERVICE_NAME -f"
        print_info "  重启服务: systemctl restart $SERVICE_NAME"
        print_info "  停止服务: systemctl stop $SERVICE_NAME"
    else
        print_info "  查看状态: rc-service $SERVICE_NAME status"
        print_info "  重启服务: rc-service $SERVICE_NAME restart"
        print_info "  停止服务: rc-service $SERVICE_NAME stop"
    fi
    print_info "=========================================="
}

# 卸载函数
uninstall() {
    print_info "开始卸载 Syncthing Relay Server..."
    
    check_root
    
    # 停止服务
    if command -v systemctl &> /dev/null; then
        if systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
            print_info "停止服务..."
            systemctl stop "$SERVICE_NAME"
        fi
        
        if systemctl is-enabled --quiet "$SERVICE_NAME" 2>/dev/null; then
            print_info "禁用服务..."
            systemctl disable "$SERVICE_NAME"
        fi
        
        if [ -f "$SERVICE_FILE" ]; then
            print_info "删除 systemd 服务文件..."
            rm -f "$SERVICE_FILE"
            systemctl daemon-reload
        fi
    elif command -v rc-service &> /dev/null; then
        print_info "停止服务..."
        rc-service "$SERVICE_NAME" stop 2>/dev/null || true
        
        print_info "禁用服务..."
        rc-update del "$SERVICE_NAME" default 2>/dev/null || true
        
        if [ -f "/etc/init.d/${SERVICE_NAME}" ]; then
            print_info "删除 OpenRC 服务文件..."
            rm -f "/etc/init.d/${SERVICE_NAME}"
        fi
    fi
    
    # 删除二进制文件
    if [ -f "${INSTALL_DIR}/strelaysrv" ]; then
        print_info "删除二进制文件..."
        rm -f "${INSTALL_DIR}/strelaysrv"
        rm -f "${INSTALL_DIR}/relaysrv"  # 删除符号链接
    fi
    
    # 删除配置文件和日志
    read -p "是否删除配置文件和日志？(y/N): " -n 1 -r
    echo
    if [[ $REPLY =~ ^[Yy]$ ]]; then
        if [ -d "$CONFIG_DIR" ]; then
            print_info "删除配置目录..."
            rm -rf "$CONFIG_DIR"
        fi
        
        if [ -d "$LOG_DIR" ]; then
            print_info "删除日志目录..."
            rm -rf "$LOG_DIR"
        fi
    else
        print_info "保留配置文件和日志"
    fi
    
    print_info "=========================================="
    print_info "卸载完成！"
    print_info "=========================================="
    print_info "脚本本身未删除: $0"
    print_info "如需删除脚本，请手动执行: rm $0"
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
