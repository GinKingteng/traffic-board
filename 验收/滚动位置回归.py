#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""0.9.60 滚动位置回归：停在软件监控页不被自动重载拽回顶部。

两层修复都要验：
  原生层  —— 停留 resident 时攒下重载、不打断；离开后补上，手动刷新仍立即生效。
  网页层  —— 万一发生重载（手动刷新 / 重开窗口），把原来的滚动位置带回来。
用真实 reload 分两阶段渲染，避免只做静态字符串检查。
"""
import base64, importlib.util, json, os, re, shutil, subprocess, sys

B = os.path.expanduser("~/Library/Application Support/流量看板/构建资源")
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

spec = importlib.util.spec_from_file_location("m", os.path.join(B, "monitor.py"))
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
data = m.assemble()
raw = json.dumps(data, ensure_ascii=False, separators=(",", ":")).replace("</", "<\\/")
page = open(os.path.join(B, "template.html"), encoding="utf-8").read().replace("__DATA_JSON__", raw)
sw = open(os.path.join(B, "main.swift"), encoding="utf-8").read()

FAKE = {
    "summary": {"running": 12, "residual": 1, "always": 2},
    "generated": "22:28",
    "running": [{"name": "软件 %02d" % i, "procCount": i + 1,
                 "trafficText": "%d MB" % (i + 1)} for i in range(12)],
    "residual": [{"name": "已退出的软件", "procCount": 2, "trafficText": "—"}],
    "always": [],
    "autostart": {"groups": [
        {"name": "浏览器", "total": 2, "enabled": 2,
         "items": [{"label": "com.demo.agent", "enabled": True, "byMe": False}]},
    ], "systemCount": 8, "userTotal": 2, "userEnabled": 2, "mineCount": 0},
    "apps": [{"name": "应用 %02d" % i, "bundle": "com.demo.a%02d" % i, "ver": "1.0",
              "path": "/Applications/应用 %02d.app" % i, "size": 1048576 * (i + 1),
              "installedAt": 1766000000, "lastUsed": 1786406400,
              "desc": "示例应用", "cat": "工具", "running": False} for i in range(12)],
    "power": {"mode": "标准"},
    "services": {"managed": 0, "lastRelease": None},
}
fake_js = json.dumps(FAKE, ensure_ascii=False).replace("</", "<\\/")
page = page.replace("<body>", '<body><script>window.__TB_TEST_DATA__ = ' + fake_js + ';</script>', 1)

PROBE = r"""<script>
var __E__=[]; window.onerror=function(x){__E__.push(String(x))};
var KEY='tbResidentScroll';
function box(){return document.querySelector('#tabResident')}
function active(){return Array.prototype.slice.call(document.querySelectorAll('.tab.on'))
  .map(function(b){return b.dataset.tab})}
