#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""流光拾账 · 从源码重建 App 与可携带 DMG。

源码放在本仓库的「构建资源/」目录；本地环境是
~/Library/Application Support/流量看板/构建资源/，不再放在 /tmp
—— macOS 会隔夜清理 /tmp，构建脚本和源码缓存曾经一起消失。
签名凭据不随仓库分发：通过环境变量 TRAFFICBOARD_SIGN_PASS 或
.secrets/sign_pass 提供，材料不全时退回临时签名。

版本只有一个来源：构建资源/VERSION。升版本只改那一个文件，
本脚本会自动把版本号同步到 monitor.py / main.swift / Info.plist / 安装说明.txt。
构建失败会自动回滚到上一版 App，DMG 也是成功后才原子替换，不会留下半成品。

  python3 构建安装包.py               # 完整重建
  python3 构建安装包.py --sync-only   # 只同步版本，不重建
"""
import os
import glob
import json
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

HOME = str(Path.home())
SUPPORT = os.path.join(HOME, "Library", "Application Support", "流量看板")
BASE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "构建资源")
APP = "/Applications/流光拾账.app"
CONTENTS = os.path.join(APP, "Contents")
RES = os.path.join(CONTENTS, "Resources")
MACOS = os.path.join(CONTENTS, "MacOS")
DMG = os.path.join(HOME, "Desktop", "流光拾账-安装包.dmg")
STAGE = os.path.join(SUPPORT, "构建临时")
BACKUP = os.path.join(SUPPORT, "构建回滚")
OLD_APP = os.path.join(BACKUP, "流光拾账.app")
VERSION_FILE = os.path.join(BASE, "VERSION")
NEW_DMG = DMG + ".building.dmg"

NEED = ("monitor.py", "template.html", "main.swift", "UsageCore.swift", "QuickSwitches.swift", "app.icns",
        "Info.plist", "安装说明.txt", "卸载.command", "为Intel电脑编译.command",
        "启动台入口.swift", "launcher.icns")
NEED += ("i18n/zh-CN.json", "i18n/en-US.json")
NEED += ("features/host.js", "features/host.css", "features/manifest.json",
         "features/FeatureCore.swift", "features/ModuleRegistry.swift")


SIGN_DIR = os.path.join(BASE, "签名")
SIGN_P12 = os.path.join(SIGN_DIR, "signing.p12")
SIGN_KC = os.path.join(SIGN_DIR, "临时.keychain-db")
SIGN_NAME = "TrafficBoard Local Signing"
SIGN_ID = "com.trafficboard.app"


def load_sign_pass():
    """签名密码只从环境变量或 .secrets/ 读取，不写进仓库。"""
    v = os.environ.get("TRAFFICBOARD_SIGN_PASS", "").strip()
    if v:
        return v
    for p in (os.path.join(SUPPORT, ".secrets", "sign_pass"),
              os.path.join(os.path.dirname(BASE), ".secrets", "sign_pass")):
        try:
            with open(p, encoding="utf-8") as f:
                return f.read().strip()
        except OSError:
            pass
    return ""


def sign_bundle():
    """用持久自签名证书给 App 固定身份。

    adhoc 签名每次编译指纹都变，macOS 当成新应用，授权反复失效。
    固定证书后身份长期不变，文件夹 / 网络授权一次即可，升级也不掉。
    证书与临时钥匙串都在持久目录，换电脑随构建资源一起走。
    """
    materials = (SIGN_P12, os.path.join(SIGN_DIR, "signing.crt"),
                 os.path.join(SIGN_DIR, "signing.key"))
    if not all(os.path.isfile(p) for p in materials):
        r = run(["/usr/bin/codesign", "--force", "--deep", "--sign", "-", APP])
        if not r or r.returncode != 0:
            raise SystemExit("临时签名失败：" + ((r.stderr or "")[:240] if r else "无输出"))
        print("     未提供固定签名材料，已使用临时签名")
        return
    sign_pass = load_sign_pass()
    if not sign_pass:
        raise SystemExit(
            "缺少签名密码：请设置环境变量 TRAFFICBOARD_SIGN_PASS，"
            "或写入 " + os.path.join(SUPPORT, ".secrets", "sign_pass"))
    # 钥匙串用完即删，避免长期留一把带私钥的钥匙在磁盘上
    if os.path.exists(SIGN_KC):
        os.remove(SIGN_KC)
    if not run(["/usr/bin/security", "create-keychain", "-p", sign_pass, SIGN_KC]):
        raise SystemExit("创建临时钥匙串失败")
    try:
        for c in (
            ["/usr/bin/security", "import", SIGN_P12, "-k", SIGN_KC,
             "-P", sign_pass, "-A"],
            ["/usr/bin/security", "set-key-partition-list", "-S",
             "apple-tool:,apple:,codesign:", "-s", "-k", sign_pass, SIGN_KC],
        ):
            r = run(c)
            if not r or r.returncode != 0:
                raise SystemExit("导入签名证书失败：" + ((r.stderr or "")[:200] if r else "无输出"))
        # 先签主可执行文件、再签整个 bundle；嵌套的启动台入口单独用它的标识签名
        helper_app = os.path.join(CONTENTS, "Library", "Helpers", "流光启动台.app")
        if os.path.isdir(helper_app):
            helper_exe = os.path.join(helper_app, "Contents", "MacOS", "LauncherEntry")
            for target in (helper_exe, helper_app):
                args = ["/usr/bin/codesign", "--force", "--sign", SIGN_NAME,
                        "--keychain", SIGN_KC]
                if target == helper_app:
                    args += ["--identifier", "com.trafficboard.launcherentry"]
                args.append(target)
                r = run(args)
                if not r or r.returncode != 0:
                    raise SystemExit("入口签名失败 %s：%s" %
                                     (target, (r.stderr or "")[:240] if r else "无输出"))
        exe = os.path.join(MACOS, "TrafficBoard")
        for target in (exe, APP):
            args = ["/usr/bin/codesign", "--force", "--sign", SIGN_NAME,
                    "--keychain", SIGN_KC]
            if target == APP:
                args += ["--identifier", SIGN_ID]
            args.append(target)
            r = run(args)
            if not r or r.returncode != 0:
                raise SystemExit("签名失败 %s：%s" %
                                 (target, (r.stderr or "")[:240] if r else "无输出"))
        r = run(["/usr/bin/codesign", "--verify", "--deep", "--strict", APP])
        if not r or r.returncode != 0:
            raise SystemExit("签名校验失败：" + ((r.stderr or "")[:240] if r else "无输出"))
        d = run(["/usr/bin/codesign", "-dv", "--verbose=4", APP])
        auth = (d.stderr + d.stdout) if d else ""
        if SIGN_NAME not in auth or "Signature=adhoc" in auth:
            raise SystemExit("签名身份不是固定证书：" + auth[-240:])
        print("     固定签名 OK · 身份:", SIGN_ID, "·", SIGN_NAME)
    finally:
        if os.path.exists(SIGN_KC):
            os.remove(SIGN_KC)


def run(cmd, env=None, timeout=180):
    try:
        return subprocess.run(cmd, capture_output=True, text=True,
                              env=env, timeout=timeout)
    except Exception as e:
        print("  !", cmd[0], e)
        return None


def read(name):
    return open(os.path.join(BASE, name), encoding="utf-8").read()


def save(name, s):
    open(os.path.join(BASE, name), "w", encoding="utf-8").write(s)


def read_version():
    if not os.path.isfile(VERSION_FILE):
        raise SystemExit("缺少唯一版本源：" + VERSION_FILE)
    v = open(VERSION_FILE, encoding="utf-8").read().strip()
    if not re.fullmatch(r"\d+\.\d+\.\d+", v):
        raise SystemExit("VERSION 文件格式不对：%r（应为 2.7.1 这种）" % v)
    return v


def sync_version(ver):
    """把 VERSION 同步到四处源码；锚点数量不对就停机，绝不瞎改。"""
    jobs = [
        ("monitor.py", r'(?m)^VERSION = "\d+\.\d+\.\d+"$',
         'VERSION = "%s"' % ver, 1),
        ("main.swift", r'(?m)^let kVersion = "\d+\.\d+\.\d+"$',
         'let kVersion = "%s"' % ver, 1),
        ("Info.plist",
         r'(<key>CFBundle(?:ShortVersionString|Version)</key>\s*<string>)\d+\.\d+\.\d+(</string>)',
         r'\g<1>' + ver + r'\g<2>', 2),
        ("安装说明.txt", r'(版本 )\d+\.\d+\.\d+( · 本地构建)',
         r'\g<1>' + ver + r'\g<2>', 1),
    ]
    changed = []
    for name, pat, rep, want in jobs:
        s = read(name)
        s2, n = re.subn(pat, rep, s)
        if n != want:
            raise SystemExit("%s 版本锚点应为 %d 处，实际 %d 处，已停机" % (name, want, n))
        if s2 != s:
            save(name, s2)
            changed.append(name)
    return changed


def check_sources(ver):
    for n in NEED:
        if not os.path.isfile(os.path.join(BASE, n)):
            raise SystemExit("缺少源码：" + os.path.join(BASE, n))
    try:
        with open(os.path.join(BASE, "features", "manifest.json"), encoding="utf-8") as f:
            manifest = json.load(f)
        for m in manifest.get("modules", []):
            for field in ("entry", "style"):
                rel = m.get(field)
                if rel and not os.path.isfile(os.path.join(BASE, "features", rel)):
                    raise SystemExit("扩展资源缺失：" + os.path.join(BASE, "features", rel))
    except SystemExit:
        raise
    except Exception as e:
        raise SystemExit("manifest.json 无效：" + str(e))
    if 'VERSION = "%s"' % ver not in read("monitor.py"):
        raise SystemExit("monitor.py 版本不是 " + ver)
    if 'let kVersion = "%s"' % ver not in read("main.swift"):
        raise SystemExit("main.swift 版本不是 " + ver)
    if read("Info.plist").count(ver) != 2:
        raise SystemExit("Info.plist 版本不是 " + ver)
    if ver not in read("安装说明.txt"):
        raise SystemExit("安装说明.txt 版本不是 " + ver)


def snapshot_app():
    """把旧 App 整体移走留作回滚，而不是直接删掉。"""
    shutil.rmtree(BACKUP, ignore_errors=True)
    os.makedirs(BACKUP)
    if os.path.exists(APP):
        shutil.move(APP, OLD_APP)


def restore_app():
    if os.path.exists(APP):
        shutil.rmtree(APP, ignore_errors=True)
    if os.path.exists(OLD_APP):
        shutil.move(OLD_APP, APP)
        print("     已回滚到上一版 App")


def build_bundle(exe):
    os.makedirs(RES)
    os.makedirs(MACOS)
    shutil.copy(exe, os.path.join(MACOS, "TrafficBoard"))
    os.chmod(os.path.join(MACOS, "TrafficBoard"), 0o755)
    for n in ("monitor.py", "template.html", "main.swift", "UsageCore.swift", "QuickSwitches.swift", "app.icns",
              "启动台入口.swift"):
        # 启动台入口源码一并放进 Resources：Intel 脚本在 Intel Mac 上要重建主程序与程序坞入口。
        shutil.copy(os.path.join(BASE, n), os.path.join(RES, n))
    shutil.copytree(os.path.join(BASE, "i18n"), os.path.join(RES, "i18n"), dirs_exist_ok=True)
    shutil.copytree(os.path.join(BASE, "features"), os.path.join(RES, "features"), dirs_exist_ok=True)
    os.makedirs(SUPPORT, exist_ok=True)
    shutil.copytree(os.path.join(BASE, "features"), os.path.join(SUPPORT, "features"), dirs_exist_ok=True)
    shutil.copy(os.path.join(BASE, "安装说明.txt"),
                os.path.join(RES, "使用说明.md"))
    shutil.copy(os.path.join(BASE, "Info.plist"),
                os.path.join(CONTENTS, "Info.plist"))
    build_entry_helper()


def build_entry_helper():
    """独立「流光启动台」程序坞入口 App：嵌在主应用内，随主应用一起分发。"""
    ver = read_version()
    helper = os.path.join(CONTENTS, "Library", "Helpers", "流光启动台.app")
    macos = os.path.join(helper, "Contents", "MacOS")
    resources = os.path.join(helper, "Contents", "Resources")
    os.makedirs(macos, exist_ok=True)
    os.makedirs(resources, exist_ok=True)
    src_exe = os.path.join(BASE, "LauncherEntry")
    if not os.path.isfile(src_exe):
        raise SystemExit("缺少启动台入口可执行文件：" + src_exe)
    shutil.copy(src_exe, os.path.join(macos, "LauncherEntry"))
    os.chmod(os.path.join(macos, "LauncherEntry"), 0o755)
    shutil.copy(os.path.join(BASE, "launcher.icns"), os.path.join(resources, "launcher.icns"))
    plist = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
	<key>CFBundleDisplayName</key><string>流光启动台</string>
	<key>CFBundleName</key><string>流光启动台</string>
	<key>CFBundleExecutable</key><string>LauncherEntry</string>
	<key>CFBundleIdentifier</key><string>com.trafficboard.launcherentry</string>
	<key>CFBundleIconFile</key><string>launcher.icns</string>
	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>%s</string>
	<key>CFBundleVersion</key><string>%s</string>
	<key>LSMinimumSystemVersion</key><string>12.0</string>
	<key>LSUIElement</key><false/>
	<key>LSMultipleInstancesProhibited</key><true/>
	<key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
""" % (ver, ver)
    Path(os.path.join(helper, "Contents", "Info.plist")).write_text(plist, encoding="utf-8")


