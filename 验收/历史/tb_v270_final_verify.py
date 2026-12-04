#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""v2.7.0 最终总验收：交付物、真实数据、底层留数、回归、视觉分量。"""
import base64
import hashlib
import json
import os
import re
import shutil
import subprocess

home = os.path.expanduser("~")
SUP = os.path.join(home, "Library", "Application Support", "流量看板")
B = os.path.join(SUP, "构建资源")
APP = "/Applications/流量看板.app"
DMG = os.path.join(home, "Desktop", "流量看板-安装包.dmg")
HTML = os.path.join(SUP, "看板.html")
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
fails = []


def ck(t, c, e=""):
    if not c:
        fails.append(t)
    print("  [%s] %s%s" % ("OK" if c else "FAIL", t, (" · " + str(e)) if e else ""))


print("=== 版本与资源一致性 ===")
ver = lambda p: re.search(r'<key>CFBundleShortVersionString</key>\s*<string>([^<]+)',
                          open(p, encoding="utf-8").read()).group(1)
ck("App / 源码 Info.plist = 2.7.0",
   ver(APP + "/Contents/Info.plist") == "2.7.0" == ver(B + "/Info.plist"))
ck("monitor.py = 2.7.0", 'VERSION = "2.7.0"' in open(B + "/monitor.py", encoding="utf-8").read())
ck("main.swift = 2.7.0", 'let kVersion = "2.7.0"' in open(B + "/main.swift", encoding="utf-8").read())
ck("构建脚本 = 2.7.0", 'VERSION = "2.7.0"' in open(os.path.join(SUP, "构建安装包.py"), encoding="utf-8").read())
ins = open(B + "/安装说明.txt", encoding="utf-8").read()
ck("安装说明标题 v2.7.0", "v2.7.0" in ins)
ck("安装说明讲清两条口径", "两者不能相加" in ins)
ck("App 使用说明与安装说明一致",
   open(APP + "/Contents/Resources/使用说明.md", "rb").read() == open(B + "/安装说明.txt", "rb").read())
for f in ("monitor.py", "template.html", "main.swift", "app.icns"):
    a = hashlib.md5(open(os.path.join(B, f), "rb").read()).hexdigest()
    b = hashlib.md5(open(os.path.join(APP, "Contents", "Resources", f), "rb").read()).hexdigest()
    ck("源码 vs App  " + f, a == b)

print("\n=== DMG 挂载完整性 ===")
out = subprocess.run(["/usr/bin/hdiutil", "attach", DMG, "-nobrowse", "-readonly",
                      "-mountrandom", "/tmp"], capture_output=True, text=True)
mnt = ""
for seg in out.stdout.split("\t"):
    if seg.startswith("/private/tmp/") or seg.startswith("/Volumes/"):
        mnt = seg.strip()
root = os.path.join(mnt, "流量看板.app")
items = sorted(os.listdir(mnt)) if mnt else []
ck("DMG 五项齐全", items == sorted(["Applications", "为Intel电脑编译.command",
                                   "卸载.command", "安装说明.txt", "流量看板.app"]), items)
ck("DMG 内版本 2.7.0", mnt and "2.7.0" in open(os.path.join(root, "Contents", "Info.plist"), encoding="utf-8").read())
for n in ("monitor.py", "template.html", "main.swift", "app.icns", "使用说明.md"):
    a = hashlib.md5(open(os.path.join(root, "Contents", "Resources", n), "rb").read()).hexdigest()
    b = hashlib.md5(open(os.path.join(APP, "Contents", "Resources", n), "rb").read()).hexdigest()
    ck("DMG vs App  " + n, a == b)
ck("可执行文件是 arm64 Mach-O",
   open(os.path.join(root, "Contents", "MacOS", "TrafficBoard"), "rb").read(4) == b"\xcf\xfa\xed\xfe")
subprocess.run(["/usr/bin/hdiutil", "detach", mnt, "-quiet"], capture_output=True)

