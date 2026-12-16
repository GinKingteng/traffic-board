#!/bin/zsh
# 卸载：停止菜单栏客户端、移除开机自启；数据保留
# 正常做法是先点菜单栏 ⇅ →「退出流量看板」；这里再兜底强制停止
LABEL="com.liuliangkanban.app"
pkill -f "流量看板.app/Contents/MacOS/TrafficBoard" >/dev/null 2>&1
launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
echo "已停止客户端并移除开机自启（菜单栏 ⇅ 图标会消失）。"
echo "数据保留在：~/Library/Application Support/流量看板/"
echo "现在可以把「流量看板」拖进废纸篓了。"
