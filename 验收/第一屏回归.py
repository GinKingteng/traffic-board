#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""0.9.5 主屏回归：看板内容单页（第一版），功能标签完整可见。"""
import base64, importlib.util, json, os, re, subprocess, sys

B = os.path.expanduser("~/Library/Application Support/流量看板/构建资源")
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
spec = importlib.util.spec_from_file_location("m", os.path.join(B, "monitor.py"))
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
data = m.assemble()
raw = json.dumps(data, ensure_ascii=False, separators=(",", ":")).replace("</", "<\\/")
page = open(os.path.join(B, "template.html"), encoding="utf-8").read().replace("__DATA_JSON__", raw)

FAKE = {
    "summary": {"running": 4, "residual": 0, "always": 2},
    "running": [{"name": "微信", "procCount": 3, "trafficText": "12 MB", "protected": False},
                {"name": "Chrome 浏览器", "procCount": 9, "trafficText": "80 MB", "protected": True},
                {"name": "搜狗输入法", "procCount": 2, "trafficText": "300 KB", "protected": True},
                {"name": "ToDesk 远程桌面", "procCount": 2, "trafficText": "1.2 MB", "protected": False}],
    "residual": [],
    "always": [{"name": "系统代理守护", "procCount": 1, "trafficText": "—", "protected": True, "note": "系统级"}],
    "autostart": {"groups": [{"name": "Chrome 浏览器", "total": 2, "enabled": 2, "items": [
        {"label": "com.google.keystone.agent", "enabled": True, "byMe": False},
        {"label": "com.google.GoogleUpdater.wake", "enabled": True, "byMe": False}]}],
        "systemCount": 12, "userTotal": 2, "userEnabled": 2, "mineCount": 0},
    "power": {"mode": "标准"}, "services": {"managed": 0, "lastRelease": None},
}

