#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""v2.7.0 第二批：菜单栏 brief、Python 端 CSV、安装说明、版本号。"""
import os

SUP = os.path.expanduser("~/Library/Application Support/流量看板")
B = os.path.join(SUP, "构建资源")
M = os.path.join(B, "monitor.py")
T = os.path.join(B, "template.html")


def rep(p, old, new, tag, count=1):
    s = open(p, encoding="utf-8").read()
    n = s.count(old)
    assert n == count, "%s: 期望 %d 处，实际 %d 处" % (tag, count, n)
    open(p, "w", encoding="utf-8").write(s.replace(old, new))
    print("  [OK] " + tag)


print("=== 菜单栏 brief 与 Python 端 CSV ===")
rep(M,
'''    elif cmd == "brief":
        # 给原生菜单栏图标用：今日总量|VPN量|口径
        d = assemble()
        x = d["days"][-1] if d["days"] else None
        print("%s|%s|%s" % (human(x["total"]) if x else "0 B",
                            human(x["vpn"]) if x else "0 B",
                            x["vpn_source"] if x else "—"))''',
'''    elif cmd == "brief":
        # 给原生菜单栏图标用：只显示今日网卡总量（唯一准确口径）
        d = assemble()
        x = d["days"][-1] if d["days"] else None
        print(human(x["total"]) if x else "0 B")''',
    "菜单栏不再带 VPN 口径")

rep(M,
'''    with open(CSV_OUT, "w", encoding="utf-8-sig", newline="") as f:
        f.write("日期,时段,应用,类型,进程名,下载字节,上传字节\\n")
        label = {"proxy": "走代理", "direct": "直连", "core": "代理软件自身"}
        for day, hour, app, via, raw, d, u in rows:
            f.write("%s,%02d:00,\\"%s\\",%s,\\"%s\\",%d,%d\\n" %
                    (day, hour, app.replace('"', "'"), label.get(via, via),
                     raw.replace('"', "'"), d, u))
        # 把没归到具体应用的那部分也列出来，导出的明细才对得上总量
        data = assemble()
        for d in data["days"]:
            if d["unattributed"] > 0:
                f.write("%s,,\\"未识别流量\\",差额（估算）,\\"\\",0,%d\\n" %
                        (d["date"], d["unattributed"]))''',
'''    with open(CSV_OUT, "w", encoding="utf-8-sig", newline="") as f:
        f.write("日期,时段,软件,类别,进程名,下载字节,上传字节\\n")
        for day, hour, app, via, raw, d, u in rows:
            # 不再把「是否连过代理端口」翻译成结论，只区分软件与转发通道
            kind = "转发通道" if via == "core" else "软件"
            f.write("%s,%02d:00,\\"%s\\",%s,\\"%s\\",%d,%d\\n" %
                    (day, hour, app.replace('"', "'"), kind,
                     raw.replace('"', "'"), d, u))
        # 两条口径的差额不是软件，单独标一行，避免被误读成某个程序
        data = assemble()
        for d in data["days"]:
            if d["unattributed"] > 0:
                f.write("%s,,\\"两条口径的差额\\",不是软件,\\"\\",0,%d\\n" %
                        (d["date"], d["unattributed"]))''',
    "Python 端 CSV 去掉走代理判断")

print("\n=== 看板范围说明 ===")
rep(T, "下方卡片、应用排行、时段图都是<b>", "下方卡片、软件排行、时段图都是<b>",
    "范围说明改名")

print("\n=== 安装说明 ===")
D = os.path.join(B, "安装说明.txt")
rep(D, "流量看板 · 安装说明（菜单栏常驻客户端 v2.6.8）",
    "流量看板 · 安装说明（菜单栏常驻客户端 v2.7.0）", "标题版本")
rep(D,
    "· 「流量监控」：原来的每日 / 每应用 / VPN / 合盖时段程序榜，全部照旧。",
    "· 「流量监控」：每天用了多少、哪个软件用了多少、各时段分布、合盖时段程序榜。",
    "流量监控页描述")
rep(D,
'''· 应用排行：只统计采样当下还活着的进程，合计通常小于总流量，
  差额列成「未识别流量」（不是具体软件，是两条口径的固有差额）。
  「系统·后台服务」是可展开明细的实测进程，已计入已识别。''',
'''· 应用排行：按进程自身收发字节统计，同一软件多个进程合并。系统里流量大的
  进程按真实名字单独列（例如「系统下载」），零碎的才合并成「其他系统服务」。
  榜尾灰色小字的「转发通道」和「两条口径的差额」都不是软件，不参与排名。''',
    "应用排行口径说明")
rep(D,
    "· VPN / 代理：估算口径基于应用侧，后台流量没抓到，会偏小。",
'''· 主界面不显示「走没走 VPN / 代理」：那个判定看进程是否连过本机代理端口，
  一个进程会被整体归类，不足以可信地回答「谁用了多少」，所以不拿它下结论。
  底层记录仍完整保留，需要自己分析时可从「导出 CSV 明细」取用。
· 两条口径要分清：总流量 / 趋势图 / 时段图读物理网卡，是唯一准确值；
  应用排行读进程字节（含本机内部通信），两者不能相加。''',
    "撤掉 VPN 估算说明，补两条口径")

print("\n=== 版本号统一 v2.7.0 ===")
rep(M, 'VERSION = "2.6.8"', 'VERSION = "2.7.0"', "monitor.py")
rep(os.path.join(B, "main.swift"), 'let kVersion = "2.6.8"',
    'let kVersion = "2.7.0"', "main.swift")
p = os.path.join(B, "Info.plist")
s = open(p, encoding="utf-8").read()
assert s.count("2.6.8") == 2, "Info.plist 版本出现次数异常"
open(p, "w", encoding="utf-8").write(s.replace("2.6.8", "2.7.0"))
print("  [OK] Info.plist (2 处)")
rep(os.path.join(SUP, "构建安装包.py"), 'VERSION = "2.6.8"',
    'VERSION = "2.7.0"', "构建安装包.py")
print("\n完成。")
