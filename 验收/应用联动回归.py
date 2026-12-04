#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""0.9.9 应用联动回归：点排行某行 → 右侧时段图切成该应用分时；再点/看全天 → 回到当天全部。"""
import base64, importlib.util, json, os, re, subprocess, sys

B = os.path.expanduser("~/Library/Application Support/流量看板/构建资源")
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
spec = importlib.util.spec_from_file_location("m", os.path.join(B, "monitor.py"))
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
data = m.assemble()
raw = json.dumps(data, ensure_ascii=False, separators=(",", ":")).replace("</", "<\\/")
page = open(os.path.join(B, "template.html"), encoding="utf-8").read().replace("__DATA_JSON__", raw)

# 挑一个当天有小时分时数据的应用名，作为点击目标
target = ""
for a in data["userApps"].get(data["today"], []):
    if a.get("hourBytes"):
        target = a["name"]; break

PROBE = r"""<script>
var __E__=[]; window.onerror=function(x){__E__.push(String(x));};
var TARGET=%s;
function txt(s){var e=document.querySelector(s);return e?e.innerText.replace(/\s+/g,' ').trim():''}
function sumBars(){return Array.prototype.slice.call(document.querySelectorAll('#hourChart .hour-seg.normal'))
  .map(function(d){return parseFloat(d.style.height)||0}).reduce(function(a,b){return a+b},0)}
setTimeout(function(){
  var out={err:__E__, target:TARGET};
  out.desc0=txt('#hourDesc');
  out.bars0=document.querySelectorAll('#hourChart .hour-col').length;
  out.rows=document.querySelectorAll('#bRank .brow').length;
  var row=Array.prototype.slice.call(document.querySelectorAll('#bRank .brow'))
    .filter(function(r){return r.dataset.app===TARGET})[0];
  out.rowFound=!!row;
  if(row){ row.click(); }
  setTimeout(function(){
    out.desc1=txt('#hourDesc');
    out.sel1=document.querySelectorAll('#bRank .brow.sel').length;
    out.note1=txt('#hourNote');
    out.note1Tip=(document.querySelector('#hourNote')||{}).title||'';
    out.hasClear=!!document.querySelector('#hourClear');
    out.cols1=document.querySelectorAll('#hourChart .hour-col').length;
    out.bars1=sumBars();
    out.gapHidden=document.querySelector('#gapBox').style.display==='none';
    // 再点一次同一个应用 → 取消
    var row2=Array.prototype.slice.call(document.querySelectorAll('#bRank .brow'))
      .filter(function(r){return r.dataset.app===TARGET})[0];
    if(row2){ row2.click(); }
    setTimeout(function(){
      out.desc2=txt('#hourDesc');
      out.sel2=document.querySelectorAll('#bRank .brow.sel').length;
      // 再选一次，然后点「看全天」
      var row3=Array.prototype.slice.call(document.querySelectorAll('#bRank .brow'))
        .filter(function(r){return r.dataset.app===TARGET})[0];
      if(row3){ row3.click(); }
      setTimeout(function(){
        var c=document.querySelector('#hourClear');
        if(c){ c.click(); }
        out.desc3=txt('#hourDesc');
        out.sel3=document.querySelectorAll('#bRank .brow.sel').length;
        var d=document.createElement('div');d.id='PROBE';
        d.setAttribute('data-j', btoa(unescape(encodeURIComponent(JSON.stringify(out)))));
        document.body.appendChild(d);
      },250);
    },250);
  },250);
},500);
</script>""" % json.dumps(target, ensure_ascii=False)

p = "/tmp/tb_099_link.html"
open(p, "w", encoding="utf-8").write(page.replace("</body>", PROBE + "</body>"))
r = subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--no-sandbox",
                    "--hide-scrollbars", "--force-device-scale-factor=1",
                    "--virtual-time-budget=5000", "--window-size=1280,900",
                    "--dump-dom", "file://" + p], capture_output=True, text=True, timeout=180)
mt = re.search(r'<div id="PROBE" data-j="([^"]+)"', r.stdout)
if not mt:
    print("探针失败", (r.stdout or "")[-900:], (r.stderr or "")[-300:]); sys.exit(1)
o = json.loads(base64.b64decode(mt.group(1)).decode("utf-8"))
for k, v in o.items():
    print("  %-11s %s" % (k, json.dumps(v, ensure_ascii=False)[:150]))

checks = {
    "无 JS 错误": not o["err"],
    "默认是当天全部": "点应用只看它" in o["desc0"] and o["bars0"] == 24,
    "排行里找到了目标应用": o.get("rowFound") is True and bool(o["target"]),
    "选中后说明切成该应用": "只看" in o["desc1"] and o["target"] in o["desc1"],
    "选中后有高亮与看全天入口": o["sel1"] == 1 and o["hasClear"] is True,
    "时段图仍是 24 列且按应用数据画": o["cols1"] == 24 and o["bars1"] > 0,
    "应用视角不混入合盖清单": o["gapHidden"] is True,
    "应用视角给全天用量并指引怎么返回":
        o["target"] in o["note1"] and "再点一次" in o["note1"] and "看全天" in o["note1"],
    "账本关系改由悬浮承载": "24 根柱子相加" in o["note1Tip"],
    "再点一次取消": "点应用只看它" in o["desc2"] and o["sel2"] == 0,
    "点「看全天」也能取消": "点应用只看它" in o["desc3"] and o["sel3"] == 0,
}
print("\n=== 应用联动验收 ===")
for k, v in checks.items():
    print("  [%s] %s" % ("OK" if v else "FAIL", k))
n = sum(bool(v) for v in checks.values())
print("总计 %d 项，通过 %d 项" % (len(checks), n))
sys.exit(0 if n == len(checks) else 1)