PROBE = r"""<script>
window.__TB_TEST_DATA__ = __FAKE__;
var __E__=[]; window.onerror=function(x){__E__.push(String(x));};
setTimeout(function(){
  var q=function(s){return document.querySelector(s)};
  var vis=function(s){var e=q(s);return !!e && e.offsetParent!==null};
  var out={err:__E__,
    stamp:q('#stamp')?q('#stamp').textContent:'',
    tabbar:document.querySelectorAll('.tabbar').length,
    tabs:Array.prototype.slice.call(document.querySelectorAll('.tab')).map(function(b){return b.textContent}),
    cards:document.querySelectorAll('#tabTraffic .cards .card').length,
    total:q('#vTotal')?q('#vTotal').textContent:'',
    topApp:q('#vTopApp')?q('#vTopApp').textContent:'',
    appCount:q('#vAppCount')?q('#vAppCount').textContent:'',
    dayBars:document.querySelectorAll('#dayChart .col').length,
    rankRows:document.querySelectorAll('#bRank .brow').length,
    rankBytes:Array.prototype.slice.call(document.querySelectorAll('#bRank .brow'))
      .reduce(function(s,r){return s+Number(r.dataset.total||0)},0),
    dayBytes:(DATA.userApps[selected]||[]).concat(DATA.system[selected]||[])
      .reduce(function(s,a){return s+a.total},0),
    dayTotal:(DATA.days.find(function(x){return x.date===selected})||{}).total,
    hourBars:document.querySelectorAll('#hourChart .hour-col').length,
    statusItems:document.querySelectorAll('#statusGrid .st-item').length,
    heat:document.querySelectorAll('#bRank .hc').length,
    links:document.querySelectorAll('.toplinks a').length,
    bars:document.querySelectorAll('#pagebar').length,
    rangeSum:q('#rangeSum')?q('#rangeSum').innerText.replace(/\s+/g,' '):'',
    cardSum:q('#vAppSum')?q('#vAppSum').innerText.replace(/\s+/g,' '):'',
    rankTop:q('#bRank')?Math.round(q('#bRank').getBoundingClientRect().top):null,
    chartTop:q('#dayChart')?Math.round(q('#dayChart').getBoundingClientRect().top):null,
    rankOnScreen:!!q('#bRank') && q('#bRank').getBoundingClientRect().top < window.innerHeight - 30,
    chartOffScreen:!!q('#dayChart') && q('#dayChart').getBoundingClientRect().top > window.innerHeight,
    rankBeforeChart:document.body.innerHTML.indexOf('id="bRank"') <
                    document.body.innerHTML.indexOf('id="dayChart"'),
    firstScreen:!!(q('#dayChart') && q('#dayChart').getBoundingClientRect().top < window.innerHeight),
    bodyText:document.body.innerText
  };
  try{
    document.querySelector('.tab[data-tab="resident"]').click();
    out.resVisible=vis('#tabResident'); out.boardHidden=!vis('#tabTraffic');
    out.resActive=document.querySelector('.tab[data-tab="resident"]').classList.contains('on');
    out.resHasStop=!!q('#btnOff') && !!q('#btnRestore');
    out.resHasResidual=!!q('#resList');
    out.resBoxVisible=vis('#residualBox');
    out.resRefreshVisible=vis('#pRefresh');
  }catch(e){out.resErr=String(e)}
  /* 软件页的行由客户端数据异步填充，等一拍再读 */
  setTimeout(function(){
    try{
      out.sumLine=q('#rSum')?q('#rSum').innerText.replace(/\s+/g,' ').slice(0,80):'';
      out.runRows=document.querySelectorAll('#runList .prow').length;
      out.autoRows=document.querySelectorAll('#autoList .arow').length;
      out.autoSum=q('#autoSum')?q('#autoSum').innerText.replace(/\s+/g,' '):'';
      out.autoBtns=document.querySelectorAll('#autoList .abtn').length;
      out.zeroSum=q('#resSum')?q('#resSum').textContent:'';
      out.zeroText=q('#resList')?q('#resList').innerText.replace(/\s+/g,' '):'';
    }catch(e){out.resErr2=String(e)}
    try{
      document.querySelector('.tab[data-tab="files"]').click();
      out.shareVisible=vis('#tabFiles');
      out.shareHasQR=!!q('#shareBox') || !!q('#shareState') || (q('#tabFiles')?q('#tabFiles').innerText.indexOf('文件互传')>=0:false);
    }catch(e){}
    try{
      document.querySelector('.tab[data-tab="process"]').click();
      out.settingsVisible=vis('#tabProcess');
      out.hasPower=!!q('#powerSel');
      out.settingsHasProcess=!!(q('#tabProcess') && q('#tabProcess').querySelector('#resList,#runList,#alwaysList'));
    }catch(e){}
    try{document.querySelector('.tab[data-tab="traffic"]').click();out.backToBoard=vis('#tabTraffic')}catch(e){}
    var d=document.createElement('div');d.id='PROBE';
    d.setAttribute('data-j',btoa(unescape(encodeURIComponent(JSON.stringify(out)))));
    document.body.appendChild(d);
  },600);
},1100);
</script>""".replace("__FAKE__", json.dumps(FAKE, ensure_ascii=False))
p = "/tmp/tb_095_probe.html"
open(p, "w", encoding="utf-8").write(page.replace("</body>", PROBE + "</body>"))
r = subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--no-sandbox",
                    "--hide-scrollbars", "--force-device-scale-factor=1",
                    "--virtual-time-budget=3400", "--window-size=1280,900",
                    "--dump-dom", "file://" + p], capture_output=True, text=True, timeout=180)
mt = re.search(r'<div id="PROBE" data-j="([^"]+)"', r.stdout)
if not mt:
    print("探针失败", (r.stdout or "")[-1200:], (r.stderr or "")[-300:]); sys.exit(1)
