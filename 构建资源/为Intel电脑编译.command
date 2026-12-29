#!/bin/zsh
# 仅当这台 Mac 是 Intel 处理器时需要运行一次：用 App 内附带的完整源码重建 x86_64 原生程序。
# 主程序与程序坞里的「流光启动台」入口都会重建；不需要联网，不改任何数据。
APP="/Applications/流光拾账.app"
RES="$APP/Contents/Resources"
if [ ! -d "$APP" ]; then
  echo "没找到「流光拾账」，请先把「流光拾账」拖进「应用程序」文件夹，再运行本脚本。"
  exit 1
fi
if [ ! -f "$RES/main.swift" ] || [ ! -f "$RES/UsageCore.swift" ] || [ ! -f "$RES/QuickSwitches.swift" ]; then
  echo "App 内缺少源码，无法为 Intel 重新编译；请使用官方安装包，不要删除 App 里的 Resources。"
  exit 1
fi
if ! /usr/bin/xcode-select -p >/dev/null 2>&1; then
  echo "需要先安装 Xcode 命令行工具：在终端执行 xcode-select --install"
  exit 1
fi

echo "正在为这台 Intel Mac 编译原生程序（含全部扩展模块）…"
SOURCES=("$RES/main.swift" "$RES/UsageCore.swift" "$RES/QuickSwitches.swift")
for f in "$RES"/features/*.swift(N) "$RES"/features/*/*.swift(N); do
  SOURCES+=("$f")
done
if [ ${#SOURCES} -le 3 ]; then
  echo "App 内缺少扩展模块源码（features/*.swift），无法编译；请使用官方安装包。"
  exit 1
fi
/usr/bin/swiftc -swift-version 5 -O -target x86_64-apple-macos12.0 \
  "${SOURCES[@]}" -o /tmp/liuguang_intel 2>/tmp/liuguang_intel_build.log
if [ ! -x /tmp/liuguang_intel ]; then
  echo "编译失败。最近的错误："
  tail -20 /tmp/liuguang_intel_build.log
  echo "请确认已安装 Xcode 命令行工具，并且 macOS 版本为 12 或更高。"
  exit 1
fi

# 先备份旧的通用/arm64 可执行文件，替换失败可以手工恢复。
cp "$APP/Contents/MacOS/TrafficBoard" /tmp/liuguang_old_main 2>/dev/null
cp /tmp/liuguang_intel "$APP/Contents/MacOS/TrafficBoard"
chmod +x "$APP/Contents/MacOS/TrafficBoard"

# 程序坞入口也是独立 App，不重建的话在 Intel 上打不开启动台。
HELPER="$APP/Contents/Library/Helpers/流光启动台.app"
if [ -f "$RES/启动台入口.swift" ] && [ -d "$HELPER/Contents/MacOS" ]; then
  echo "正在为 Intel 编译「流光启动台」入口…"
  /usr/bin/swiftc -swift-version 5 -O -target x86_64-apple-macos12.0 \
    "$RES/启动台入口.swift" -o /tmp/liuguang_intel_entry 2>/tmp/liuguang_intel_entry.log
  if [ -x /tmp/liuguang_intel_entry ]; then
    cp /tmp/liuguang_intel_entry "$HELPER/Contents/MacOS/LauncherEntry"
    chmod +x "$HELPER/Contents/MacOS/LauncherEntry"
  else
    echo "提示：「流光启动台」入口未能编译，主程序已可用；启动台仍可从主程序菜单或快捷键打开。"
  fi
else
  echo "提示：App 内没有启动台入口源码，本次只重建主程序。"
fi

# 替换可执行文件后原签名失效：整包临时签名（ad-hoc），否则 macOS 会拒绝启动。
/usr/bin/codesign --force --deep --sign - "$APP" >/tmp/liuguang_intel_sign.log 2>&1
if /usr/bin/codesign --verify --deep --strict "$APP" >/dev/null 2>&1; then
  echo "签名校验通过。"
else
  echo "提示：临时签名校验未通过，首次打开时可能需要在「系统设置 → 隐私与安全性」里允许。"
fi

echo "编译完成。请先按 ⌘Q 退出正在运行的旧版，再重新双击「流光拾账」。"
echo "首次启动可能重新询问屏幕录制、辅助功能等权限，这是替换可执行文件后的正常现象。"
