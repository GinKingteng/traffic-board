#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""构建失败回滚的沙盘演练。

复制真实构建脚本到 /tmp 沙盘，把 App / DMG / 回滚目录全部改指向沙盘，
注入一个 DMG 制作失败，验证：旧 App 被完整放回、旧 DMG 不被覆盖、
真实 /Applications 里的客户端全程不受影响。
"""
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tempfile

HOME = os.path.expanduser("~")
SUPPORT = os.path.join(HOME, "Library", "Application Support", "流量看板")
SCRIPT = os.path.join(SUPPORT, "构建安装包.py")
REAL_APP = "/Applications/流量看板.app"
REAL_INFO = os.path.join(REAL_APP, "Contents", "Info.plist")


def md5(p):
    return hashlib.md5(open(p, "rb").read()).hexdigest() if os.path.isfile(p) else ""


real_before = md5(REAL_INFO)
src = open(SCRIPT, encoding="utf-8").read()
box = tempfile.mkdtemp(prefix="tb_rollback_")

repl = [
    ('APP = "/Applications/流量看板.app"',
     'APP = %r' % os.path.join(box, "流量看板.app")),
    ('DMG = os.path.join(HOME, "Desktop", "流量看板-安装包.dmg")',
     'DMG = %r' % os.path.join(box, "安装包.dmg")),
    ('STAGE = os.path.join(SUPPORT, "构建临时")',
     'STAGE = %r' % os.path.join(box, "构建临时")),
    ('BACKUP = os.path.join(SUPPORT, "构建回滚")',
     'BACKUP = %r' % os.path.join(box, "构建回滚")),
    ('run(["/usr/bin/python3", os.path.join(RES, "monitor.py"), "sample"], env=env)',
     'pass  # 沙盘：不写真实数据库'),
    ('rr = run(["/usr/bin/python3", os.path.join(RES, "monitor.py"), "brief"], env=env)',
     'rr = None  # 沙盘'),
    ('"/usr/bin/hdiutil"', '"/nonexistent/hdiutil"'),  # 注入失败
]
for old, new in repl:
    if src.count(old) != 1:
        print("FAIL 锚点 %r 命中 %d 次" % (old[:50], src.count(old)))
        sys.exit(1)
    src = src.replace(old, new, 1)
src, n = re.subn(r"def restart_client\(\):.*?\n\ndef main\(\):",
                 'def restart_client():\n    print("     (沙盘跳过客户端重启)")\n\n\ndef main():',
                 src, flags=re.S)
if n != 1:
    print("FAIL restart_client 锚点命中 %d 次" % n)
    sys.exit(1)

# 造一个「上一版 App」和「上一版 DMG」
app = os.path.join(box, "流量看板.app")
res = os.path.join(app, "Contents", "Resources")
os.makedirs(res)
os.makedirs(os.path.join(app, "Contents", "MacOS"))
open(os.path.join(app, "Contents", "Info.plist"), "w", encoding="utf-8").write(
    "<plist><string>2.7.0</string></plist>")
open(os.path.join(res, "OLD_MARKER"), "w", encoding="utf-8").write("旧版标记")
open(os.path.join(app, "Contents", "MacOS", "TrafficBoard"), "w").write("OLD_BINARY")
dmg = os.path.join(box, "安装包.dmg")
open(dmg, "w").write("OLD_DMG")
dmg_before = md5(dmg)

probe = os.path.join(box, "build_probe.py")
open(probe, "w", encoding="utf-8").write(src)
r = subprocess.run(["/usr/bin/python3", probe], capture_output=True, text=True, timeout=300)

print("=== 演练输出（尾部） ===")
print("\n".join((r.stdout or "").strip().split("\n")[-9:]))
if r.returncode == 0:
    print("  stderr:", (r.stderr or "")[-400:])

checks = {
    "构建确实按预期失败": r.returncode != 0,
    "走了回滚分支": "构建失败，开始回滚" in (r.stdout or ""),
    "旧 App 被放回": os.path.isfile(os.path.join(res, "OLD_MARKER")) and
                 open(os.path.join(res, "OLD_MARKER"), encoding="utf-8").read() == "旧版标记",
    "旧 App 的版本文件未被半成品覆盖": "2.7.0" in open(
        os.path.join(app, "Contents", "Info.plist"), encoding="utf-8").read(),
    "旧 DMG 未被覆盖": os.path.isfile(dmg) and md5(dmg) == dmg_before and
                  open(dmg).read() == "OLD_DMG",
    "没有留下 .building.dmg 半成品": not os.path.exists(dmg + ".building.dmg"),
    "没有留下 .building 可执行文件": not os.path.exists(
        os.path.join(SUPPORT, "构建资源", "TrafficBoard.building")),
    "真实客户端 Info.plist 全程未变": real_before and md5(REAL_INFO) == real_before,
    "沙盘没有重启真实客户端": "跳过客户端重启" in (r.stdout or ""),
}
print("\n=== 演练验收 ===")
for k, v in checks.items():
    print("  [%s] %s" % ("OK" if v else "FAIL", k))
n_ok = sum(bool(v) for v in checks.values())
print("总计 %d 项，通过 %d 项" % (len(checks), n_ok))
shutil.rmtree(box, ignore_errors=True)
sys.exit(0 if n_ok == len(checks) else 1)
