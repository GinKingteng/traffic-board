#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""0.9.62 共享文件缩略图回归。

三层：静态断言 → 本机 ImageIO 对 HEIC/JPG 真出图 → Chrome headless 真渲染列表。
全程只在 /tmp 产临时文件，不动共享目录里的原文件。
"""
import base64
import json
import os
import re
import shutil
import subprocess
import sys

HOME = os.path.expanduser("~")
SUP = os.path.join(HOME, "Library", "Application Support", "流量看板")
B = os.path.join(SUP, "构建资源")
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
TMP = "/tmp/tb_thumb_probe"
SHARE = os.path.join(HOME, "Downloads", "流量看板-互传")

checks = []


def ck(name, ok, extra=""):
    checks.append((name, bool(ok), extra))


def txt(p):
    return open(p, encoding="utf-8").read()


sw = txt(os.path.join(B, "main.swift"))
tpl = txt(os.path.join(B, "template.html"))
ver = txt(os.path.join(B, "VERSION")).strip()

# ---------------------------------------------------------------- 静态
ck("版本文件可读且不绑死小版本",
   re.match(r"^0\.9\.\d+$", ver) is not None, ver)
ck("原生用 ImageIO 取缩略图、不依赖异步 QuickLook",
   "import ImageIO" in sw and "CGImageSourceCreateThumbnailAtIndex" in sw
   and "QLThumbnailGenerator" not in sw)
ck("缩略图按名字+大小+修改时间缓存", "thumbKey" in sw and "文件缩略图" in sw)
ck("HEIC 在支持列表里", '"heic"' in sw)
ck("缩略图在后台队列预热", "warmShareThumbs" in sw and "actionQueue.async" in sw)
ck("状态接口只读缓存、不在主线程生成",
   "row[\"thumb\"] = rel" in sw and "fileExists(atPath:" in sw
   and "makeShareThumb" not in sw.split("private func shareStatus")[1].split("private func")[0])
ck("添加文件后立刻预热", "warmShareThumbs()" in sw.split("private func addShareFiles")[1])
ck("前端有缩略图容器与失败回退",
   ".sthumb" in tpl and "function thumbBox" in tpl and "onerror=\"this.remove()\"" in tpl)
ck("缩略图挂在每一行", "thumbBox(f)" in tpl and 'files.map(f => \'<div class="srow">\'' in tpl)

# ---------------------------------------------------------------- 出图能力
shutil.rmtree(TMP, ignore_errors=True)
thumbdir = os.path.join(TMP, "文件缩略图")
os.makedirs(thumbdir, exist_ok=True)
names = [n for n in os.listdir(SHARE)
         if not n.startswith(".") and os.path.isfile(os.path.join(SHARE, n))] if os.path.isdir(SHARE) else []
heic = next((n for n in names if n.lower().endswith((".heic", ".heif"))), None)
jpg = next((n for n in names if n.lower().endswith((".jpg", ".jpeg", ".png"))), None)
ck("共享目录里有 HEIC 与 JPG 可供实测", bool(heic and jpg),
   "heic=%s jpg=%s" % (heic, jpg))

SWIFT = r'''
import Foundation
import ImageIO
import CoreGraphics
import AppKit
let args = Array(CommandLine.arguments.dropFirst())
let outDir = args.last!
for p in args.dropLast() {
    let name = (p as NSString).lastPathComponent
    let out = (outDir as NSString).appendingPathComponent(name + ".jpg")
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: p) as CFURL, nil) else {
        print("NO_SRC|\(name)"); continue
    }
    let opts: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: 128,
        kCGImageSourceCreateThumbnailWithTransform: true
    ]
    guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
        print("NO_THUMB|\(name)"); continue
    }
    let rep = NSBitmapImageRep(cgImage: cg)
    guard let d = rep.representation(using: .jpeg,
                                     properties: [.compressionFactor: 0.72]) else {
        print("NO_JPEG|\(name)"); continue
    }
    try? d.write(to: URL(fileURLWithPath: out))
    print("OK|\(name)|\(cg.width)x\(cg.height)|\(d.count)")
}
'''
swfile = os.path.join(TMP, "make.swift")
open(swfile, "w", encoding="utf-8").write(SWIFT)
inputs = [os.path.join(SHARE, n) for n in (heic, jpg) if n]
r = subprocess.run(["/usr/bin/xcrun", "swift", swfile] + inputs + [thumbdir],
                   capture_output=True, text=True, timeout=180)
lines = [x for x in (r.stdout or "").splitlines() if x.startswith(("OK|", "NO_"))]
ck("ImageIO 对 HEIC 真能出图", any(x.startswith("OK|") and ".HEIC" in x.upper() for x in lines),
   (r.stdout or "")[-200:] + (r.stderr or "")[-200:])
ck("ImageIO 对 JPG 真能出图", any(x.startswith("OK|") and (".JPG" in x.upper() or ".JPEG" in x.upper()) for x in lines),
   (r.stdout or "")[-200:])
ok_files = [x for x in os.listdir(thumbdir) if x.endswith(".jpg")]
ck("输出是合法 JPEG 且尺寸受控", bool(ok_files) and all(
    open(os.path.join(thumbdir, x), "rb").read(2) == b"\xff\xd8"
    and 0 < os.path.getsize(os.path.join(thumbdir, x)) < 100 * 1024 for x in ok_files),
   str([(x, os.path.getsize(os.path.join(thumbdir, x))) for x in ok_files]))
ck("缩略图边长不超过 128", all(
    int(re.search(r"\|(\d+)x(\d+)\|", x).group(1)) <= 128
    and int(re.search(r"\|(\d+)x(\d+)\|", x).group(2)) <= 128
    for x in lines if x.startswith("OK|")) if any(x.startswith("OK|") for x in lines) else False)

# ---------------------------------------------------------------- 真实渲染
html = os.path.join(SUP, "看板.html")
m = re.search(r"const DATA\s*=\s*(\{.*?\});", txt(html), re.S) if os.path.isfile(html) else None
data_str = m.group(1) if m else "{}"
page = tpl.replace("__DATA_JSON__", data_str)

ok_src = ("文件缩略图/" + ok_files[0]) if ok_files else "文件缩略图/ok.jpg"
PROBE = r'''<script>
window.__TB_TEST_DATA__ = {};
setTimeout(function(){
  if(typeof renderShare === 'function'){
    renderShare({ok:true, running:false, url:'', qr:null, files:[
      {name:'IMG_001.HEIC', size:3778716, mtime:'11-30 10:19', thumb:'__OK__'},
      {name:'report.pdf', size:123456, mtime:'11-30 10:19'},
      {name:'broken.JPG', size:9876, mtime:'11-30 10:19', thumb:'文件缩略图/missing.jpg'}
    ], total:0, hidden:[], stale:false});
  }
  setTimeout(function(){
    var rows=document.querySelectorAll('#shareList .srow');
    var ths=document.querySelectorAll('#shareList .sthumb');
    var q=function(e){return e?getComputedStyle(e):null};
    var out={
      rows: rows.length,
      thumbs: ths.length,
      imgs: document.querySelectorAll('#shareList .sthumb img').length,
      srcs: Array.prototype.slice.call(document.querySelectorAll('#shareList .sthumb img')).map(function(e){return e.getAttribute('src')}),
      pdfText: ths[1]?ths[1].textContent.trim():'',
      brokenText: ths[2]?ths[2].textContent.trim():'',
      w: q(ths[0])?parseFloat(q(ths[0]).width):0,
      h: q(ths[0])?parseFloat(q(ths[0]).height):0,
      fit: (function(){var e=document.querySelector('#shareList .sthumb img');return e?getComputedStyle(e).objectFit:''})(),
      err: (window.__E__||[])
    };
    var d=document.createElement('div'); d.id='PROBE';
    d.setAttribute('data-j', btoa(unescape(encodeURIComponent(JSON.stringify(out)))));
    document.body.appendChild(d);
  }, 500);
}, 700);
</script>'''.replace("__OK__", ok_src)
p = os.path.join(TMP, "index.html")
open(p, "w", encoding="utf-8").write(page.replace("</body>", PROBE + "</body>"))
r = subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--no-sandbox",
                    "--hide-scrollbars", "--allow-file-access-from-files",
                    "--virtual-time-budget=4200", "--window-size=1280,900",
                    "--dump-dom", "file://" + p],
                   capture_output=True, text=True, timeout=240)
mt = re.search(r'<div id="PROBE" data-j="([^"]+)"', r.stdout)
ck("浏览器探针跑通", mt is not None, (r.stdout or "")[-300:])
o = json.loads(base64.b64decode(mt.group(1)).decode("utf-8")) if mt else {}
ck("三行都带缩略图位", o.get("rows") == 3 and o.get("thumbs") == 3, str(o.get("thumbs")))
ck("图片行内嵌缩略图、非图片行不嵌", o.get("imgs") == 1 and o.get("srcs") == [ok_src],
   str(o.get("srcs")))
ck("PDF 行显示扩展名", o.get("pdfText") == "PDF", o.get("pdfText"))
ck("图坏掉自动退回扩展名（img 被移除）", o.get("imgs") == 1 and o.get("brokenText") == "JPG",
   "imgs=%s text=%s" % (o.get("imgs"), o.get("brokenText")))
ck("缩略图 44×44 且裁剪填充", o.get("w") == 44 and o.get("h") == 44 and o.get("fit") == "cover",
   "%sx%s fit=%s" % (o.get("w"), o.get("h"), o.get("fit")))

bad = [x for x in checks if not x[1]]
for n, ok, e in checks:
    print(("  OK  " if ok else " FAIL ") + n + (("  → " + str(e)) if (e and not ok) else ""))
print("总计 %d/%d 通过" % (len(checks) - len(bad), len(checks)))
shutil.rmtree(TMP, ignore_errors=True)
sys.exit(1 if bad else 0)
