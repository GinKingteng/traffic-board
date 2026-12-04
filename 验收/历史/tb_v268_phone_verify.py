#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""v2.6.8 手机端验收：loading / empty / error / timeout / ok 五态 + 状态切换 + 重试。

做法：从 monitor.py 取 PHONE_HTML，注入 mock fetch（模拟各种 /list 响应），
用无头 Chrome 真实执行页面 JS，再把探针结果从 --dump-dom 里读回来。
"""
import base64
import importlib.util
import json
import os
import re
import subprocess

M = ("/Users/jianqingteng/Library/Application Support/流量看板/"
     "构建资源/monitor.py")
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
NODE = ("/Users/jianqingteng/.workbuddy/binaries/node/"
        "versions/22.22.2-6/bin/node")

spec = importlib.util.spec_from_file_location("tb", M)
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
phone = m.PHONE_HTML
js = "\n".join(re.findall(r"<script[^>]*>(.*?)</script>", phone, re.S))
open("/tmp/tb_v268_phone.js", "w", encoding="utf-8").write(js)
r = subprocess.run([NODE, "--check", "/tmp/tb_v268_phone.js"],
                   capture_output=True, text=True)
print("JS 语法:", "通过" if r.returncode == 0 else r.stderr[:400])

EMPTY_TXT = "暂无文件，上传或让电脑端添加后会出现在这里"
NET_TXT = "连不上电脑，请确认看板还开着、文件互传已开启"
SLOW_TXT = "连接较慢，点下方「重试」再试一次"

FILES3 = [
    {"name": "IMG_01.HEIC", "size": 4718592, "mtime": "11-11 08:58"},
    {"name": "IMG_02.HEIC", "size": 4508877, "mtime": "11-11 08:59"},
    {"name": "季度汇报.pdf", "size": 2483021, "mtime": "11-11 09:00"},
]
FILES2 = FILES3[:2]


def mock(resp, hang=False, queue=None, reject=False):
    return """<script>
