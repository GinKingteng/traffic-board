#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""v2.7.1 数据层：归因质量分级、阈值、显示名、CSV 统一、健康留痕、清废弃字段。"""
import os

B = os.path.expanduser("~/Library/Application Support/流量看板/构建资源")
M = os.path.join(B, "monitor.py")


def rep(old, new, tag, count=1):
    p = M
    s = open(p, encoding="utf-8").read()
    n = s.count(old)
    assert n == count, "%s: 期望 %d 处，实际 %d 处" % (tag, count, n)
    open(p, "w", encoding="utf-8").write(s.replace(old, new))
    print("  [OK] " + tag)


print("=== 1. SYS_LABEL 补齐 + 兜底 ===")
rep('''SYS_LABEL = {
    "系统·系统下载": "系统下载 nsurlsessiond",
    "系统·系统更新": "系统更新 softwareupdated",
    "系统·iCloud": "iCloud cloudd",
    "系统·Apple 推送": "Apple 推送 apsd",
    "系统·内核": "系统内核 kernel_task",
}''',
'''SYS_LABEL = {
    "系统·系统下载": "系统下载 nsurlsessiond",
    "系统·系统更新": "系统更新 softwareupdated",
    "系统·iCloud": "iCloud cloudd",
    "系统·Apple 推送": "Apple 推送 apsd",
    "系统·内核": "系统内核 kernel_task",
    "系统·域名解析": "域名解析 mDNSResponder",
    "系统·日志": "系统日志 syslogd",
    "系统·Wi-Fi": "Wi-Fi airportd",
    "系统·隔空投送": "隔空投送 sharingd",
    "系统·接力 Handoff": "接力 Handoff rapportd",
    "系统·账号服务": "账号服务 identityservice",
    "系统·网络诊断": "网络诊断 symptomsd",
    "系统·局域网发现": "局域网发现 netbiosd",
    "系统·证书校验": "证书校验 trustd",
    "系统·网络配置": "网络配置 configd",
    "系统·系统服务": "系统服务 launchd",
}


def shown_app_name(app):
    """系统项统一「中文名 · 进程名」；兜底项去掉重复的「系统·」前缀。"""
    s = SYS_LABEL.get(app, app)
    return s[len(SYS_PREFIX):] if s.startswith(SYS_PREFIX) else s''',
    "补齐系统项显示名")

print("\n=== 2. 删掉不再使用的 vpn 派生计算 ===")
rep('''        pd, pu = iface[day]["physical"]
        vd, vu = iface[day]["vpn"]
        total = pd + pu
        vpn_iface = vd + vu
        proxy_apps = sum(e["via"]["proxy"] for e in apps_raw[day].values())
        direct_apps = sum(e["via"]["direct"] for e in apps_raw[day].values())
        # utun 上可能只有系统级零星流量，而真正的代理走 7897 端口不经隧道。
        # 取两个观测口径中较大的一个：不重复相加，也不会因只开系统代理而漏算。
        if vpn_iface >= proxy_apps and vpn_iface > 0:
            vpn_raw, vpn_source = vpn_iface, "VPN 隧道网卡"
        else:
            vpn_raw, vpn_source = proxy_apps, "代理端口估算"
        # 应用侧字节包含本机回环，可能大于网卡总量；展示值封顶，保证卡片自洽
        vpn = min(vpn_raw, total) if total > 0 else vpn_raw
        vpn_pct = round(vpn / total * 100) if total > 0 else 0
''',
'''        pd, pu = iface[day]["physical"]
        total = pd + pu
        # v2.7.1：不再计算「走 VPN / 代理」派生指标。
        # 原始数据仍完整留在 app_daily.via / iface_daily(vpn) / meta.proxy_ports，
        # 需要时可从数据库重算，看板 JSON 不再背这些已废弃字段。
''',
    "删 vpn 派生计算")

rep('''            "vpn": vpn, "vpn_raw": vpn_raw, "vpn_pct": vpn_pct,
            "vpn_iface": vpn_iface, "proxy_apps": proxy_apps,
            "direct_apps": direct_apps, "direct": max(0, total - vpn),
            "vpn_source": vpn_source,
            "identified": identified, "unattributed": unattributed,
            "appCount": app_count,''',
'''            "identified": identified, "unattributed": unattributed,
            "appCount": app_count, "coverage": coverage, "quality": quality,''',
    "days 换为质量字段")

print("\n=== 3. 阈值纯比例 + 合并项不竞争榜首 + 质量分级 ===")
rep('        sys_floor = max(20 * 1048576, int(total * 0.01))',
    '        sys_floor = max(1048576, int(total * 0.01))',
    "阈值去掉 20MB 硬下限")
rep('            lst.append({"name": SYS_LABEL.get(app, app),',
    '            lst.append({"name": shown_app_name(app),',
    "使用统一显示名")