o = json.loads(base64.b64decode(mt.group(1)).decode("utf-8"))
for k in ("stamp","tabbar","tabs","cards","total","topApp","appCount","dayBars",
          "rankRows","rankBytes","dayBytes","dayTotal","cardSum","hourBars","statusItems","heat","links","rangeSum",
          "rankTop","chartTop","rankOnScreen","chartOffScreen","rankBeforeChart","firstScreen",
          "resVisible","boardHidden","sumLine","runRows","autoRows","autoSum","autoBtns","resActive",
          "resHasStop","resHasResidual","resBoxVisible","resRefreshVisible","zeroSum","zeroText",
          "shareVisible","shareHasQR","settingsVisible","hasPower","settingsHasProcess",
          "backToBoard","err"):
    print("  %-16s %s" % (k, json.dumps(o.get(k), ensure_ascii=False)[:150]))
bad = [w for w in ("归因覆盖率","未归到软件的流量","两条口径","软件更新","更新记录",
                   "nsurlsessiond","数据不完整","代理内核") if w in o["bodyText"]]
print("  残留旧黑话      ", bad)
checks = {
    "无 JS 运行时错误": not o["err"],
    "功能标签完整可见": o["tabbar"] == 1 and o["tabs"] == ["看板","软件监控","文件互传","设置"],
    "看板仍是第一版单页": o["cards"] == 3 and o["dayBars"] >= 9 and o["hourBars"] == 24,
    "三卡有值": o["total"] != "—" and o["topApp"] != "—" and o["appCount"].endswith("项"),
    "应用排行在首屏": o.get("rankOnScreen") is True,
    "趋势图不在首屏": o.get("chartOffScreen") is True,
    "应用排在趋势图之前": o.get("rankBeforeChart") is True,
    "排行列全全部应用且无热力": o["rankRows"] >= 8 and o["heat"] == 0,
    "排行逐项相加 = 总流量": o["rankBytes"] == o["dayBytes"] == o["dayTotal"],
    "状态灯 4 个": o["statusItems"] == 4,
    "区间合计有值（合计 + 日均）": "合计" in o.get("rangeSum", "") and
        "日均" in o.get("rangeSum", "") and re.search(r"\d", o.get("rangeSum", "")) is not None,
    "没有藏在角落的小链接": o["links"] == 0,
    "软件监控可进入且有内容": o.get("resVisible") is True and o.get("runRows", 0) >= 3,
    "软件监控标签高亮": o.get("resActive") is True,
    "软件页含收起/放回与服务状态": o.get("resHasStop") is True,
    "软件页含已退残留清单": o.get("resHasResidual") is True,
    "0 条时残留段常显且刷新按钮仍可用": o.get("resBoxVisible") is True
        and o.get("resRefreshVisible") is True,
    "0 条时写明当前没有残留": o.get("zeroSum") == "0 个"
        and "当前没有已退出但后台还在跑的软件" in o.get("zeroText", ""),
    "软件页含开机自启分组并可切开关": o.get("autoRows", 0) >= 1 and
        o.get("autoBtns", 0) >= 1 and "开着" in o.get("autoSum", ""),
    "文件互传页可用": o.get("shareVisible") is True and o.get("shareHasQR") is True,
    "设置页只放省电（不与软件页重复）": o.get("settingsVisible") is True and
        o.get("hasPower") is True and o.get("settingsHasProcess") is False,
    "可以切回看板": o.get("backToBoard") is True,
    "无旧口径黑话": not bad,
    "卡片写明软件实测 / 未归因 / 总量": all(w in o.get("cardSum", "")
        for w in ("软件", "未归因", "＝")),
}
print("\n=== 验收 ===")
for k, v in checks.items():
    print("  [%s] %s" % ("OK" if v else "FAIL", k))
n = sum(bool(v) for v in checks.values())
print("总计 %d 项，通过 %d 项" % (len(checks), n))
sys.exit(0 if n == len(checks) else 1)
