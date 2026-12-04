#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""0.9.13 剪贴板页回归：五个标签、记录列表、搜索、复制回来、删除、清空、暂停。"""
import base64, importlib.util, json, os, re, subprocess, sys

B = os.path.expanduser("~/Library/Application Support/流量看板/构建资源")
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
spec = importlib.util.spec_from_file_location("m", os.path.join(B, "monitor.py"))
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
raw = json.dumps(m.assemble(), ensure_ascii=False, separators=(",", ":")).replace("</", "<\\/")
page = open(os.path.join(B, "template.html"), encoding="utf-8").read().replace("__DATA_JSON__", raw)

FAKE = {
    "clipboard": [
        {"id": "c1", "text": "下周会议地址：https://example.com/meeting\n记得带那份报价单",
         "time": "11-16 08:50", "app": "微信", "len": 38},
        {"id": "c2", "text": "客户反馈：上午那版原型有几处文案要改",
         "time": "11-16 08:47", "app": "WPS Office", "len": 22},
        {"id": "c3", "text": "npm install -g tool",
         "time": "11-16 08:40", "app": "终端", "len": 19},
    ],
    "clipPaused": False,
}

PROBE = """<script>
var __E__=[]; window.onerror=function(x){__E__.push(String(x));};
window.__TB_TEST_DATA__ = __FAKE__;
function wait(ms){return new Promise(function(r){setTimeout(r,ms)})}
function txt(s){var e=document.querySelector(s);return e?e.innerText.replace(/\\s+/g,' ').trim():''}
function vis(s){var e=document.querySelector(s);return !!e && getComputedStyle(e).display!=='none'}
function rows(){return document.querySelectorAll('#cList .crow').length}
(async function(){
  await wait(250);
  var out={err:__E__};
  out.tabs=Array.prototype.slice.call(document.querySelectorAll('.tab')).map(function(b){return b.textContent});
  document.querySelector('.tab[data-tab="clipboard"]').click();
  await wait(450);
  out.visible=vis('#tabClipboard');
  out.rows=rows();
  out.sum=txt('#cSum');
  out.first=txt('#cList .crow:first-child .ctext');
  out.meta=txt('#cList .crow:first-child .cmeta');
  out.btns=document.querySelectorAll('#cList [data-copy]').length;
  // 搜索：无匹配 → 空状态；清空搜索 → 恢复
  var s=document.querySelector('#cSearch'); s.value='完全不存在的关键词';
  s.dispatchEvent(new Event('input'));
  await wait(80);
  out.searchRows=rows(); out.searchEmpty=txt('#cList .empty');
  s.value=''; s.dispatchEvent(new Event('input'));
  await wait(80);
  out.restoredRows=rows();
  // 复制回来：预览模式不真写剪贴板，只要流程不报错
  document.querySelector('#cList [data-copy]').click();
  await wait(250);
  out.afterCopy=rows();
  // 删除：确认框出现 → 确认 → 假后端状态更新 → 列表变 2 条
  document.querySelector('#cList [data-del]').click();
  out.confirmShown=vis('#confirmBox');
  document.querySelector('#cfYes').click();
  window.__TB_TEST_DATA__.clipboard = window.__TB_TEST_DATA__.clipboard.slice(1);
  await wait(400);
  out.afterDelete=rows();
  // 暂停记录（假后端状态跟着翻转）
  window.__TB_TEST_DATA__.clipPaused = true;
  document.querySelector('#cPause').click();
  await wait(300);
  out.pauseText=txt('#cPause'); out.pauseStatus=txt('#cStatus');
  // 清空：确认 → 假后端清空 → 空状态
  document.querySelector('#cClear').click();
  out.clearConfirm=vis('#confirmBox');
  document.querySelector('#cfYes').click();
  window.__TB_TEST_DATA__.clipboard = [];
  await wait(400);
  out.afterClear=rows(); out.clearEmpty=txt('#cList .empty');
  var d=document.createElement('div');d.id='PROBE';
  d.setAttribute('data-j',btoa(unescape(encodeURIComponent(JSON.stringify(out)))));
  document.body.appendChild(d);
})();
</script>""".replace("__FAKE__", json.dumps(FAKE, ensure_ascii=False))

p = "/tmp/tb_013_clip.html"
open(p, "w", encoding="utf-8").write(page.replace("</body>", PROBE + "</body>"))
r = subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--no-sandbox",
                    "--hide-scrollbars", "--force-device-scale-factor=1",
                    "--virtual-time-budget=7000", "--window-size=1280,1000",
                    "--dump-dom", "file://" + p], capture_output=True, text=True, timeout=180)
mt = re.search(r'<div id="PROBE" data-j="([^"]+)"', r.stdout)
if not mt:
    print("探针失败", (r.stdout or "")[-1200:], (r.stderr or "")[-300:]); sys.exit(1)
o = json.loads(base64.b64decode(mt.group(1)).decode("utf-8"))
for k, v in o.items():
    print("  %-14s %s" % (k, json.dumps(v, ensure_ascii=False)[:180]))

checks = {
    "无 JS 错误": not o["err"],
    "五个标签顺序正确": o["tabs"] == ["看板", "软件监控", "文件互传", "剪贴板", "设置"],
    "剪贴板页可进入且有 3 条": o["visible"] is True and o["rows"] == 3,
    "汇总计数正确": "共 3 条" in o["sum"],
    "内容预览与来源可见": "会议地址" in o["first"] and "微信" in o["meta"],
    "每条都有复制按钮": o["btns"] == 3,
    "搜索无结果给空状态": o["searchRows"] == 0 and "没有找到" in o["searchEmpty"],
    "清空搜索后恢复": o["restoredRows"] == 3,
    "复制回来不报错": o["afterCopy"] == 3,
    "删除先确认再执行": o["confirmShown"] is True and o["afterDelete"] == 2,
    "暂停记录有明确状态": o["pauseText"] == "继续记录" and "已暂停" in o["pauseStatus"],
    "清空后显示空状态": o["clearConfirm"] is True and o["afterClear"] == 0 and
        "还没有复制记录" in o["clearEmpty"],
}
print("\n=== 剪贴板验收 ===")
for k, v in checks.items():
    print("  [%s] %s" % ("OK" if v else "FAIL", k))
n = sum(bool(v) for v in checks.values())
print("总计 %d 项，通过 %d 项" % (len(checks), n))
sys.exit(0 if n == len(checks) else 1)