window.__LIST_CALLS__ = 0;
window.__REMOVED__ = '';
window.__HANG__ = %s;
window.__QUEUE__ = %s;
window.__RESP__ = %s;
window.fetch = function(url, opt){
  if(%s) return Promise.reject(new Error('offline'));
  if(String(url).indexOf('/list') === 0){
    window.__LIST_CALLS__++;
    if(window.__HANG__) return new Promise(function(){});
    var d = window.__QUEUE__.length ? window.__QUEUE__.shift() : window.__RESP__;
    return Promise.resolve({ json: function(){ return Promise.resolve(d); } });
  }
  if(String(url).indexOf('/remove') === 0){
    window.__REMOVED__ = String(url);
    return Promise.resolve({ json: function(){
      return Promise.resolve({ok:true, msg:'已从共享列表移除，文件仍原样留在共享文件夹'}); } });
  }
  return Promise.resolve({ json: function(){ return Promise.resolve({ok:false}); } });
};
</script>""" % (
        "true" if hang else "false",
        json.dumps(queue or [], ensure_ascii=False),
        json.dumps(resp, ensure_ascii=False),
        "true" if reject else "false")


def snap_expr():
    return """(function(){
  var e = document.querySelector('#list .empty');
  return { text: document.getElementById('list').textContent.replace(/\\s+/g,' ').trim(),
           emptyText: e ? e.textContent.trim() : '',
           emptyBad: e ? e.classList.contains('bad') : false,
           rows: document.querySelectorAll('#list .row').length,
           btn: document.getElementById('reload').textContent.trim(),
           state: listState,
           calls: window.__LIST_CALLS__ };
})()"""


PROBE = r"""<script>
var __OUT__ = {};
function __emit(){
  var d = document.createElement('div'); d.id = 'PROBE';
  d.setAttribute('data-j', btoa(unescape(encodeURIComponent(JSON.stringify(__OUT__)))));
  document.body.appendChild(d);
}
__EXTRA__
setTimeout(function(){
  __OUT__.first = __SNAP__;
  __STEPS__
}, __DELAY__);
</script>"""


def build(name, resp, steps="", hang=False, queue=None, extra="",
          reject=False, delay=500):
    page = phone.replace("</head>",
                         mock(resp, hang, queue, reject) + extra + "</head>")
    page = page.replace("</style>",
                        "html,body{max-width:390px;margin:0}\n</style>")
    probe = (PROBE.replace("__EXTRA__", "")
                  .replace("__SNAP__", snap_expr())
                  .replace("__STEPS__", steps)
                  .replace("__DELAY__", str(delay)))
    page = page.replace("</body>", probe + "</body>")
    p = "/tmp/tb_v268_%s.html" % name
    open(p, "w", encoding="utf-8").write(page)
    return p


def chrome(src, budget=1600, png=None):
    args = [CHROME, "--headless=new", "--disable-gpu", "--no-sandbox",
            "--hide-scrollbars", "--force-device-scale-factor=1",
            "--virtual-time-budget=%d" % budget,
            "--window-size=390,844", "--dump-dom", "file://" + src]
    r = subprocess.run(args, capture_output=True, text=True, timeout=150)
    dom = r.stdout
    mt = re.search(r'<div id="PROBE" data-j="([^"]+)"', dom)
    if not mt:
        print("  ! 探针没跑出来:", dom[-500:])
        return {}
    return json.loads(base64.b64decode(mt.group(1)).decode("utf-8"))


def step_js(varname, action, delay=260):
    """执行 action，等 delay 毫秒（虚拟时间）后把快照写入 __OUT__[varname]。"""
    return ("%s\nsetTimeout(function(){ __OUT__.%s = %s; %s }, %d);"
            % (action, varname, snap_expr(), "__emit();" if varname == "last" else "", delay))


results = {}
scenes = {}

# 1. 空列表（用户实际投诉的场景）
scenes["empty"] = dict(
    resp={"ok": True, "files": []},
    steps=("refresh(); refresh();\n"
           "setTimeout(function(){ __OUT__.second = %s; __emit(); }, 700);"
           % snap_expr()))

# 2. 服务端返回错误
scenes["error_msg"] = dict(
    resp={"ok": False, "msg": "口令已失效，请重新扫码"},
    steps="__emit();")

# 3. 网络断开：fetch reject
scenes["error_net"] = dict(
    resp={"ok": True, "files": FILES3}, reject=True,
    steps="__emit();")

# 4. 弱网挂起 8 秒
scenes["timeout"] = dict(
    resp={"ok": True, "files": []}, hang=True, delay=8500,
    steps="__emit();")

# 5. 正常列表
scenes["ok"] = dict(
    resp={"ok": True, "files": FILES3},
    steps="__emit();")

# 6. 空 -> 有数据（先空，再刷新成 3 个）
scenes["empty_to_ok"] = dict(
    resp={"ok": True, "files": []},
    steps=("window.__RESP__ = %s; refresh(true);\n"
           "setTimeout(function(){ __OUT__.second = %s; __emit(); }, 400);"
           % (json.dumps({"ok": True, "files": FILES3}, ensure_ascii=False),
              snap_expr())))

# 7. 有数据 -> 空（先 3 个，再刷新成空）
scenes["ok_to_empty"] = dict(
    resp={"ok": True, "files": FILES3},
    steps=("window.__RESP__ = %s; refresh(true);\n"
           "setTimeout(function(){ __OUT__.second = %s; __emit(); }, 400);"
           % (json.dumps({"ok": True, "files": []}, ensure_ascii=False),
              snap_expr())))

# 8. 错误态点「重试」恢复成正常列表
scenes["retry"] = dict(
    resp={"ok": False, "msg": "口令已失效"},
    steps=("window.__RESP__ = %s; document.getElementById('reload').click();\n"
           "setTimeout(function(){ __OUT__.second = %s; __emit(); }, 400);"
           % (json.dumps({"ok": True, "files": FILES3}, ensure_ascii=False),
              snap_expr())))

# 9. 移除成功后强制刷新（列表少一行）
scenes["remove"] = dict(
    resp={"ok": True, "files": FILES3},
    steps=("window.__RESP__ = %s;\n"
           "var b = document.querySelector('#list .rm'); b.click(); b.click();\n"
           "setTimeout(function(){ __OUT__.second = %s; "
           "__OUT__.removed = window.__REMOVED__; __emit(); }, 450);"
           % (json.dumps({"ok": True, "files": FILES2}, ensure_ascii=False),
              snap_expr())))

for name, cfg in scenes.items():
    budget = 11000 if name == "timeout" else 2400
    p = build(name, **cfg)
    out = chrome(p, budget)
    results[name] = out
    print("\n--- %s ---" % name)
    for k, v in out.items():
        print("  %-8s %s" % (k, v))

f = results.get("first", {})
checks = {
    "JS 语法通过": r.returncode == 0,
    "显式状态机 listState": "var listState = 'loading'" in js,
    "四态齐备": all(x in js for x in ("'empty'", "'error'", "'ok'", "'loading'")),
    "空态文案是「暂无文件」": "暂无文件，上传或让电脑端添加后会出现在这里" in js,
    "不再有「共享文件夹还是空的」": "共享文件夹还是空的" not in js,
    "错误态红色样式": ".empty.bad" in phone and "state === 'error' ? ' bad'" in js,
    "8 秒加载超时": "}, 8000);" in js and SLOW_TXT in js,
    "刷新按钮可变「重试」": "state === 'error' ? '重试'" in js,
    "移除后强制刷新": "refresh(true)" in js,
    "点刷新走强制刷新": "reloadBtn.onclick = function(){ refresh(true); }" in js,
    "页脚口径（电脑看板恢复）": "移除后可在电脑看板恢复显示" in phone,
    "旧版 listReady 已清除": "listReady" not in js,
    "confirm 仍未回归": "confirm(" not in js,
    "进度节流仍在": "120 - (Date.now() - lastAt)" in js,
    "DOM 行复用仍在": "old[f.name]" in js,
    "20 秒轮询仍在": "}, 20000);" in js,
}
checks.update({
    "① 空列表显示暂无文件": results["empty"]["first"]["emptyText"] == EMPTY_TXT
        and "读取中" not in results["empty"]["first"]["text"],
    "① 空态不等于 loading": results["empty"]["first"]["state"] == "empty",
    "① 空态按钮是「刷新列表」": results["empty"]["first"]["btn"] == "刷新列表",
    "① 空态不带红色错误样式": results["empty"]["first"]["emptyBad"] is False,
    "① 反复刷新不再卡住": results["empty"]["second"]["state"] == "empty"
        and results["empty"]["second"]["emptyText"] == EMPTY_TXT,
    "② 服务端错误显示原因": results["error_msg"]["first"]["emptyText"] == "口令已失效，请重新扫码",
    "② 服务端错误变「重试」": results["error_msg"]["first"]["btn"] == "重试",
    "② 服务端错误为 error 态": results["error_msg"]["first"]["state"] == "error"
        and results["error_msg"]["first"]["emptyBad"] is True,
    "③ 断网显示可操作提示": results["error_net"]["first"]["emptyText"] == NET_TXT,
    "③ 断网变「重试」": results["error_net"]["first"]["btn"] == "重试",
    "④ 弱网 8 秒转超时提示": results["timeout"]["first"]["emptyText"] == SLOW_TXT,
    "④ 超时态变「重试」": results["timeout"]["first"]["btn"] == "重试",
    "⑤ 正常列表 3 行": results["ok"]["first"]["rows"] == 3
        and results["ok"]["first"]["state"] == "ok",
    "⑥ 空 → 有数据不卡空态": results["empty_to_ok"]["second"]["rows"] == 3
        and results["empty_to_ok"]["second"]["state"] == "ok",
    "⑦ 有数据 → 空显示暂无文件": results["ok_to_empty"]["second"]["emptyText"] == EMPTY_TXT,
    "⑧ 错误态点重试恢复列表": results["retry"]["second"]["rows"] == 3
        and results["retry"]["second"]["btn"] == "刷新列表",
    "⑧ 重试确实发了新请求": results["retry"]["second"]["calls"] >= 2,
    "⑨ 移除后只剩 2 行": results["remove"]["second"]["rows"] == 2,
    "⑨ 移除请求带文件名": "/remove" in results["remove"].get("removed", ""),
})
print("\n=== 验收汇总 ===")
for k, v in checks.items():
    print("  [%s] %s" % ("OK" if v else "FAIL", k))
print("总计 %d 项，通过 %d 项" % (len(checks), sum(bool(v) for v in checks.values())))

# 空态截图
subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--no-sandbox",
                "--hide-scrollbars", "--force-device-scale-factor=1",
                "--virtual-time-budget=1600", "--window-size=390,844",
                "--screenshot=/tmp/tb_v268_empty.png",
                "file:///tmp/tb_v268_empty.html"],
               capture_output=True, text=True, timeout=120)
print("空态截图:", "/tmp/tb_v268_empty.png",
      "OK" if os.path.exists("/tmp/tb_v268_empty.png") else "失败")
raise SystemExit(0 if all(checks.values()) else 1)
