#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""0.9.8 区间合计探针：默认全部、切近 7 天、点峰值日跳转。"""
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
setTimeout(function(){
  var q=function(s){return document.querySelector(s)};
  var out={err:__E__, days:%d};
  out.sumAll = q('#rangeSum') ? q('#rangeSum').innerText.replace(/\s+/g,' ') : '';
  out.totalAll = q('#vTotal') ? q('#vTotal').innerText : '';
  out.segBtns = Array.prototype.slice.call(document.querySelectorAll('#seg button'))
    .filter(function(b){return b.offsetParent!==null}).map(function(b){return b.innerText});
  try{
    var b7 = Array.prototype.slice.call(document.querySelectorAll('#seg button'))
      .filter(function(b){return b.dataset.r==='7'})[0];
    if(b7){ b7.click(); }
  }catch(e){ out.clickErr=String(e); }
  setTimeout(function(){
    out.sum7 = q('#rangeSum') ? q('#rangeSum').innerText.replace(/\s+/g,' ') : '';
    out.totalAfter = q('#vTotal') ? q('#vTotal').innerText : '';
    var pick = q('#rangeSum .rpick');
    out.pickLabel = pick ? pick.innerText : '';
    if(pick){ pick.click(); }
    out.selAfter = q('#daySel') ? q('#daySel').value : '';
    out.pickTarget = pick ? pick.dataset.day : '';
    var d=document.createElement('div');d.id='PROBE';
    d.setAttribute('data-j', btoa(unescape(encodeURIComponent(JSON.stringify(out)))));
    document.body.appendChild(d);
  }, 300);
}, 400);
</script>""" % len(data["days"])

p = "/tmp/tb_098_range.html"
open(p, "w", encoding="utf-8").write(page.replace("</body>", PROBE + "</body>"))
r = subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--no-sandbox",
                    "--hide-scrollbars", "--force-device-scale-factor=1",
                    "--virtual-time-budget=4000", "--window-size=1280,900",
                    "--dump-dom", "file://" + p], capture_output=True, text=True, timeout=180)
mt = re.search(r'<div id="PROBE" data-j="([^"]+)"', r.stdout)
if not mt:
    print("探针失败", (r.stdout or "")[-800:], (r.stderr or "")[-300:]); sys.exit(1)
o = json.loads(base64.b64decode(mt.group(1)).decode("utf-8"))
for k, v in o.items():
    print("  %-12s %s" % (k, json.dumps(v, ensure_ascii=False)[:170]))

checks = {
    "无 JS 错误": not o["err"] and not o.get("clickErr"),
    "默认按全部统计": "全部" in o["sumAll"] and "合计" in o["sumAll"] and "日均" in o["sumAll"],
    "给出起止日期": "/" in o["sumAll"],
    "列出最多的一天": "最多" in o["sumAll"],
    "范围按钮可见": "近 7 天" in o["segBtns"] and "全部" in o["segBtns"],
    "切近 7 天后文案跟着变": "最近 7 天" in o["sum7"],
    "切范围不改变当日卡片": o["totalAll"] == o["totalAfter"],
    "点峰值日能跳到那天": o["selAfter"] == o["pickTarget"] and bool(o["pickTarget"]),
}
print("\n=== 区间合计验收 ===")
for k, v in checks.items():
    print("  [%s] %s" % ("OK" if v else "FAIL", k))
n = sum(bool(v) for v in checks.values())
print("总计 %d 项，通过 %d 项" % (len(checks), n))
sys.exit(0 if n == len(checks) else 1)