def build_dmg():
    shutil.rmtree(STAGE, ignore_errors=True)
    os.makedirs(STAGE)
    shutil.copytree(APP, os.path.join(STAGE, "流光拾账.app"), symlinks=True)
    os.symlink("/Applications", os.path.join(STAGE, "Applications"))
    for n in ("安装说明.txt", "卸载.command", "为Intel电脑编译.command"):
        dst = os.path.join(STAGE, n)
        shutil.copy(os.path.join(BASE, n), dst)
        if n.endswith(".command"):
            os.chmod(dst, 0o755)
    if os.path.exists(NEW_DMG):
        os.remove(NEW_DMG)
    r = run(["/usr/bin/hdiutil", "create", "-volname", "流光拾账",
             "-srcfolder", STAGE, "-ov", "-format", "UDZO", NEW_DMG], timeout=300)
    if not r or r.returncode != 0 or not os.path.exists(NEW_DMG):
        if os.path.exists(NEW_DMG):
            os.remove(NEW_DMG)
        raise RuntimeError("DMG 制作失败：" + ((r.stderr or "")[:300] if r else "无输出"))
    os.replace(NEW_DMG, DMG)   # 原子替换：失败时桌面上的旧安装包保持完好
    shutil.rmtree(STAGE, ignore_errors=True)
    print("     DMG:", DMG, "OK")