function ss(k,v){try{if(arguments.length>1)sessionStorage.setItem(k,v);return sessionStorage.getItem(k)}catch(e){return null}}
function ls(k){try{return localStorage.getItem(k)}catch(e){return 'na'}}
var stage = ss('tbScrollStage') || '1';
if(stage === '1'){
  /* 阶段一：真的滚到中间，记下位置，然后整页重载 */
  setTimeout(function(){
    var t=box();
    var max = Math.max(0, Math.round(t.scrollHeight - t.clientHeight));
    var target = Math.min(Math.round(max*0.55), 320);
    if(target < 30) target = Math.min(30, max);
    t.scrollTop = target;
    try{localStorage.setItem(KEY, String(Math.round(target)));}catch(e){}
    ss('tbScrollStage','2'); ss('tbScrollTarget', String(Math.round(target)));
    ss('tbScrollMax', String(max));
    location.reload();
  }, 1000);
} else {
  /* 阶段二：重载之后，检查位置有没有被带回来 */
  var samples=[];
  var si=setInterval(function(){samples.push(Math.round(box().scrollTop));},100);
  setTimeout(function(){
    clearInterval(si);
    var t=box();
    var target=Number(ss('tbScrollTarget')||0), max=Number(ss('tbScrollMax')||0);
    var before=Math.round(t.scrollTop);
    var out={
      err:__E__, hash:location.hash, active:active(),
      residentVisible:getComputedStyle(t).display!=='none',
      target:target, max:max, scrollTop:before, saved:ls(KEY),
      hasStop:!!document.querySelector('#btnOff') && !!document.querySelector('#btnRestore'),
      hasResidual:!!document.querySelector('#resList'),
      runRows:document.querySelectorAll('#runList .prow').length,
      appRows:document.querySelectorAll('#appsList .iapp').length,
      samples:samples.slice(0,18),
      scrollRestoration:(history.scrollRestoration||'na'),
      restoreFinished:(typeof resRestorePending!=='undefined') && resRestorePending===false
    };
    /* 用户主动切标签：原行为是不重置这个容器的位置，别被恢复逻辑卡住 */
    document.querySelector('.tab[data-tab="traffic"]').click();
    document.querySelector('.tab[data-tab="resident"]').click();
    out.afterSwitch=Math.round(t.scrollTop);
    out.afterSwitchKept=(out.afterSwitch===before);
    var d=document.createElement('div'); d.id='PROBE';
    d.setAttribute('data-j', btoa(unescape(encodeURIComponent(JSON.stringify(out)))));
    document.body.appendChild(d);
  }, 1800);
}
</script>"""

p = "/tmp/tb_scroll_0960.html"
open(p, "w", encoding="utf-8").write(page.replace("</body>", PROBE + "</body>", 1))
profile = "/tmp/tb_scroll_profile_0960"
shutil.rmtree(profile, ignore_errors=True)
r = subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--no-sandbox",
                    "--hide-scrollbars", "--force-device-scale-factor=1",
                    "--user-data-dir=" + profile, "--virtual-time-budget=7000",
                    "--window-size=1280,900", "--dump-dom", "file://" + p + "#resident"],
                   capture_output=True, text=True, timeout=180)
mt = re.search(r'<div id="PROBE" data-j="([^"]+)"', r.stdout or "")
if not mt:
    print("探针失败（两阶段 reload 没跑完）")
    print((r.stdout or "")[-800:])
    print((r.stderr or "")[-300:])
    sys.exit(1)
o = json.loads(base64.b64decode(mt.group(1)).decode("utf-8"))
shutil.rmtree(profile, ignore_errors=True)

print("  hash=%s active=%s 可滚高度=%s 目标=%s 恢复后=%s 本地记录=%s" %
      (o["hash"], o["active"], o["max"], o["target"], o["scrollTop"], o["saved"]))
print("  进程行=%s 应用行=%s 四段按钮=%s 残留段=%s JS错误=%s" %
      (o["runRows"], o["appRows"], o["hasStop"], o["hasResidual"], o["err"]))
print("  诊断 scrollRestoration=%s 滚动采样=%s" %
      (o.get("scrollRestoration"), o.get("samples")))

checks = {
    "原生声明了延后重载标记": "var pendingReload = false" in sw,
    "停在软件监控页时攒下重载、不整页重载":
        'self.currentTab == "resident"' in sw and "self.pendingReload = true" in sw,
    "离开软件监控页后补上重载":
        'self.pendingReload && self.currentTab != "resident"' in sw,
    "手动刷新仍无条件立即重载": "if force {" in sw and "self.loadHTML()" in sw,
    "网页记录并恢复滚动位置":
        "RES_SCROLL_KEY" in page and "function saveResScroll" in page and
        "function restoreResScroll" in page,
    "只在自动重载恢复时带回位置": 'if(bootTab === "resident")' in page,
    "关掉浏览器自带的滚动恢复，避免两套逻辑抢位置":
        'history.scrollRestoration = "manual"' in page,
    "用户主动点标签取消待恢复": "resRestorePending = false; setTab(b.dataset.tab)" in page,
    "重载后仍停在软件监控页":
        o["active"] == ["resident"] and o["residentVisible"] and o["hash"] == "#resident",
    "重载后精确回到原位置（不是只停在下半页）":
        o["max"] >= 30 and abs(o["scrollTop"] - o["target"]) <= 4,
    "浏览器不再自行覆盖滚动位置": o.get("scrollRestoration") == "manual",
    "本地记录里留有上次位置": str(o["target"]) == str(o["saved"]),
    "恢复完成后不再占用滚动保存": o["restoreFinished"] is True,
    "主动切标签保持原滚动行为": o["afterSwitchKept"] is True,
    "软件监控原有内容没被改没":
        o["hasStop"] and o["hasResidual"] and o["runRows"] >= 3,
    "两阶段无 JS 运行时错误": not o["err"],
}
print("\n=== 滚动位置验收 ===")
for k, v in checks.items():
    print("  [%s] %s" % ("OK" if v else "FAIL", k))
n = sum(bool(v) for v in checks.values())
print("总计 %d 项，通过 %d 项" % (len(checks), n))
sys.exit(0 if n == len(checks) else 1)
