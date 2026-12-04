#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""0.9.7 合并验证：软件页吃 getProcesses 数据后，汇总行 / 残留块 / 不代管折叠是否正确。"""
import base64, importlib.util, json, os, re, subprocess, sys

B = os.path.expanduser("~/Library/Application Support/流量看板/构建资源")
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
spec = importlib.util.spec_from_file_location("m", os.path.join(B, "monitor.py"))
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
raw = json.dumps(m.assemble(), ensure_ascii=False, separators=(",", ":")).replace("</", "<\\/")
page = open(os.path.join(B, "template.html"), encoding="utf-8").read().replace("__DATA_JSON__", raw)

FAKE = {
    "summary": {"running": 4, "residual": 2, "always": 6},
    "running": [{"name": "微信", "procCount": 3, "trafficText": "12 MB", "protected": False}],
    "residual": [
        {"name": "ToDesk", "procCount": 2, "trafficText": "1.2 MB", "protected": False,
         "services": ["com.todesk.agent"], "enabledServices": 1},
        {"name": "Logi Options+", "procCount": 1, "trafficText": "—", "protected": False},
    ],
    "always": [
        {"name": "搜狗输入法", "procCount": 2, "trafficText": "300 KB", "protected": True,
         "note": "输入法，不代管"},
        {"name": "旧遥控器残留", "procCount": 1, "trafficText": "—", "protected": True,
         "orphan": True, "note": "主程序已卸载，只剩后台件"},
    ],
    "power": {"mode": "标准"},
    "services": {"managed": 2, "lastRelease": None},
    "generated": "2026-11-13 16:30:00",
}

PROBE = """<script>
window.__TB_TEST_DATA__ = %s;
</script><script>
var __E__=[]; window.onerror=function(x){__E__.push(String(x));};
setTimeout(function(){
  var q=function(s){return document.querySelector(s)};
  var out={err:__E__};
  try{
    document.querySelector('.tab[data-tab="resident"]').click();
  }catch(e){}
  setTimeout(function(){
    out.sum = q('#rSum') ? q('#rSum').innerText.replace(/\\s+/g,' ') : '';
    var rb = q('#residualBox');
    out.resBoxVisible = !!rb && rb.offsetParent !== null;
    out.resRows = document.querySelectorAll('#resList .prow').length;
    out.resHasStop = document.querySelectorAll('#resList [data-stop]').length;
    out.alwaysBtn = q('#alwaysBtn') ? q('#alwaysBtn').innerText.replace(/\\s+/g,' ') : '';
    out.alwaysHidden = q('#alwaysBox') ? q('#alwaysBox').offsetParent === null : null;
    out.alwaysRowsBefore = document.querySelectorAll('#alwaysBox .prow').length;
    try{ q('#alwaysBtn').click(); }catch(e){}
    out.alwaysShown = q('#alwaysBox') ? q('#alwaysBox').offsetParent !== null : null;
    out.alwaysRowsAfter = document.querySelectorAll('#alwaysBox .prow').length;
    document.querySelector('.tab[data-tab="process"]').click();
    var tp = q('#tabProcess');
    out.settingsDup = !!(tp && tp.querySelector('#resList,#runList,#alwaysList'));
    out.settingsPower = !!(tp && tp.querySelector('#powerSel'));
    out.settingsPwBadge = q('#pwBadge') ? q('#pwBadge').innerText : '';
    var d=document.createElement('div');d.id='PROBE';
    d.setAttribute('data-j', btoa(unescape(encodeURIComponent(JSON.stringify(out)))));
    document.body.appendChild(d);
  }, 400);
}, 300);
</script>""" % json.dumps(FAKE, ensure_ascii=False)

p = "/tmp/tb_097_probe.html"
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
    print("  %-18s %s" % (k, json.dumps(v, ensure_ascii=False)[:160]))

checks = {
    "无 JS 错误": not o["err"],
    "汇总行带残留数": "2" in o["sum"] and "已退出但后台还在跑" in o["sum"],
    "有残留时残留块出现": o["resBoxVisible"] is True,
    "残留块 2 行且都可停": o["resRows"] == 2 and o["resHasStop"] == 2,
    "不代管折叠默认收起且计数正确": o["alwaysHidden"] is True and "6" in o["alwaysBtn"],
    "展开后 2 行（含残留待清理）": o["alwaysShown"] is True and o["alwaysRowsAfter"] == 2,
    "设置页没有进程清单": o["settingsDup"] is False and o["settingsPower"] is True,
    "设置页电源徽标有值": "标准" in o["settingsPwBadge"],
}
print("\n=== 合并验收 ===")
for k, v in checks.items():
    print("  [%s] %s" % ("OK" if v else "FAIL", k))
n = sum(bool(v) for v in checks.values())
print("总计 %d 项，通过 %d 项" % (len(checks), n))
sys.exit(0 if n == len(checks) else 1)