def restart_client():
    run(["/usr/bin/pkill", "-f", "流光拾账.app/Contents/MacOS/TrafficBoard"])
    run(["/usr/bin/pkill", "-f", "流光启动台.app/Contents/MacOS/LauncherEntry"])
    time.sleep(1)
    r = run(["/usr/bin/pgrep", "-f", "Contents/MacOS/TrafficBoard"])
    if r and [x for x in (r.stdout or "").split() if x.isdigit()]:
        run(["/usr/bin/pkill", "-9", "-f",
             "流光拾账.app/Contents/MacOS/TrafficBoard"])
        time.sleep(1)
    for _ in range(3):
        run(["/usr/bin/open", "-a", APP])
        time.sleep(1.5)
        r = run(["/usr/bin/pgrep", "-f", "Contents/MacOS/TrafficBoard"])
        if r and "TrafficBoard" in (r.stdout or ""):
            break
    r = run(["/usr/bin/pgrep", "-f", "Contents/MacOS/TrafficBoard"])
    pids = sorted(int(x) for x in (r.stdout or "").split() if x.isdigit())
    for pid in pids[1:]:
        run(["/bin/kill", "-TERM", str(pid)])
    print("     客户端实例数:", len(pids))


def main():
    ver = read_version()
    changed = sync_version(ver)
    print("1/6  校验持久源码")
    check_sources(ver)
    print("     唯一版本源:", VERSION_FILE, "→", ver,
          "（同步了 " + (", ".join(changed) if changed else "无改动") + "）")

    print("2/6  编译原生可执行文件")
    exe = os.path.join(BASE, "TrafficBoard")
    exe_new = exe + ".building"
    feature_sources = sorted(glob.glob(os.path.join(BASE, "features", "*.swift"))
                             + glob.glob(os.path.join(BASE, "features", "*", "*.swift")))
    if not feature_sources:
        raise SystemExit("缺少扩展 Swift 源码：features/*.swift")
    r = run(["/usr/bin/swiftc", "-swift-version", "5", "-O",
             "-target", "arm64-apple-macos12.0",
             os.path.join(BASE, "main.swift"), os.path.join(BASE, "UsageCore.swift"),
             os.path.join(BASE, "QuickSwitches.swift")] + feature_sources +
            ["-o", exe_new], timeout=420)
    if not r or r.returncode != 0 or not os.path.exists(exe_new):
        if os.path.exists(exe_new):
            os.remove(exe_new)
        raise SystemExit("编译失败：" + ((r.stderr or "")[:600] if r else "无输出"))
    os.replace(exe_new, exe)   # 编译成功才替换，旧可执行文件不受影响
    entry_exe = os.path.join(BASE, "LauncherEntry")
    entry_new = entry_exe + ".building"
    r = run(["/usr/bin/swiftc", "-swift-version", "5", "-O",
             "-target", "arm64-apple-macos12.0",
             os.path.join(BASE, "启动台入口.swift"), "-o", entry_new], timeout=180)
    if not r or r.returncode != 0 or not os.path.exists(entry_new):
        if os.path.exists(entry_new):
            os.remove(entry_new)
        raise SystemExit("启动台入口编译失败：" + ((r.stderr or "")[:600] if r else "无输出"))
    os.replace(entry_new, entry_exe)
    print("     Mach-O arm64 OK（主程序 + 启动台入口）")

    print("3/6  重建 App 骨架（旧版已留作回滚）")
    snapshot_app()
    try:
        build_bundle(exe)
        print("     固定签名")
        sign_bundle()
        print("4/6  生成初始看板")
        os.makedirs(SUPPORT, exist_ok=True)
        env = dict(os.environ)
        env["TRAFFICBOARD_RES"] = RES
        env["TRAFFICBOARD_APP"] = APP
        env.pop("TRAFFICBOARD_NATIVE", None)
        run(["/usr/bin/python3", os.path.join(RES, "monitor.py"), "sample"], env=env)
        rr = run(["/usr/bin/python3", os.path.join(RES, "monitor.py"), "brief"], env=env)
        print("     菜单栏将显示:", rr.stdout.strip() if rr else "—")
        print("     看板:", os.path.join(SUPPORT, "看板.html"))
        print("5/6  制作 DMG 安装包")
        build_dmg()
        run(["/usr/bin/xattr", "-cr", APP])
    except Exception as e:
        print("  !! 构建失败，开始回滚：", e)
        restore_app()
        restart_client()
        raise
    shutil.rmtree(BACKUP, ignore_errors=True)

    print("6/6  重启客户端（保证单实例）")
    restart_client()
    if os.path.exists(DMG):
        run(["/usr/bin/xattr", "-d", "com.apple.quarantine", DMG])
    print("完成 · 测试版 " + ver)


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "--sync-only":
        _v = read_version()
        print("版本已同步：", _v, "改动：", ", ".join(sync_version(_v)) or "无")
    else:
        main()
