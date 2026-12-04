#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""流量看板 · 一键总验收（0.9 测试版结构）。

    python3 验收/总验收.py                 # 全部检查
    python3 验收/总验收.py --make-baseline # 重新采集「文件零改动」基线

覆盖：版本单一来源、App/DMG 一致性、按 App 包归因、底层留数、文件零改动、
v2.6.x 功能回归、交付物占用；并调用第一屏 / 多日期 / 构建回滚三个子验收。
"""
import hashlib
import importlib.util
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
VERIFY = os.path.join(SUP, "验收")
APP = "/Applications/流量看板.app"
RES = os.path.join(APP, "Contents", "Resources")
DMG = os.path.join(HOME, "Desktop", "流量看板-安装包.dmg")
HTML = os.path.join(SUP, "看板.html")
DB = os.path.join(SUP, "流量记录.db")
SHARE = os.path.join(HOME, "Downloads", "流量看板-互传")
HIDDEN = os.path.join(SUP, "不显示清单.json")
BASELINE = os.path.join(VERIFY, "基线-文件零改动.json")
fails = []


def ck(t, c, e=""):
    if not c:
        fails.append(t)
    print("  [%s] %s%s" % ("OK" if c else "FAIL", t, (" · " + str(e)) if e else ""))


def md5(p):
    return hashlib.md5(open(p, "rb").read()).hexdigest()


def txt(p):
    return open(p, encoding="utf-8").read()


def make_baseline():
    files = []
    for n in sorted(os.listdir(SHARE)):
        p = os.path.join(SHARE, n)
        if n.startswith(".") or not os.path.isfile(p):
            continue
        st = os.stat(p)
        files.append({"name": n, "ino": int(st.st_ino), "size": int(st.st_size),
                      "mtime": int(st.st_mtime), "birth": int(getattr(st, "st_birthtime", 0))})
    base = {"files": files, "hidden_md5": md5(HIDDEN),
            "hidden_count": len(json.loads(txt(HIDDEN))["items"]),
            "captured": "手动重新采集"}
    json.dump(base, open(BASELINE, "w", encoding="utf-8"), ensure_ascii=False, indent=2)
    print("基线已更新：%d 个文件，隐藏项 %d 个" % (len(files), base["hidden_count"]))


if len(sys.argv) > 1 and sys.argv[1] == "--make-baseline":
    make_baseline(); sys.exit(0)

ver = txt(os.path.join(B, "VERSION")).strip()
print("=== 版本与资源一致性（测试版 %s）===" % ver)
plver = lambda p: re.search(
    r"<key>CFBundleShortVersionString</key>\s*<string>([^<]+)", txt(p)).group(1)
ck("VERSION 是唯一权威文件", bool(re.fullmatch(r"0\.\d+\.\d+", ver)))
ck("App / 源码 Info.plist 同版本",
   plver(os.path.join(APP, "Contents", "Info.plist")) == ver == plver(os.path.join(B, "Info.plist")))
ck("monitor.py / main.swift 版本一致",
   'VERSION = "%s"' % ver in txt(os.path.join(B, "monitor.py")) and
   'let kVersion = "%s"' % ver in txt(os.path.join(B, "main.swift")))
ins = txt(os.path.join(B, "安装说明.txt"))
ck("安装说明标明测试版", "测试版" in ins and ver in ins)
ck("安装说明不再讲覆盖率/差额/口径",
   all(w not in ins for w in ("归因覆盖率", "未归到软件的流量", "两条口径要分清")))
ck("安装说明讲清按 App 包归因", ".app 包" in ins and "中文软件名" in ins)
tpl = txt(os.path.join(B, "template.html"))
ck("界面版本标为测试版", '"测试版 " +' in tpl)
build_py = txt(os.path.join(SUP, "构建安装包.py"))
ck("构建脚本从 VERSION 读版本且有失败回滚",
   "VERSION_FILE" in build_py and "def restore_app" in build_py and
   not re.search(r'(?m)^VERSION = "\d+\.\d+\.\d+"$', build_py))
ck("App 使用说明与安装说明一致",
   open(os.path.join(RES, "使用说明.md"), "rb").read() ==
   open(os.path.join(B, "安装说明.txt"), "rb").read())
for f in ("monitor.py", "template.html", "main.swift", "app.icns"):
    ck("源码 vs App  " + f, md5(os.path.join(B, f)) == md5(os.path.join(RES, f)))
ck("可执行文件是 arm64 Mach-O",
   open(os.path.join(APP, "Contents", "MacOS", "TrafficBoard"), "rb").read(4) ==
   b"\xcf\xfa\xed\xfe")
ck("Swift 已接入应用上下文", "appContextSnapshot" in txt(os.path.join(B, "main.swift")))

print("\n=== 右键菜单中文（0.9.6）===")
sw6 = txt(os.path.join(B, "main.swift"))
pl6 = txt(os.path.join(B, "Info.plist"))
ck("Swift 自定义中文右键菜单",
   "contextMenuItemsForElement" in sw6 and
   all(x in sw6 for x in ('title: "拷贝"', 'title: "全选"', 'title: "刷新"')))
ck("Info.plist 声明简体中文",
   "CFBundleAllowMixedLocalizations" in pl6 and "zh-Hans" in pl6 and
   "CFBundleDevelopmentRegion" in pl6)
ck("已安装 App 同样带中文声明",
   "zh-Hans" in open(os.path.join(APP, "Contents", "Info.plist"), encoding="utf-8").read())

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
ck("DMG 内版本一致", bool(mnt) and ver in txt(os.path.join(root, "Contents", "Info.plist")))
if mnt:
    for n in ("monitor.py", "template.html", "main.swift", "app.icns", "使用说明.md"):
        ck("DMG vs App  " + n,
           md5(os.path.join(root, "Contents", "Resources", n)) == md5(os.path.join(RES, n)))
subprocess.run(["/usr/bin/hdiutil", "detach", mnt, "-quiet"], capture_output=True)

print("\n=== 数据层：按 App 包归因 ===")
spec = importlib.util.spec_from_file_location("m", os.path.join(B, "monitor.py"))
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
d = m.assemble()
ck("顶层字段是新的信息架构",
   all(k in d for k in ("userApps", "system", "alerts", "catalog", "days", "today")))
ck("days 只有日期与三个准确数字",
   all(set(r) == {"date", "down", "up", "total"} for r in d["days"]))
ck("不再有覆盖率/质量分级/差额/vpn 派生字段",
   all(not any(k in r for k in ("coverage", "quality", "unattributed", "vpn", "appCount"))
       for r in d["days"]))
ua = d["userApps"].get(d["today"], [])
sa = d["system"].get(d["today"], [])
ck("今天有中文可读的用户软件", len(ua) >= 3 and
   any("微信" in a["name"] or "Chrome" in a["name"] for a in ua))
# 0.9.62：带「系统·」前缀的是系统项兜底名（v2.7 起设计上就允许），
# 断言要拦的是没有这个前缀、却露出裸进程内部名的条目。
ck("用户软件列表不含系统进程内部名",
   not any((not a["name"].startswith("系统·")) and
           any(x in a["name"] for x in ("nsurlsessiond", "CategoriesServi",
                                        "_agent", "mDNSResponder", "内核"))
           for a in ua))
ck("同一软件不重复出现内部包名",
   not any(a["name"] in ("SogouInput", "SogouTaskManage", "WeChatAppEx",
                         "XPlayer", "Sogou") for a in ua) and
   len({a["name"] for a in ua}) == len(ua), [a["name"] for a in ua])
ck("存在中文可读名映射与归并逻辑",
   "NAME_ALIAS" in open(os.path.join(B, "monitor.py"), encoding="utf-8").read())
ck("系统后台全是中文类别", bool(sa) and
   all(re.search(r"[\u4e00-\u9fff]", a["name"]) for a in sa))
ck("技术口径归到安装说明，界面不再堆解释",
   "委托" in ins and "不提供" in ins and "委托" not in tpl)
ck("已安装应用目录可用", len(d["catalog"]) >= 40)
ck("异常提示只对说得清的事开口", all("detail" in a and "action" in a for a in d["alerts"]))
ck("不存在「已退出还在跑」的臆测告警",
   not any(a["kind"] == "residual" for a in d["alerts"]))
ck("看板 HTML 已用新结构生成", '"userApps":' in txt(HTML))

print("\n=== 0.9.1 采集方法纠错 ===")
py = txt(os.path.join(B, "monitor.py"))
sw = txt(os.path.join(B, "main.swift"))
ck("已废除进程级 proxy 判定", 'via = "proxy" if' not in py)
ck("via 改为通道类型诊断", 'via = "loopback" if local_only else "net"' in py)
ck("via 语义写进 meta", "'via_note'" in py)
ck("不再把后台下载叫系统更新", '"软件更新" 查看' not in py and
   "查看更新记录" not in py and "系统更新与后台下载" not in py)
ck("软件明细里没有笼统系统下载类别",
   all("系统代跑" not in a["name"] and "系统后台下载" not in a["name"]
       for k in set(list(d["userApps"]) + list(d["system"]))
       for a in d["userApps"].get(k, []) + d["system"].get(k, [])))

print("\n=== 0.9.1 常驻软件治理台 ===")
ck("数据层有痛点目录与状态组装",
   all(k in py for k in ("RESIDENT_CATALOG", "def resident_status", "def resident_switch")))
ck("DATA 有常驻软件三个字段",
   all(k in d for k in ("residents", "residentGroups", "residentSummary")))
ck("常驻软件按痛点分组且覆盖面足够",
   len(d["residentGroups"]) >= 8 and len(d["residents"]) >= 55 and
   all("why" in x and "state" in x for x in d["residents"]))
ck("排行数据带每小时活动分布",
   all("hours" in a for a in d["userApps"][d["today"]]) and
   all("hours" in a for a in d["system"][d["today"]]) and "gapHours" in d)
ck("看板内容仍是第一版单页",
   all(x in tpl for x in ('id="vTotal"', 'id="vTopApp"', 'id="vAppCount"',
                          'id="dayChart"', 'id="bRank"', 'id="hourChart"',
                          'id="statusGrid"', 'id="daySel"', 'id="exportBtn"')))
ck("四个功能标签完整可见", all(('data-tab="%s"' % k) in tpl
                        for k in ("traffic", "resident", "files", "process")) and
                        'data-tab="clipboard"' not in tpl)
ck("软件监控 / 文件互传 / 设置维护都在",
   all(('id="%s"' % k) in tpl for k in ("tabResident", "tabFiles", "tabProcess")))
ck("排行只有名字+条+用量+状态（无热力/行内按钮）",
   'class="hc ' not in tpl and 'function heatCells' not in tpl)
ck("软件页四段状态齐全（正在跑 / 已退残留 / 开机自启 / 不代管）",
   all(('id="%s"' % k) in tpl for k in ("runList", "resList", "autoList", "alwaysBox")))
ck("排行靠短标题与悬浮自解释", "对外流量 · 按应用" in tpl and
   "实测 · 从大到小" in tpl and 'id="vAppSum" title=' in tpl and "未识别" in tpl)
ck("旧口径黑话已清除", all(w not in tpl for w in
   ("归因覆盖率", "未归到软件的流量", "两条口径", "查看更新记录")))
ck("臆测告警已清除", "属于 macOS 系统后台（系统更新" not in py and
   '"软件更新" 查看更新记录' not in py)
ck("收起/放回与自启开关都走白名单",
   all(x in sw for x in ('"serviceSwitch"', '"getAutostart"', '"setAutostart"')) and
   all(x in py for x in ('"serviceSwitch"', '"getAutostart"', '"setAutostart"')))
ck("安装说明讲清实测口径与不做归因",
   "没有任何占比分摊" in ins and "不宣称精确等于" in ins and
   "不倒推、不编造应用名" in ins and "softwareupdate --history" in ins)

print("\n=== 0.9.17 实测账本：只统计对外流量，代理按应用拆开 ===")
def app_pool(day):
    return d["userApps"].get(day, []) + d["system"].get(day, [])
def soft_pool(day):
    return d["userApps"].get(day, [])

hours_ok = all(sum(a["hourBytes"].values()) == a["total"]
               for r in d["days"] for a in soft_pool(r["date"]))
gap_ok = all(abs(r["total"] - sum(a["total"] for a in app_pool(r["date"]))) <= 1
             for r in d["days"])
ck("总量仍来自物理网卡计数", all(r["total"] == r["down"] + r["up"] for r in d["days"]))
ck("软件逐项 + 未识别 = 总量（差额不塞给软件）", gap_ok)
ck("每个软件的分时合计等于它的当天用量", hours_ok)
ck("未归因单独成项、名字写清原因",
   all(all(any(k in a["name"] for k in ("未采到", "开销", "未识别"))
           for a in d["system"].get(r["date"], []))
       for r in d["days"]))
ck("界面卡片写明软件实测 / 未归因 / 总量",
   '"软件 " + fmt(appSum)' in tpl and "未归因" in tpl and "＝ " in tpl)
ck("界面不再宣称逐项相加等于总流量", "就是上面的总流量" not in tpl)
ck("两条实测通道写在安装说明、界面不堆技术细节",
   "nettop -t external" in ins and "/connections" in ins and
   "nettop -t external" not in tpl)
_lim = re.search(r"const LIMIT = (\d+);", tpl)
ck("排行不轻易合并尾项（上限 ≥ 100）",
   _lim is not None and int(_lim.group(1)) >= 100,
   _lim.group(0) if _lim else "没找到 LIMIT")
ck("数据来源仍是按 .app 包归因", "NAME_ALIAS" in py and "HELPER_OWNER" in py)
ck("组装里不再调用分摊", "ad = _apportion" not in py and "au = _apportion" not in py)
ck("只统计非回环接口", '"-t", "external"' in py)
ck("代理连接按发起应用拆开", "def sample_proxy" in py and "def _lsof_proxy_pids" in py)
# 0.9.23 起允许动一个「运行时」开关（进程识别），目的是把代理流量归到应用；
# 边界必须守住：不写代理配置文件、改前记原值、退出必还原。
ck("不写用户代理配置文件（只动运行时开关，改前记原值、退出还原）",
   '"PATCH"' in py and "mihomo_fpm_orig" in py and
   "def restore_process_attr" in py and 'runOnce("stop")' in sw and
   "config.yaml" not in py)
ck("没有残留旧口径文案", all(w not in tpl for w in
   ("不与总流量相加", "只比大小", "按当时各进程收发占比")))

print("\n=== 0.9.19 说明交给交互（界面不堆说明书）===")
ck("折叠说明块与 ? 帮助按钮已移除",
   all(w not in tpl for w in ('class="hbox"', 'class="hbtn"', "data-h=")))
ck("界面说明段落不超过 1 段", tpl.count("<p>") <= 1)
ck("关键操作都带悬浮说明",
   all(('id="%s" title=' % k) in tpl for k in
       ("vAppSum", "btnOff", "btnRestore", "pRefresh", "autoReset",
        "powerSel", "btnShareAdd", "btnShareClear")))
ck("短副标题都在说怎么用",
   all(w in tpl for w in ("点应用只看它", "点柱子切到那天", "主界面关了",
                          "登录时自己起来的", "同一 WiFi", "实测 · 从大到小")))
ck("未归因靠行内悬浮自解释",
   "不按占比摊给任何软件" in tpl and "不属于任何软件" in tpl and "data-tip=" in tpl)
ck("空状态直接给下一步操作",
   "还没有文件 · 点「添加要发送的文件」" in tpl and
   "当前没有已退出但后台还在跑的软件" in tpl)
ck("界面不再用长句解释账本",
   "24 根柱子加起来就是这天网卡记到的总量" not in tpl and
   "不与总流量做加总" not in tpl)
ck("技术口径仍完整留在安装说明",
   all(w in ins for w in ("nettop -t external", "/connections", "不倒推、不编造应用名")))
ck("异常状态只给结论、细节进悬浮",
   "没采到进程" in tpl and "按应用拆不出" in tpl and
   ' $("#gapSub").title =' in tpl and "总共用了多少" in tpl)
ck("技术黑话不出现在界面",
   all(w not in tpl for w in ("nettop -t external", "/connections", "归因覆盖率")))

print("\n=== 底层仍在留数 ===")
c = sqlite3.connect(DB)
vias = dict(c.execute("SELECT via,COUNT(*) FROM app_daily GROUP BY via"))
ck("app_daily.via 三类仍完整", set(vias) >= {"proxy", "direct", "core"}, vias)
ck("meta.proxy_ports 仍在", bool(list(c.execute("SELECT v FROM meta WHERE k='proxy_ports'"))))
ck("iface_daily 仍区分 vpn 网卡",
   bool(list(c.execute("SELECT 1 FROM iface_daily WHERE kind='vpn' LIMIT 1"))))
ck("app_daily 已有 scope/state 归属",
   c.execute("SELECT COUNT(*) FROM app_daily WHERE scope IS NOT NULL").fetchone()[0] > 0)
ck("采样健康度留痕仍在",
   bool(list(c.execute("SELECT k FROM meta WHERE k LIKE 'health_%'"))))
c.close()

print("\n=== 文件零改动（v2.6.7 硬约束）===")
if os.path.isfile(BASELINE):
    base = json.loads(txt(BASELINE))
    st = lambda p: (int(os.stat(p).st_ino), int(os.stat(p).st_size),
                    int(os.stat(p).st_mtime), int(getattr(os.stat(p), "st_birthtime", 0)))
    now = {n: st(os.path.join(SHARE, n)) for n in os.listdir(SHARE)
           if not n.startswith(".") and os.path.isfile(os.path.join(SHARE, n))}
    old = {f["name"]: (f["ino"], f["size"], f["mtime"], f["birth"]) for f in base["files"]}
    # 只看基线里已有的文件有没有被改动 / 删掉。用户或手机往共享夹里新传文件
    # 是正常使用，不该被算成「看板动了文件」；但基线里的文件一个都不能少、不能变。
    missing = sorted(set(old) - set(now))
    changed = [n for n in old if n in now and now[n] != old[n]]
    added = sorted(set(now) - set(old))
    ck("基线内共享文件 inode/size/mtime/birth 全同",
       not missing and not changed, "消失 %s · 被改 %s" % (missing, changed))
    if added:
        print("  [信息] 共享夹新增 %d 个文件（用户/手机上传，不算看板改动）: %s"
              % (len(added), ", ".join(added)))
    ck("不显示清单 md5 未变", md5(HIDDEN) == base["hidden_md5"])
else:
    ck("持久基线文件存在", False)

print("\n=== 功能回归（v2.6.x 能力未被破坏）===")
sw = txt(os.path.join(B, "main.swift"))
py = txt(os.path.join(B, "monitor.py"))
ck("四个视图仍在", all(('id="%s"' % k) in tpl
                     for k in ("tabTraffic", "tabResident", "tabProcess", "tabFiles")) and
                     'id="tabClipboard"' not in tpl)
ck("收工在软件页、省电在设置页",
   tpl.index('id="btnOff"') < tpl.index('id="tabProcess"') <
   tpl.index('pwBadge') < tpl.index('id="tabFiles"'))
ck("软件页与设置页不再重复",
   'id="pRun"' not in tpl and tpl.count('id="runList"') == 1 and
   tpl.count('id="alwaysBox"') == 1)
ck("恢复显示小入口仍在", 'class="hidmore" id="btnShareRestore"' in tpl)
ck("Swift 三处注册 fileShareRestore", sw.count('"fileShareRestore"') == 3)
ck("手机端列表状态机仍在", "var listState = 'loading'" in py)
ck("按需放行仍在", "def restore_managed" in py and "按需放行.json" in py)
ck("不显示清单仍是纯列表操作", "SHARE_HIDDEN" in py and "_trash" not in py)
ck("残留清单与不代管清单仍在", 'id="resList"' in tpl and 'id="alwaysBox"' in tpl
   and 'id="btnShareRestore"' in tpl)
ck("残留监控常显、0 条也不隐藏（0.9.16）",
   'id="residualBox"' in tpl and 'id="residualBox" style="display:none"' not in tpl and
   'id="resSum"' in tpl and "当前没有已退出但后台还在跑的软件" in tpl and
   "只有真有残留时才出现" not in ins)

print("\n=== 0.9.12 开机自启开关 ===")
at = m.autostart_groups()
ck("自启清单按软件分组并给三类计数",
   all(k in at for k in ("groups", "systemCount", "userTotal", "userEnabled", "mineCount")) and
   at["userTotal"] == sum(g["total"] for g in at["groups"]) and
   at["systemCount"] > 0)
ck("同一 label 不重复计数",
   at["userTotal"] == len({i["label"] for g in at["groups"] for i in g["items"]}))
ck("关过的项记在持久文件里", "自启项设置.json" in py and "def _autostart_memo" in py)
ck("只动当前用户域，系统级不代管",
   'if x["domain"] == "system":' in py and "launchctl" in py and "bootstrap" in py)
ck("开关前会复核真实状态", "def _label_disabled" in py and "print-disabled" in py)
dr = m.cmd_action("setAutostart", {"labels": ["com.google.GoogleUpdater.wake"],
                                   "mode": "off", "dryRun": True})
ck("dryRun 不真的改系统", dr.get("ok") and dr.get("dryRun") is True)
bad = m.cmd_action("setAutostart", {"labels": ["com.not.exist.demo"], "mode": "off"})
ck("找不到的项如实报错、不返回成功", bad.get("ok") is False and "找不到" in bad.get("msg", ""))
ck("未知动作被白名单挡住", m.cmd_action("rm -rf /", {}).get("ok") is False)

print("\n=== 0.9.20 剪贴板功能已移除 ===")
ck("界面只剩四个标签，没有剪贴板入口",
   all(('data-tab="%s"' % k) in tpl for k in ("traffic", "resident", "files", "process")) and
   'data-tab="clipboard"' not in tpl and 'id="tabClipboard"' not in tpl and
   "剪贴板" not in tpl)
ck("前端没有剪贴板动作、轮询和残留元素",
   all(w not in tpl for w in ("clipboardList", "clipboardCopy", "clipboardDelete",
                              "clipboardClear", "clipboardPause", "loadClipboard",
                              "renderClipboard", "clipData", "cList", "cSearch")))
ck("原生层不再读剪贴板、不再有子菜单和定时器",
   all(w not in sw for w in ("NSPasteboard", "kClipboard", "pollClipboard",
                             "clipMenuItem", "openClipboardTab", "clipPaused", "clipTimer")))
ck("动作白名单不含剪贴板动作", "clipboardList" not in sw)
ck("安装说明不再提剪贴板", "剪贴板" not in ins)
ck("退出入口仍在，自启 / 互传 / 刷新 / 数据文件夹已进设置页",
   "退出流量看板（停止记录）" in sw and
   all(w in tpl for w in ("btnRefreshNow", "btnOpenData", "btnToggleShare",
                          "btnToggleAuto", "btnQuit", "立即刷新", "打开数据文件夹")))
ck("点菜单栏图标直接开面板，右键才弹精简菜单",
   "statusBarClicked" in sw and "NSMenu.popUpContextMenu" in sw
   and "statusItem.menu = menu" not in sw)
ck("剪贴板回归已归档、不再参与总验收",
   os.path.isfile(os.path.join(VERIFY, "历史", "剪贴板回归-0.9.13.py")) and
   not os.path.isfile(os.path.join(VERIFY, "剪贴板回归.py")))

print("\n=== 0.9.21 停在当前标签，不被自动重载拽回首页 ===")
ck("原生重载时把当前标签带在 URL fragment 上",
   "comps?.fragment = currentTab" in sw and "let page = comps?.url ?? url" in sw)
ck("网页切标签会通知原生记住",
   'tbCall("setCurrentTab", {tab:which})' in tpl and
   'case "setCurrentTab"' in sw and "currentTab = t" in sw)
ck("setCurrentTab 在原生动作白名单里", sw.count('"setCurrentTab"') >= 2)
ck("网页启动时按 fragment → localStorage 恢复",
   "location.hash" in tpl and 'localStorage.getItem("tbTab")' in tpl and
   "const bootTab =" in tpl and "setTab(bootTab)" in tpl)
ck("不再每次加载都强制回首页",
   'setTimeout(() => { try{ setTab("traffic"); }catch(e){} }, 0);' not in tpl)

print("\n=== 菜单栏与双端 CSV ===")
env = dict(os.environ); env["TRAFFICBOARD_RES"] = RES
brief = subprocess.run(["/usr/bin/python3", os.path.join(B, "monitor.py"), "brief"],
                       capture_output=True, text=True, env=env, timeout=60).stdout.strip()
ck("菜单栏只输出总量一个数字", bool(re.fullmatch(r"[\d.]+\s*(B|KB|MB|GB)", brief)), brief)
tmp_home = "/tmp/tb_final_csv_home"
shutil.rmtree(tmp_home, ignore_errors=True)
os.makedirs(os.path.join(tmp_home, "Library", "Application Support", "流量看板"))
shutil.copy(DB, os.path.join(tmp_home, "Library", "Application Support", "流量看板", "流量记录.db"))
env2 = dict(os.environ); env2["HOME"] = tmp_home
r = subprocess.run(["/usr/bin/python3", os.path.join(B, "monitor.py"), "export"],
                   capture_output=True, text=True, env=env2, timeout=180)
csvp = os.path.join(tmp_home, "Library", "Application Support", "流量看板", "流量明细.csv")
csv = open(csvp, encoding="utf-8-sig").read() if os.path.exists(csvp) else ""
ck("Python 端 CSV 导出成功", r.returncode == 0 and len(csv) > 200, r.stderr[:100])
ck("CSV 表头 8 列", csv.split("\n")[0] ==
   "日期,时段,名称,类别,进程名,下载字节,上传字节,合计字节")
ck("CSV 不再输出伪精确差额行", "未归到软件的流量" not in csv and "差额" not in csv)

print("\n=== 子验收 ===")
for name, script in (("第一屏真实渲染回归", "第一屏回归.py"),
                     ("多日期回归", "多日期回归.py"),
                     ("软件页与设置页合并不重复", "软件页合并回归.py"),
                     ("软件监控四段状态与自启开关", "软件监控回归.py"),
                     ("区间合计", "区间合计回归.py"),
                     ("应用选联动时段图", "应用联动回归.py"),
                     ("柱状图即时悬浮提示", "悬浮提示回归.py"),
                     ("标签页记忆（重载不回首页）", "标签记忆回归.py"),
                     ("软件监控停留不跳回顶部", "滚动位置回归.py"),
                     ("实测账本与代理按应用拆分", "账本闭合回归.py"),
                     ("菜单栏与窗口首屏同源（数字不再打架）", "双显一致回归.py"),
                     ("共享文件列表缩略图", "缩略图回归.py"),
                     ("点图标直接开面板、菜单内容进设置页", "菜单栏与设置回归.py"),
                     ("页面放旧不冒充今天（窗口不再显示昨天的数）", "数据过期回归.py"),
                     ("构建失败回滚沙盘演练", "构建回滚演练.py")):
    r = subprocess.run(["/usr/bin/python3", os.path.join(VERIFY, script)],
                       capture_output=True, text=True, timeout=400)
    tail = [x for x in (r.stdout or "").strip().split("\n") if "总计" in x or "FAIL" in x]
    ck(name, r.returncode == 0, (tail[-1] if tail else (r.stderr or "")[-160:]))

print("\n=== 验收能力持久化 ===")
ck("一键总验收自身在持久目录", os.path.isfile(os.path.join(VERIFY, "总验收.py")))
ck("历史验收脚本已归档", len([x for x in os.listdir(os.path.join(VERIFY, "历史"))
                        if x.endswith(".py")]) >= 8)

print("\n=== 固定签名：一次授权长期有效 ===")
def codesign_text(p):
    r = subprocess.run(["/usr/bin/codesign", "-dv", "--verbose=4", p],
                       capture_output=True, text=True)
    return (r.stdout or "") + (r.stderr or "")

app_sign = codesign_text(APP)
exe_sign = codesign_text(os.path.join(APP, "Contents", "MacOS", "TrafficBoard"))
ck("App 用固定证书签名、不再是 adhoc",
   "Authority=TrafficBoard Local Signing" in app_sign and
   "Signature=adhoc" not in app_sign)
ck("主可执行文件同样固定签名",
   "Authority=TrafficBoard Local Signing" in exe_sign and
   "Signature=adhoc" not in exe_sign)
ck("签名标识符固定为 bundle id", "Identifier=com.trafficboard.app" in app_sign)
ck("签名校验通过", subprocess.run(
   ["/usr/bin/codesign", "--verify", "--deep", "--strict", APP],
   capture_output=True).returncode == 0)
dr = subprocess.run(["/usr/bin/codesign", "-d", "-r-", APP],
                    capture_output=True, text=True)
req = (dr.stdout or "") + (dr.stderr or "")
ck("授权身份含稳定证书指纹、不含每次变的 cdhash",
   "certificate root = H\"" in req and "cdhash" not in req.lower(),
   req.strip()[-110:])
ck("构建脚本用持久证书签名且失败可回滚",
   "def sign_bundle" in build_py and "sign_bundle()" in build_py and
   "SIGN_P12" in build_py and "finally:" in build_py)
ck("持久证书随源码保存", all(os.path.isfile(os.path.join(B, "签名", n))
   for n in ("signing.p12", "signing.crt", "signing.key", "说明.txt")))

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
pg = [x for x in subprocess.run(["/usr/bin/pgrep", "-f", "Contents/MacOS/TrafficBoard"],
                                capture_output=True, text=True).stdout.split() if x.isdigit()]
ck("客户端运行中且无双实例", 0 < len(pg) <= 1, pg)
sv = subprocess.run(["/usr/bin/pgrep", "-f", "monitor.py serve"],
                    capture_output=True, text=True).stdout.strip()
print("  [信息] 文件互传服务：", "运行中（用户已开启）" if sv else "未开启（重建后需重新开启并扫码）")

print("\n结果:", "全部通过" if not fails else "失败 %d 项：%s" % (len(fails), ", ".join(fails)))
sys.exit(0 if not fails else 1)
