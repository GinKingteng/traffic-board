#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""0.9.12 软件监控回归：正在运行 / 已退残留 / 开机自启清单（可展开、可切开关）。"""
import base64, importlib.util, json, os, re, subprocess, sys

B = os.path.expanduser("~/Library/Application Support/流量看板/构建资源")
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
spec = importlib.util.spec_from_file_location("m", os.path.join(B, "monitor.py"))
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
data = m.assemble()
raw = json.dumps(data, ensure_ascii=False, separators=(",", ":")).replace("</", "<\\/")
page = open(os.path.join(B, "template.html"), encoding="utf-8").read().replace("__DATA_JSON__", raw)

FAKE = {
    "summary": {"running": 2, "residual": 1, "always": 5},
    "running": [
        {"name": "微信", "procCount": 3, "trafficText": "12 MB", "protected": False},
        {"name": "Chrome 浏览器", "procCount": 9, "trafficText": "80 MB", "protected": True},
    ],
    "residual": [
        {"name": "ToDesk 远程桌面", "procCount": 2, "trafficText": "1.2 MB", "protected": False,
         "services": ["com.youqu.todesk.startup"], "enabledServices": 1},
    ],
    "always": [{"name": "搜狗输入法", "procCount": 2, "trafficText": "300 KB",
                "protected": True, "note": "输入法，不代管"}],
    "autostart": {
        "groups": [
            {"name": "Chrome 浏览器", "total": 2, "enabled": 2, "items": [
                {"label": "com.google.keystone.agent", "enabled": True, "byMe": False},
                {"label": "com.google.GoogleUpdater.wake", "enabled": True, "byMe": False}]},
            {"name": "百度网盘", "total": 1, "enabled": 0, "items": [
                {"label": "netdisk_service", "enabled": False, "byMe": True}]},
        ],
        "systemCount": 12, "userTotal": 3, "userEnabled": 2, "mineCount": 1,
    },
    "power": {"mode": "标准"}, "services": {"managed": 0, "lastRelease": None},
    "generated": "2026-11-13 17:50:00",
}

PROBE = """<script>
window.__TB_TEST_DATA__ = %s;
var __E__=[]; window.onerror=function(x){__E__.push(String(x));};
function txt(s){var e=document.querySelector(s);return e?e.innerText.replace(/\\s+/g,' ').trim():''}
setTimeout(function(){
  var out={err:__E__};
  document.querySelector('.tab[data-tab="resident"]').click();
  setTimeout(function(){
    out.sum=txt('#rSum');
    out.runRows=document.querySelectorAll('#runList .prow').length;
    out.resRows=document.querySelectorAll('#resList .prow').length;
    out.resShown=document.querySelector('#residualBox').offsetParent!==null;
    out.autoRows=document.querySelectorAll('#autoList .arow').length;
    out.autoSum=txt('#autoSum');
    out.btnTexts=Array.prototype.slice.call(document.querySelectorAll('#autoList .abtn'))
      .map(function(b){return b.innerText});
    out.sysNote=txt('#autoSysNote');
    // 展开第一组看具体项
    var row=document.querySelector('#autoList .arow');
    if(row){ row.click(); }
    out.itemsAfter=document.querySelectorAll('#autoList .aitems .airow').length;
    out.labels=Array.prototype.slice.call(document.querySelectorAll('#autoList .aitems code'))
      .map(function(c){return c.innerText});
    // 点「关闭自启」（预览模式走假回调，不应报错）
    var btn=document.querySelector('#autoList .abtn');
    if(btn){ btn.click(); }
    // 第二段：把残留清成 0 条，这一块仍要常显、给空状态、刷新按钮仍可用
    var zero = JSON.parse(JSON.stringify(window.__TB_TEST_DATA__));
    zero.summary.residual = 0;
    zero.residual = [];
    renderProcesses(zero);
    out.zeroShown = document.querySelector('#residualBox').offsetParent !== null;
    out.zeroSum = txt('#resSum');
    out.zeroText = txt('#resList');
    out.zeroStopBtns = document.querySelectorAll('#resList [data-stop]').length;
    out.zeroRefresh = document.querySelector('#pRefresh').offsetParent !== null;
    setTimeout(function(){
      var d=document.createElement('div');d.id='PROBE';
      d.setAttribute('data-j', btoa(unescape(encodeURIComponent(JSON.stringify(out)))));
      document.body.appendChild(d);
    },260);
  },420);
},350);
</script>""" % json.dumps(FAKE, ensure_ascii=False)

p = "/tmp/tb_101_res.html"
open(p, "w", encoding="utf-8").write(page.replace("</body>", PROBE + "</body>"))
r = subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--no-sandbox",
                    "--hide-scrollbars", "--force-device-scale-factor=1",
                    "--virtual-time-budget=5000", "--window-size=1280,1100",
                    "--dump-dom", "file://" + p], capture_output=True, text=True, timeout=180)
mt = re.search(r'<div id="PROBE" data-j="([^"]+)"', r.stdout)
if not mt:
    print("探针失败", (r.stdout or "")[-1200:], (r.stderr or "")[-300:]); sys.exit(1)
o = json.loads(base64.b64decode(mt.group(1)).decode("utf-8"))
for k, v in o.items():
    print("  %-11s %s" % (k, json.dumps(v, ensure_ascii=False)[:170]))

checks = {
    "无 JS 错误": not o["err"],
    "汇总写清三类状态": "正在运行 2 个" in o["sum"] and "已退出但后台还在跑 1 个" in o["sum"] and
        "开机自启 3 项" in o["sum"] and "我关过 1 项" in o["sum"],
    "正在运行列表有行": o["runRows"] == 2,
    "已退残留可见且有行": o["resShown"] is True and o["resRows"] == 1,
    "自启按软件分组": o["autoRows"] == 2,
    "自启统计正确": "共 3 项" in o["autoSum"] and "开着 2 项" in o["autoSum"],
    "开着的一组给「关闭自启」": "关闭自启" in o["btnTexts"],
    "全关的一组给「开启自启」": "开启自启" in o["btnTexts"],
    "系统级写明不代管": "系统级" in o["sysNote"] and "12" in o["sysNote"],
    "点行能展开具体项": o["itemsAfter"] == 2,
    "展开后能看到服务 label": any("keystone" in x for x in o["labels"]),
    "0 条时残留段仍常显": o.get("zeroShown") is True,
    "0 条时标题写明 0 个": o.get("zeroSum") == "0 个",
    "0 条时给空状态而不是整块消失": "当前没有已退出但后台还在跑的软件" in o.get("zeroText", "")
        and "会自动列在这里并给「停止」按钮" in o.get("zeroText", ""),
    "0 条时指引去看常驻后台服务": "常驻后台服务" in o.get("zeroText", ""),
    "0 条时没有假的停止按钮": o.get("zeroStopBtns") == 0,
    "0 条时刷新按钮仍在": o.get("zeroRefresh") is True,
}
print("\n=== 软件监控验收 ===")
for k, v in checks.items():
    print("  [%s] %s" % ("OK" if v else "FAIL", k))
n = sum(bool(v) for v in checks.values())
print("总计 %d 项，通过 %d 项" % (len(checks), n))
sys.exit(0 if n == len(checks) else 1)
