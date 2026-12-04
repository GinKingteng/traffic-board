#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""0.9.63 回归：点菜单栏图标直接开面板，下拉菜单内容搬进「设置」页。

左键行为是原生事件，验收用静态断言；设置页用 Chrome headless 真渲染。
"""
import base64
import json
import os
import re
import subprocess
import sys

HOME = os.path.expanduser("~")
SUP = os.path.join(HOME, "Library", "Application Support", "流量看板")
B = os.path.join(SUP, "构建资源")
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
TMP = "/tmp/tb_menu_settings_probe.html"

checks = []


def ck(name, ok, extra=""):
    checks.append((name, bool(ok), extra))


def txt(p):
    return open(p, encoding="utf-8").read()


sw = txt(os.path.join(B, "main.swift"))
tpl = txt(os.path.join(B, "template.html"))
ver = txt(os.path.join(B, "VERSION")).strip()

# ---------------------------------------------------------------- 静态
ck("版本号格式对（不绑死小版本）", re.match(r"^0\.9\.\d+$", ver) is not None, ver)
ck("菜单栏按钮绑了点击动作，左右键都触发",
   "btn.action = #selector(statusBarClicked(_:))" in sw
   and "sendAction(on: [.leftMouseUp, .rightMouseUp])" in sw)
ck("statusItem 不再常驻下拉菜单", "statusItem.menu = menu" not in sw)
ck("左键直接开面板、右键才弹菜单",
   "NSMenu.popUpContextMenu(statusMenu, with: e, for: btn)" in sw
   and "showWindow()" in sw.split("@objc func statusBarClicked")[1][:400])
ck("右键菜单只剩退出一项",
   "statusMenu = NSMenu()" in sw
   and sw.count("statusMenu.addItem(") == 1
   and "退出流量看板（停止记录）" in sw)
ck("旧菜单状态项与 updateMenu 已清理",
   all(w not in sw for w in ("updateMenu()", "stateItem", "autostartItem", "shareMenuItem")))
ck("四个新动作都在白名单与原生动作表里",
   all(sw.count('"%s"' % a) >= 2 for a in
       ("refreshNow", "openDataFolder", "quitAppAction", "appAutostartToggle")))
ck("runNativeAction 四个分支齐",
   all(('case "%s"' % a) in sw for a in
       ("refreshNow", "openDataFolder", "quitAppAction", "appAutostartToggle")))
ck("开机自启切换返回真实状态", "appAutostartSwitch" in sw and 'fileExists(atPath: kPlist)' in sw)
ck("设置页包含本机区与 5 个操作入口",
   all(w in tpl for w in ("id=\"tabProcess\"", "id=\"appState\"", "id=\"appVer\"",
                          "id=\"btnRefreshNow\"", "id=\"btnOpenData\"",
                          "id=\"btnToggleShare\"", "id=\"btnToggleAuto\"",
                          "id=\"btnQuit\"", "退出流量看板（停止记录）")))
ck("切到设置页会读取状态", "loadAppSettings()" in tpl and "if(which === \"process\"){" in tpl)
ck("页脚不再指引去菜单栏找数据文件夹", "菜单栏 ⇅ →「打开数据文件夹」" not in tpl)
ck("注释不再写「唯一退出入口是菜单栏」", "唯一退出入口是菜单栏" not in sw)

# ---------------------------------------------------------------- 真实渲染
board = os.path.join(SUP, "看板.html")
m = re.search(r"const DATA\s*=\s*(\{.*?\});", txt(board), re.S) if os.path.isfile(board) else None
page = tpl.replace("__DATA_JSON__", m.group(1) if m else "{}")

PROBE = r'''<script>
var __E__=[]; window.onerror=function(x){__E__.push(String(x));};
setTimeout(function(){
  try{ setTab('process'); }catch(e){ __E__.push('setTab:'+e); }
}, 100);
setTimeout(function(){
  try{ renderAppSettings({version:'__VER__', launchd:true}, {running:true}); }
  catch(e){ __E__.push('render:'+e); }
}, 500);
setTimeout(function(){
  var q=function(s){return document.querySelector(s)};
  var vis=function(s){var e=q(s);return !!e && e.offsetParent!==null};
  var names=['btnRefreshNow','btnOpenData','btnToggleShare','btnToggleAuto','btnQuit'];
  var out={
    tabVisible: getComputedStyle(q('#tabProcess')).display !== 'none',
    onTab: (function(){var e=document.querySelector('.tab.on');return e?e.dataset.tab:''})(),
    state: q('#appState')?q('#appState').textContent.trim():'',
    ver: q('#appVer')?q('#appVer').textContent.trim():'',
    auto: q('#btnToggleAuto')?q('#btnToggleAuto').textContent.trim():'',
    share: q('#btnToggleShare')?q('#btnToggleShare').textContent.trim():'',
    btns: names.map(function(n){return vis('#'+n)}),
    quitClass: q('#btnQuit')?q('#btnQuit').className:'',
    labels: names.map(function(n){return q('#'+n)?q('#'+n).textContent.trim():''})
  };
  try{ q('#btnQuit').click(); }catch(e){ __E__.push('quit:'+e); }
  setTimeout(function(){
    out.confirmVisible = getComputedStyle(q('#confirmBox')).display !== 'none';
    try{ q('#cfNo').click(); }catch(e){}
    // 其余按钮在预览模式点一遍，只要求不抛异常
    names.slice(0,4).forEach(function(n){
      try{ q('#'+n).click(); }catch(e){ __E__.push(n+':'+e); }
    });
    out.err = __E__;
    var d=document.createElement('div'); d.id='PROBE';
    d.setAttribute('data-j', btoa(unescape(encodeURIComponent(JSON.stringify(out)))));
    document.body.appendChild(d);
  }, 220);
}, 700);
</script>'''
open(TMP, "w", encoding="utf-8").write(
    page.replace("</body>", PROBE.replace("__VER__", ver) + "</body>"))
r = subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--no-sandbox",
                    "--hide-scrollbars", "--force-device-scale-factor=1",
                    "--virtual-time-budget=3200", "--window-size=1280,900",
                    "--dump-dom", "file://" + TMP],
                   capture_output=True, text=True, timeout=240)
mt = re.search(r'<div id="PROBE" data-j="([^"]+)"', r.stdout)
ck("浏览器探针跑通", mt is not None, (r.stdout or "")[-300:])
o = json.loads(base64.b64decode(mt.group(1)).decode("utf-8")) if mt else {}
ck("设置页确实可见", o.get("tabVisible") is True)
ck("设置标签高亮跟着切换（DOM 判定，不受 headless 过渡影响）",
   o.get("onTab") == "process", o.get("onTab"))
ck("版本与运行状态显示正确",
   o.get("ver") == "v" + ver and "每 20 秒记录" in (o.get("state") or ""),
   "ver=%s state=%s" % (o.get("ver"), o.get("state")))
ck("自启 / 互传开关显示真实状态",
   o.get("auto") == "开机自启：开（点击关闭）" and o.get("share") == "文件互传：开（点击关闭）",
   "auto=%s share=%s" % (o.get("auto"), o.get("share")))
ck("五个入口都在设置页可见", o.get("btns") == [True] * 5, str(o.get("btns")))
ck("退出按钮带危险样式", "quit" in (o.get("quitClass") or ""), o.get("quitClass"))
ck("退出先弹二次确认", o.get("confirmVisible") is True)
ck("按钮点击无脚本异常", not o.get("err"), str(o.get("err"))[:200])

bad = [x for x in checks if not x[1]]
for n, ok, e in checks:
    print(("  OK  " if ok else " FAIL ") + n + (("  → " + str(e)) if (e and not ok) else ""))
print("总计 %d/%d 通过" % (len(checks) - len(bad), len(checks)))
try:
    os.remove(TMP)
except OSError:
    pass
sys.exit(1 if bad else 0)
