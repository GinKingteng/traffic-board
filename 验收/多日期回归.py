#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""0.9.1 多日期回归：按天分析页逐日切换正常，主屏始终固定今天。"""
import base64, importlib.util, json, os, re, subprocess, sys
HOME = os.path.expanduser("~")
B = os.path.join(HOME, "Library", "Application Support", "流量看板", "构建资源")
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
  var out={err:__E__, perDay:{}};
  DATA.days.forEach(function(d){
    selected=d.date;
    try{renderScope();renderAll();}catch(e){__E__.push(d.date+': '+e)}
    out.perDay[d.date]={
      card:q('#vTotal')?q('#vTotal').textContent:'',
      topapp:q('#vTopApp')?q('#vTopApp').textContent:'',
      barCount:document.querySelectorAll('#dayChart .col').length,
      hourBars:document.querySelectorAll('#hourChart .hour-col').length,
      rankRows:document.querySelectorAll('#bRank .brow').length,
      label:q('#labTotal')?q('#labTotal').textContent:''
    };
  });
  out.days=DATA.days.length;
  var e=document.createElement('div');e.id='PROBE';
  e.setAttribute('data-j',btoa(unescape(encodeURIComponent(JSON.stringify(out)))));
  document.body.appendChild(e);
},700);
</script>"""
p = "/tmp/tb_days_probe.html"
open(p, "w", encoding="utf-8").write(page.replace("</body>", PROBE + "</body>"))
r = subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--no-sandbox",
                    "--hide-scrollbars", "--virtual-time-budget=2600",
                    "--window-size=1280,900", "--dump-dom", "file://" + p],
                   capture_output=True, text=True, timeout=180)
mt = re.search(r'<div id="PROBE" data-j="([^"]+)"', r.stdout)
if not mt:
    print("探针失败", r.stdout[-800:]); sys.exit(1)
o = json.loads(base64.b64decode(mt.group(1)).decode("utf-8"))
print("=== 逐日 ===")
for day, s in o["perDay"].items():
    print("  %s  总量 %-9s 最费 %-14s 柱 %2d 时段 %2d 应用榜 %2d" %
          (day, s["card"], s["topapp"], s["barCount"], s["hourBars"], s["rankRows"]))
checks = {
    "逐日切换无 JS 错误": not o["err"],
    "历史日期全部覆盖": len(o["perDay"]) == o["days"] and o["days"] >= 9,
    "每天都能画出趋势柱": all(s["barCount"] == o["days"] for s in o["perDay"].values()),
    "每天都能画出 24 时段": all(s["hourBars"] == 24 for s in o["perDay"].values()),
    "总量随日期变化（切换真的生效）": len(set(s["card"] for s in o["perDay"].values())) > 1,
    "最费应用随日期变化": len(set(s["topapp"] for s in o["perDay"].values())) > 1,
    "多数日期软件榜有内容": len([1 for s in o["perDay"].values() if s["rankRows"] > 0]) >= 5,
}
print("\n=== 验收 ===")
for k, v in checks.items():
    print("  [%s] %s" % ("OK" if v else "FAIL", k))
n = sum(bool(v) for v in checks.values())
print("总计 %d 项，通过 %d 项" % (len(checks), n))
sys.exit(0 if n == len(checks) else 1)