rep('''        lst.sort(key=lambda x: -x["total"])
        cores.sort(key=lambda x: -x["total"])
        cores_by_day[day] = cores
        # 应用侧字节含本机回环，与网卡总量不是一条口径；差额只作提示，不是软件
        identified = sum(a["total"] for a in lst)
        unattributed = max(0, total - identified)
        app_count = sum(1 for a in lst if a["kind"] == "app")''',
'''        # 合并项永远排在末尾，不参与榜首竞争（低流量日曾把它顶成「最费软件」）
        lst.sort(key=lambda x: (x["kind"] == "sysgroup", -x["total"]))
        cores.sort(key=lambda x: -x["total"])
        cores_by_day[day] = cores
        # 应用侧字节含本机回环，与网卡总量不是一条口径；差额是真实发生、
        # 但没归到任何软件的流量，不是「口径误差」，产品上必须按缺失对待
        identified = sum(a["total"] for a in lst if a["kind"] == "app")
        unattributed = max(0, total - identified)
        app_count = sum(1 for a in lst if a["kind"] == "app")
        coverage = round(identified / total * 100) if total > 0 else 0
        if total <= 0 or not app_count:
            quality = "none"
        elif coverage < 50:
            quality = "low"
        else:
            quality = "ok"''',
    "排序、identified 口径与质量分级")

print("\n=== 4. 采样健康度留痕 ===")
rep('''    gap_down = gap_up = 0
    # 接口级：物理网卡 = 总流量，utun 等虚拟网卡 = VPN 通道流量''',
'''    gap_down = gap_up = 0
    sample_iface_bytes = sample_app_bytes = 0
    # 接口级：物理网卡 = 总流量，utun 等虚拟网卡 = VPN 通道流量''',
    "初始化本次采样计数")
rep('''            if kind == "physical":
                cur.execute("""INSERT OR IGNORE INTO iface_hourly''',
'''            if kind == "physical":
                sample_iface_bytes += dd + du
                cur.execute("""INSERT OR IGNORE INTO iface_hourly''',
    "累计网卡增量")
rep('''            via = "proxy" if (conn_ports & ports) else "direct"
        add_row(cur, "app_daily", ["day", "hour", "app", "via", "raw"],''',
'''            via = "proxy" if (conn_ports & ports) else "direct"
        if via != "core":
            sample_app_bytes += dd + du
        add_row(cur, "app_daily", ["day", "hour", "app", "via", "raw"],''',
    "累计可归因应用增量")
rep('''    cur.execute("INSERT OR REPLACE INTO meta(k,v) VALUES('proxy_ports',?)",
                (",".join(str(x) for x in sorted(ports)),))''',
'''    cur.execute("INSERT OR REPLACE INTO meta(k,v) VALUES('proxy_ports',?)",
                (",".join(str(x) for x in sorted(ports)),))
    # v2.7.1：按天留一条采样健康度（次数|应用侧字节|网卡字节|异常次数）。
    # 早期 11-07/11-08 出现过每小时恒定的 ~8 倍缺口，当时没有任何线索可查；
    # 留痕后再遇到就能直接判断是采样链路问题还是真实没归到软件。
    hkey = "health_" + day
    try:
        hn, hab, hib, hlow = (int(x) for x in (meta.get(hkey) or "0|0|0|0").split("|"))
    except Exception:
        hn = hab = hib = hlow = 0
    hn += 1
    hab += sample_app_bytes
    hib += sample_iface_bytes
    if sample_iface_bytes > 0 and sample_app_bytes * 2 < sample_iface_bytes:
        hlow += 1
    cur.execute("INSERT OR REPLACE INTO meta(k,v) VALUES(?,?)",
                (hkey, "%d|%d|%d|%d" % (hn, hab, hib, hlow)))''',
    "写健康度到 meta")

print("\n=== 5. Python 端 CSV 与看板统一列 ===")
rep('''    with open(CSV_OUT, "w", encoding="utf-8-sig", newline="") as f:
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
'''    with open(CSV_OUT, "w", encoding="utf-8-sig", newline="") as f:
        # 与看板「导出 CSV 明细」完全同构：日期,时段,名称,类别,进程名,下载,上传,合计
        f.write("日期,时段,名称,类别,进程名,下载字节,上传字节,合计字节\\n")
        for day, hour, app, via, raw, d, u in rows:
            kind = "转发通道" if via == "core" else "软件"
            f.write("%s,%02d:00,\\"%s\\",%s,\\"%s\\",%d,%d,%d\\n" %
                    (day, hour, app.replace('"', "'"), kind,
                     raw.replace('"', "'"), d, u, d + u))
        data = assemble()
        for d in data["days"]:
            if d["unattributed"] > 0:
                f.write("%s,,\\"未归到软件的流量\\",不是软件,\\"\\",0,0,%d\\n" %
                        (d["date"], d["unattributed"]))''',
    "CSV 列统一")

print("\n完成。")
