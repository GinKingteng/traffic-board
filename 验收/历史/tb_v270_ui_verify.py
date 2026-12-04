#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""v2.7.0 看板真实渲染验收：软件优先、无 VPN 判断、榜首一致、榜尾小字。"""
import base64
import json
import os
import re
import subprocess

H = ("/Users/jianqingteng/Library/Application Support/流量看板/看板.html")
T = ("/Users/jianqingteng/Library/Application Support/流量看板/构建资源/template.html")
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
html = open(H, encoding="utf-8").read()
tpl = open(T, encoding="utf-8").read()

PROBE = r"""<script>
var __ERR__ = [];
window.onerror = function(m){ __ERR__.push(String(m)); };
window.__CSV__ = '';
var __Blob__ = window.Blob;
window.Blob = function(parts, o){ window.__CSV__ = (parts||[]).join(''); return new __Blob__(parts, o); };
window.URL.createObjectURL = function(){ return 'blob:mock'; };
window.URL.revokeObjectURL = function(){};
HTMLAnchorElement.prototype.click = function(){};
setTimeout(function(){
  var q = function(s){ return document.querySelector(s); };
  var rows = Array.prototype.slice.call(document.querySelectorAll('#appRank .rank-row')).map(function(r){
    return { name: r.querySelector('.rank-name span').textContent.trim(),
             val: r.querySelector('.rank-val').textContent.trim(),
             tag: r.querySelector('.tag') ? r.querySelector('.tag').textContent.trim() : '' };
  });
  var bars = Array.prototype.slice.call(document.querySelectorAll('#dayChart .bar'));
  var out = {
    jsErrors: __ERR__,
    cardTotal: q('#vTotal').textContent.trim(),
    cardTop: q('#vTopApp').textContent.trim(),
    cardTopSub: q('#vTopSub').textContent.trim(),
    cardCount: q('#vAppCount').textContent.trim(),
    cardSum: q('#vAppSum').textContent.trim(),
    cardNote: q('#vAppNote').textContent.trim(),
    topRow: rows.length ? rows[0].name : '',
    topVal: rows.length ? rows[0].val : '',
    rowCount: rows.length,
    rows: rows,
    appDesc: q('#appDesc').textContent.trim(),
    nsTitle: q('#appNonSoftware .ns-title') ? q('#appNonSoftware .ns-title').textContent.trim() : '',
    nsRows: Array.prototype.slice.call(document.querySelectorAll('#appNonSoftware .ns-row'))
              .map(function(x){ return x.textContent.replace(/\s+/g,' ').trim(); }),
    barCount: bars.length,
    barsWithOrange: bars.filter(function(b){ return b.querySelector('.vpn'); }).length,
    tips: Array.prototype.slice.call(document.querySelectorAll('#dayChart .tip'))
            .map(function(t){ return t.textContent.trim(); }),
    legend: q('.legend') ? q('.legend').textContent.replace(/\s+/g,' ').trim() : '',
    hasVpnBlock: !!q('#vpnList') || !!q('#helpVpn'),
    bodyText: document.body.innerText,
    dount: document.querySelectorAll('.donut').length,
    rankTags: Array.prototype.slice.call(document.querySelectorAll('#appRank .tag'))
                .map(function(x){ return x.textContent.trim(); })
  };
  try{ exportCsv(); }catch(e){ out.csvError = String(e); }
  out.csv = window.__CSV__;
  var d = document.createElement('div'); d.id='PROBE';
  d.setAttribute('data-j', btoa(unescape(encodeURIComponent(JSON.stringify(out)))));
  document.body.appendChild(d);
}, 400);
</script>"""

page = html.replace("</body>", PROBE + "</body>")
p = "/tmp/tb_v270_probe.html"
open(p, "w", encoding="utf-8").write(page)

r = subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--no-sandbox",
                    "--hide-scrollbars", "--force-device-scale-factor=1",
                    "--virtual-time-budget=1800", "--window-size=1280,900",
                    "--dump-dom", "file://" + p],
                   capture_output=True, text=True, timeout=150)
mt = re.search(r'<div id="PROBE" data-j="([^"]+)"', r.stdout)
if not mt:
    print("探针没跑出来:", r.stdout[-800:])
    raise SystemExit(1)
o = json.loads(base64.b64decode(mt.group(1)).decode("utf-8"))

