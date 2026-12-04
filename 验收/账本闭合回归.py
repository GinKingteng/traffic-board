#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""0.9.17 实测账本回归：只统计对外流量、代理按应用拆开、差额如实标未识别。"""
import base64, importlib.util, json, os, re, sqlite3, subprocess, sys

B = os.path.expanduser("~/Library/Application Support/流量看板/构建资源")
DB = os.path.expanduser("~/Library/Application Support/流量看板/流量记录.db")
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
spec = importlib.util.spec_from_file_location("m", os.path.join(B, "monitor.py"))
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
data = m.assemble()
raw = json.dumps(data, ensure_ascii=False, separators=(",", ":")).replace("</", "<\\/")
page = open(os.path.join(B, "template.html"), encoding="utf-8").read().replace("__DATA_JSON__", raw)

PROBE = r"""<script>
var __E__=[]; window.onerror=function(x){__E__.push(String(x))};
function txt(s){var e=document.querySelector(s);return e?e.innerText.replace(/\s+/g,' ').trim():''}
function rows(){return Array.prototype.slice.call(document.querySelectorAll('#bRank .brow'))}
setTimeout(function(){
  var out={err:__E__};
  out.total=txt('#vTotal');
  out.card=txt('#vAppSum');
  out.desc=txt('#tabTraffic .panel .desc');
  out.descTip=(document.querySelector('#tabTraffic .panel .desc')||{}).title||'';
  out.helpBoxes=document.querySelectorAll('.hbox').length;
  out.helpBtns=document.querySelectorAll('.hbtn').length;
  out.rowCount=rows().length;
  out.rowBytes=rows().reduce(function(s,r){return s+Number(r.dataset.total||0)},0);
  out.softBytes=(DATA.userApps[selected]||[]).reduce(function(s,a){return s+a.total},0);
  out.gapBytes=(DATA.system[selected]||[]).reduce(function(s,a){return s+a.total},0);
  out.daysTotal=(DATA.days.find(function(x){return x.date===selected})||{}).total;
  out.softNames=(DATA.userApps[selected]||[]).map(function(a){return a.name});
  out.gapNames=(DATA.system[selected]||[]).map(function(a){return a.name});
  out.hasSysDownload=document.querySelector('#tabTraffic').innerText.indexOf('系统后台下载')>=0;
  out.restRow=rows().filter(function(r){return r.classList.contains('rest')}).length;
  out.firstRow=rows()[0]?rows()[0].querySelector('.bname').innerText.trim():'';
  out.firstTotal=rows()[0]?Number(rows()[0].dataset.total||0):0;
  out.maxItem=(DATA.userApps[selected]||[]).concat(DATA.system[selected]||[])
    .reduce(function(a,b){return a.total>b.total?a:b},{name:'',total:-1}).name;
  var days=DATA.days.filter(function(x){return x.total>0});
  if(days.length>1){
    var sel=document.querySelector('#daySel');
    sel.value=days[days.length-2].date;
    sel.dispatchEvent(new Event('change'));
    out.day2=days[days.length-2].date;
    out.rowBytes2=rows().reduce(function(s,r){return s+Number(r.dataset.total||0)},0);
    out.dayBytes2=(DATA.userApps[selected]||[]).concat(DATA.system[selected]||[])
      .reduce(function(s,a){return s+a.total},0);
    out.daysTotal2=(DATA.days.find(function(x){return x.date===selected})||{}).total;
  }
  var d=document.createElement('div');d.id='PROBE';
  d.setAttribute('data-j',btoa(unescape(encodeURIComponent(JSON.stringify(out)))));
  document.body.appendChild(d);
},750);
</script>"""
p = "/tmp/tb_017_ledger.html"
open(p, "w", encoding="utf-8").write(page.replace("</body>", PROBE + "</body>"))
r = subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--no-sandbox",
                    "--hide-scrollbars", "--force-device-scale-factor=1",
                    "--virtual-time-budget=4500", "--window-size=1280,1000",
                    "--dump-dom", "file://" + p], capture_output=True, text=True, timeout=180)
