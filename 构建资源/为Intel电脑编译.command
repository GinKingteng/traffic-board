#!/bin/zsh
# 仅新电脑是 Intel Mac 时需要运行一次
APP="/Applications/流量看板.app"
SRC="$APP/Contents/Resources/main.swift"
CORE="$APP/Contents/Resources/UsageCore.swift"
if [ ! -f "$SRC" ]; then
  echo "没找到 App，请先把「流量看板」拖进「应用程序」文件夹。"
  exit 1
fi
echo "正在为这台 Intel Mac 编译原生程序…"
/usr/bin/swiftc -swift-version 5 -O -target x86_64-apple-macos12.0 \
  -o /tmp/tb_intel "$SRC" "$CORE" -framework Cocoa -framework WebKit
if [ -x /tmp/tb_intel ]; then
  cp /tmp/tb_intel "$APP/Contents/MacOS/TrafficBoard"
  chmod +x "$APP/Contents/MacOS/TrafficBoard"
  echo "编译完成，现在可以双击「流量看板」了。"
else
  echo "编译失败，请先安装 Xcode 命令行工具：xcode-select --install"
fi