print("=== 渲染结果 ===")
for k in ("jsErrors", "cardTotal", "cardTop", "cardTopSub", "cardCount", "cardSum",
          "cardNote", "topRow", "topVal", "rowCount", "appDesc", "nsTitle",
          "nsRows", "barCount", "barsWithOrange", "legend", "hasVpnBlock",
          "dount", "rankTags", "csvError"):
    print("  %-16s %s" % (k, o.get(k)))
print("  tips[0]          ", o["tips"][0] if o["tips"] else "—")
print("\n=== 应用榜 ===")
for x in o["rows"]:
    print("  %-30s %-10s %s" % (x["name"], x["val"], x["tag"]))
print("\n=== CSV 前 6 行 ===")
for line in o.get("csv", "").split("\n")[:6]:
    print("  " + line)

checks = {
    "页面无 JS 运行时错误": not o["jsErrors"],
    "卡片 1 是总流量": bool(re.match(r"^[\d.]+\s*(B|KB|MB|GB)$", o["cardTotal"])),
    "卡片 2 是榜首且等于排行榜第一行": o["cardTop"] == o["topRow"] and o["topRow"] != "",
    "榜首是真实软件/系统具体项": "系统·系统下载" in o["topRow"] or "nsurlsessiond" in o["topRow"],
    "榜首不再是代理内核": "Clash" not in o["topRow"] and "内核" not in o["topRow"],
    "榜首不再是笼统后台服务": o["topRow"] != "系统·后台服务",
    "卡片 2 副标题讲清是进程字节": "进程自身收发字节" in o["cardTopSub"],
    "卡片 3 显示识别项数": "项" in o["cardCount"],
    "卡片 3 明确不与总量相加": "不与总流量相加" in o["cardNote"],
    "应用榜说明讲清两条口径": "口径不同，不相加" in o["appDesc"],
    "应用榜里没有代理内核": not any("Clash" in x["name"] or "aTrust" in x["name"] for x in o["rows"]),
    "应用榜里没有未识别流量行": not any("未识别" in x["name"] for x in o["rows"]),
    "应用榜标签只有软件/系统类": all(x["tag"] in ("软件", "系统服务", "系统小项合并") for x in o["rows"]),
    "榜尾小字存在并说明不是软件": "不是软件" in o["nsTitle"] and "不参与排名" in o["nsTitle"],
    "榜尾列出转发通道": any("转发通道" in x for x in o["nsRows"]),
    "榜尾列出口径差额": any("两条口径的差额" in x for x in o["nsRows"]),
    "趋势图柱子无橙色分段": o["barsWithOrange"] == 0 and o["barCount"] > 0,
    "趋势图 tooltip 无 VPN": all("VPN" not in t for t in o["tips"]),
    "图例只讲网卡总量": "网卡总量" in o["legend"] and "VPN" not in o["legend"],
    "「走代理 / VPN 的应用」区块已删除": not o["hasVpnBlock"],
    "环形图已删除": o["dount"] == 0,
    "界面无「其中走 VPN / 代理」": "其中走 VPN" not in o["bodyText"],
    "界面无「走代理」判断": "走代理" not in o["bodyText"],
    "界面无「直连」判断": "直连" not in o["bodyText"],
    "CSV 导出成功": not o.get("csvError") and len(o.get("csv", "")) > 100,
    "CSV 无走代理/直连字段": "走代理" not in o["csv"] and "直连" not in o["csv"],
    "CSV 区分软件与转发通道": "软件" in o["csv"] and "转发通道" in o["csv"],
    "CSV 差额行标注不是软件": "不是软件" in o["csv"],
}
print("\n=== 验收汇总 ===")
for k, v in checks.items():
    print("  [%s] %s" % ("OK" if v else "FAIL", k))
print("总计 %d 项，通过 %d 项" % (len(checks), sum(bool(v) for v in checks.values())))

# 三张卡片 + 应用榜截图
subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--no-sandbox",
                "--hide-scrollbars", "--force-device-scale-factor=1",
                "--virtual-time-budget=1500", "--window-size=1280,1050",
                "--screenshot=/tmp/tb_v270_board.png", "file://" + H],
               capture_output=True, text=True, timeout=150)
print("截图:", "/tmp/tb_v270_board.png",
      "OK" if os.path.exists("/tmp/tb_v270_board.png") else "失败")
raise SystemExit(0 if all(checks.values()) else 1)