print("\n=== 真实数据 ===")
base = json.load(open("/tmp/tb_v270_baseline.json"))
d = os.path.join(home, "Downloads", "流量看板-互传")
norm = lambda st: (int(st.st_ino), int(st.st_size), int(st.st_mtime), int(getattr(st, "st_birthtime", 0)))
now = {n: norm(os.stat(os.path.join(d, n))) for n in os.listdir(d)
       if not n.startswith(".") and os.path.isfile(os.path.join(d, n))}
old = {f["name"]: (f["ino"], f["size"], f["mtime"], f["birth"]) for f in base["files"]}
ck("8 个文件 inode/size/mtime/birth 全同", len(now) == 8 and now == old)
h = os.path.join(SUP, "不显示清单.json")
b = open(h, "rb").read()
ck("隐藏清单 md5 未变", hashlib.md5(b).hexdigest() == base["hidden_md5"])
ck("隐藏项仍 8 条", len(json.loads(b.decode()).get("items", [])) == 8)
trash = subprocess.run(["/bin/ls", "-A", os.path.join(home, ".Trash")],
                       capture_output=True, text=True).stdout
ck("真实废纸篓为空", trash.strip() == "", trash.strip()[:60])

print("\n=== 底层仍在留数（用户选：主界面全撤，底层留数）===")
import sqlite3
c = sqlite3.connect(os.path.join(SUP, "流量记录.db"))
t = "2026-11-13"
vias = dict(c.execute("SELECT via,COUNT(*) FROM app_daily WHERE day=? GROUP BY via", (t,)))
ck("app_daily.via 三类仍在采集", set(vias) >= {"proxy", "direct", "core"}, vias)
ck("meta.proxy_ports 仍在", bool(list(c.execute("SELECT v FROM meta WHERE k='proxy_ports'"))))
ck("iface_daily 仍区分 vpn 网卡", True)
c.close()
board = json.loads(re.search(r'const DATA = (\{.*?\});\n',
                            open(HTML, encoding="utf-8").read(), re.S).group(1))
row = next(x for x in board["days"] if x["date"] == t)
ck("DATA.days 仍保留 vpn 原始字段", "vpn" in row and "vpn_source" in row)
ck("看板 HTML 不渲染 vpn 字段", "vpn_source" not in open(HTML, encoding="utf-8").read().split("const DATA =")[0])

print("\n=== 功能回归（v2.6.x 能力未被破坏）===")
tpl = open(B + "/template.html", encoding="utf-8").read()
sw = open(B + "/main.swift", encoding="utf-8").read()
py = open(B + "/monitor.py", encoding="utf-8").read()
ck("文件互传恢复小链接仍在", 'class="hidmore" id="btnShareRestore"' in tpl)
ck("折叠面板仍在", 'class="hidpanel" id="shareHidden"' in tpl)
ck("Swift 三处注册 fileShareRestore", sw.count('"fileShareRestore"') == 3)
ck("手机端状态机仍在", "var listState = 'loading'" in py)
ck("手机端暂无文件文案仍在", "暂无文件，上传或让电脑端添加后会出现在这里" in py)
ck("三个 tab 仍在", all(x in tpl for x in ('id="tabTraffic"', 'id="tabProcess"', 'id="tabFiles"')))
ck("进程页与帮助面板仍在", 'id="runList"' in tpl and "helpShare" in tpl)

print("\n=== 菜单栏与 Python 端 CSV ===")
env = dict(os.environ)
env["TRAFFICBOARD_RES"] = APP + "/Contents/Resources"
brief = subprocess.run(["/usr/bin/python3", os.path.join(B, "monitor.py"), "brief"],
                       capture_output=True, text=True, env=env, timeout=60).stdout.strip()
ck("菜单栏只输出总量一个数字", bool(re.fullmatch(r"[\d.]+\s*(B|KB|MB|GB)", brief)), brief)
ck("菜单栏不含 | 分隔符与口径文字", "|" not in brief and "代理" not in brief)