mt = re.search(r'<div id="PROBE" data-j="([^"]+)"', r.stdout)
if not mt:
    print("探针失败", (r.stdout or "")[-1000:], (r.stderr or "")[-300:]); sys.exit(1)
o = json.loads(base64.b64decode(mt.group(1)).decode("utf-8"))
for k, v in o.items():
    print("  %-14s %s" % (k, json.dumps(v, ensure_ascii=False)[:170]))


def soft(day):
    return data["userApps"].get(day, [])


def syss(day):
    return data["system"].get(day, [])


all_hours_ok = all(
    sum(a["hourBytes"].values()) == a["total"] for x in data["days"]
    for a in soft(x["date"]))
gap_ok = all(
    abs(x["total"] - sum(a["total"] for a in soft(x["date"]))
        - sum(a["total"] for a in syss(x["date"]))) <= 1
    for x in data["days"])
no_fake_cat = all(
    "系统代跑" not in a["name"] and "系统后台下载" not in a["name"]
    for x in data["days"] for a in soft(x["date"]) + syss(x["date"]))

c = sqlite3.connect(DB)
net = list(c.execute("SELECT app,SUM(down+up) FROM net_daily GROUP BY app ORDER BY 2 DESC"))
prox = list(c.execute("SELECT app,SUM(down+up) FROM proxy_daily GROUP BY app ORDER BY 2 DESC"))
c.close()
proxy_apps = [a for a, _ in prox]
proxy_split = bool(prox) and any(
    a != "未识别（代理连接）" and not a.startswith("系统") for a in proxy_apps)
print("\n  直连实测:", net[:6])
print("  代理按应用:", prox[:6])

checks = {
    "无 JS 错误": not o["err"],
    "后端：软件分时合计 = 当天用量": all_hours_ok,
    "后端：总量 = 软件实测 + 未识别（不硬塞给软件）": gap_ok,
    "后端：没有笼统系统下载类别": no_fake_cat,
    "后端：nettop -t external 有直连实测": bool(net),
    "后端：代理连接已按发起应用拆开": proxy_split,
    "后端：代理拆分里没有虚构类别名": all("分摊" not in a for a, _ in prox),
    "界面：所有行带精确字节数": o["rowCount"] > 0 and o["rowBytes"] > 0,
    "界面：逐行相加 = 软件实测 + 未识别": o["rowBytes"] == o["softBytes"] + o["gapBytes"],
    "界面：卡片写明软件实测 / 未归因 / 总量":
        all(w in o["card"] for w in ("软件", "未归因", "＝")),
    "界面：短标题说清这是什么、悬浮说清账本关系":
        o["desc"] == "实测 · 从大到小" and "未识别" in o["descTip"],
    "界面：没有折叠说明块和 ? 按钮": o["helpBoxes"] == 0 and o["helpBtns"] == 0,
    "界面：不再出现「系统后台下载」": not o["hasSysDownload"],
    "界面：未归因不混进软件名":
        # 「未识别（代理连接）」是真实的未知连接，属于软件行；
        # 只有「未采到」「开销」这两笔差额必须留在系统行里。
        all(not any(k in n for k in ("未采到", "开销")) for n in o["softNames"]) and
        all(any(k in n for k in ("未采到", "开销", "未识别")) for n in o["gapNames"]),
    "界面：没有藏起来的未列出行": o["restRow"] == 0,
    "界面：最大的一项（含未识别）排第一，不置底":
        o["firstRow"] == o["maxItem"] and o["firstTotal"] > 0,
    "换一天仍成立": o.get("day2") is None or
        o["rowBytes2"] == o["dayBytes2"] == o["daysTotal2"],
}
print("\n=== 实测账本验收 ===")
for k, v in checks.items():
    print("  [%s] %s" % ("OK" if v else "FAIL", k))
n = sum(bool(v) for v in checks.values())
print("总计 %d 项，通过 %d 项" % (len(checks), n))
sys.exit(0 if n == len(checks) else 1)
