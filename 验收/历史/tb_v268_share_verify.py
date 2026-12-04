#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""v2.6.8 Mac 端验收：恢复显示从常驻大面板收起为标题旁小链接。

用真实生成的 看板.html，注入 WKWebView 消息桥 mock，跑真实页面 JS。
"""
import base64
import json
import os
import re
import subprocess

H = ("/Users/jianqingteng/Library/Application Support/流量看板/看板.html")
T = ("/Users/jianqingteng/Library/Application Support/流量看板/"
     "构建资源/template.html")
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
html = open(H, encoding="utf-8").read()
tpl = open(T, encoding="utf-8").read()

HIDDEN = [
    {"name": "IMG_20261111_084856.HEIC", "size": 3778716, "mtime": "11-11 08:50"},
    {"name": "IMG_20261111_084911.HEIC", "size": 3678726, "mtime": "11-11 08:51"},
    {"name": "IMG_20261111_085233.HEIC", "size": 3774624, "mtime": "11-11 08:52"},
    {"name": "IMG_20261111_085809.HEIC", "size": 4757284, "mtime": "11-11 08:58"},
    {"name": "IMG_20261111_085931.HEIC", "size": 4536272, "mtime": "11-11 08:59"},
    {"name": "IMG_20261111_090600.HEIC", "size": 3852017, "mtime": "11-11 09:06"},
    {"name": "IMG_20261111_112213.HEIC", "size": 3691010, "mtime": "11-11 11:22"},
    {"name": "Screenshot_2026-11-11.jpg", "size": 515143, "mtime": "11-11 09:01"},
]

BRIDGE = """<script>
window.__RESTORE_CALLS__ = [];
window.__STATUS_CALLS__ = 0;
window.__STATUS__ = %s;
window.webkit = {messageHandlers:{tbBridge:{postMessage:function(msg){
  var id = msg.id, action = msg.action, out;
  if(action === 'fileShareStatus'){
    window.__STATUS_CALLS__++;
    out = window.__STATUS__;
  } else if(action === 'fileShareRestore'){
    window.__RESTORE_CALLS__.push({all: !!msg.all, name: msg.name || ''});
    if(msg.all) window.__STATUS__.hidden = [];
    else window.__STATUS__.hidden = window.__STATUS__.hidden.filter(
      function(f){ return f.name !== msg.name; });
    out = {ok:true, restored:1, msg:'已恢复显示 1 个文件'};
  } else if(action === 'getStatus'){
    out = {ok:false};
  } else {
    out = {ok:true};
  }
  setTimeout(function(){
    var b64 = btoa(unescape(encodeURIComponent(JSON.stringify(out))));
    window.__tbCallback(id, true, b64);
  }, 10);
}}}};
try{ localStorage.removeItem('tbTab'); }catch(e){}
</script>"""


def status(hidden):
    return {"ok": True, "running": False, "files": [], "hidden": hidden,
            "total": 0, "url": "", "port": 0, "qr": "", "warning": "",
            "stale": False}


def snap():
    return """(function(){
  var more = document.getElementById('btnShareRestore');
  var panel = document.getElementById('shareHidden');
  var list = document.getElementById('shareHiddenList');
  var cs = getComputedStyle(more);
  return {
    moreDisplay: more.style.display,
    moreText: more.textContent.trim(),
    moreFont: cs.fontSize,
    moreParent: more.parentElement ? more.parentElement.className : '',
    panelDisplay: panel.style.display,
    panelClass: panel.className,
    panelHeight: Math.round(panel.getBoundingClientRect().height),
    listMax: getComputedStyle(list).maxHeight,
    listOverflow: getComputedStyle(list).overflowY,
    hiddenRows: list.querySelectorAll('.hidrow').length,
    restoreBtns: list.querySelectorAll('[data-restore]').length,
    oldBigPanel: document.querySelectorAll('.shbar,.shlist,#shareHiddenBar').length,
    summary: document.getElementById('shareSummary').textContent.trim(),
    listText: document.getElementById('shareList').textContent.replace(/\\s+/g,' ').trim(),
    hidOpen: (typeof hidOpen !== 'undefined') ? hidOpen : null,
    calls: window.__RESTORE_CALLS__.slice(),
    statusCalls: window.__STATUS_CALLS__
  };
})()"""


PROBE = r"""<script>
var __OUT__ = {};
function __emit(){
  var d = document.createElement('div'); d.id='PROBE';
  d.setAttribute('data-j', btoa(unescape(encodeURIComponent(JSON.stringify(__OUT__)))));
  document.body.appendChild(d);
}
setTab('files');
setTimeout(function(){
  __OUT__.first = __SNAP__;
  var more = document.getElementById('btnShareRestore');
  more.click();
  __OUT__.expanded = __SNAP__;
  more.click();
  __OUT__.collapsed = __SNAP__;
  more.click();   // 展开后做单条恢复
  var one = document.querySelector('#shareHiddenList [data-restore]');
  if(one) one.click();
  setTimeout(function(){
    __OUT__.afterOne = __SNAP__;
    document.getElementById('btnShareRestore').click();   // 收起，核对数量文案
    __OUT__.afterOneCollapsed = __SNAP__;
    document.getElementById('btnShareRestore').click();   // 再展开
    document.getElementById('btnShareRestoreAll').click();
    setTimeout(function(){
      __OUT__.afterAll = __SNAP__;
      __emit();
    }, 300);
  }, 300);
}, 250);
</script>"""


def make(path, hidden, probe, autosteps=None, w=1280):
    page = html.replace("</head>", BRIDGE % json.dumps(status(hidden), ensure_ascii=False)
                        + "</head>")
    if probe:
        page = page.replace("</body>",
                            PROBE.replace("__SNAP__", snap()) + "</body>")
    if autosteps:
        page = page.replace("</body>", "<script>" + autosteps + "</script></body>")
    open(path, "w", encoding="utf-8").write(page)
    return path


def dump(p, budget=1800):
    r = subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--no-sandbox",
                        "--hide-scrollbars", "--force-device-scale-factor=1",
                        "--virtual-time-budget=%d" % budget,
                        "--window-size=1280,900", "--dump-dom", "file://" + p],
                       capture_output=True, text=True, timeout=150)
    mt = re.search(r'<div id="PROBE" data-j="([^"]+)"', r.stdout)
    if not mt:
        print("  ! 探针没出来", r.stdout[-600:])
        return {}
    return json.loads(base64.b64decode(mt.group(1)).decode("utf-8"))


def shot(p, out, budget=1800, h=1000):
    subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--no-sandbox",
                    "--hide-scrollbars", "--force-device-scale-factor=1",
                    "--virtual-time-budget=%d" % budget,
                    "--window-size=1280,%d" % h, "--screenshot=" + out,
                    "file://" + p], capture_output=True, text=True, timeout=150)
    return out if os.path.exists(out) else None


r = dump(make("/tmp/tb_v268_share_probe.html", HIDDEN, True))
print("=== 交互探针 ===")
for k, v in r.items():
    print("  %-12s %s" % (k, v))

# 无隐藏项场景：小链接必须完全不出现
PROBE0 = r"""<script>
setTab('files');
setTimeout(function(){
  var more = document.getElementById('btnShareRestore');
  var d = document.createElement('div'); d.id='PROBE';
  d.setAttribute('data-j', btoa(unescape(encodeURIComponent(JSON.stringify({
    display: more.style.display,
    text: more.textContent.trim(),
    panel: document.getElementById('shareHidden').style.display,
    rows: document.querySelectorAll('.hidrow').length
  })))));
  document.body.appendChild(d);
}, 250);
</script>"""
p0 = html.replace("</head>", BRIDGE % json.dumps(status([]), ensure_ascii=False)
                  + "</head>").replace("</body>", PROBE0 + "</body>")
open("/tmp/tb_v268_share_none.html", "w", encoding="utf-8").write(p0)
r0 = dump("/tmp/tb_v268_share_none.html")
print("\n=== 无隐藏项 ===")
for k, v in r0.items():
    print("  %-12s %s" % (k, v))

# 截图：默认收起 / 点击展开
auto_closed = ("setTab('files');\n"
               "setTimeout(function(){ window.scrollTo(0,0); }, 200);")
auto_open = ("setTab('files');\n"
             "setTimeout(function(){ document.getElementById('btnShareRestore').click(); }, 220);")
pc = make("/tmp/tb_v268_share_closed.html", HIDDEN, False, auto_closed)
po = make("/tmp/tb_v268_share_open.html", HIDDEN, False, auto_open)
print("\n截图:", shot(pc, "/tmp/tb_v268_share_closed.png", 1200, 1050))
print("截图:", shot(po, "/tmp/tb_v268_share_open.png", 1200, 1050))

checks = {
    "源码已删除 .shbar/.shlist 大面板": ".shbar{" not in tpl and ".shlist{" not in tpl,
    "源码有 .hidmore 小链接": ".hidmore{" in tpl,
    "源码有 .hidpanel 折叠面板": ".hidpanel{" in tpl,
    "源码有 hidOpen 状态": "hidOpen = false" in tpl,
    "面板默认 display:none": 'id="shareHidden" style="display:none"' in tpl,
    "小链接默认 display:none": 'id="btnShareRestore" style="display:none"' in tpl,
    "小链接放在 head-acts（标题旁）": bool(re.search(
        r'class="head-acts"[\s\S]{0,600}id="btnShareRestore"', tpl)),
    "列表限高 168px 可滚动": "max-height:168px" in tpl or "max-height: 168px" in tpl,
    "仅 hidden>0 才显示小链接": 'more.style.display = hid.length ? "" : "none"' in tpl,
    "全部恢复入口仍在": 'id="btnShareRestoreAll"' in tpl,
    "单条恢复入口仍在": 'data-restore=' in tpl,
    "清空确认文案讲小链接": "标题旁的小链接里恢复" in tpl,
    "移除确认文案讲小链接": "可在标题旁的小链接里恢复" in tpl,
}
f = r.get("first", {})
e = r.get("expanded", {})
c = r.get("collapsed", {})
a1 = r.get("afterOne", {})
a1c = r.get("afterOneCollapsed", {})
a2 = r.get("afterAll", {})
checks.update({
    "① 默认只有小链接、无大面板": f.get("moreDisplay") == "" and f.get("oldBigPanel") == 0,
    "① 默认面板收起": f.get("panelDisplay") == "none" and f.get("hidOpen") is False,
    "① 小链接文案低调": f.get("moreText") == "已移除 8 个 · 恢复",
    "① 小链接 12px 灰色": f.get("moreFont") == "12px",
    "① 小链接在标题工具条里": "head-acts" in (f.get("moreParent") or ""),
    "① 隐藏项已预渲染 8 条": f.get("hiddenRows") == 8 and f.get("restoreBtns") == 8,
    "① 空列表提示正常": "暂无文件" in (f.get("summary") or ""),
    "② 点击才展开面板": e.get("panelDisplay") == "" and e.get("hidOpen") is True,
    "② 展开后小链接变「收起」": e.get("moreText") == "收起",
    "② 面板紧凑（< 260px）": 0 < e.get("panelHeight", 9999) < 260,
    "② 列表限高 168px": e.get("listMax") == "168px" and e.get("listOverflow") == "auto",
    "③ 再点收起": c.get("panelDisplay") == "none" and c.get("moreText") == "已移除 8 个 · 恢复",
    "④ 单条恢复真的发请求": any(x.get("name") and not x.get("all")
                                for x in a1.get("calls", [])),
    "④ 单条恢复后剩 7 条": a1.get("hiddenRows") == 7,
    "④ 展开态小链接显示「收起」": a1.get("moreText") == "收起",
    "④ 收起后文案更新为 7 个": a1c.get("moreText") == "已移除 7 个 · 恢复"
        and a1c.get("panelDisplay") == "none",
    "④ 恢复后仍保持展开便于连续操作": a1.get("panelDisplay") == "",
    "⑤ 全部恢复真的发请求": any(x.get("all") for x in a2.get("calls", [])),
    "⑤ 全部恢复后小链接消失": a2.get("moreDisplay") == "none",
    "⑤ 全部恢复后面板自动收起": a2.get("panelDisplay") == "none" and a2.get("hidOpen") is False,
    "⑤ 全部恢复后 0 条": a2.get("hiddenRows") == 0,
    "⑥ 无隐藏项时小链接不出现": r0.get("display") == "none" and r0.get("panel") == "none",
    "⑦ 默认状态截图已生成": os.path.exists("/tmp/tb_v268_share_closed.png"),
    "⑧ 展开状态截图已生成": os.path.exists("/tmp/tb_v268_share_open.png"),
})
print("\n=== 验收汇总 ===")
for k, v in checks.items():
    print("  [%s] %s" % ("OK" if v else "FAIL", k))
print("总计 %d 项，通过 %d 项" % (len(checks), sum(bool(v) for v in checks.values())))
raise SystemExit(0 if all(checks.values()) else 1)
