#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""0.9.10 悬浮提示回归：柱状图不再用原生 title，鼠标移上去立刻出气泡。"""
import base64, importlib.util, json, os, re, subprocess, sys

B = os.path.expanduser("~/Library/Application Support/流量看板/构建资源")
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
spec = importlib.util.spec_from_file_location("m", os.path.join(B, "monitor.py"))
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
data = m.assemble()
raw = json.dumps(data, ensure_ascii=False, separators=(",", ":")).replace("</", "<\\/")
page = open(os.path.join(B, "template.html"), encoding="utf-8").read().replace("__DATA_JSON__", raw)

PROBE = r"""<script>
var __E__=[]; window.onerror=function(x){__E__.push(String(x));};
function fire(el, type){
  el.dispatchEvent(new PointerEvent(type, {bubbles:true, clientX:640, clientY:520}));
}
var out={err:__E__};
setTimeout(function(){
  var box=document.querySelector('#tipBox');
  out.boxExists=!!box;
  out.bars=document.querySelectorAll('#hourChart .hour-col').length;
  out.nativeTitle=document.querySelectorAll('#hourChart [title]').length;
  var col=document.querySelectorAll('#hourChart .hour-col')[8];
  out.hasTipAttr=!!(col && col.dataset.tip);
  if(col){ fire(col,'pointerover'); }
  out.on=!!(box && box.classList.contains('on'));
  out.text=box?box.innerText.replace(/\s+/g,' ').trim():'';
  setTimeout(function(){
    out.opacity=box?getComputedStyle(box).opacity:'';
    out.dur=box?getComputedStyle(box).transitionDuration:'';
    if(col){ fire(col,'pointerout'); }
    out.offAfterOut=box?!box.classList.contains('on'):true;
    // 未识别项按流量排序可能在第一行，但它没有分时数据；探针要选一个真实应用
    var apps=(DATA.userApps[selected]||[]).filter(function(a){
      return a.hourBytes && Object.keys(a.hourBytes).length; });
    var row=apps.length ? Array.prototype.slice.call(document.querySelectorAll('#bRank .brow'))
      .filter(function(r){return r.dataset.app===apps[0].name})[0] : null;
    if(row){ row.click(); }
    out.probeTarget=row?row.dataset.app:'none';
    setTimeout(function(){
      out.appCols=document.querySelectorAll('#hourChart .hour-col').length;
      out.appNativeTitle=document.querySelectorAll('#hourChart [title]').length;
      var cols=Array.prototype.slice.call(document.querySelectorAll('#hourChart .hour-col'));
      var c2=cols.filter(function(c){return (c.dataset.tip||'').indexOf('占它全天')>=0})[0] || cols[8];
      if(c2){ fire(c2,'pointerover'); }
      out.appText=box?box.innerText.replace(/\s+/g,' ').trim():'';
      var d=document.createElement('div');d.id='PROBE';
      d.setAttribute('data-j', btoa(unescape(encodeURIComponent(JSON.stringify(out)))));
      document.body.appendChild(d);
    },250);
  },180);
},400);
</script>"""

p = "/tmp/tb_100_tip.html"
open(p, "w", encoding="utf-8").write(page.replace("</body>", PROBE + "</body>"))
r = subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--no-sandbox",
                    "--hide-scrollbars", "--force-device-scale-factor=1",
                    "--virtual-time-budget=4500", "--window-size=1280,900",
                    "--dump-dom", "file://" + p], capture_output=True, text=True, timeout=180)
mt = re.search(r'<div id="PROBE" data-j="([^"]+)"', r.stdout)
if not mt:
    print("探针失败", (r.stdout or "")[-900:], (r.stderr or "")[-300:]); sys.exit(1)
o = json.loads(base64.b64decode(mt.group(1)).decode("utf-8"))
for k, v in o.items():
    print("  %-14s %s" % (k, json.dumps(v, ensure_ascii=False)[:150]))

checks = {
    "无 JS 错误": not o["err"],
    "气泡容器存在": o["boxExists"] is True,
    "24 根柱子": o["bars"] == 24,
    "柱子上没有原生 title": o["nativeTitle"] == 0,
    "每列带提示内容": o["hasTipAttr"] is True,
    "移上去立即显示": o["on"] is True and o.get("dur") in ("0.07s", "0.070s"),
    "提示含小时与数字": "点" in o["text"] and re.search(r"\d", o["text"]) is not None,
    "移开后收起": o["offAfterOut"] is True,
    "应用视角同样无原生 title": o["appNativeTitle"] == 0 and o["appCols"] == 24,
    "应用视角提示含占比": "占它全天" in o["appText"],
}
print("\n=== 悬浮提示验收 ===")
for k, v in checks.items():
    print("  [%s] %s" % ("OK" if v else "FAIL", k))
n = sum(bool(v) for v in checks.values())
print("总计 %d 项，通过 %d 项" % (len(checks), n))
sys.exit(0 if n == len(checks) else 1)