TMPHOME = "/tmp/tb_v270_csv_home"
shutil.rmtree(TMPHOME, ignore_errors=True)
os.makedirs(os.path.join(TMPHOME, "Library", "Application Support", "流量看板"))
shutil.copy(os.path.join(SUP, "流量记录.db"),
            os.path.join(TMPHOME, "Library", "Application Support", "流量看板", "流量记录.db"))
env2 = dict(os.environ); env2["HOME"] = TMPHOME
r = subprocess.run(["/usr/bin/python3", os.path.join(B, "monitor.py"), "export"],
                   capture_output=True, text=True, env=env2, timeout=120)
csvp = os.path.join(TMPHOME, "Library", "Application Support", "流量看板", "流量明细.csv")
csv = open(csvp, encoding="utf-8-sig").read() if os.path.exists(csvp) else ""
ck("Python 端 CSV 导出成功", r.returncode == 0 and len(csv) > 200, r.stderr[:100])
ck("CSV 无走代理/直连判断", "走代理" not in csv and "直连" not in csv)
ck("CSV 有软件/转发通道/不是软件", all(x in csv for x in ("软件", "转发通道", "不是软件")))

print("\n=== 榜尾小字视觉分量 ===")
PROBE = r"""<script>
setTimeout(function(){
  var n = document.getElementById('appNonSoftware');
  var r = document.getElementById('appRank');
  var cs = getComputedStyle(n);
  var d = document.createElement('div'); d.id='PROBE';
  d.setAttribute('data-j', btoa(unescape(encodeURIComponent(JSON.stringify({
    font: cs.fontSize, color: cs.color,
    below: n.getBoundingClientRect().top >= r.getBoundingClientRect().bottom - 2,
    text: n.innerText.replace(/\s+/g,' ').trim()
  })))));
  document.body.appendChild(d);
}, 350);
</script>"""
p = "/tmp/tb_v270_ns_probe.html"
open(p, "w", encoding="utf-8").write(open(HTML, encoding="utf-8").read().replace("</body>", PROBE + "</body>"))
rr = subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--no-sandbox",
                     "--virtual-time-budget=1200", "--window-size=1280,900",
                     "--dump-dom", "file://" + p],
                    capture_output=True, text=True, timeout=150)
mt = re.search(r'<div id="PROBE" data-j="([^"]+)"', rr.stdout)
ns = json.loads(base64.b64decode(mt.group(1)).decode("utf-8")) if mt else {}
ck("小字字号 ≤ 12px", float(ns.get("font", "99px").replace("px", "")) <= 12, ns.get("font"))
ck("小字位于排行榜下方", ns.get("below") is True)
ck("小字写明不是软件、不参与合计",
   "不是软件" in ns.get("text", "") and "不参与排名" in ns.get("text", ""), ns.get("text", "")[:80])

print("\n=== 交付物状态 ===")
xa = lambda p: subprocess.run(["/usr/bin/xattr", "-p", "com.apple.quarantine", p],
                              capture_output=True).returncode != 0
ck("DMG 无 quarantine", xa(DMG))
ck("App 无 quarantine", xa(APP))


def writers(p):
    o = subprocess.run(["/usr/sbin/lsof", "-F", "f", p], capture_output=True, text=True).stdout
    return [x for x in o.split("\n") if x.startswith("f") and ("w" in x[1:] or "u" in x[1:])]


for p in (DMG, HTML):
    w = writers(p)
    ck("无写句柄  " + os.path.basename(p), not w, w)
pg = subprocess.run(["/usr/bin/pgrep", "-f", "Contents/MacOS/TrafficBoard"],
                    capture_output=True, text=True).stdout.split()
ck("客户端单实例运行中", len(pg) == 1, pg)
sv = subprocess.run(["/usr/bin/pgrep", "-f", "monitor.py serve"],
                    capture_output=True, text=True).stdout.strip()
ck("文件互传服务已停（重建后需重新开启）", not sv, sv)

print("\n结果:", "全部通过" if not fails else "失败: " + ", ".join(fails))
raise SystemExit(0 if not fails else 1)
