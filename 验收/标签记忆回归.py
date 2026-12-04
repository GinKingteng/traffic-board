#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""0.9.21 标签记忆回归：页面重载后停在当前标签，不被拽回看板首页。

原生每 60 秒会用带 fragment 的 file URL 重载看板（loadHTML），
这里模拟三种重载场景，确认网页都能恢复到原来那一页。
"""
import base64, importlib.util, json, os, re, shutil, subprocess, sys

B = os.path.expanduser("~/Library/Application Support/流量看板/构建资源")
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
spec = importlib.util.spec_from_file_location("m", os.path.join(B, "monitor.py"))
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
data = m.assemble()
raw = json.dumps(data, ensure_ascii=False, separators=(",", ":")).replace("</", "<\\/")
page = open(os.path.join(B, "template.html"), encoding="utf-8").read().replace("__DATA_JSON__", raw)

PROBE = r"""<script>
var __E__=[]; window.onerror=function(x){__E__.push(String(x))};
function vis(id){var e=document.querySelector(id);return e?getComputedStyle(e).display!=='none':false}
function active(){return Array.prototype.slice.call(document.querySelectorAll('.tab.on'))
  .map(function(b){return b.dataset.tab})}
function saved(){try{return localStorage.getItem('tbTab')||''}catch(e){return 'na'}}
setTimeout(function(){
  var out={err:__E__, hash:location.hash};
  out.traffic=vis('#tabTraffic'); out.resident=vis('#tabResident');
  out.files=vis('#tabFiles'); out.process=vis('#tabProcess');
  out.active=active(); out.saved=saved();
  var b=document.querySelector('.tab[data-tab="files"]'); if(b) b.click();
  setTimeout(function(){
    out.afterClick=vis('#tabFiles') && active().join()==='files';
    out.savedAfter=saved();
    var d=document.createElement('div');d.id='PROBE';
    d.setAttribute('data-j', btoa(unescape(encodeURIComponent(JSON.stringify(out)))));
    document.body.appendChild(d);
  },150);
},600);
</script>"""


def run(frag, tag):
    p = "/tmp/tb_tabmem_%s.html" % tag
    open(p, "w", encoding="utf-8").write(page.replace("</body>", PROBE + "</body>"))
    profile = "/tmp/tb_tabmem_profile_%s" % tag
    shutil.rmtree(profile, ignore_errors=True)
    r = subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--no-sandbox",
                        "--hide-scrollbars", "--force-device-scale-factor=1",
                        "--user-data-dir=" + profile,
                        "--virtual-time-budget=4000", "--window-size=1280,900",
                        "--dump-dom", "file://" + p + (("#" + frag) if frag else "")],
                       capture_output=True, text=True, timeout=180)
    mt = re.search(r'<div id="PROBE" data-j="([^"]+)"', r.stdout)
    if not mt:
        print("探针失败", tag, (r.stdout or "")[-600:], (r.stderr or "")[-200:])
        sys.exit(1)
    o = json.loads(base64.b64decode(mt.group(1)).decode("utf-8"))
    shutil.rmtree(profile, ignore_errors=True)
    return o


a = run("resident", "resident")
b = run("files", "files")
c = run("", "default")
for k, o in (("#resident", a), ("#files", b), ("无 fragment", c)):
    print("  %-12s hash=%s active=%s 看板=%s 软件监控=%s 文件互传=%s" %
          (k, o["hash"], o["active"], o["traffic"], o["resident"], o["files"]))

checks = {
    "带 #resident 重载后停在软件监控":
        a["resident"] is True and a["traffic"] is False and a["active"] == ["resident"],
    "带 #files 重载后停在文件互传":
        b["files"] is True and b["traffic"] is False and b["active"] == ["files"],
    "无 fragment 时默认看板":
        c["traffic"] is True and c["files"] is False and c["active"] == ["traffic"],
    "恢复后仍可正常切到别的标签": a["afterClick"] is True,
    "切标签会写回本地记录":
        a["savedAfter"] == "files" and b["savedAfter"] == "files",
    "重载恢复时也会写回本地记录":
        a["saved"] == "resident" and b["saved"] == "files",
    "三个场景都无 JS 错误": not a["err"] and not b["err"] and not c["err"],
}
print("\n=== 标签记忆验收 ===")
for k, v in checks.items():
    print("  [%s] %s" % ("OK" if v else "FAIL", k))
n = sum(bool(v) for v in checks.values())
print("总计 %d 项，通过 %d 项" % (len(checks), n))
sys.exit(0 if n == len(checks) else 1)
