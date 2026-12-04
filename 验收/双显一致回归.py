#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""0.9.61 双显一致回归：菜单栏数字与窗口首屏必须是同一个数。

以前 brief 会自己再跑一次 assemble()，窗口 HTML 也是一次 assemble()，
两次读库之间夹进采样就会对不上。现在两者共用 write_report() 写下的
同一份「今日概览.json」。本验收在隔离的临时 HOME 里跑，不碰真实数据。
"""
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys

HOME = os.path.expanduser("~")
SUP = os.path.join(HOME, "Library", "Application Support", "流量看板")
B = os.path.join(SUP, "构建资源")
TMP = "/tmp/tb_pair_home_0961"


def txt(p):
    return open(p, encoding="utf-8").read()


def human(n):
    # 与 monitor.py / 网页 fmt() 同一套小数位：<10 两位、<100 一位、>=100 取整
    n = float(n or 0)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if n < 1024 or unit == "TB":
            if unit == "B":
                return "%d B" % int(n)
            if n >= 100:
                return "%.0f %s" % (n, unit)
            if n >= 10:
                return "%.1f %s" % (n, unit)
            return "%.2f %s" % (n, unit)
        n /= 1024
    return "%.2f TB" % n


checks = []


def ck(name, ok, extra=""):
    checks.append((name, bool(ok), extra))


py = txt(os.path.join(B, "monitor.py"))
sw = txt(os.path.join(B, "main.swift"))
ver = txt(os.path.join(B, "VERSION")).strip()

ck("版本文件可读且不绑死小版本",
   re.match(r"^0\.9\.\d+$", ver) is not None, ver)
ck("write_report 顺手写今日概览",
   "今日概览.json" in py and "os.replace(t, p)" in py)
ck("brief 优先读概览、不再独立 assemble",
   re.search(r'elif cmd == "brief":[\s\S]{0,700}今日概览\.json', py) is not None
   and 'print(human(o["total"]))' in py)
ck("brief 保留老数据目录回退",
   'x = d["days"][-1]' in py and 'except Exception:' in py)
ck("原生层抽出单一标题入口 applyBrief",
   "private func applyBrief" in sw and sw.count("self.applyBrief(") >= 2)
ck("采样前先刷一次标题，不会被慢采样卡住",
   'let early = self.runOnce("brief")' in sw
   and '_ = self.runOnce("sample")' in sw
   and sw.index('let early = self.runOnce("brief")')
   < sw.index('_ = self.runOnce("sample")'))
ck("采样后标题与窗口重载在同一批更新",
   'let brief = self.runOnce("brief")' in sw
   and "self.applyBrief(brief)" in sw
   and sw.index('let brief = self.runOnce("brief")')
   < sw.index("self.applyBrief(brief)"))

# ---------------------------------------------------------------- 隔离实测
shutil.rmtree(TMP, ignore_errors=True)
app_sup = os.path.join(TMP, "Library", "Application Support", "流量看板")
os.makedirs(app_sup, exist_ok=True)
shutil.copy(os.path.join(SUP, "流量记录.db"), os.path.join(app_sup, "流量记录.db"))
shutil.copy(os.path.join(B, "template.html"), os.path.join(app_sup, "template.html"))
env = dict(os.environ)
env["HOME"] = TMP
env["TRAFFICBOARD_RES"] = app_sup
script = os.path.join(B, "monitor.py")


def run(*args):
    return subprocess.run(["/usr/bin/python3", script] + list(args),
                          capture_output=True, text=True, env=env, timeout=180)


r = run("report")
ck("隔离环境能生成看板 HTML", r.returncode == 0, (r.stderr or "")[:120])
html = os.path.join(app_sup, "看板.html")
ovp = os.path.join(app_sup, "今日概览.json")
ck("生成了与 HTML 同源的今日概览",
   os.path.isfile(html) and os.path.isfile(ovp))

m = re.search(r"const DATA\s*=\s*(\{.*?\});", txt(html), re.S) if os.path.isfile(html) else None
ck("HTML 内嵌 DATA 可解析", m is not None)
data = json.loads(m.group(1)) if m else {}
html_total = data["days"][-1]["total"] if data.get("days") else None
ov = json.load(open(ovp, encoding="utf-8")) if os.path.isfile(ovp) else {}
ck("概览 total 与窗口首屏 total 完全相同",
   html_total is not None and ov.get("total") == html_total,
   "html=%s ov=%s" % (html_total, ov.get("total")))

brief = run("brief").stdout.strip()
ck("brief 只输出一个总量数字",
   bool(re.fullmatch(r"[\d.]+\s*(B|KB|MB|GB)", brief)), brief)
ck("菜单栏字符串 == 窗口首屏 human(total)",
   brief == human(html_total),
   "brief=%s expect=%s" % (brief, human(html_total)))

# 改库但不重跑 report：brief 必须仍认概览，不再自己读库另算一遍。
c = sqlite3.connect(os.path.join(app_sup, "流量记录.db"))
if ov.get("date"):
    c.execute("UPDATE iface_daily SET down=down+? WHERE day=? AND kind='physical'",
              (500 * 1024 * 1024, ov["date"]))
    c.commit()
c.close()
brief2 = run("brief").stdout.strip()
ck("brief 不再独立读库（改库后仍与窗口同源）", brief2 == brief,
   "before=%s after=%s" % (brief, brief2))

# 老数据目录（还没有概览文件）仍能显示总量
os.remove(ovp)
brief3 = run("brief").stdout.strip()
ck("无概览时回退仍能显示总量",
   bool(re.fullmatch(r"[\d.]+\s*(B|KB|MB|GB)", brief3)), brief3)

shutil.rmtree(TMP, ignore_errors=True)

bad = [x for x in checks if not x[1]]
for n, ok, e in checks:
    print(("  OK  " if ok else " FAIL ") + n
          + (("  → " + str(e)) if (e and not ok) else ""))
print("总计 %d/%d 通过" % (len(checks) - len(bad), len(checks)))
sys.exit(1 if bad else 0)
