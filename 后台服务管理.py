#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""流量看板 · 第三方后台服务管理器

只处理「用户已经退出、但后台仍在跑」的非系统必需服务。
做法：launchctl disable（禁止自启/复活）+ bootout（停掉当前进程）。
不删除任何 plist、不卸载任何软件；原始状态写入快照，可精确恢复。

明确不动：Clash Verge（代理正在用）、WPS、Logi Options+ 全系列（含 updater）、搜狗输入法、
Chrome、流量看板自身，以及所有 com.apple.* 系统服务。
"""

import os
import re
import sys
import json
import subprocess
from datetime import datetime

HOME = os.path.expanduser("~")
UID = str(os.getuid())
DIR = os.path.join(HOME, "Library", "Application Support", "流量看板")
STATE = os.path.join(DIR, "后台服务快照.json")
UA = os.path.join(HOME, "Library", "LaunchAgents")
LA = "/Library/LaunchAgents"
LD = "/Library/LaunchDaemons"

# (label, plist 路径, 中文说明)
GUI_SERVICES = [
    ("com.youqu.todesk.desktop",       None,                                              "ToDesk 远程桌面 · 会话代理"),
    ("com.youqu.todesk.client.startup", None,                                           "ToDesk 远程桌面 · 客户端自启"),
    ("com.youqu.todesk.session",       LA + "/com.youqu.todesk.session.plist",         "ToDesk 远程桌面 · 会话服务"),
    ("com.youqu.todesk.startup",       LA + "/com.youqu.todesk.startup.plist",         "ToDesk 远程桌面 · 开机启动"),
    ("com.sangfor.aTrustCore",         LA + "/com.sangfor.aTrustCore.plist",           "aTrust 企业 VPN · 核心插件"),
    ("com.sangfor.aTrustDaemon",       LA + "/com.sangfor.aTrustDaemon.plist",         "aTrust 企业 VPN · 守护"),
    ("com.sangfor.aTrustTray",         LA + "/com.sangfor.aTrustTray.plist",           "aTrust 企业 VPN · 托盘"),
    ("com.tencent.Lemon.trash",        UA + "/com.tencent.Lemon.trash.plist",          "腾讯柠檬清理 · 废纸篓监视"),
    ("com.tencent.LemonMonitor",       LA + "/com.tencent.LemonMonitor.plist",         "腾讯柠檬清理 · 监控"),
    ("netdisk_service",                UA + "/netdisk_service.plist",                  "百度网盘 · 后台同步守护"),
    ("com.adobe.ccxprocess",           LA + "/com.adobe.ccxprocess.plist",             "Adobe · CCX 后台进程"),
    ("com.google.GoogleUpdater.wake",  UA + "/com.google.GoogleUpdater.wake.plist",    "Google · 定时唤醒更新器"),
    ("com.google.keystone.agent",      UA + "/com.google.keystone.agent.plist",        "Google · Keystone 更新代理"),
    ("com.google.keystone.xpcservice", UA + "/com.google.keystone.xpcservice.plist",   "Google · Keystone XPC"),
]

SYSTEM_SERVICES = [
    ("com.youqu.todesk.service",              LD + "/com.youqu.todesk.service.plist",              "ToDesk · 系统级服务（KeepAlive）"),
    ("com.youqu.todesk.UninstallerHelper",    LD + "/com.youqu.todesk.UninstallerHelper.plist",    "ToDesk · 卸载助手"),
    ("com.youqu.todesk.UninstallerWatcher",   LD + "/com.youqu.todesk.UninstallerWatcher.plist",   "ToDesk · 卸载监视"),
    ("com.sangfor.aTrustTunnel",              LD + "/com.sangfor.aTrustTunnel.plist",              "aTrust · VPN 隧道（KeepAlive）"),
    ("com.sangfor.aTrustUninstallMonitor",    LD + "/com.sangfor.aTrustUninstallMonitor.plist",    "aTrust · 卸载监视"),
    ("com.sangfor.limit.maxfiles",            LD + "/com.sangfor.limit.maxfiles.plist",            "aTrust · 文件句柄限制"),
    ("com.tencent.Lemon",                     LD + "/com.tencent.Lemon.plist",                     "腾讯柠檬清理 · 系统守护"),
    ("com.tencent.Lemon.uninstall",           LD + "/com.tencent.Lemon.uninstall.plist",           "腾讯柠檬清理 · 卸载守护"),
    ("com.leigod.helper",                     LD + "/com.leigod.helper.plist",                     "雷神加速器 · 特权助手"),
    ("com.hedge.group.mac.helper",            LD + "/com.hedge.group.mac.helper.plist",            "第三方特权助手（常驻）"),
    ("com.microsoft.autoupdate.helpertool",   LD + "/com.microsoft.autoupdate.helpertool.plist",   "Microsoft · 自动更新助手"),
    ("com.adobe.acc.installer.v2",            LD + "/com.adobe.acc.installer.v2.plist",            "Adobe · 安装器助手"),
]

WATCH_PROCS = [
    "ToDesk_Service", "ToDesk_Session_Proxy", "aTrustAgent", "netdisk_service",
    "LemonDaemon", "LemonMonitor", "CCXProcess", "GoogleUpdater",
    "leigod", "com.hedge.group.mac.helper",
]


def run(args, quiet=True):
    try:
        r = subprocess.run(args, capture_output=True, text=True, timeout=25)
        return r.returncode, r.stdout, r.stderr
    except Exception as e:
        return -1, "", str(e)


def disabled_map(domain):
    """读取某个 launchd 域里显式的 enable/disable 状态。"""
    _, out, _ = run(["launchctl", "print-disabled", domain])
    m = {}
    for label, state in re.findall(r'"([^"]+)"\s*=>\s*(enabled|disabled)', out):
        m[label] = state
    return m


def current_state():
    g = disabled_map("gui/" + UID)
    s = disabled_map("system")
    return {
        "created": datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
        "uid": UID,
        "gui": {l: g.get(l, "enabled") for l, _, _ in GUI_SERVICES},
        "system": {l: s.get(l, "enabled") for l, _, _ in SYSTEM_SERVICES},
    }


def save_snapshot():
    os.makedirs(DIR, exist_ok=True)
    if os.path.exists(STATE):
        return json.load(open(STATE, encoding="utf-8"))
    snap = current_state()
    with open(STATE, "w", encoding="utf-8") as f:
        json.dump(snap, f, ensure_ascii=False, indent=2)
    return snap


def admin_shell(cmd):
    """通过系统授权窗口执行一次 root shell 命令（给用户留足输密码时间）。"""
    script = 'do shell script "' + cmd.replace('\\', '\\\\').replace('"', '\\"') + '" with administrator privileges'
    try:
        r = subprocess.run(["osascript", "-e", script],
                           capture_output=True, text=True, timeout=180)
        return r.returncode, r.stdout, r.stderr
    except subprocess.TimeoutExpired:
        return -1, "", "授权窗口超时：没有输入管理员密码"
    except Exception as e:
        return -1, "", str(e)


def live_procs():
    _, out, _ = run(["pgrep", "-fil", "|".join(WATCH_PROCS)])
    return [l for l in out.splitlines() if l.strip()]


def do_status():
    g = disabled_map("gui/" + UID)
    s = disabled_map("system")
    print("── 用户级 / 系统级 Agent（gui 域）──")
    for l, _, desc in GUI_SERVICES:
        print(f"  {g.get(l, 'enabled'):9s}  {desc}")
    print("\n── 系统级 Daemon（system 域）──")
    for l, _, desc in SYSTEM_SERVICES:
        print(f"  {s.get(l, 'enabled'):9s}  {desc}")
    print("\n── 仍在运行的残留进程 ──")
    ps = live_procs()
    if not ps:
        print("  （无）")
    for l in ps[:20]:
        print("  ", l[:150])
    print(f"\n共 {len(ps)} 个残留进程")


def do_apply():
    snap = save_snapshot()
    print("已记录原始状态：", STATE)
    print("\n[1/2] 停用用户级 / 系统级 Agent ...")
    for l, _, desc in GUI_SERVICES:
        run(["launchctl", "disable", "gui/" + UID + "/" + l])
        run(["launchctl", "bootout", "gui/" + UID + "/" + l])
        print("  已停用", desc)

    print("\n[2/2] 停用系统级 Daemon（需要管理员密码，只弹一次）...")
    parts = []
    for l, _, _ in SYSTEM_SERVICES:
        parts.append(f"/bin/launchctl disable system/{l} 2>/dev/null")
        parts.append(f"/bin/launchctl bootout system/{l} 2>/dev/null")
    parts.append("true")
    rc, out, err = admin_shell("; ".join(parts))
    if rc != 0:
        print("  系统级授权失败：", (err or out).strip()[:300])
        print("  用户级部分已完成；系统级未改动。")
    else:
        for _, _, desc in SYSTEM_SERVICES:
            print("  已停用", desc)

    print("\n── 停用后的残留进程 ──")
    ps = live_procs()
    if not ps:
        print("  （无，已清空）")
    for l in ps[:20]:
        print("  ", l[:150])
    print(f"\n剩余 {len(ps)} 个")
    print("\n提示：想恢复全部服务，运行本工具选「2 恢复」，或重新登录一次系统。")


def do_restore():
    if not os.path.exists(STATE):
        print("没有找到快照，无法恢复：", STATE)
        return
    snap = json.load(open(STATE, encoding="utf-8"))
    print("恢复到快照时间：", snap.get("created"))
    gui_enable, sys_enable = [], []
    for l, _, _ in GUI_SERVICES:
        if snap.get("gui", {}).get(l, "enabled") == "enabled":
            gui_enable.append(l)
    for l, _, _ in SYSTEM_SERVICES:
        if snap.get("system", {}).get(l, "enabled") == "enabled":
            sys_enable.append(l)

    for l in gui_enable:
        run(["launchctl", "enable", "gui/" + UID + "/" + l])
        print("  已重新启用", l)
    if sys_enable:
        parts = [f"/bin/launchctl enable system/{l} 2>/dev/null" for l in sys_enable]
        parts.append("true")
        rc, out, err = admin_shell("; ".join(parts))
        print("  系统级重新启用：", "完成" if rc == 0 else (err or out).strip()[:200])

    # 把plist重新装回域，让服务立刻可用；已加载的会报错，忽略
    for l, p, _ in GUI_SERVICES:
        if l in gui_enable and p and os.path.exists(p):
            run(["launchctl", "bootstrap", "gui/" + UID, p])
    if sys_enable:
        parts = []
        for l, p, _ in SYSTEM_SERVICES:
            if l in sys_enable and p and os.path.exists(p):
                parts.append(f"/bin/launchctl bootstrap system {p} 2>/dev/null")
        if parts:
            parts.append("true")
            admin_shell("; ".join(parts))
    print("\n恢复完成。若个别软件没立刻出现，重新打开该 App 或重新登录一次即可。")


if __name__ == "__main__":
    mode = sys.argv[1] if len(sys.argv) > 1 else "status"
    if mode == "status":
        do_status()
    elif mode == "apply":
        do_apply()
    elif mode == "restore":
        do_restore()
    else:
        print("用法: 后台服务管理.py status|apply|restore")
