#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""v2.6.8 服务端端到端：隔离 HOME 起测试服务，验证空列表链路 + 纯清单操作。

重点：用户投诉的「一直读取中」在后端这一侧必须是 /list 正常返回 files:[]；
以及移除/清空后文件实体零改动、下载被拦截。
"""
import json
import os
import shutil
import subprocess
import time
import urllib.error
import urllib.parse
import urllib.request

M = "/Applications/流量看板.app/Contents/Resources/monitor.py"
HOME = "/tmp/tb_v268_home"
SHARE = "/tmp/tb_v268_share"
TOKEN = "TESTTOKEN268"
HIDDEN = HOME + "/Library/Application Support/流量看板/不显示清单.json"
STATE = HOME + "/Library/Application Support/流量看板/文件互传状态.json"
for d in (HOME, SHARE):
    shutil.rmtree(d, ignore_errors=True)
os.makedirs(HOME + "/Library/Application Support/流量看板", exist_ok=True)
os.makedirs(SHARE, exist_ok=True)

env = dict(os.environ)
env["HOME"] = HOME
proc = subprocess.Popen(["/usr/bin/python3", M, "serve", TOKEN, SHARE],
                        env=env, stdout=subprocess.PIPE,
                        stderr=subprocess.PIPE, text=True)
# 不走系统代理，否则局域网地址会被代理拦成 502
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
fail = []


def check(tag, cond, extra=""):
    if not cond:
        fail.append(tag)
    print("  [%s] %s%s" % ("OK" if cond else "FAIL", tag,
                           (" · " + str(extra)) if extra else ""))


port, host = 0, ""
for _ in range(40):
    time.sleep(0.25)
    if os.path.exists(STATE):
        try:
            s = json.load(open(STATE, encoding="utf-8"))
            port, host = s["port"], s["ip"]
            break
        except Exception:
            pass
check("测试服务已启动", port > 0, "%s:%s" % (host, port))
if not port:
    print(proc.communicate(timeout=5))
    raise SystemExit(1)


def req(path, data=None, token=TOKEN):
    url = "http://%s:%d%s%sk=%s" % (
        host, port, path, "&" if "?" in path else "?", token)
    r = opener.open(urllib.request.Request(
        url, data=data, method="POST" if data is not None else "GET"), timeout=10)
    return r.status, r.read()


def stat_all():
    out = {}
    for n in os.listdir(SHARE):
        p = os.path.join(SHARE, n)
        if os.path.isfile(p):
            st = os.stat(p)
            out[n] = (st.st_ino, st.st_size, int(st.st_mtime),
                      int(getattr(st, "st_birthtime", 0)))
    return out


try:
    # ---- 手机页 ----
    st, body = req("/")
    html = body.decode("utf-8")
    check("手机页返回 200", st == 200)
    check("是 v2.6.8 状态机页面", "var listState = 'loading'" in html)
    check("空态文案已内置", "暂无文件，上传或让电脑端添加后会出现在这里" in html)
    check("弱网超时文案已内置", "连接较慢" in html)
    check("错误态重试文案已内置", "'重试' : '刷新列表'" in html)
    check("旧空态文案已清除", "共享文件夹还是空的" not in html)
    check("无浏览器原生 confirm", "confirm(" not in html)
    check("页脚口径正确", "移除后可在电脑看板恢复显示" in html)

    # ---- 空目录：用户投诉场景的服务端一侧 ----
    st, body = req("/list")
    j = json.loads(body)
    check("空目录 /list 返回 ok + files:[]",
          st == 200 and j.get("ok") is True and j.get("files") == [], j)

    # ---- 上传两个文件（含中文名）----
    p1 = "hello-流量看板-268".encode("utf-8")
    p2 = b"B" * 2048
    st, body = req("/upload?name=" + urllib.parse.quote("测试 文件.txt"), data=p1)
    check("中文名上传成功", json.loads(body).get("ok") is True)
    st, body = req("/upload?name=" + urllib.parse.quote("B.bin"), data=p2)
    check("第二个文件上传成功", json.loads(body).get("ok") is True)
    before = stat_all()
    check("目录里确实有 2 个文件", len(before) == 2, sorted(before))

    st, body = req("/list")
    files = json.loads(body)["files"]
    check("列表出现 2 个文件", len(files) == 2, [f["name"] for f in files])

    st, body = req("/dl/" + urllib.parse.quote("测试 文件.txt"))
    check("下载内容一致", st == 200 and body == p1)
    st, body = req("/dl/B.bin")
    check("二进制下载一致", st == 200 and body == p2)

    # ---- 移除：只写清单，不动文件 ----
    st, body = req("/remove?name=" + urllib.parse.quote("测试 文件.txt"), data=b"")
    jr = json.loads(body)
    check("移除成功", jr.get("ok") is True, jr.get("msg"))
    check("移除提示口径正确", "文件仍原样留在共享文件夹" in (jr.get("msg") or ""))
    check("移除后文件实体零改动", stat_all() == before)
    st, body = req("/list")
    names = [f["name"] for f in json.loads(body)["files"]]
    check("列表只剩 1 个", names == ["B.bin"], names)
    check("隐藏清单已生成", os.path.isfile(HIDDEN))
    hj = json.load(open(HIDDEN, encoding="utf-8"))
    check("隐藏清单含 1 条且键正确",
          len(hj.get("items", [])) == 1
          and hj["items"][0]["name"] == "测试 文件.txt", hj.get("items"))
    try:
        req("/dl/" + urllib.parse.quote("测试 文件.txt"))
        check("被移除的文件下载被拦截", False, "竟然下载成功")
    except urllib.error.HTTPError as e:
        check("被移除的文件下载被拦截", e.code == 404,
              "%s %s" % (e.code, e.read().decode("utf-8", "replace")[:80]))

    # ---- 清空：同样只写清单 ----
    st, body = req("/clear", data=b"")
    jc = json.loads(body)
    check("清空成功", jc.get("ok") is True, jc.get("msg"))
    check("清空后文件实体零改动", stat_all() == before)
    st, body = req("/list")
    check("清空后列表为空", json.loads(body)["files"] == [])
    hj = json.load(open(HIDDEN, encoding="utf-8"))
    check("隐藏清单含 2 条", len(hj.get("items", [])) == 2)

    trash = HOME + "/.Trash"
    check("隔离废纸篓里没有文件",
          not os.path.isdir(trash) or os.listdir(trash) == [],
          os.listdir(trash) if os.path.isdir(trash) else "不存在")

    # ---- 错误口令：手机端应能进 error 态显示原因 ----
    try:
        req("/list", token="WRONG")
        check("错误口令被拒", False, "竟然通过")
    except urllib.error.HTTPError as e:
        j = json.loads(e.read().decode("utf-8"))
        check("错误口令返回可展示的原因",
              e.code == 403 and j.get("ok") is False and bool(j.get("msg")), j)
finally:
    proc.terminate()
    try:
        proc.wait(timeout=5)
    except Exception:
        proc.kill()
    print("  测试服务已停止，pid:", proc.pid)

left = subprocess.run(["/usr/bin/pgrep", "-fl", "tb_v268_share"],
                      capture_output=True, text=True).stdout.strip()
check("强退后无残留服务进程", not left, left)
print("\n最终结果:", "全部通过" if not fail else "失败: " + ", ".join(fail))
raise SystemExit(0 if not fail else 1)
