#!/bin/zsh
# 卸载：停止菜单栏客户端、移除开机自启；数据保留
# 正常做法是先真正退出：菜单栏「⋯」→「退出流光拾账」，或主窗口「设置 → 退出」；这里再兜底停止。
LABEL="com.liuliangkanban.app"
pkill -x TrafficBoard >/dev/null 2>&1
pkill -f "流光启动台.app/Contents/MacOS/LauncherEntry" >/dev/null 2>&1
launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
echo "已停止「流光拾账」与「流光启动台」，并移除开机自启（菜单栏里的流量、网速、日历、流光菜单会一起消失）。"
echo "数据保留在：~/Library/Application Support/流量看板/"
echo "现在可以把「流光拾账」拖进废纸篓了。"
