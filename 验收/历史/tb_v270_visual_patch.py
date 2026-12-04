#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""v2.7.0 视觉修正：避开 .top 类名冲突；系统大项显示真实进程名。"""
import os

B = os.path.expanduser("~/Library/Application Support/流量看板/构建资源")
M = os.path.join(B, "monitor.py")
T = os.path.join(B, "template.html")


def rep(p, old, new, tag, count=1):
    s = open(p, encoding="utf-8").read()
    n = s.count(old)
    assert n == count, "%s: 期望 %d 处，实际 %d 处" % (tag, count, n)
    open(p, "w", encoding="utf-8").write(s.replace(old, new))
    print("  [OK] " + tag)


print("=== 避开 .top 类名冲突（.top 是页头横幅，带 flex）===")
rep(T, ".card.top{background:linear-gradient(160deg,#f7faff 0%,#fff 60%);border-color:#dbe6fb}",
    ".card.lead{background:linear-gradient(160deg,#f7faff 0%,#fff 60%);border-color:#dbe6fb}",
    "CSS 改名 .lead")
rep(T, '<div class="card top">', '<div class="card lead">', "HTML 改名 .lead")
rep(T,
    ".stat-value.app{font-size:26px;letter-spacing:-.3px;color:var(--ink)}",
    ".stat-value.app{font-size:22px;letter-spacing:-.3px;color:var(--ink);\n"
    "  white-space:nowrap;overflow:hidden;text-overflow:ellipsis}",
    "长名字不撑破卡片")

print("\n=== 系统大项显示真实进程名 ===")
rep(M,
'''def assemble():''',
'''# v2.7：系统大项在排行榜里按真实名字显示，并带上进程名，
# 让用户一眼能认出「是谁在用」，不再看到笼统的「系统·后台服务」。
SYS_LABEL = {
    "系统·系统下载": "系统下载 nsurlsessiond",
    "系统·系统更新": "系统更新 softwareupdated",
    "系统·iCloud": "iCloud cloudd",
    "系统·Apple 推送": "Apple 推送 apsd",
    "系统·内核": "系统内核 kernel_task",
}


def assemble():''',
    "增加 SYS_LABEL 映射")

rep(M,
'''            lst.append({"name": app, "down": e["down"], "up": e["up"],
                        "total": t, "via": via, "kind": "app"})
        if small_sys > 0:
            lst.append({"name": SYS_PREFIX + "其他系统服务", "down": 0, "up": 0,
                        "total": small_sys, "via": "sys", "kind": "sysgroup",
                        "count": small_n})''',
'''            lst.append({"name": SYS_LABEL.get(app, app),
                        "down": e["down"], "up": e["up"],
                        "total": t, "via": via, "kind": "app",
                        "sysitem": app.startswith(SYS_PREFIX)})
        if small_sys > 0:
            lst.append({"name": "其他系统服务（%d 项）" % small_n,
                        "down": 0, "up": 0,
                        "total": small_sys, "via": "sys", "kind": "sysgroup",
                        "sysitem": True, "count": small_n})''',
    "应用名映射与 sysitem 标记")

rep(T,
'''      const sysitem = a.name.startsWith("系统·");''',
'''      const sysitem = !!a.sysitem;''',
    "排行榜改用 sysitem 判断")
rep(T,
'''    $("#vTopApp").textContent = apps[0].name;''',
'''    $("#vTopApp").textContent = apps[0].name;
    $("#vTopApp").title = apps[0].name;''',
    "卡片长名字可悬停看全")
rep(T,
'''           (a.kind === "sysgroup" ? "系统小项合并" : "软件") + "," +''',
'''           (a.kind === "sysgroup" ? "系统小项合并" : (a.sysitem ? "系统服务" : "软件")) + "," +''',
    "CSV 类别区分系统服务")

print("\n完成。")
