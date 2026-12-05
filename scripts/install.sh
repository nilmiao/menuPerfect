#!/usr/bin/env bash
# 一行安装：克隆源码、构建、安装到 /Applications/MenuPerfect.app 并启动。
#   curl -fsSL https://raw.githubusercontent.com/nilmiao/menuPerfect/main/scripts/install.sh | bash
# 前置：Apple 芯片 Mac、macOS 14+、已安装 Xcode 或命令行工具（xcode-select --install）。
# 重复运行即升级。
#
# 签名：没有本机证书时用 ad-hoc 签名，能用，但每次重新安装后系统会把它当成新应用，
# 需要在 系统设置 → 隐私与安全性 → 辅助功能 里把 MenuPerfect 关掉再打开一次。
# 想让升级后授权不失效，安装前先跑一次 scripts/create-signing-cert.sh（会往你的登录钥匙串导入一个只用于本机签名的自签名证书，需要你确认）。
#
# 环境变量（给测试用）：MP_REPO=<git 地址或本地路径>，MP_BUILD_ONLY=1 只构建不安装不启动。
set -euo pipefail

REPO="${MP_REPO:-https://github.com/nilmiao/menuPerfect.git}"

[[ "$(uname -m)" == "arm64" ]] || { echo "需要 Apple 芯片（arm64）的 Mac"; exit 1; }
MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
(( MAJOR >= 14 )) || { echo "需要 macOS 14 或更高，当前 $(sw_vers -productVersion)"; exit 1; }
command -v swift >/dev/null || { echo "缺少 Swift：先运行 xcode-select --install，装完再跑本脚本"; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
git clone --depth 1 "$REPO" "$WORK/menuPerfect"

if [[ "${MP_BUILD_ONLY:-}" == "1" ]]; then
  "$WORK/menuPerfect/scripts/build.sh"
  echo "仅构建（MP_BUILD_ONLY=1）：产物在临时目录，脚本结束即删除"
  exit 0
fi

"$WORK/menuPerfect/scripts/build.sh" --install
# 下载来的源码在本机构建，产物不带隔离标记；保险起见清一次
xattr -dr com.apple.quarantine /Applications/MenuPerfect.app 2>/dev/null || true
echo
echo "已安装并启动。菜单栏右侧出现箭头即成功。"
echo "首次使用：设置窗口会自动打开，点「去授权」，在 辅助功能 里打开 MenuPerfect，然后退出并重新打开一次 MenuPerfect（排序需要）。"
