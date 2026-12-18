#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""0.9.64 数据过期回归：页面放旧了，不能再把昨天的数标成「今天」。

背景：菜单栏显示今天 2.3 GB，窗口还停在昨天 17:49 的 6.11 GB —— 页面是昨天生成的，
DATA.today 就是昨天，页面却照样写「今天总流量」。这里钉死三件事：
  1. 页面用真实今天判断，不拿 DATA.today 冒充；
  2. 数据不是今天的，顶部明说「数据停在 … · 正在更新…」，标签退成「当天总流量」；
  3. 旧页面自己喊一次 refreshNow，原生也会在窗口露面时补采。
"""
import base64, importlib.util, json, os, re, subprocess, sys

HOME = os.path.expanduser("~")
B = os.path.join(HOME, "Library", "Application Support", "流量看板", "构建资源")
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

spec = importlib.util.spec_from_file_location("m", os.path.join(B, "monitor.py"))
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

tpl = open(os.path.join(B, "template.html"), encoding="utf-8").read()
sw = open(os.path.join(B, "main.swift"), encoding="utf-8").read()
data = m.assemble()

STUB = """<script>
window.__calls = [];
try{
  window.webkit = window.webkit || {};
  window.webkit.messageHandlers = window.webkit.messageHandlers || {};
  window.webkit.messageHandlers.tbBridge = {postMessage:function(msg){
    try{ window.__calls.push(msg.action); }catch(e){}
  }};
}catch(e){ window.__stubErr = String(e); }
</script>"""

PROBE = r"""<script>
setTimeout(function(){
  var q=function(s){return document.querySelector(s)};
  var opts=[].slice.call(document.querySelectorAll('#daySel option')).map(function(o){return o.textContent});
  var sel=q('#daySel');
  var out={
    err: window.__E__ || [],
    lab: q('#labTotal') ? q('#labTotal').textContent : '',
    totalText: q('#vTotal') ? q('#vTotal').textContent : '',
    stamp: q('#stamp') ? q('#stamp').textContent : '',
    stale: (typeof DATA_STALE !== 'undefined') ? DATA_STALE : null,
    realToday: (typeof REAL_TODAY !== 'undefined') ? REAL_TODAY : null,
    todayMarkers: opts.filter(function(t){return t.indexOf('今天 · ') === 0}).length,
    selText: (sel && sel.selectedOptions && sel.selectedOptions[0]) ? sel.selectedOptions[0].textContent : '',
    calls: window.__calls || []
  };
  var e=document.createElement('div'); e.id='PROBE';
  e.setAttribute('data-j', btoa(unescape(encodeURIComponent(JSON.stringify(out)))));
  document.body.appendChild(e);
}, __PROBE_MS__);
</script>"""


def run_case(label, payload, budget=2600, probe_ms=900, tpl_text=None):
    raw = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).replace("</", "<\\/")
    page = (tpl_text or tpl).replace("__DATA_JSON__", raw)
    page = page.replace("<body>", "<body>" + STUB, 1)
    page = page.replace("</body>",
                        PROBE.replace("__PROBE_MS__", str(probe_ms)) + "</body>")
    p = "/tmp/tb_stale_%s.html" % label
    open(p, "w", encoding="utf-8").write(page)
    r = subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--no-sandbox",
                        "--hide-scrollbars", "--virtual-time-budget=%d" % budget,
                        "--window-size=1280,900", "--dump-dom", "file://" + p],
                       capture_output=True, text=True, timeout=180)
    mt = re.search(r'<div id="PROBE" data-j="([^"]+)"', r.stdout)
    if not mt:
        print("探针失败（%s）" % label, (r.stdout or "")[-600:])
        return {}
    return json.loads(base64.b64decode(mt.group(1)).decode("utf-8"))


# 今天的页面：真实数据
today_case = run_case("today", data)

# 昨天的页面：把 today / generated 退回前一天，其余数据不动
old = json.loads(json.dumps(data))
days = data.get("days") or []
prev = days[-2]["date"] if len(days) > 1 else "2000-01-01"
old["today"] = prev
old["generated"] = prev + " 17:49:40"
stale_case = run_case("stale", old)

# 跨天：页面本身还是「今天」的样子，但页面时间已跨过零点（真实今天 ≠ REAL_TODAY），
# 等 10 秒定时器自己喊 refreshNow，不依赖重启或重新打开窗口。
cross_tpl = tpl.replace("const REAL_TODAY = tbToday();",
                        'const REAL_TODAY = "%s";' % prev, 1)
cross = json.loads(json.dumps(data))
cross["today"] = prev
cross["generated"] = prev + " 17:49:40"
cross_case = run_case("crossday", cross, budget=13000, probe_ms=11500, tpl_text=cross_tpl)

print("=== 今天的数据 ===")
for k in ("lab", "totalText", "stamp", "stale", "realToday", "selText", "todayMarkers", "calls", "err"):
    print("  %-12s %s" % (k, json.dumps(today_case.get(k), ensure_ascii=False)[:120]))
print("=== 跨天的页面（真实今天 != REAL_TODAY）===")
for k in ("calls", "err"):
    print("  %-12s %s" % (k, json.dumps(cross_case.get(k), ensure_ascii=False)[:160]))
print("=== 放旧的数据 ===")
for k in ("lab", "totalText", "stamp", "stale", "realToday", "selText", "todayMarkers", "calls", "err"):
    print("  %-12s %s" % (k, json.dumps(stale_case.get(k), ensure_ascii=False)[:120]))

_ri = sw.index("func runOnce(")
_ro = sw[_ri:sw.index("// MARK:", _ri)]
_ro = "\n".join(l for l in _ro.splitlines() if not l.strip().startswith("//"))

checks = {
    "前端用真实今天判断，不拿 DATA.today 冒充":
        "const REAL_TODAY = tbToday();" in tpl and "const DATA_STALE = DATA.today !== REAL_TODAY;" in tpl,
    "「今天」标签跟真实日期走（下拉 / 说明 / 卡片）":
        tpl.count("tbToday() ?") >= 3 and "selected === DATA.today ? \"今天\"" not in tpl,
    "旧页面顶部明说数据停在哪":
        "数据停在 " in tpl and "正在更新" in tpl and 'classList.add("warn")' in tpl,
    "旧页面自己喊一次补数据":
        'tbCall("refreshNow", {})' in tpl,
    "原生在窗口露面时补采":
        "refreshIfStale()" in sw and "func refreshIfStale" in sw and "boardBecameActive" in sw,
    "原生按 HTML 的年龄判断新旧":
        "func htmlAge()" in sw and "htmlAge() > 90" in sw,
    "窗口重新可见会触发检查":
        "didChangeOcclusionStateNotification" in sw and "didBecomeKeyNotification" in sw,
    "采样不叠加（有硬超时阈值放行重试）":
        "refreshStaleLimit" in sw and "isRefreshing" in sw,
    "跨天定时器自动请求刷新（不重启）":
        "refreshNow" in (cross_case.get("calls") or []),
    "runOnce 超时不再依赖 waitUntilExit/全局队列":
        "p.waitUntilExit()" not in _ro and "readers.wait()" not in _ro
        and "DispatchGroup()" not in _ro and "p.terminationHandler" in _ro,
    "runOnce 输出走临时文件并清理":
        "NSTemporaryDirectory()" in sw and "removeItem(atPath: outPath)" in sw,
    "采样看门狗可重建队列":
        "workerGeneration" in sw and "重建采样队列" in sw,
    "monitor 子进程自成进程组（超时可整组收尾）":
        "os.setpgid(0, 0)" in open(os.path.join(B, "monitor.py"), encoding="utf-8").read(),
    "今天的数据不误报过期":
        today_case.get("stale") is False and "最后更新" in (today_case.get("stamp") or "")
        and today_case.get("lab") == "今天总流量",
    "旧数据标成「当天总流量」":
        stale_case.get("stale") is True and stale_case.get("lab") == "当天总流量",
    "旧数据顶部写明停在什么时候":
        "数据停在" in (stale_case.get("stamp") or "")
        and (stale_case.get("stamp") or "").endswith("正在更新…"),
    "旧数据选中的那天不再被叫作「今天」":
        stale_case.get("selText") == prev and (today_case.get("selText") or "").startswith("今天 · "),
    "旧数据会自动请求刷新":
        "refreshNow" in (stale_case.get("calls") or []),
    "今天的数据不会白跑一次刷新":
        "refreshNow" not in (today_case.get("calls") or []),
    "页面无 JS 错误":
        not today_case.get("err") and not stale_case.get("err"),
    "版本号不绑死小版本":
        re.match(r"^0\.9\.\d+$", open(os.path.join(B, "VERSION"), encoding="utf-8").read().strip()) is not None,
}

print("\n=== 验收 ===")
_today_total = ((data.get("days") or [{}])[-1] or {}).get("total")
checks["窗口首屏与菜单栏同一串字（小数位也一致）"] = \
    today_case.get("totalText") == m.human(_today_total)
for k, v in checks.items():
    print("  [%s] %s" % ("OK" if v else "FAIL", k))
n = sum(bool(v) for v in checks.values())
print("总计 %d 项，通过 %d 项" % (len(checks), n))
sys.exit(0 if n == len(checks) else 1)
