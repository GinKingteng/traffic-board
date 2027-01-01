#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
流光拾账 - macOS 本地流量监控

只用系统自带的 /usr/bin/python3 + nettop + netstat，零第三方依赖。
数据统一放在 ~/Library/Application Support/流量看板/（本 App 专属目录），
日志按 macOS 规范放 ~/Library/Logs/流量看板.log，由原生菜单栏客户端驱动。
流量与使用明细只存本机；检查更新仅在手动点击时访问官网版本清单；匿名使用统计默认开启（仅启动/退出各一条事件，可在设置关闭）；不写死用户名，换电脑可直接用。

命令（均由菜单栏客户端调用，无隐藏后台进程）：
    python3 monitor.py sample    采集一次（计算增量并入库）
    python3 monitor.py report    仅重新生成看板
    python3 monitor.py export    导出 CSV 明细到数据目录
    python3 monitor.py status    打印运行状态
    python3 monitor.py brief     菜单栏用的今日总量
    python3 monitor.py serve     局域网文件互传（由客户端拉起，勿手动运行）
"""

import os
import re
import sys
import json
import time
import sqlite3
import subprocess
import ctypes
import plistlib
import shutil
from concurrent.futures import ThreadPoolExecutor
import glob
from collections import defaultdict
from datetime import datetime, timedelta

# 全部路径基于当前用户的家目录，不写死任何用户名，换电脑可直接用
HOME = os.path.expanduser("~")
RES = os.environ.get("TRAFFICBOARD_RES") or os.path.dirname(os.path.abspath(__file__))
TEMPLATE = os.path.join(RES, "template.html")

# App 专属数据目录：用中文 App 名，独立、不与其他软件混淆，不往家目录里丢东西
APP_SUPPORT = os.environ.get("TRAFFICBOARD_DATA_DIR") or os.path.join(HOME, "Library", "Application Support", "流量看板")
DATA_DIR = APP_SUPPORT
DB = os.path.join(APP_SUPPORT, "流量记录.db")
HTML_OUT = os.path.join(APP_SUPPORT, "看板.html")
# 看板页局部更新用：与看板.html 同一轮写下的数据，原生每轮采样后把它喂给页面，只重跑渲染不整页重载
DATA_JSON_OUT = os.path.join(APP_SUPPORT, "看板数据.json")
# 日志按 macOS 规范放到 ~/Library/Logs
LOG = os.path.join(HOME, "Library", "Logs", "流量看板.log")
CSV_OUT = os.path.join(APP_SUPPORT, "流量明细.csv")
# 原生客户端写的登录项（由 Swift App 管理，这里只负责显示状态）
APP_PLIST = os.path.join(HOME, "Library", "LaunchAgents", "com.liuliangkanban.app.plist")

LABEL = "com.liuliangkanban.app"
PLIST = os.path.join(HOME, "Library", "LaunchAgents", LABEL + ".plist")
VERSION = "1.2.2"

# ---------- 界面语言与词典 ----------
# 与 Swift (menu/alert) 和 template.html 共用 构建资源/i18n/*.json。
# 优先级：环境变量 LIUGUANG_LANG > 用户偏好 liuguang.language（UserDefaults，bundle com.trafficboard.app）> 系统语言。
UI_LANG_ENV = "LIUGUANG_LANG"
PREF_DOMAIN = os.environ.get("LIUGUANG_PREF_DOMAIN") or "com.trafficboard.app"
PREF_LANG_KEY = "liuguang.language"
_LANG_CACHE = {"lang": None, "dict": {}, "fallback": {}}


def _norm_lang(raw):
    raw = (raw or "").strip().strip('"').lower()
    if raw.startswith("zh"):
        return "zh-CN"
    if raw.startswith("en"):
        return "en-US"
    return ""


def ui_lang():
    """当前界面语言：zh-CN / en-US（system 或未设置时跟随系统）。"""
    env = _norm_lang(os.environ.get(UI_LANG_ENV, ""))
    if env:
        return env
    try:
        r = subprocess.run(["/usr/bin/defaults", "read", PREF_DOMAIN, PREF_LANG_KEY],
                           capture_output=True, text=True, timeout=3)
        pref = r.stdout.strip() if r.returncode == 0 else ""
    except Exception:
        pref = ""
    if pref and pref != "system":
        n = _norm_lang(pref)
        if n:
            return n
    try:
        r = subprocess.run(["/usr/bin/defaults", "read", "-g", "AppleLanguages"],
                           capture_output=True, text=True, timeout=3)
        m = re.search(r'"([^"]+)"', r.stdout or "")
        if m:
            n = _norm_lang(m.group(1))
            if n:
                return n
    except Exception:
        pass
    return "zh-CN"


def _py_dict(lang):
    try:
        with open(os.path.join(RES, "i18n", lang + ".json"), encoding="utf-8") as f:
            return json.load(f).get("python") or {}
    except Exception:
        return {}


def py_t(key, *args):
    """界面消息（非日志）走词典；缺词条回退中文，再回退 key 本身。"""
    # 常驻的互传服务进程里，用户切换语言后 2 秒内跟上；短命进程等于只查一次。
    if _LANG_CACHE["lang"] is None or time.time() - _LANG_CACHE.get("ts", 0) > 2:
        lang = ui_lang()
        _LANG_CACHE["lang"] = lang
        _LANG_CACHE["dict"] = _py_dict(lang)
        _LANG_CACHE["fallback"] = _py_dict("zh-CN")
        _LANG_CACHE["ts"] = time.time()
    text = _LANG_CACHE["dict"].get(key)
    if text is None:
        text = _LANG_CACHE["fallback"].get(key, key)
    if args:
        try:
            return str(text).format(*args)
        except Exception:
            return str(text)
    return str(text)


def _i18n_bundle():
    """给 template.html 注入的前端词典：{lang: strings} + {lang: names}。"""
    strings, names = {}, {}
    for lang in ("zh-CN", "en-US"):
        try:
            with open(os.path.join(RES, "i18n", lang + ".json"), encoding="utf-8") as f:
                d = json.load(f)
            strings[lang] = d.get("strings") or {}
            if d.get("names"):
                names[lang] = d["names"]
        except Exception:
            strings[lang] = {}
    return strings, names


def _js_safe_json(obj):
    raw = json.dumps(obj, ensure_ascii=False, separators=(",", ":"))
    raw = raw.replace("</", "<\\/").replace("\u2028", "\\u2028").replace("\u2029", "\\u2029")
    return raw

NETTOP = "/usr/bin/nettop"
NETSTAT = "/usr/sbin/netstat"
PS = "/bin/ps"
INTERVAL = 20

PROC_RE = re.compile(r"^(.+)\.(\d+),(\d*),(\d*),\s*$")
LOOPBACK_RE = re.compile(r"(?:127\.0\.0\.1|\[?::1\]?):(\d+)")
APP_IN_PATH = re.compile(r"/([^/]+\.app)/")
CORE_RE = re.compile(
    r"(clash|mihomo|surge|v2ray|xray|sing.?box|trojan|shadowrocket|quantumult|"
    r"wireguard|openvpn|tunnelblick|atrust|sangfor|netch|proxifier|stash|loon|"
    r"egern|privoxy|hysteria|tuic|naive|brook|vless|vpn)",
    re.I,
)
SYS_PREFIX = "系统·"

# 把看不懂的进程名翻译成人话；以 系统· 开头的会自动收进「系统后台」
FRIENDLY = {
    "mDNSResponder": SYS_PREFIX + "域名解析",
    "apsd": SYS_PREFIX + "Apple 推送",
    "syslogd": SYS_PREFIX + "日志",
    "airportd": SYS_PREFIX + "Wi-Fi",
    "wifip2pd": SYS_PREFIX + "隔空投送",
    "sharingd": SYS_PREFIX + "隔空投送",
    "rapportd": SYS_PREFIX + "接力 Handoff",
    "identityservice": SYS_PREFIX + "账号服务",
    "symptomsd": SYS_PREFIX + "网络诊断",
    "netbiosd": SYS_PREFIX + "局域网发现",
    "cloudd": SYS_PREFIX + "iCloud",
    "nsurlsessiond": SYS_PREFIX + "系统下载",
    # 0.9.23：App Store 的大流量全在 appstoreagent 身上。以前它被 lsof 截成
    # "appstorea"、查不到译名，最后并进「系统后台进程」这个黑洞。
    "appstoreagent": SYS_PREFIX + "App Store 更新",
    "appstored": SYS_PREFIX + "App Store 服务",
    "mobileassetd": SYS_PREFIX + "系统资源下载",
    "installd": SYS_PREFIX + "软件安装",
    "helpd": SYS_PREFIX + "帮助服务",
    "webprivacyd": SYS_PREFIX + "隐私防护",
    "softwareupdated": SYS_PREFIX + "系统更新",
    "trustd": SYS_PREFIX + "证书校验",
    "configd": SYS_PREFIX + "网络配置",
    "SpringBoard": SYS_PREFIX + "系统服务",
    "kernel_task": SYS_PREFIX + "内核",
    "launchd": SYS_PREFIX + "系统服务",
    "Google Chrome H": "Chrome 浏览器",
    "Google Chrome": "Chrome 浏览器",
    "Safari": "Safari 浏览器",
    "Firefox": "Firefox 浏览器",
    "Microsoft Edge": "Edge 浏览器",
    "WeChat": "微信",
    "Weixin": "微信",
    "QQ": "QQ",
    "DingTalk": "钉钉",
    "Feishu": "飞书",
    "Lark": "飞书",
    "Electron": "Electron 应用",
    "wpsoffice": "WPS Office",
    "wpscloudsvr": "WPS 云服务",
    "wpsbackend": "WPS 后台",
    "SogouInput": "搜狗输入法",
    "node": "Node.js 程序",
    "verge-mihomo": "Clash Verge · 代理内核",
    "aTrustAgent": "aTrust · 企业 VPN",
    "Cursor": "Cursor 编辑器",
    "Code": "VS Code 编辑器",
    "WorkBuddy": "WorkBuddy",
    "python3": "Python 程序",
    "curl": "命令行下载",
    "git": "Git",
    "Docker": "Docker",
    "com.apple.WebKit": "网页内容进程",
}


# ---------------------------------------------------------------- 基础工具

def run(cmd, timeout=40):
    try:
        r = subprocess.run(cmd, capture_output=True, text=True,
                           timeout=timeout, errors="replace")
        return r.stdout or ""
    except Exception:
        return ""


def log(msg):
    try:
        os.makedirs(os.path.dirname(LOG), exist_ok=True)
        line = "%s  %s\n" % (datetime.now().strftime("%Y-%m-%d %H:%M:%S"), msg)
        if os.path.exists(LOG) and os.path.getsize(LOG) > 1024 * 1024:
            with open(LOG, "w", encoding="utf-8") as f:
                f.write("")
        with open(LOG, "a", encoding="utf-8") as f:
            f.write(line)
    except Exception:
        pass


def human(n):
    n = float(n or 0)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if n < 1024 or unit == "TB":
            if unit == "B":
                return "%d B" % int(n)
            # 0.9.64：小数位与网页 fmt() 完全一致，菜单栏和窗口读出来是同一串字，
            # 不再出现「菜单栏 3.1 GB、窗口 3.12 GB」这种看着像打架的情况。
            if n >= 100:
                return "%.0f %s" % (n, unit)
            if n >= 10:
                return "%.1f %s" % (n, unit)
            return "%.2f %s" % (n, unit)
        n /= 1024
    return "%.2f TB" % n


# ---------------------------------------------------------------- 数据库

def _daemon_running():
    try:
        r = subprocess.run(["/usr/bin/pgrep", "-f", "monitor.py daemon"],
                           capture_output=True, text=True, timeout=5)
        return bool((r.stdout or "").strip())
    except Exception:
        return False


def _launchctl_registered():
    try:
        r = subprocess.run(["/bin/launchctl", "list"],
                           capture_output=True, text=True, timeout=5)
        return LABEL in (r.stdout or "")
    except Exception:
        return False


def runtime_status():
    app = os.environ.get("TRAFFICBOARD_APP", "")
    return {
        "version": VERSION,
        "appPath": app,
        "appInstalled": bool(app) and os.path.isdir(app),
        "daemon": os.environ.get("TRAFFICBOARD_NATIVE") == "1" or _daemon_running(),
        "launchd": os.path.exists(APP_PLIST),
        "plist": APP_PLIST,
        "plistExists": os.path.exists(APP_PLIST),
        "supportDir": APP_SUPPORT,
        "res": RES,
    }


def install_launchd(activate=True):
    """写开机自启配置；activate=True 时同时注册服务并拉起后台采集。"""
    from xml.sax.saxutils import escape
    os.makedirs(os.path.dirname(PLIST), exist_ok=True)
    os.makedirs(DATA_DIR, exist_ok=True)
    script = os.path.join(RES, "monitor.py")
    app = os.environ.get("TRAFFICBOARD_APP", "")
    plist = f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>{LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/python3</string>
    <string>{escape(script)}</string>
    <string>daemon</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>TRAFFICBOARD_RES</key><string>{escape(RES)}</string>
    <key>TRAFFICBOARD_APP</key><string>{escape(app)}</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Background</string>
  <key>StandardOutPath</key><string>{escape(os.path.join(DATA_DIR, 'launchd.out.log'))}</string>
  <key>StandardErrorPath</key><string>{escape(os.path.join(DATA_DIR, 'launchd.err.log'))}</string>
</dict>
</plist>
"""
    try:
        with open(PLIST, "w", encoding="utf-8") as f:
            f.write(plist)
    except Exception as e:
        log("写 plist 失败: %s" % e)
        return False
    if not activate:
        return True
    uid = str(os.getuid())
    subprocess.run(["/bin/launchctl", "bootout", "gui/%s/%s" % (uid, LABEL)],
                   capture_output=True)
    r = subprocess.run(["/bin/launchctl", "bootstrap", "gui/%s" % uid, PLIST],
                       capture_output=True, text=True)
    if r.returncode != 0:
        log("bootstrap 未成功: %s" % (r.stderr or "").strip()[:120])
        subprocess.run(["/bin/launchctl", "load", "-w", PLIST], capture_output=True)
    time.sleep(1)
    if not _daemon_running():
        env = dict(os.environ)
        env["TRAFFICBOARD_RES"] = RES
        env["TRAFFICBOARD_APP"] = app
        try:
            subprocess.Popen(["/usr/bin/python3", script, "daemon"], env=env,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                             start_new_session=True)
            time.sleep(0.8)
        except Exception as e:
            log("拉起守护失败: %s" % e)
    return True


def db_connect(timeout=10.0):
    """统一的数据库连接：busy_timeout + WAL。
    20 秒采样与界面读取/导出同时打开数据库时不会互相 database is locked。"""
    conn = sqlite3.connect(DB, timeout=timeout)
    try:
        conn.execute("PRAGMA busy_timeout=10000")
        conn.execute("PRAGMA journal_mode=WAL")
    except Exception:
        pass
    return conn


def init_db():
    os.makedirs(DATA_DIR, exist_ok=True)
    os.makedirs(APP_SUPPORT, exist_ok=True)
    c = db_connect()
    cur = c.cursor()
    cur.execute("""CREATE TABLE IF NOT EXISTS iface_daily (
        day TEXT NOT NULL, kind TEXT NOT NULL, down INTEGER NOT NULL, up INTEGER NOT NULL,
        PRIMARY KEY(day, kind))""")
    cur.execute("""CREATE TABLE IF NOT EXISTS app_daily (
        day TEXT NOT NULL, hour INTEGER NOT NULL, app TEXT NOT NULL, via TEXT NOT NULL,
        raw TEXT NOT NULL, down INTEGER NOT NULL, up INTEGER NOT NULL,
        PRIMARY KEY(day, hour, app, via, raw))""")
    cur.execute("""CREATE TABLE IF NOT EXISTS snapshot (
        key TEXT PRIMARY KEY, down INTEGER NOT NULL, up INTEGER NOT NULL, ts REAL NOT NULL)""")
    cur.execute("CREATE TABLE IF NOT EXISTS meta (k TEXT PRIMARY KEY, v TEXT NOT NULL)")
    # 0.9：给进程明细补归属。历史行 scope/state 为空，assemble() 会按旧口径兼容。
    cols = {r[1] for r in cur.execute("PRAGMA table_info(app_daily)")}
    for col in ("scope", "state"):
        if col not in cols:
            cur.execute("ALTER TABLE app_daily ADD COLUMN %s TEXT" % col)
    # v2.3：网卡口径的逐小时记录。gap_down/gap_up 是「跨合盖/长时间未采样」累计出来的
    # 那部分，单独标出来，不假装它发生在某个整点；estimated=1 表示升级前回补的估算值。
    cur.execute("""CREATE TABLE IF NOT EXISTS iface_hourly (
        day TEXT NOT NULL, hour INTEGER NOT NULL, kind TEXT NOT NULL,
        down INTEGER NOT NULL DEFAULT 0, up INTEGER NOT NULL DEFAULT 0,
        gap_down INTEGER NOT NULL DEFAULT 0, gap_up INTEGER NOT NULL DEFAULT 0,
        estimated INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(day, hour, kind))""")
    # v2.3：记录每次超过 5 分钟的采样空档，用来向用户解释「合盖也会产生流量」
    cur.execute("""CREATE TABLE IF NOT EXISTS gaps (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        day TEXT NOT NULL, hour INTEGER NOT NULL,
        started TEXT NOT NULL, ended TEXT NOT NULL, seconds INTEGER NOT NULL,
        down INTEGER NOT NULL, up INTEGER NOT NULL, cross_day INTEGER NOT NULL DEFAULT 0)""")
    # v2.4：每段长间隔里，「一直活着的进程」在这段时间产生了多少流量。
    # 只覆盖常驻进程；短命系统任务在采样间隙里起来又退出，nettop 抓不到，界面会说明。
    cur.execute("""CREATE TABLE IF NOT EXISTS gap_procs (
        gap_id INTEGER NOT NULL, name TEXT NOT NULL, via TEXT NOT NULL,
        down INTEGER NOT NULL, up INTEGER NOT NULL,
        PRIMARY KEY(gap_id, name, via))""")
    # 0.9.17：只记「真的走了外网」的实测字节，不再把网卡总量按占比分摊给软件。
    #   net_daily    nettop -t external，Apple 自带，只看非回环接口、按进程给字节
    #   proxy_daily  mihomo /connections，每条代理连接按发起应用累计
    # 两个 state 表存上一次的累计读数，用来做差值；连接/进程消失后不留脏基线。
    cur.execute("""CREATE TABLE IF NOT EXISTS net_daily (
        day TEXT NOT NULL, hour INTEGER NOT NULL, app TEXT NOT NULL,
        down INTEGER NOT NULL, up INTEGER NOT NULL,
        PRIMARY KEY(day, hour, app))""")
    cur.execute("""CREATE TABLE IF NOT EXISTS net_state (
        key TEXT PRIMARY KEY, down INTEGER NOT NULL, up INTEGER NOT NULL,
        seen INTEGER NOT NULL DEFAULT 0)""")
    # 0.9.24：老库补 seen。nettop 只列当前有对外流量的进程，进程闲下来就从输出里消失；
    # 留着它的旧基线，再出现时才能算出这段时间用了多少。
    ncols = {r[1] for r in cur.execute("PRAGMA table_info(net_state)")}
    if "seen" not in ncols:
        cur.execute("ALTER TABLE net_state ADD COLUMN seen INTEGER NOT NULL DEFAULT 0")
    cur.execute("""CREATE TABLE IF NOT EXISTS proxy_daily (
        day TEXT NOT NULL, hour INTEGER NOT NULL, app TEXT NOT NULL,
        down INTEGER NOT NULL, up INTEGER NOT NULL,
        PRIMARY KEY(day, hour, app))""")
    cur.execute("""CREATE TABLE IF NOT EXISTS proxy_state (
        cid TEXT PRIMARY KEY, down INTEGER NOT NULL, up INTEGER NOT NULL)""")
    c.commit()
    c.close()
    backfill_hours()


def backfill_hours():
    """升级到 v2.3 时，把「只有按日总量」的老记录补成逐小时。

    老版本的小时图用的是应用侧数据，和总量卡片对不上。这里按当天已有的应用
    时段分布，把当天网卡总量摊回 24 小时，并全部标成 estimated=1（估算），
    界面上用斜纹和文字明确说明，绝不冒充精确分时。只跑一次。
    """
    c = db_connect()
    cur = c.cursor()
    if cur.execute("SELECT 1 FROM meta WHERE k='hour_backfill_v23'").fetchone():
        c.close()
        return
    days = [r[0] for r in cur.execute(
        "SELECT DISTINCT day FROM iface_daily WHERE kind='physical'")]
    for day in days:
        if cur.execute("SELECT 1 FROM iface_hourly WHERE day=? AND kind='physical' LIMIT 1",
                       (day,)).fetchone():
            continue
        tot = cur.execute(
            "SELECT down,up FROM iface_daily WHERE day=? AND kind='physical'",
            (day,)).fetchone()
        if not tot or tot[0] + tot[1] <= 0:
            continue
        shape = dict(cur.execute(
            "SELECT hour, SUM(down+up) FROM app_daily WHERE day=? GROUP BY hour",
            (day,)).fetchall())
        s = sum(shape.values())
        weights = [(h, (shape.get(h, 0) / s) if s > 0 else 1 / 24.0)
                   for h in range(24)]
        # 用累计份额做差，保证回补后的 24 小时字节数与当天总量严格相等
        acc_d = acc_u = 0
        cum = 0.0
        for h, w in weights:
            cum += w
            d = int(round(tot[0] * cum)) - acc_d
            u = int(round(tot[1] * cum)) - acc_u
            acc_d += d
            acc_u += u
            if d + u <= 0:
                continue
            cur.execute("""INSERT OR REPLACE INTO iface_hourly
                (day,hour,kind,down,up,gap_down,gap_up,estimated)
                VALUES(?,?,?,?,?,?,?,1)""",
                        (day, h, "physical", d, u, d, u))
    cur.execute("INSERT OR REPLACE INTO meta(k,v) VALUES('hour_backfill_v23','1')")
    c.commit()
    c.close()


def add_row(cur, table, where, params, deltas):
    """对 (down, up) 做累加；不存在则插入。"""
    set_clause = " AND ".join("%s=?" % k for k in where)
    sql = "UPDATE %s SET down=down+?, up=up+? WHERE %s" % (table, set_clause)
    cur.execute(sql, [deltas[0], deltas[1]] + list(params))
    if cur.rowcount == 0:
        cols = list(where) + ["down", "up"]
        vals = list(params) + [deltas[0], deltas[1]]
        cur.execute("INSERT OR IGNORE INTO %s (%s) VALUES (%s)" %
                    (table, ",".join(cols), ",".join("?" for _ in vals)), vals)


# ---------------------------------------------------------------- 0.9 按「我装的软件」归因
# 之前把 nettop 的进程名直接摆给用户：nsurlsessiond、CategoriesServi、
# logioptionsplus_agent……用户装了 60 多个常开软件，却看不见自己的软件。
# 现在：进程 → 可执行路径 → .app 包 → 中文软件名；系统守护进程收进中文类别；
# 代理内核只是转发通道，字节只留底层，不进界面。

APP_CONTEXT = os.path.join(APP_SUPPORT, "应用上下文.json")

# App 包目录名 → 用户看得懂的名字。没收录的用包原名（本身就是产品名，可识别）。
APP_CN = {
    "WeChat": "微信", "Weixin": "微信", "wpsoffice": "WPS Office",
    "Google Chrome": "Chrome 浏览器", "Safari": "Safari 浏览器",
    "Microsoft Edge": "Edge 浏览器", "Firefox": "Firefox 浏览器",
    "Lark": "飞书", "Feishu": "飞书", "TencentMeeting": "腾讯会议",
    "Thunder": "迅雷", "BaiduNetdisk_mac": "百度网盘",
    "logioptionsplus": "Logi Options+（罗技）",
    "Clash Verge": "Clash Verge（代理）", "aTrust": "aTrust（VPN）",
    "ToDesk": "ToDesk（远程控制）", "iKuuuVPN": "iKuuuVPN（VPN）",
    "QQ": "QQ", "Xmind": "Xmind 思维导图", "GarageBand": "库乐队",
    "Microsoft Word": "Word", "Microsoft Excel": "Excel",
    "Microsoft PowerPoint": "PowerPoint", "Microsoft OneNote": "OneNote",
    "Keka": "Keka 解压", "Snipaste": "Snipaste 截图", "Mos": "Mos（滚轮平滑）",
    "Rectangle": "Rectangle（窗口管理）", "Stats": "Stats（系统监控）",
    "Antivirus One": "Antivirus One（杀毒）", "MacCleanBox": "MacCleanBox（清理）",
    "Adobe Photoshop 2026": "Photoshop", "draw.io": "draw.io 流程图",
    "Final Cut Pro Creator Studio": "Final Cut Pro", "Trae": "Trae 编辑器",
    "Axure RP 11": "Axure RP 11", "CrossOver": "CrossOver",
    "WorkBuddy": "WorkBuddy", "DeepSeek Harness": "DeepSeek",
    "TencentMeeting": "腾讯会议", "iMovie": "iMovie",
    "SogouInput": "搜狗输入法",
}

# 历史行 / helper 进程写进数据库时留下的内部包名 → 用户可读名。
# 同一软件只应出现一行；不能让「搜狗输入法」和「SogouInput」各占一行。
NAME_ALIAS = {
    "SogouInput": "搜狗输入法",
    "WeChatAppEx": "微信", "XPlayer": "微信",
    "SogouTaskManage": "搜狗输入法",
}

# 辅助进程不在 .app 包里，用路径/进程名关键字归回它的主软件
HELPER_OWNER = [
    ("clash-verge", "Clash Verge（代理）"), ("mihomo", "Clash Verge（代理）"),
    ("clash", "Clash Verge（代理）"), ("atrust", "aTrust（VPN）"),
    ("sangfor", "aTrust（VPN）"), ("todesk", "ToDesk（远程控制）"),
    ("logi", "Logi Options+（罗技）"), ("logitech", "Logi Options+（罗技）"),
    ("sogou", "搜狗输入法"), ("wps", "WPS Office"), ("kingsoft", "WPS Office"),
    ("baidunetdisk", "百度网盘"), ("google", "Chrome 浏览器"),
    ("workbuddy", "WorkBuddy"), ("tencent", "微信 / QQ"),
]

# 系统进程 → 中文类别。界面上不再出现任何进程名。
SYS_CATEGORY = {
    # 名字保持中性：nsurlsessiond 的下载委托方系统不提供，
    # 不能因为某一周装过系统更新就把每天的大下载都叫「系统更新」。
    "系统代跑的后台传输": ("nsurlsessiond", "softwareupdated", "mobileassetd",
                  "appstoreagent", "appstored", "helpd", "storekitagent",
                  "itunescloudd", "amsaccountsd", "amsengagementd", "commerce"),
    "iCloud 同步": ("cloudd", "bird", "mstreamd", "com.apple.iClou",
                 "iCloudNotificat", "cloudtelemetryd"),
    "系统推送": ("apsd", "appleaccountd"),
    "定位与地图": ("locationd", "com.apple.geod", "geoanalyticsd"),
    "网络基础服务": ("mDNSResponder", "configd", "networkservicep", "captiveagent",
                 "airportd", "wifip2pd", "netbiosd", "symptomsd", "syspolicyd"),
    "账号与安全": ("accountsd", "akd", "trustd", "identityservice", "passd", "timed"),
}
_CAT_BY_PROC = {p: cat for cat, ps in SYS_CATEGORY.items() for p in ps}


def sys_category(proc, old_app=""):
    p = proc or ""
    if p in _CAT_BY_PROC:
        return _CAT_BY_PROC[p]
    for k, cat in _CAT_BY_PROC.items():
        if k.startswith("com.apple.") and p.startswith(k):
            return cat
    a = old_app or ""
    if "系统下载" in a or "系统后台" in a or "系统更新" in a or "帮助" in a or "系统资源" in a:
        return "系统代跑的后台传输"
    if "iCloud" in a or "隔空投送" in a:
        return "iCloud 同步"
    if "推送" in a:
        return "系统推送"
    if "域名解析" in a or "Wi-Fi" in a or "网络" in a:
        return "网络基础服务"
    return "其他系统服务"


def load_app_context():
    """Swift 每次采样前写下：前台 pid、所有在跑的 App、本地化中文名。"""
    empty = {"front": 0, "pids": {}, "bundles": set(), "names": {},
             "dirnames": {}, "empty": True}
    try:
        d = json.load(open(APP_CONTEXT, encoding="utf-8"))
        pids = {int(k): v for k, v in (d.get("apps") or {}).items()}
        # helper 进程的 pid 不在 runningApplications 里，但它的可执行路径一定
        # 落在主程序的 .app 包内。用包目录名反查本地化名，避免界面出现
        # SogouInput / WeChatAppEx 这类内部包名。
        dirnames = {}
        for info in pids.values():
            p = info.get("path") or ""
            n = info.get("name") or ""
            if not p.endswith(".app") or not n:
                continue
            key = os.path.basename(p)[:-4]
            if key and key not in dirnames:
                dirnames[key] = n
        return {
            "front": int(d.get("frontPid") or 0),
            "pids": pids,
            "bundles": set(d.get("bundles") or []),
            "names": d.get("names") or {},
            "dirnames": dirnames,
            "empty": False,
        }
    except Exception:
        return empty


def classify(proc, path, pid, ctx):
    """返回 (用户能看懂的名字, 归属 scope, 状态)。"""
    path = path or ""
    proc = proc or ""
    if CORE_RE.search(proc) or CORE_RE.search(path):
        return proc, "core", "后台"
    m = APP_IN_PATH.search(path)
    if m and not path.startswith(("/System/", "/usr/", "/Library/Apple/")):
        app = m.group(1)[:-4]
        info = ctx["pids"].get(pid) or {}
        name = (APP_CN.get(app) or ctx.get("dirnames", {}).get(app) or
                info.get("name") or app)
        # 一个软件的大头流量常来自 helper 进程，不能因此断言「软件已退出」；
        # 宁可只说「后台」，也不做没有把握的异常判断。
        return name, "userapp", ("在用" if pid == ctx["front"] else "后台")
    low = (path + " " + proc).lower()
    for kw, owner in HELPER_OWNER:
        if kw in low:
            return owner, "userapp", ("在用" if pid == ctx["front"] else "后台")
    # 系统进程统一用细名：能查到具体进程就叫进程名（如「App Store 更新」），
    # 查不到才退回类别名。这样排行和进程明细说的是同一件事。
    return _sys_proc_cn(proc, path), "system", "后台"


def installed_apps():
    """扫描本机已安装的 App，用于「展开全部」列出今天没用流量的软件。"""
    out, seen = [], set()
    for root in ("/Applications", "/System/Applications",
                 os.path.join(os.path.expanduser("~"), "Applications")):
        try:
            names = sorted(os.listdir(root))
        except Exception:
            continue
        for n in names:
            if not n.endswith(".app"):
                continue
            key = n[:-4]
            if key in seen:
                continue
            seen.add(key)
            disp = APP_CN.get(key, key)
            is_sys = root.startswith("/System/")
            out.append({"name": disp, "bundle": key, "system": is_sys,
                        "path": os.path.join(root, n)})
    return out


def app_paths_map():
    """应用显示名 / bundle 名 → .app 绝对路径，供前端按路径取真实图标。
    只做展示映射；没有安装包路径的进程（后台服务、未识别流量）由前端首字兜底。"""
    out = {}
    try:
        for a in installed_apps():
            p = a.get("path")
            if not p:
                continue
            out[a["name"]] = p
            out.setdefault(a["bundle"], p)
    except Exception:
        pass
    try:
        for a in _app_catalog():
            p = a.get("path")
            if not p:
                continue
            if a.get("name"):
                out.setdefault(a["name"], p)
            out.setdefault(os.path.basename(p)[:-4], p)
    except Exception:
        pass
    return out

# ---------------------------------------------------------------- 采集

def read_ifaces():
    """从 netstat -ibn 读物理网卡 / VPN 虚拟网卡的累计字节数。
    -n 禁止名字解析：不带 -n 时 netstat 会卡约 5 秒做 DNS 反查，而这里只需要数字列。
    """
    out = run([NETSTAT, "-ibn"])
    res = {}
    for line in out.splitlines():
        p = line.split()
        if len(p) < 7 or len(p) < 3 or "<Link#" not in p[2]:
            continue
        try:
            ib, ob = int(p[-5]), int(p[-2])
        except (ValueError, IndexError):
            continue
        name = p[0].rstrip("*")
        if re.fullmatch(r"en\d+", name):
            kind = "physical"
        elif re.fullmatch(r"(utun|ppp|ipsec|tun|tap)\d+", name):
            kind = "vpn"
        else:
            continue
        key = "%s:%s" % (kind, name)
        d, u = res.get(key, (0, 0))
        res[key] = (d + ib, u + ob)
    return res


def read_nettop():
    """返回每个进程的累计收发字节 + 它的连接明细。"""
    out = run([NETTOP, "-L", "1", "-J", "bytes_in,bytes_out", "-n"])
    procs, cur = [], None
    for raw in out.splitlines():
        line = raw.strip()
        if not line or line.startswith(","):
            continue
        if "<->" in line:
            if cur is not None:
                cur["conns"].append(line)
            continue
        m = PROC_RE.match(line)
        if not m:
            continue
        cur = {
            "name": m.group(1), "pid": m.group(2),
            "down": int(m.group(3) or 0), "up": int(m.group(4) or 0),
            "conns": [],
        }
        procs.append(cur)
    return procs


# ==================== 0.9.17：只记对外流量，代理连接按发起应用拆开 ====================
# 用户要的是「这台电脑对外用了多少网、分别是哪个软件用的」，不是把网卡总量
# 按进程占比摊回软件的估算。两条实测来源：
#   nettop -t external   Apple 自带，只看非回环接口，按进程给真实收发字节；
#   mihomo /connections  代理自己知道每条连接，配合 lsof 的 sourcePort → pid
#                         把转发量归回发起它的应用（不依赖代理的进程识别开关）。
# 都不做任何分摊；对不上的部分如实标「未识别」，绝不编软件名。
CURL = "/usr/bin/curl"
LSOF = "/usr/sbin/lsof"
MIHOMO_SOCKETS = (
    "/var/run/clash-verge-service/users/%s/verge-mihomo.sock" % os.getuid(),
    "/var/run/clash-verge-service/users/501/verge-mihomo.sock",
)


def _mihomo_socks():
    """mihomo 的服务端 socket 可能挂在任意用户的 run 目录下，全部试一遍。"""
    socks = list(MIHOMO_SOCKETS)
    base = "/var/run/clash-verge-service/users"
    try:
        for uid in os.listdir(base):
            p = os.path.join(base, uid, "verge-mihomo.sock")
            if p not in socks:
                socks.append(p)
    except Exception:
        pass
    return socks


def _mihomo_patch(path, body):
    """改 mihomo 的运行时配置（只动内存，不写它的配置文件，重启即恢复）。"""
    for sock in _mihomo_socks():
        if not os.path.exists(sock):
            continue
        try:
            r = subprocess.run(
                [CURL, "-s", "-o", "/dev/null", "-w", "%{http_code}", "-m", "3",
                 "-X", "PATCH", "-H", "Content-Type: application/json",
                 "-d", json.dumps(body), "--unix-socket", sock,
                 "http://localhost" + path],
                capture_output=True, text=True, timeout=6)
            if (r.stdout or "").strip() in ("200", "204"):
                return True
        except Exception:
            continue
    return False


def _mihomo_get(path):
    """通过本机 Unix socket 读 mihomo 的 RESTful 接口；代理没装就返回 None。"""
    for sock in _mihomo_socks():
        if not os.path.exists(sock):
            continue
        try:
            r = subprocess.run([CURL, "-s", "-m", "3", "--unix-socket", sock,
                                "http://localhost" + path],
                               capture_output=True, text=True, timeout=6)
            if r.stdout:
                return json.loads(r.stdout)
        except Exception:
            continue
    return None


FPM_META = "mihomo_fpm_orig"


def ensure_process_attr(cur):
    """让 mihomo 把「发起进程」写进连接元数据（find-process-mode=always）。

    strict 模式下多数连接拿不到 process，只能靠 lsof 事后按源端口反查；连接一
    关闭就查不到人，这条流量的归属就永远丢了。这里改的是 mihomo 的运行时变量，
    不碰它的配置文件，退出看板时还原成原值；规则表里没有 PROCESS 类型规则，
    改它不会影响任何一条分流结果。
    """
    cfg = _mihomo_get("/configs")
    if not isinstance(cfg, dict):
        return False
    mode = str(cfg.get("find-process-mode") or "").strip()
    if mode == "always":
        return True
    if not cur.execute("SELECT 1 FROM meta WHERE k=?", (FPM_META,)).fetchone():
        cur.execute("INSERT OR REPLACE INTO meta(k,v) VALUES(?,?)",
                    (FPM_META, mode or "strict"))
    return _mihomo_patch("/configs", {"find-process-mode": "always"})


def restore_process_attr():
    """退出时把 mihomo 的进程识别开关还原，不留改动。"""
    orig = ""
    try:
        c = db_connect()
        try:
            row = c.execute("SELECT v FROM meta WHERE k=?", (FPM_META,)).fetchone()
            orig = (row[0] if row else "") or ""
        finally:
            c.close()
    except Exception:
        return "读数失败"
    if not orig:
        return "无需还原"
    if not _mihomo_patch("/configs", {"find-process-mode": orig}):
        return "还原失败（mihomo 未响应）"
    try:
        c = db_connect()
        c.execute("DELETE FROM meta WHERE k=?", (FPM_META,))
        c.commit()
        c.close()
    except Exception:
        pass
    return "已还原为 %s" % orig


def _lsof_proxy_pids(ports):
    """{本机源端口: (pid, 进程名)}；用 lsof 看谁连到了本机代理端口。"""
    out = {}
    if not ports:
        return out
    args = [LSOF, "-nP"]
    for p in sorted(ports):
        args += ["-iTCP:%s" % p]
    try:
        r = subprocess.run(args, capture_output=True, text=True, timeout=8)
    except Exception:
        return out
    for line in (r.stdout or "").splitlines()[1:]:
        parts = line.split()
        if len(parts) < 9 or "TCP" not in parts:
            continue
        m = re.search(r"127\.0\.0\.1:(\d+)->127\.0\.0\.1:\d+", line)
        if not m:
            continue
        try:
            out[m.group(1)] = (int(parts[1]), parts[0])
        except ValueError:
            continue
    return out


def _proc_base(path):
    """把 ps 给的可执行路径收敛成进程名（basename）。"""
    p = (path or "").strip().strip('"')
    return os.path.basename(p.rstrip("/")) if p else ""


def _proc_key(proc, path=""):
    """还原被截断的进程名。

    lsof 的 COMMAND 只给 9 个字符（nsurlsessiond → nsurlsess），nettop 给 16 个
    字符；而 ps 的完整路径一直就在手上。不拿它兜底，真实进程名就永久丢失，
    最后只能并进「系统后台进程」，谁用了多少流量也就说不清了。
    """
    base = _proc_base(path)
    cands = [c for c in (base, (proc or "").strip()) if c]
    for c in cands:
        if c in FRIENDLY or c in APP_CN or c in NAME_ALIAS:
            return c
    for c in cands:
        for k in FRIENDLY:
            if len(k) >= 8 and (c.startswith(k) or k.startswith(c)):
                return k
    return base or (cands[-1] if cands else "")


def _sys_proc_cn(proc, path=""):
    """系统守护进程给中文可读名；没有译名的就报真实进程名。

    0.9.23 起不再兜底成「系统后台进程」——那是把真话藏起来，用户要的是
    「哪个进程用了多少」，宁可显示 appstoreagent 这种英文名，也不并成一坨。
    """
    key = _proc_key(proc, path)
    n = FRIENDLY.get(key, "")
    if n.startswith(SYS_PREFIX):
        return n[len(SYS_PREFIX):]
    if n:
        return n
    return (SYS_PREFIX + key) if key else "系统后台进程"


def _proxy_app_name(meta, port_map, ctx, paths):
    """优先用 mihomo 给的 processPath / process；没有就靠 lsof 配到 PID。
    系统进程给具体进程名，绝不套「系统下载」这类笼统类别。"""
    proc = meta.get("process") or ""
    path = meta.get("processPath") or ""
    pid = -1
    if not proc and not path:
        hit = port_map.get(str(meta.get("sourcePort") or ""))
        if hit:
            pid, proc = hit
            path = paths.get(str(pid)) or paths.get(pid) or ""
    if path and ".app/" in path:
        name, scope, _ = classify(proc, path, pid, ctx)
        if scope == "userapp" and name:
            return name
        m = APP_IN_PATH.search(path)
        if m:
            app = m.group(1)[:-4]
            return APP_CN.get(app, app)
    low = (path + " " + proc).lower()
    for kw, owner in HELPER_OWNER:
        if kw in low:
            return owner
    if proc:
        if proc in APP_CN or proc in NAME_ALIAS:
            return APP_CN.get(proc, NAME_ALIAS.get(proc, proc))
        return _sys_proc_cn(proc, path)
    return "未识别（代理连接）"


def sample_external(cur, day, hour, ctx, prev_ts=0, starts=None):
    """nettop -t external：只记非回环接口的真实字节，按进程做累计差值。"""
    try:
        r = subprocess.run([NETTOP, "-t", "external", "-P", "-L", "1", "-n",
                            "-J", "bytes_in,bytes_out"],
                           capture_output=True, text=True, timeout=30)
    except Exception:
        return
    parsed = []
    for line in (r.stdout or "").splitlines():
        m = PROC_RE.match(line.strip())
        if not m:
            continue
        parsed.append((m.group(1), m.group(2),
                       int(m.group(3) or 0), int(m.group(4) or 0)))
    if not parsed:
        return
    paths = pid_paths([p[1] for p in parsed])
    state = {k: (d, u) for k, d, u in
             cur.execute("SELECT key,down,up FROM net_state")}
    new_state, rows = {}, []
    for proc, pid, d, u in parsed:
        key = "%s.%s" % (proc, pid)
        new_state[key] = (d, u)
        old = state.get(key)
        if old is None:
            # 首次见到：只有确认它是上次采样之后才启动的，累计值才等于本次用量。
            # 早于上次采样就起来的进程，累计值含历史，宁可少算也不猜。
            st = (starts or {}).get(int(pid)) or 0
            if not (st and prev_ts and st >= prev_ts - 1):
                continue
            dd, du = d, u
        else:
            dd, du = max(0, d - old[0]), max(0, u - old[1])
        if dd + du <= 0:
            continue
        path = paths.get(pid) or paths.get(str(pid)) or ""
        name, scope, _ = classify(proc, path, int(pid), ctx)
        if scope == "core":
            continue           # 代理内核那一跳由 proxy_daily 按应用拆开，别重复计
        if scope == "system":
            name = _sys_proc_cn(proc, path)
        rows.append((name, dd, du))
    now_ts = int(time.time())
    cur.executemany("INSERT OR REPLACE INTO net_state(key,down,up,seen) VALUES(?,?,?,?)",
                    [(k, v[0], v[1], now_ts) for k, v in new_state.items()])
    cur.execute("DELETE FROM net_state WHERE seen < ?", (now_ts - NET_STATE_TTL,))
    for name, dd, du in rows:
        add_row(cur, "net_daily", ["day", "hour", "app"],
                [day, hour, name], [dd, du])


def _conn_start_ts(c):
    """mihomo 给的连接建立时间；用来判断这条连接是不是本次采样周期内新建的。"""
    s = c.get("start") or ""
    if not s:
        return 0
    try:
        dt = datetime.fromisoformat(s.replace("Z", "+00:00"))
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=datetime.now().astimezone().tzinfo)
        return dt.timestamp()
    except Exception:
        return 0


# 0.9.23：连接一关闭就从 /connections 里消失，它这一生用的字节也跟着消失。
# 20 秒才看一次，等于把所有「20 秒内建连又断开」的流量整个丢掉——实测 25MB 的
# 下载在列表里留下 0 字节。所以一次采样内连续轮询，边看边记。
PROXY_POLL_INTERVAL = 1.5    # 秒
PROXY_POLL_WINDOW = 13.0     # 秒；留余量给 nettop 和落库，整体不超 20 秒
NET_STATE_TTL = 3 * 86400    # 秒；net_state 保留基线的时间，超过就清掉


def sample_proxy(cur, day, hour, ctx, prev_ts=0):
    """mihomo 每条连接的累计字节做差值，归到发起它的应用；不做任何占比分摊。"""
    t0 = time.time()
    state = {cid: (d, u) for cid, d, u in
             cur.execute("SELECT cid,down,up FROM proxy_state")}
    names = {}                                  # cid → 应用名，本采样内缓存
    acc = defaultdict(lambda: [0, 0])
    port_map, paths = {}, {}
    last_conns, got = None, False
    while True:
        data = _mihomo_get("/connections")
        if data is not None:
            got = True
            conns = data.get("connections") or []
            last_conns = conns
            # 只有 mihomo 没写 metadata.process 的连接才要 lsof 兜底，
            # 而 lsof 一次 0.2-2 秒，整个采样只做一次。
            need = [c for c in conns
                    if not (c.get("metadata") or {}).get("process")
                    and str(c.get("id") or "") not in names]
            if need and not port_map:
                ports = {str((c.get("metadata") or {}).get("inboundPort"))
                         for c in conns
                         if (c.get("metadata") or {}).get("inboundPort")}
                port_map = _lsof_proxy_pids(ports)
                if port_map:
                    paths = pid_paths([str(p) for p, _ in port_map.values()])
            for c in conns:
                cid = str(c.get("id") or "")
                if not cid:
                    continue
                d, u = int(c.get("download") or 0), int(c.get("upload") or 0)
                old = state.get(cid)
                if old is None:
                    # 上次采样之后才建立的连接：当前累计值就是本次用量；
                    # 建立时间缺失或早于上次采样的，只立基线，不计。
                    st = _conn_start_ts(c)
                    state[cid] = (d, u)
                    if not (st and prev_ts and st >= prev_ts - 1):
                        continue
                    dd, du = d, u
                else:
                    dd, du = max(0, d - old[0]), max(0, u - old[1])
                    state[cid] = (d, u)
                if dd + du <= 0:
                    continue
                app = names.get(cid)
                if app is None:
                    app = _proxy_app_name(c.get("metadata") or {},
                                          port_map, ctx, paths)
                    names[cid] = app
                acc[app][0] += dd
                acc[app][1] += du
        if time.time() - t0 >= PROXY_POLL_WINDOW:
            break
        time.sleep(PROXY_POLL_INTERVAL)

    if not got:
        return                     # 没装代理 / API 不可用，保持状态
    # 只留最后一次轮询还活着的连接，关掉的不再占行；拿到空列表才等于确实清空。
    live = {str(c.get("id") or "") for c in (last_conns or []) if c.get("id")}
    cur.execute("DELETE FROM proxy_state")
    cur.executemany("INSERT OR REPLACE INTO proxy_state VALUES(?,?,?)",
                    [(cid, state[cid][0], state[cid][1])
                     for cid in live if cid in state])
    for app, (dd, du) in acc.items():
        add_row(cur, "proxy_daily", ["day", "hour", "app"],
                [day, hour, app], [dd, du])


def discover_proxy_ports(procs):
    """自动找出本机代理端口。

    macOS 的临时端口范围是 49152-65535，连接里出现的这类端口是客户端随机端口，
    不是代理服务端口，必须排除，否则会把本机进程间通信误判成「走代理」。
    """
    cnt = defaultdict(int)
    by_proc = defaultdict(set)
    for p in procs:
        for c in p["conns"]:
            for port in LOOPBACK_RE.findall(c):
                n = int(port)
                if 1024 <= n <= 65535:
                    cnt[n] += 1
                    by_proc[n].add(p["pid"])
    common = {7890, 7891, 7892, 7897, 7898, 1080, 1081, 1087,
              8080, 8888, 8889, 20171, 7078, 1086, 33210}
    ports = set()
    for n, c in cnt.items():
        if n >= 49152 and n not in common:
            continue
        # 已知代理端口，或被多个不同进程反复连接的高频端口
        if n in common or (c >= 3 and len(by_proc[n]) >= 2):
            ports.add(n)
    return ports


_ETIME_RE = re.compile(r"^(?:(\d+)-)?(?:(\d+):)?(\d+):(\d+)$")


def _parse_etime(s):
    """ps 的 etime：D-HH:MM:SS / HH:MM:SS / MM:SS，换算成秒。"""
    m = _ETIME_RE.match((s or "").strip())
    if not m:
        return 0
    days, hh, mm, ss = m.groups()
    return (int(days or 0) * 86400 + int(hh or 0) * 3600 +
            int(mm) * 60 + int(ss))


def pid_starts():
    """pid → 启动时间戳。用来判断「首次见到」的进程是不是上次采样之后才起来的。"""
    out = {}
    now = time.time()
    for line in run([PS, "-axo", "pid=,etime="], timeout=15).splitlines():
        parts = line.split()
        if len(parts) < 2:
            continue
        try:
            out[int(parts[0])] = now - _parse_etime(parts[1])
        except ValueError:
            continue
    return out


def pid_paths(pids):
    """拿进程可执行文件路径，用来还原真正的应用名。ps 不可用时退回 libproc。"""
    paths = {}
    try:
        out = run([PS, "-axo", "pid=,comm="], timeout=15)
        for line in out.splitlines():
            parts = line.strip().split(None, 1)
            if len(parts) == 2:
                paths[parts[0]] = parts[1]
    except Exception:
        pass
    if paths:
        return paths
    try:
        lib = ctypes.CDLL("/usr/lib/libproc.dylib")
        lib.proc_pidpath.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32]
        lib.proc_pidpath.restype = ctypes.c_int
        buf = ctypes.create_string_buffer(4096)
        for pid in pids:
            try:
                n = lib.proc_pidpath(int(pid), buf, 4096)
                if n > 0:
                    paths[pid] = buf.value.decode("utf-8", "replace")
            except Exception:
                continue
    except Exception:
        pass
    return paths


def display_name(proc_name, path):
    """返回 (显示名, 是否系统后台)。"""
    if path:
        m = APP_IN_PATH.search(path)
        if m:
            app = m.group(1)[:-4]
            return FRIENDLY.get(app, app), False
    if proc_name in FRIENDLY:
        v = FRIENDLY[proc_name]
        return v, v.startswith(SYS_PREFIX)
    # nettop 会把进程名截断到 16 字符，做一次前缀匹配
    for k, v in FRIENDLY.items():
        if len(k) >= 8 and (proc_name.startswith(k) or k.startswith(proc_name)):
            return v, v.startswith(SYS_PREFIX)
    if proc_name and proc_name[0].islower() and " " not in proc_name:
        return SYS_PREFIX + proc_name, True
    return proc_name, False


def delta(d, u, pd, pu):
    """累计计数器差值；首次或计数器重置时返回 0，宁可少算也不虚高。"""
    if pd is None or pu is None:
        return 0, 0
    if d < pd or u < pu:
        return 0, 0
    return d - pd, u - pu


def sample():
    init_db()
    now = datetime.now()
    day, hour = now.strftime("%Y-%m-%d"), now.hour
    ifaces = read_ifaces()
    procs = read_nettop()
    ports = discover_proxy_ports(procs)
    paths = pid_paths([p["pid"] for p in procs])
    starts = pid_starts()

    conn = db_connect()
    cur = conn.cursor()
    meta = dict(cur.execute("SELECT k,v FROM meta").fetchall())
    # 0.9.23：每次采样确保代理把「发起进程」写进连接元数据；不改它的配置文件。
    try:
        ensure_process_attr(cur)
        conn.commit()
    except Exception as e:
        log("进程识别开关异常: %s" % e)
    snap = {}
    for k, d, u in cur.execute("SELECT key, down, up FROM snapshot"):
        snap[k] = (d, u)
    new_snap = {}

    # 距上一次采样的间隔。合盖 / 退出 App 之后，这段里产生的流量会在恢复采样的
    # 那一刻一次性结算；必须把它单独标出来，否则会让人误以为「早上八点用了 500MB」。
    prev_ts = None
    if meta.get("last_sample_ts"):
        try:
            prev_ts = float(meta["last_sample_ts"])
        except ValueError:
            pass
    if prev_ts is None and meta.get("last_sample"):
        try:
            prev_ts = datetime.strptime(
                meta["last_sample"], "%Y-%m-%d %H:%M:%S").timestamp()
        except ValueError:
            pass
    gap_sec = max(0.0, now.timestamp() - prev_ts) if prev_ts else 0.0
    is_gap = gap_sec > 300  # 超过 5 分钟视为「后台 / 合盖累计」
    prev_dt = datetime.fromtimestamp(prev_ts) if prev_ts else None

    gap_down = gap_up = 0
    sample_iface_bytes = sample_app_bytes = 0
    # 接口级：物理网卡 = 总流量，utun 等虚拟网卡 = VPN 通道流量
    for key, (d, u) in ifaces.items():
        kind = key.split(":", 1)[0]
        pd, pu = snap.get(key, (None, None))
        dd, du = delta(d, u, pd, pu)
        new_snap[key] = (d, u)
        if dd + du > 0:
            add_row(cur, "iface_daily", ["day", "kind"],
                    [day, kind], [dd, du])
            if kind == "physical":
                sample_iface_bytes += dd + du
                cur.execute("""INSERT OR IGNORE INTO iface_hourly
                    (day,hour,kind,down,up,gap_down,gap_up,estimated)
                    VALUES(?,?,?,0,0,0,0,0)""", (day, hour, kind))
                if is_gap:
                    cur.execute("""UPDATE iface_hourly
                        SET down=down+?, up=up+?, gap_down=gap_down+?, gap_up=gap_up+?
                        WHERE day=? AND hour=? AND kind=?""",
                                (dd, du, dd, du, day, hour, kind))
                    gap_down += dd
                    gap_up += du
                else:
                    cur.execute("""UPDATE iface_hourly SET down=down+?, up=up+?
                        WHERE day=? AND hour=? AND kind=?""",
                                (dd, du, day, hour, kind))

    gap_id = None
    if is_gap and gap_down + gap_up > 0:
        cur.execute("""INSERT INTO gaps
            (day,hour,started,ended,seconds,down,up,cross_day)
            VALUES(?,?,?,?,?,?,?,?)""",
                    (day, hour,
                     prev_dt.strftime("%Y-%m-%d %H:%M:%S") if prev_dt else "未知",
                     now.strftime("%Y-%m-%d %H:%M:%S"), int(gap_sec),
                     gap_down, gap_up,
                     1 if (prev_dt and prev_dt.strftime("%Y-%m-%d") != day) else 0))
        gap_id = cur.lastrowid

    # 进程级：按「我装的软件」归因。系统守护归中文类别，代理内核只留底层。
    ctx = load_app_context()
    gap_acc = defaultdict(lambda: [0, 0])
    for p in procs:
        key = "proc:%s:%s" % (p["name"], p["pid"])
        pd, pu = snap.get(key, (None, None))
        dd, du = delta(p["down"], p["up"], pd, pu)
        new_snap[key] = (p["down"], p["up"])
        if dd + du <= 0:
            continue
        path = paths.get(p["pid"], "")
        name, scope, state = classify(p["name"], path, int(p["pid"]), ctx)
        # 0.9.1：via 只描述「这段字节走的是哪种通道」，是诊断用结构标记，
        # 不再是「走没走代理 / VPN」的结论。旧算法只要进程任一连接碰过代理
        # 端口，就把整个进程全部字节判为 proxy；同一份数据经应用 → loopback
        # → 代理内核 → 网卡被记 3~4 遍，内核一行就能超过物理网卡总量
        # （11-13：内核 2546 MB / 网卡 2130 MB = 120%）。这是方法错误，
        # 不是数字没对齐，所以彻底停止这种判定。
        # 现在：转发内核 core 单独留数、不进任何统计；纯本机回环标 loopback；
        # 其余标 net。历史行里的 proxy/direct 是旧数据，原样保留不动。
        if CORE_RE.search(p["name"]) or (path and CORE_RE.search(path)):
            via = "core"
        else:
            conns = p["conns"] or []
            local_only = bool(conns) and all(LOOPBACK_RE.search(c) for c in conns)
            via = "loopback" if local_only else "net"
        if via == "core":
            scope = "core"
        else:
            sample_app_bytes += dd + du
        add_row(cur, "app_daily", ["day", "hour", "app", "via", "raw"],
                [day, hour, name, via, p["name"]], [dd, du])
        cur.execute("""UPDATE app_daily SET scope=?, state=?
                       WHERE day=? AND hour=? AND app=? AND via=? AND raw=?""",
                    (scope, state, day, hour, name, via, p["name"]))
        # 这段长间隔里该进程的增量，直接挂到刚记下的合盖记录上
        if gap_id is not None:
            e = gap_acc[(name, via)]
            e[0] += dd
            e[1] += du

    if gap_id is not None:
        cur.executemany("""INSERT OR REPLACE INTO gap_procs
            (gap_id,name,via,down,up) VALUES(?,?,?,?,?)""",
                        [(gap_id, n, v, d, u) for (n, v), (d, u) in gap_acc.items()])

    cur.execute("DELETE FROM snapshot")
    cur.executemany("INSERT INTO snapshot(key,down,up,ts) VALUES(?,?,?,?)",
                    [(k, d, u, time.time()) for k, (d, u) in new_snap.items()])
    cur.execute("INSERT OR REPLACE INTO meta(k,v) VALUES('last_sample',?)",
                (now.strftime("%Y-%m-%d %H:%M:%S"),))
    cur.execute("INSERT OR REPLACE INTO meta(k,v) VALUES('last_sample_ts',?)",
                (str(now.timestamp()),))
    # 代理端口只作为诊断留数，不参与任何面向用户的判断
    cur.execute("INSERT OR REPLACE INTO meta(k,v) VALUES('proxy_ports',?)",
                (",".join(str(x) for x in sorted(ports)),))
    cur.execute("INSERT OR REPLACE INTO meta(k,v) VALUES('via_note',?)",
                ("0.9.1 起 via 仅为通道类型 core/loopback/net 的诊断标记；"
                 "旧 proxy/direct 为历史数据；字段不参与任何面向用户的合计",))
    # v2.7.1：按天留一条采样健康度（次数|应用侧字节|网卡字节|异常次数）。
    # 早期 11-07/11-08 出现过每小时恒定的 ~8 倍缺口，当时没有任何线索可查；
    # 留痕后再遇到就能直接判断是采样链路问题还是真实没归到软件。
    hkey = "health_" + day
    try:
        hn, hab, hib, hlow = (int(x) for x in (meta.get(hkey) or "0|0|0|0").split("|"))
    except Exception:
        hn = hab = hib = hlow = 0
    hn += 1
    hab += sample_app_bytes
    hib += sample_iface_bytes
    if sample_iface_bytes > 0 and sample_app_bytes * 2 < sample_iface_bytes:
        hlow += 1
    cur.execute("INSERT OR REPLACE INTO meta(k,v) VALUES(?,?)",
                (hkey, "%d|%d|%d|%d" % (hn, hab, hib, hlow)))
    # 0.9.17：对外流量的两条实测通道。独立 try，代理没装或 API 不通不影响主采集。
    try:
        sample_external(cur, day, hour, ctx, prev_ts or 0, starts)
    except Exception as e:
        log("对外流量采集异常: %s" % e)
    try:
        sample_proxy(cur, day, hour, ctx, prev_ts or 0)
    except Exception as e:
        log("代理连接采集异常: %s" % e)
    conn.commit()
    conn.close()
    write_report()
    return True


# ---------------------------------------------------------------- 组装数据

# v2.7：系统大项在排行榜里按真实名字显示，并带上进程名，
# 让用户一眼能认出「是谁在用」，不再看到笼统的「系统·后台服务」。
SYS_LABEL = {
    "系统·系统下载": "系统下载 nsurlsessiond",
    "系统·系统更新": "系统更新 softwareupdated",
    "系统·iCloud": "iCloud cloudd",
    "系统·Apple 推送": "Apple 推送 apsd",
    "系统·内核": "系统内核 kernel_task",
    "系统·域名解析": "域名解析 mDNSResponder",
    "系统·日志": "系统日志 syslogd",
    "系统·Wi-Fi": "Wi-Fi airportd",
    "系统·隔空投送": "隔空投送 sharingd",
    "系统·接力 Handoff": "接力 Handoff rapportd",
    "系统·账号服务": "账号服务 identityservice",
    "系统·网络诊断": "网络诊断 symptomsd",
    "系统·局域网发现": "局域网发现 netbiosd",
    "系统·证书校验": "证书校验 trustd",
    "系统·网络配置": "网络配置 configd",
    "系统·系统服务": "系统服务 launchd",
    # v2.7.1：这些是真实出现过的 MB 级系统项。当天总量小时会越过合并阈值
    # 单独上榜，必须让人一眼看懂是什么，不能只甩一个进程名。
    "系统·helpd": "帮助与提示 helpd",
    "系统·locationd": "定位服务 locationd",
    "系统·syspolicyd": "安全策略 syspolicyd",
    "系统·mobileassetd": "系统资源下载 mobileassetd",
    "系统·amsengagementd": "Apple 媒体服务 amsengagementd",
    "系统·appstored": "App Store appstored",
    "系统·appstoreagent": "App Store 更新 appstoreagent",
    "系统·itunescloudd": "iTunes 云同步 itunescloudd",
    "系统·akd": "账户认证 akd",
    "系统·accountsd": "账户服务 accountsd",
    "系统·timed": "时间同步 timed",
    "系统·captiveagent": "网络登录 captiveagent",
    "系统·cloudtelemetryd": "诊断上报 cloudtelemetryd",
    "系统·networkservicep": "网络服务代理 networkservicep",
}


def shown_app_name(app):
    """系统项统一「中文名 · 进程名」；兜底项去掉重复的「系统·」前缀。"""
    s = SYS_LABEL.get(app, app)
    return s[len(SYS_PREFIX):] if s.startswith(SYS_PREFIX) else s



# ==================== 0.9.1：常驻软件治理台 ====================
# 用户装这 60+ 软件不是为了看它们各用了多少 MB，是为了解决一个个具体痛点：
# 网络进不去、窗口不好摆、右键不够用、要接公司内网、要远程、要同步……
# 装完之后的痛点才是这个应用该管的：谁开机自启、谁在后台偷跑、谁合盖还在动、
# 谁和谁抢路由、想临时停一批又怕坏了自己下次打不开。
# 所以主屏给的是「状态」，不是账本数字；流量只当后台活动的一个信号。

CATEGORY_ORDER = ["网络接入", "交互增强", "办公协作", "浏览器",
                  "云同步与下载", "安全与清理", "硬件与驱动",
                  "创作工具", "后台服务", "其他工具"]

# App 包目录名 → (痛点分组, 它到底解决什么问题)
RESIDENT_CATALOG = {
    "Clash Verge": ("网络接入", "代理分流，访问受限站点"),
    "iKuuuVPN": ("网络接入", "备用代理线路"),
    "aTrust": ("网络接入", "接入公司内网 / 企业 VPN"),
    "雷神加速器": ("网络接入", "游戏网络加速"),
    "ToDesk": ("网络接入", "远程控制这台 Mac"),
    "小米互联服务": ("网络接入", "手机与电脑互联"),
    "SogouInput": ("交互增强", "中文输入"),
    "iRightMouse": ("交互增强", "增强右键菜单"),
    "Mos": ("交互增强", "平滑第三方鼠标滚轮"),
    "Rectangle": ("交互增强", "快捷键排布窗口"),
    "Compositor": ("交互增强", "窗口布局管理"),
    "AutoRaise": ("交互增强", "鼠标悬停即激活窗口"),
    "Snipaste": ("交互增强", "截图与贴图"),
    "DockDoor": ("交互增强", "Dock 悬停预览窗口"),
    "Topit": ("交互增强", "窗口置顶"),
    "Pane": ("交互增强", "窗口分屏"),
    "Only Switch": ("交互增强", "菜单栏快捷开关"),
    "Stats": ("交互增强", "菜单栏看系统状态"),
    "State": ("交互增强", "菜单栏状态展示"),
    "Bluesnooze": ("交互增强", "合盖时保持蓝牙连接"),
    "LaunchOS": ("交互增强", "启动台替代"),
    "Cardinal": ("交互增强", "效率小工具"),
    "FlowVision": ("交互增强", "窗口 / 画面辅助"),
    "Pixel Port": ("交互增强", "屏幕取色与像素工具"),
    "macEverything": ("交互增强", "全局搜索与快速启动"),
    "pap.er": ("交互增强", "壁纸"),
    "Ntfstool": ("交互增强", "NTFS 磁盘读写"),
    "Keka": ("交互增强", "解压缩"),
    "CrossOver": ("交互增强", "运行 Windows 程序"),
    "Utilities": ("交互增强", "系统小工具集"),
    "卸载插件-易安装": ("交互增强", "卸载残留清理"),
    "wpsoffice": ("办公协作", "文档 / 表格 / 演示"),
    "Microsoft Word": ("办公协作", "Word 文档"),
    "Microsoft Excel": ("办公协作", "Excel 表格"),
    "Microsoft PowerPoint": ("办公协作", "PPT 演示"),
    "Microsoft OneNote": ("办公协作", "笔记"),
    "Lark": ("办公协作", "团队沟通与文档"),
    "WeChat": ("办公协作", "即时通讯"),
    "QQ": ("办公协作", "即时通讯"),
    "TencentMeeting": ("办公协作", "视频会议"),
    "Xmind": ("办公协作", "思维导图"),
    "draw.io": ("办公协作", "流程图"),
    "Axure RP 11": ("办公协作", "产品原型"),
    "Trae": ("办公协作", "代码编辑器"),
    "DeepSeek Harness": ("办公协作", "AI 助手"),
    "WorkBuddy": ("办公协作", "AI 工作台"),
    "E-Mobile": ("办公协作", "企业移动办公"),
    "记事本+": ("办公协作", "轻量笔记"),
    "浮引": ("办公协作", "随手记录"),
    "Google Chrome": ("浏览器", "主力浏览器"),
    "Safari": ("浏览器", "系统浏览器"),
    "BaiduNetdisk_mac": ("云同步与下载", "网盘同步"),
    "Thunder": ("云同步与下载", "大文件下载"),
    "Antivirus One": ("安全与清理", "杀毒防护"),
    "MacCleanBox": ("安全与清理", "垃圾清理"),
    "logioptionsplus": ("硬件与驱动", "罗技键鼠自定义"),
    "Adobe Photoshop 2026": ("创作工具", "图像编辑"),
    "Final Cut Pro Creator Studio": ("创作工具", "视频剪辑"),
    "GarageBand": ("创作工具", "音乐制作"),
    "iMovie": ("创作工具", "简易剪辑"),
    "Exposure X7": ("创作工具", "照片管理"),
    "BorisFX": ("创作工具", "视频特效"),
    "Sweet Home 3D": ("创作工具", "室内设计"),
    "Keynote Creator Studio": ("创作工具", "演示文稿"),
    "Numbers Creator Studio": ("创作工具", "电子表格"),
    "Pages Creator Studio": ("创作工具", "排版文稿"),
    "流光拾账": ("其他工具", "就是这个应用自己"),
    "流量看板": ("其他工具", "就是这个应用自己"),
}

# 开机自启服务 label / 名字关键字 → 归属软件（与上面的显示名对齐）
SERVICE_OWNER = [
    ("clash-verge", "Clash Verge（代理）"),
    ("sangfor", "aTrust（VPN）"),
    ("youqu.todesk", "ToDesk（远程控制）"),
    ("sogou", "搜狗输入法"),
    ("logi", "Logi Options+（罗技）"),
    ("netdisk_service", "百度网盘"),
    ("google", "Chrome 浏览器"),
    ("adobe", "Adobe 组件"),
    ("leigod", "雷神加速器"),
    ("microsoft", "Microsoft Office"),
]


def service_owner(label, name=""):
    low = (str(label) + " " + str(name)).lower()
    for kw, owner in SERVICE_OWNER:
        if kw in low:
            return owner
    return name or label


def resident_status(cur, today, ctx):
    """把「装了什么 / 谁自启 / 谁在跑 / 谁在我没用时活动」组装成状态清单。

    故意不产出任何可与总流量相加的 MB 数字：主屏一旦同时摆两套口径的数字，
    用户必然要问「算不算在总流量里」。状态信号不参与对账，歧义就不存在。
    """
    svcs = _service_catalog()
    managed = _managed_load().get("items", [])
    managed_labels = {x.get("label", "") for x in managed}
    by_owner = defaultdict(list)
    for x in svcs:
        by_owner[service_owner(x["label"], x["name"])].append(x)

    running_paths = [(i.get("path") or "") for i in ctx["pids"].values()]
    front_path = (ctx["pids"].get(ctx["front"]) or {}).get("path", "")

    act = defaultdict(lambda: {"hours": set(), "states": set()})
    for app, hour, state in cur.execute(
            "SELECT app,hour,state FROM app_daily WHERE day=? AND scope='userapp'", (today,)):
        e = act[app]
        e["hours"].add(int(hour))
        if state:
            e["states"].add(state)
    lid = set()
    for (nm,) in cur.execute(
            "SELECT p.name FROM gap_procs p JOIN gaps g ON p.gap_id=g.id WHERE g.day=?", (today,)):
        lid.add(nm)

    items, seen = [], set()
    for a in installed_apps():
        if a["system"]:
            continue
        key = a["bundle"]
        if key in seen:
            continue
        seen.add(key)
        cat, why = RESIDENT_CATALOG.get(key, ("其他工具", "常用工具"))
        app_path = "/Applications/" + key + ".app"
        running = any(p.startswith(app_path) for p in running_paths if p)
        front = bool(front_path and front_path.startswith(app_path))
        ainfo = act.get(a["name"], {"hours": set(), "states": set()})
        state = "在用" if front else ("后台" if running else "未运行")
        if ainfo["hours"]:
            activity = "有后台活动" if "后台" in ainfo["states"] else "今天用过"
        elif running:
            # 代理内核等转发通道的字节只留在 core 行、不算进 userapp，
            # 但软件本身确实在后台常驻；不能因为没抓到流量就说「今天没动」。
            activity = "在用" if front else "后台常驻"
        else:
            activity = "今天没动"
        own = by_owner.get(a["name"], [])
        user_svc = [x for x in own if x["domain"] != "system" and not x["protected"]]
        items.append({
            "name": a["name"], "dir": key, "category": cat, "why": why,
            "path": a.get("path", app_path),
            "running": running, "front": front, "state": state,
            "activity": activity, "lastHour": max(ainfo["hours"]) if ainfo["hours"] else None,
            "hours": sorted(ainfo["hours"]),
            "lidActive": a["name"] in lid,
            "autostart": len(own), "svcNames": [x["label"] for x in own],
            "manageable": bool(user_svc),
            "paused": bool(user_svc) and all(x["label"] in managed_labels for x in user_svc),
        })

    # 输入法装在 /Library/Input Methods，不在 /Applications，installed_apps()
    # 扫不到；单独补回来，否则它会被误归进「后台服务」组。
    if "搜狗输入法" not in {x["name"] for x in items}:
        own = by_owner.get("搜狗输入法", [])
        im_path = "/Library/Input Methods/SogouInput.app"
        im_running = any(p.startswith(im_path) for p in running_paths if p)
        im_act = act.get("搜狗输入法", {"hours": set(), "states": set()})
        items.append({
            "name": "搜狗输入法", "dir": "SogouInput", "category": "交互增强",
            "why": "中文输入",
            "path": im_path,
            "running": im_running, "front": False,
            "state": "后台" if im_running else "未运行",
            "activity": ("今天用过" if im_act["hours"] else
                         "后台常驻" if im_running else "今天没动"),
            "lastHour": max(im_act["hours"]) if im_act["hours"] else None,
            "hours": sorted(im_act["hours"]), "lidActive": "搜狗输入法" in lid,
            "autostart": len(own), "svcNames": [x["label"] for x in own],
            "manageable": False, "paused": False,
        })

    # 只有后台服务、没有 App 包的（更新器、组件），也要让用户看得见
    have = {x["name"] for x in items}
    for owner, own in by_owner.items():
        if owner in have:
            continue
        user_svc = [x for x in own if x["domain"] != "system" and not x["protected"]]
        items.append({
            "name": owner, "dir": "", "category": "后台服务",
            "why": "随系统启动，通常不需要一直开着",
            "path": "",
            "running": None, "front": False, "state": "后台服务",
            "activity": "今天没动", "lastHour": None, "hours": [],
            "lidActive": False,
            "autostart": len(own), "svcNames": [x["label"] for x in own],
            "manageable": bool(user_svc),
            "paused": bool(user_svc) and all(x["label"] in managed_labels for x in user_svc),
        })

    rank = {"在用": 0, "后台": 1, "后台服务": 2, "未运行": 3}
    items.sort(key=lambda x: (CATEGORY_ORDER.index(x["category"]) if x["category"] in CATEGORY_ORDER else 99,
                              rank.get(x["state"], 9), x["name"]))
    groups = []
    for cat in CATEGORY_ORDER:
        g = [x for x in items if x["category"] == cat]
        if g:
            groups.append({"category": cat, "items": g})

    net_running = [x["name"] for x in items
                   if x["category"] == "网络接入" and x["running"]]
    summary = {
        "total": len(items),
        "running": len([x for x in items if x["running"]]),
        "autostart": len([x for x in items if x["autostart"]]),
        "background": len([x for x in items if x["activity"] == "有后台活动"]),
        "lid": len([x for x in items if x["lidActive"]]),
        "paused": len([x for x in items if x["paused"]]),
        "netRunning": net_running,
    }
    return items, groups, summary


# ==================== 0.9.12：开机自启项（持久开关） ====================
# 与「收工 / 按需放行」的区别：
#   按需放行 = 本次会话临时 bootout，打开软件自动放回，从不写永久标记；
#   自启开关 = 用户主动设置的持久状态（launchctl disable / enable），
#              只影响「开机自动启动」，手动打开软件一律不受影响，随时可开回来。
AUTOSTART_MEMO = os.path.join(DATA_DIR, "自启项设置.json")


def _autostart_memo():
    try:
        d = json.load(open(AUTOSTART_MEMO, encoding="utf-8"))
        if isinstance(d, dict) and isinstance(d.get("byMe"), list):
            return d
    except Exception:
        pass
    return {"byMe": [], "at": ""}


def _autostart_save(d):
    os.makedirs(DATA_DIR, exist_ok=True)
    tmp = AUTOSTART_MEMO + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(d, f, ensure_ascii=False, indent=2)
    os.replace(tmp, AUTOSTART_MEMO)


def autostart_groups():
    """列出第三方开机自启项，按所属软件分组；系统级只计数不代管。"""
    gmap, _ = _disabled_maps()
    memo = _autostart_memo()
    mine = set(memo.get("byMe", []))
    by = defaultdict(list)
    seen_labels = set()
    sys_count = 0
    for x in _service_catalog():
        if x["label"] in seen_labels:
            continue      # 同一 label 可能同时存在于用户级与全局目录，只算一项
        seen_labels.add(x["label"])
        if x["domain"] == "system":
            sys_count += 1
            continue
        owner = service_owner(x["label"], x["name"])
        by[owner].append({
            "label": x["label"],
            "enabled": gmap.get(x["label"], "enabled") == "enabled",
            "byMe": x["label"] in mine,
            "protected": bool(x["protected"]),
        })
    groups = []
    for owner, items in by.items():
        items.sort(key=lambda i: (not i["enabled"], i["label"]))
        groups.append({"name": owner, "items": items, "total": len(items),
                       "enabled": sum(1 for i in items if i["enabled"])})
    groups.sort(key=lambda g: (-g["enabled"], g["name"]))
    return {"groups": groups, "systemCount": sys_count,
            "userTotal": sum(g["total"] for g in groups),
            "userEnabled": sum(g["enabled"] for g in groups),
            "mineCount": len([1 for g in groups for i in g["items"] if i["byMe"]])}


def set_autostart(labels, mode):
    """持久关闭 / 开启指定自启项。只动当前用户（gui）域，系统域一律拒绝。"""
    labels = [str(x) for x in (labels or [])][:40]
    if not labels:
        return {"ok": False, "msg": py_t("py.autostart.noLabels")}
    if mode not in ("off", "on"):
        return {"ok": False, "msg": py_t("py.autostart.unknownOp")}
    cat = {x["label"]: x for x in _service_catalog()}
    memo = _autostart_memo()
    mine = set(memo.get("byMe", []))
    done, skipped_sys, skipped_missing, failed = [], [], [], []
    for lb in labels:
        x = cat.get(lb)
        if not x:
            skipped_missing.append(lb)
            continue
        if x["domain"] == "system":
            skipped_sys.append(lb)
            continue
        if mode == "off":
            _sh(["launchctl", "disable", x["domain"] + "/" + lb], 15)
            _sh(["launchctl", "bootout", x["domain"] + "/" + lb], 15)
            if _label_disabled(lb):
                done.append(lb)
                mine.add(lb)
            else:
                failed.append(lb)
        else:
            _sh(["launchctl", "enable", x["domain"] + "/" + lb], 15)
            _bootstrap(lb, x.get("plist", ""))
            if not _label_disabled(lb):
                done.append(lb)
                mine.discard(lb)
            else:
                failed.append(lb)
    memo["byMe"] = sorted(mine)
    memo["at"] = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    _autostart_save(memo)
    verb = py_t("py.autostart.verb.off") if mode == "off" else py_t("py.autostart.verb.on")
    skipped = skipped_sys + skipped_missing
    if not done and skipped_missing and not failed:
        return {"ok": False, "done": [], "failed": [], "skipped": skipped,
                "skippedSys": skipped_sys, "skippedMissing": skipped_missing,
                "msg": py_t("py.autostart.itemGone")}
    if not done and failed:
        return {"ok": False, "done": [], "failed": failed, "skipped": skipped,
                "skippedSys": skipped_sys, "skippedMissing": skipped_missing,
                "msg": py_t("py.autostart.denied", verb)}
    tail = py_t("py.autostart.tail.sys", len(skipped_sys)) if skipped_sys else ""
    if skipped_missing:
        tail += py_t("py.autostart.tail.missing", len(skipped_missing))
    okkey = "py.autostart.ok.off" if mode == "off" else "py.autostart.ok.on"
    return {"ok": True, "done": done, "failed": failed, "skipped": skipped,
            "skippedSys": skipped_sys, "skippedMissing": skipped_missing,
            "msg": py_t(okkey, len(done), tail)}


def _label_disabled(label):
    gmap, smap = _disabled_maps()
    return gmap.get(label) == "disabled" or smap.get(label) == "disabled"


def reset_autostart():
    """把用户在看板里关掉的自启项全部开回来（不动其他项）。"""
    memo = _autostart_memo()
    mine = list(memo.get("byMe", []))
    if not mine:
        return {"ok": True, "msg": py_t("py.autostart.resetNone"), "done": []}
    r = set_autostart(mine, "on")
    if r.get("ok"):
        memo = _autostart_memo()
        memo["byMe"] = []
        _autostart_save(memo)
        r["msg"] = py_t("py.autostart.restored", len(r.get("done", [])))
    return r


def resident_switch(owner, mode):
    """按软件粒度临时收起 / 放回它的用户级自启服务。

    沿用 v2.6.4 的按需放行：只 bootout、不写持久禁用标记、system 域整类不碰，
    用户一打开这个软件，菜单栏 App 的 releaseServices 会自动把服务放回。
    """
    st = _managed_load()
    if mode == "on":
        todo = [x for x in st.get("items", [])
                if service_owner(x.get("label", ""), x.get("name", "")) == owner]
        for x in todo:
            _bootstrap(x["label"], x.get("plist", ""))
        left = [x for x in st.get("items", []) if x not in todo]
        _managed_save(left)
        return {"ok": True, "count": len(todo), "managed": len(left),
                "msg": py_t("py.resident.on", owner, len(todo))}
    svcs = [x for x in _service_catalog()
            if service_owner(x["label"], x["name"]) == owner
            and not x["protected"] and x["domain"] != "system"]
    if not svcs:
        return {"ok": False, "msg": py_t("py.resident.none", owner)}
    busy = {x["label"] for x in _in_use_services(svcs)}
    todo = [x for x in svcs if x["label"] not in busy]
    if not todo:
        return {"ok": False, "msg": py_t("py.resident.busy", owner)}
    for x in todo:
        _sh(["/bin/launchctl", "bootout", x["domain"] + "/" + x["label"]], 10)
    _managed_add(todo)
    return {"ok": True, "count": len(todo), "skipped": len(busy),
            "managed": len(_managed_load().get("items", [])),
            "msg": py_t("py.resident.off", owner, len(todo))}


def _apportion(total, weights):
    """按权重把整数 total 分到各键；最大余数法保证「一分不差」。

    nettop 的进程字节只用来定比例，网卡累计差值才是当天唯一准确的账本。
    两者本来就不相等（走代理会重复计、短命进程会漏计），所以不是拿进程数
    直接当答案，而是把真实总量按当时的占比摊回去。
    """
    if total <= 0:
        return {}
    keys = [k for k, w in weights.items() if w > 0]
    if not keys:
        return {}
    total_w = sum(weights[k] for k in keys)
    exact = {k: total * weights[k] / total_w for k in keys}
    out = {k: int(exact[k]) for k in keys}
    left = total - sum(out.values())
    order = sorted(keys, key=lambda k: (-(exact[k] - out[k]), -weights[k], str(k)))
    for k in order[:left]:
        out[k] += 1
    return out


def assemble():
    """只回答两件事：这台电脑今天一共用了多少，其中每个软件各用了多少。

    网卡累计差值是唯一准确的账本。进程快照只用来定「当时谁占多少比例」，
    把每小时的网卡真实用量按这个比例分摊回软件，所以逐项相加必然等于总量。
    不产出差额、覆盖率、质量分级这类没有物理意义的派生数字。
    """
    init_db()
    conn = db_connect()
    cur = conn.cursor()

    iface = defaultdict(lambda: {"physical": (0, 0), "vpn": (0, 0)})
    for day, kind, d, u in cur.execute("SELECT day,kind,down,up FROM iface_daily"):
        a, b = iface[day][kind]
        iface[day][kind] = (a + d, b + u)

    # 按软件 / 系统类别聚合。scope 为空的是升级前的历史行，按旧口径兼容。
    # 同一个软件在数据库里可能同时存在中文名、内部包名、helper 名三种写法，
    # 统一归并到一个用户看得懂的名字后再聚合，避免列表里出现重复行。
    ctx_full = load_app_context()
    ctx_names = ctx_full.get("dirnames", {})
    readable = dict(ctx_names)
    readable.update(NAME_ALIAS)
    user = defaultdict(lambda: defaultdict(lambda: {
        "down": 0, "up": 0, "states": set(), "hours": defaultdict(int)}))
    syst = defaultdict(lambda: defaultdict(lambda: [0, 0]))
    sys_raw = defaultdict(lambda: defaultdict(lambda: [0, 0]))
    # 0.9.2：每个系统类别的小时分布，界面上画活动热力格用
    sys_hours = defaultdict(lambda: defaultdict(lambda: defaultdict(int)))
    # 系统代跑传输的小时峰值：只留数，绝不用它推断「这是系统更新」。
    # nsurlsessiond 不提供「字节 ↔ 委托方」映射，任何具体归因都是臆测。
    dl_hours = defaultdict(lambda: defaultdict(int))
    # 0.9.14：每小时、每个软件当时的收发字节，只当分摊权重用
    raw_by_hour = defaultdict(lambda: defaultdict(lambda: defaultdict(lambda: [0, 0])))
    states_by_key = defaultdict(lambda: defaultdict(set))
    cat_procs = defaultdict(lambda: defaultdict(lambda: defaultdict(int)))
    for day, hour, app, via, raw, d, u, scope, state in cur.execute(
            "SELECT day,hour,app,via,raw,down,up,scope,state FROM app_daily"):
        t = d + u
        legacy = scope is None
        if legacy:
            # 升级前的行只有旧显示名。按名字还原归属，界面上不再露出
            # CategoriesServi / logioptionsplus_agent 这类内部进程名。
            if via == "core" or "代理内核" in app:
                scope = "core"
            elif app.startswith(SYS_PREFIX) or app.startswith("系统") or \
                 (app == raw and raw.isascii() and " " not in raw and
                  ("_" in raw or raw[0].islower() or raw.endswith("Servi"))):
                scope = "system"
            else:
                scope = "userapp"
                # 旧口径里 helper 进程被单独列成内部名，归回它的主软件
                low = (app + " " + raw).lower()
                for kw, owner in HELPER_OWNER:
                    if kw in low:
                        app = owner
                        break
        if scope == "core":
            continue                       # 转发通道：字节只留数据库，不进界面
        if scope == "system":
            cat = sys_category(raw, app)
            syst[day][cat][0] += d
            syst[day][cat][1] += u
            sys_hours[day][cat][hour] += t
            sys_raw[day][raw][0] += d
            sys_raw[day][raw][1] += u
            cat_procs[day][cat][raw or app] += d + u
            if cat == "系统代跑的后台传输":
                dl_hours[day][hour] += t
            w = raw_by_hour[day][hour][("system", cat)]
            w[0] += d; w[1] += u
            if state:
                states_by_key[day][("system", cat)].add(state)
        else:
            app = APP_CN.get(app, readable.get(app, app))
            e = user[day][app]
            e["down"] += d
            e["up"] += u
            e["hours"][hour] += t
            w = raw_by_hour[day][hour][("userapp", app)]
            w[0] += d; w[1] += u
            if state:
                e["states"].add(state)
                states_by_key[day][("userapp", app)].add(state)

    iface_hours = defaultdict(lambda: defaultdict(lambda: [0, 0, 0, 0]))
    for day, hour, kind, d, u, gd, gu, est in cur.execute(
            "SELECT day,hour,kind,down,up,gap_down,gap_up,estimated FROM iface_hourly"):
        if kind != "physical":
            continue
        e = iface_hours[day][hour]
        e[0] += d; e[1] += u; e[2] += gd; e[3] += gu

    gap_procs = defaultdict(list)
    for gid, name, via, d, u in cur.execute(
            "SELECT gap_id,name,via,down,up FROM gap_procs"):
        gap_procs[gid].append({"name": name, "via": via, "total": d + u})
    gaps_by_day = defaultdict(list)
    for gid, day, hour, started, ended, secs, d, u, cross in cur.execute(
            "SELECT id,day,hour,started,ended,seconds,down,up,cross_day FROM gaps ORDER BY id"):
        gaps_by_day[day].append({
            "h": hour, "started": started, "ended": ended, "seconds": secs,
            "total": d + u, "crossDay": bool(cross),
            "procs": sorted(gap_procs.get(gid, []), key=lambda x: -x["total"])[:8]})

    all_days = sorted(set(list(iface.keys()) + list(user.keys()) +
                          list(syst.keys()) + list(iface_hours.keys())))
    today = datetime.now().strftime("%Y-%m-%d")
    if today not in all_days:
        all_days.append(today)
        all_days.sort()

    days, hours_by_day, sys_by_day, apps_by_day = [], {}, {}, {}
    for day in all_days:
        pd, pu = iface[day]["physical"]
        days.append({"date": day, "down": pd, "up": pu, "total": pd + pu})
        apps_by_day[day] = []
        for name, e in sorted(user[day].items(), key=lambda x: -(x[1]["down"] + x[1]["up"])):
            if e["down"] + e["up"] < 1024:
                continue   # 几字节的内部进程名不必出现在主界面，展开全部里能看到软件
            states = e["states"]
            state = ("今天用过" if not states else
                     "在用" if "在用" in states else "后台")
            apps_by_day[day].append({
                "name": name, "down": e["down"], "up": e["up"],
                "total": e["down"] + e["up"], "state": state,
                "peakHour": max(e["hours"], key=e["hours"].get) if e["hours"] else None,
                # 0.9.2：今天哪些小时有活动，界面上画成 24 格热力条
                "hours": sorted(h for h, v in e["hours"].items() if v > 0),
                # 0.9.9：每小时字节数。点某个应用后，右侧时段图按它画分布；
                # 这是进程自身收发的分时，只比高低，不与总流量相加。
                "hourBytes": {str(h): v for h, v in sorted(e["hours"].items()) if v > 0},
            })
        sys_by_day[day] = [
            {"name": k, "down": v[0], "up": v[1], "total": v[0] + v[1],
             "hours": sorted(h for h, n in sys_hours[day][k].items() if n > 0),
             "hourBytes": {str(h): n for h, n in sorted(sys_hours[day][k].items()) if n > 0}}
            for k, v in sorted(syst[day].items(), key=lambda x: -(x[1][0] + x[1][1]))]
        hrows = [{"h": h, "down": v[0], "up": v[1],
                  "gapDown": min(v[2], v[0]), "gapUp": min(v[3], v[1])}
                 for h, v in sorted(iface_hours[day].items())]
        rd = pd - sum(r["down"] for r in hrows)
        ru = pu - sum(r["up"] for r in hrows)
        if rd > 0 or ru > 0:
            h = hrows[-1]["h"] if hrows else (datetime.now().hour if day == today else 23)
            target = next((r for r in hrows if r["h"] == h), None)
            if target is None:
                target = {"h": h, "down": 0, "up": 0, "gapDown": 0, "gapUp": 0}
                hrows.append(target)
                hrows.sort(key=lambda r: r["h"])
            target["down"] += rd; target["up"] += ru
            target["gapDown"] += rd; target["gapUp"] += ru
        hours_by_day[day] = hrows

    # 0.9.17：不再分摊。软件用量全部来自原始测量值：
    #   net_daily    0.9.17 起，nettop -t external 的非回环进程字节
    #   proxy_daily   0.9.17 起，mihomo 每条代理连接按发起应用累计
    #   app_daily     旧版本留下的 via='net' 实测行（只补新通道没覆盖的小时）
    # 本机回环、转发内核一律不算；旧记录里走代理但没拆到应用的部分，
    # 单独记「未识别」，不按占比塞给任何软件，也不假装逐项相加等于总量。
    new_hours = set()
    for day, hour in cur.execute("SELECT DISTINCT day,hour FROM net_daily"):
        new_hours.add((day, hour))
    for day, hour in cur.execute("SELECT DISTINCT day,hour FROM proxy_daily"):
        new_hours.add((day, hour))

    # 早期采集可能把系统守护进程的内部名直接写进实测表，展示层统一成中文可读名；
    # 数据库里保留原名供诊断，不改动历史记录。
    SYS_NAME_FIX = {
        "mDNSResponder": "域名解析", "apsd": "Apple 推送",
        "nsurlsessiond": "后台传输服务", "helpd": "帮助服务",
        "mobileassetd": "系统资源服务", "softwareupdated": "系统更新服务",
        "appstoreagent": "App Store 后台", "cloudd": "iCloud 同步",
        "CategoriesServi": "系统服务", "syspolicyd": "系统策略服务",
        "webprivacyd": "隐私防护服务", "trustd": "证书校验服务",
        "netbiosd": "局域网发现", "sharingd": "隔空投送",
    }
    def _blank():
        return {"down": 0, "up": 0, "hours": defaultdict(int)}
    # 排行只认两本对外账：直连走 net_daily，走代理的走 proxy_daily。
    # app_daily 的 via='loopback' 是应用连本机代理的环回流量（没出网卡），
    # app_daily 的 via='net' 是改版前把本机回环也混进来的旧通道 —— 它们和
    # net_daily / proxy_daily 的对外字节不是一本账，不能并进排行（否则同一条
    # 流量会按名字错位双计，软件合计会超过网卡总量），只留作诊断。
    measured = defaultdict(lambda: defaultdict(_blank))
    OLD_GENERIC = {"系统后台下载", "系统代跑的后台传输", "系统后台进程"}
    for day, hour, app, d, u in cur.execute(
            "SELECT day,hour,app,down,up FROM net_daily"):
        name = SYS_NAME_FIX.get(app, app)
        if name in OLD_GENERIC:
            # 直连通道的历史行没留进程名，改不了名字就别装作知道是谁，
            # 名字里写明这是旧记录，量照旧计入网卡总账。
            name = "系统·后台下载（旧记录）"
        e = measured[day][name]
        e["down"] += d; e["up"] += u; e["hours"][hour] += d + u
    for day, hour, app, d, u in cur.execute(
            "SELECT day,hour,app,down,up FROM proxy_daily"):
        name = SYS_NAME_FIX.get(app, app)
        e = measured[day][name]
        e["down"] += d; e["up"] += u; e["hours"][hour] += d + u
    for day in all_days:
        apps, syss = [], []
        for name, e in measured[day].items():
            tot = e["down"] + e["up"]
            if tot < 1024:
                continue           # 不足 1 KB 的零碎系统进程不占版面，量并入未识别
            hb = {h: v for h, v in e["hours"].items() if v > 0}
            apps.append({
                "name": name, "down": e["down"], "up": e["up"], "total": tot,
                "state": "后台", "hours": sorted(hb),
                "hourBytes": {str(h): v for h, v in sorted(hb.items())},
                "hourDown": {str(h): v for h, v in sorted(hb.items())},
                "hourUp": {}, "peakHour": max(hb, key=hb.get) if hb else None,
            })
        apps.sort(key=lambda x: -x["total"])
        apps_by_day[day] = apps
        # 网卡总量与逐项实测的差：改动前走代理、没按应用拆开的记录，以及
        # socket 层与接口层的口径差。如实摆出来，绝不摊给某个软件。
        pd, pu = iface[day]["physical"]
        gap = pd + pu - sum(x["total"] for x in apps)
        if gap > 0:
            # 差额不是糊成一团，分成两笔能说清来源的账：
            #   1) 看板没运行/睡眠的那段时间，网卡照样在走，谁也归不了；
            #   2) 剩下的是 socket 层看不到的字节：链路层帧头、TCP 重传、
            #      组播广播、TLS 加密开销。它们不属于任何一个软件。
            missed = sum(int(d) + int(u) for d, u in cur.execute(
                "SELECT down,up FROM gaps WHERE day=?", (day,)).fetchall())
            off = max(0, min(missed, gap))
            if off > 0:
                syss.append({
                    "name": "未采到（看板没运行）", "down": off, "up": 0,
                    "total": off, "hours": [], "hourBytes": {},
                    "hourDown": {}, "hourUp": {}, "peakHour": None, "procs": []})
            rest = gap - off
            if rest > 0:
                syss.append({
                    "name": "系统与链路开销", "down": rest, "up": 0,
                    "total": rest, "hours": [], "hourBytes": {},
                    "hourDown": {}, "hourUp": {}, "peakHour": None, "procs": []})
        # 系统行按量排序，和用户软件一样从大到小
        syss.sort(key=lambda x: -x["total"])
        sys_by_day[day] = syss

    # 常驻软件状态：主屏的主角
    residents, resident_groups, resident_summary = resident_status(cur, today, ctx_full)

    # 异常提示：只围绕「这堆常驻软件本身」，且必须能说清、能操作。
    # 系统后台大下载不再占主屏（它属于按天分析页的账本说明）。
    alerts = []
    nr = resident_summary["netRunning"]
    if len(nr) >= 2:
        alerts.append({
            "kind": "conflict", "title": "有 %d 个网络接入软件同时在跑" % len(nr),
            "detail": "、".join(nr) + " 都可能改路由 / 代理设置，容易互相抢，出现「开着代理却连不上」。",
            "action": "到下面「网络接入」分组，只留一个，其余可临时停用",
        })
    idle_auto = [x["name"] for x in residents
                 if x["autostart"] and not x["running"] and x["activity"] == "今天没动"]
    if len(idle_auto) >= 3:
        alerts.append({
            "kind": "idle", "title": "%d 项开机自启，今天一次没用" % len(idle_auto),
            "detail": "、".join(idle_auto[:6]) + ("…" if len(idle_auto) > 6 else "")
                      + " 每次开机都会自己起来，占用登录时间。",
            "action": "在下面的分组里对不用的软件点「临时停用」，打开它时会自动恢复",
        })
    lid_names = [x["name"] for x in residents if x["lidActive"]]
    if lid_names:
        alerts.append({
            "kind": "lid", "title": "%d 个软件在合盖期间还在活动" % len(lid_names),
            "detail": "、".join(lid_names[:6]) + ("…" if len(lid_names) > 6 else "")
                      + " 在没用电脑的时段产生过连接。",
            "action": "可到「设置 → 省电与合盖」关闭合盖后台联网",
        })

    # 合盖 / 未采样时段落在哪几个小时，热力格里用琥珀色标出来。
    # 只取 30 分钟以上的长间隔：5 分钟的采样空档到处都有，全标成琥珀会盖满全天、
    # 失去「这段时间我明明没在用」的意义。
    gap_hours = {d: sorted({g["h"] for g in gs if g["seconds"] >= 1800})
                 for d, gs in gaps_by_day.items()}

    meta = {}
    try:
        conn2 = db_connect()
        for k, v in conn2.execute("SELECT k, v FROM meta"):
            meta[k] = v
        conn2.close()
    except Exception:
        pass
    conn.close()

    return {
        "generated": datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
        "today": today,
        "days": days,
        "userApps": apps_by_day,
        "system": sys_by_day,
        "systemRaw": {d: [{"name": k, "total": v[0] + v[1]}
                         for k, v in sorted(sys_raw[d].items(),
                                            key=lambda x: -(x[1][0] + x[1][1]))]
                      for d in sys_raw},
        "catalog": [a for a in installed_apps() if not a["system"]],
        "appPaths": app_paths_map(),
        "residents": residents,
        "residentGroups": resident_groups,
        "residentSummary": resident_summary,
        "alerts": alerts,
        "hours": hours_by_day,
        "gaps": dict(gaps_by_day),
        "gapHours": gap_hours,
        "meta": meta,
        "runtime": {k: v for k, v in runtime_status().items()
                    if k in ("version", "appInstalled", "daemon", "launchd", "plistExists")},
    }


def write_report():
    data = assemble()
    raw = json.dumps(data, ensure_ascii=False, separators=(",", ":"))
    raw = raw.replace("</", "<\\/").replace("\u2028", "\\u2028").replace("\u2029", "\\u2029")
    try:
        with open(TEMPLATE, "r", encoding="utf-8") as f:
            tpl = f.read()
    except Exception as e:
        log("读取模板失败: %s" % e)
        return False
    os.makedirs(APP_SUPPORT, exist_ok=True)
    out = tpl.replace("__DATA_JSON__", raw)
    strings, names = _i18n_bundle()
    out = out.replace("__I18N_JSON__", _js_safe_json(strings))
    out = out.replace("__NAME_MAP__", _js_safe_json(names))
    lang = ui_lang()
    out = out.replace("__BOOT_LANG__", lang)
    out = out.replace('<html lang="zh-CN">', '<html lang="%s">' % lang)
    tmp = HTML_OUT + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(out)
    os.replace(tmp, HTML_OUT)
    # 看板页局部更新：同一份 raw 也落一份 JSON，原生每轮采样完成后把它喂给页面（与看板.html 同批数据）
    try:
        tmpj = DATA_JSON_OUT + ".tmp"
        with open(tmpj, "w", encoding="utf-8") as f:
            f.write(raw)
        os.replace(tmpj, DATA_JSON_OUT)
    except Exception as e:
        log("写看板数据失败: %s" % e)
    # 0.9.61：菜单栏和窗口必须读同一份「今天用了多少」。以前 brief 会另跑一次
    # assemble()，两次读库之间只要夹进一次采样，两个显示就会对不上。现在由生成
    # HTML 的同一次 assemble() 顺手写一份概览，brief 只读它，物理上不可能打架。
    try:
        today = data["days"][-1] if data["days"] else None
        ov = {"date": today["date"] if today else "",
              "total": today["total"] if today else 0}
        p = os.path.join(APP_SUPPORT, "今日概览.json")
        t = p + ".tmp"
        with open(t, "w", encoding="utf-8") as f:
            json.dump(ov, f, ensure_ascii=False)
        os.replace(t, p)
    except Exception as e:
        log("写今日概览失败: %s" % e)
    return True


def export_csv():
    """导出与界面同一本账：每个软件每小时的分摊用量，加总就是当天网卡总量。"""
    init_db()
    d = assemble()
    with open(CSV_OUT, "w", encoding="utf-8-sig", newline="") as f:
        f.write(py_t("py.csv.header") + "\n")
        for row in d["days"]:
            day = row["date"]
            for scope, items in ((py_t("py.csv.scope.mine"), d["userApps"].get(day, [])),
                                (py_t("py.csv.scope.system"), d["system"].get(day, []))):
                for a in items:
                    for h in sorted(set(list((a.get("hourDown") or {}).keys()) +
                                       list((a.get("hourUp") or {}).keys())),
                                    key=lambda x: int(x)):
                        dd = (a.get("hourDown") or {}).get(h, 0)
                        uu = (a.get("hourUp") or {}).get(h, 0)
                        if dd + uu <= 0:
                            continue
                        f.write("%s,%02d:00,\"%s\",%s,\"%s\",%d,%d,%d\n" %
                                (day, int(h), a["name"].replace('"', "'"), scope,
                                 py_t("py.csv.share"), dd, uu, dd + uu))
    return CSV_OUT


def status():
    init_db()
    conn = db_connect()
    meta = dict(conn.execute("SELECT k,v FROM meta").fetchall())
    n = conn.execute("SELECT COUNT(*) FROM app_daily").fetchone()[0]
    conn.close()
    print("最后采集:", meta.get("last_sample", "尚无"))
    print("发现的代理端口:", meta.get("proxy_ports", "无"))
    print("明细记录数:", n)
    rt = runtime_status()
    print("客户端:", rt["appPath"] or "（源码目录运行）",
          "已安装" if rt["appInstalled"] else "未安装")
    print("版本:", rt["version"])
    print("后台采集:", "运行中" if rt["daemon"] else "未运行")
    print("开机自启:", "已注册" if rt["launchd"] else "未注册（配置已写好，下次登录生效）")
    print("数据库:", DB)
    print("看板:", HTML_OUT)


def daemon():
    # 单实例锁：launchd 和手动启动若同时存在，只保留一个，避免重复记账
    try:
        import fcntl
        os.makedirs(DATA_DIR, exist_ok=True)
        lockf = open(os.path.join(DATA_DIR, "monitor.lock"), "w")
        fcntl.flock(lockf, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except (ImportError, IOError, OSError) as e:
        log("已有守护实例在运行，本次退出: %s" % e)
        return
    log("守护启动，间隔 %d 秒" % INTERVAL)
    while True:
        try:
            sample()
        except Exception as e:
            log("采集异常: %s" % e)
        time.sleep(INTERVAL)


# ───────────────────────────────────────────────────────────────
# v2.5 · 进程监控与本机动作（供原生客户端 tbBridge 调用）
# 安全约定：只接受白名单动作；停止前二次判定「软件已关」；保护名单不可停；
#           系统级操作一律走系统授权窗口，不静默提权。
# ───────────────────────────────────────────────────────────────
UA = os.path.join(HOME, "Library", "LaunchAgents")
LA = "/Library/LaunchAgents"
LD = "/Library/LaunchDaemons"
UID = str(os.getuid())
SNAP = os.path.join(DATA_DIR, "后台服务快照.json")
# v2.6.4 按需放行：记录「本次会话由看板临时收起」的用户级服务。
# 用户自己打开对应软件时，看板会立刻整组放回，不要密码、不用手动恢复。
MANAGED = os.path.join(DATA_DIR, "按需放行.json")

CANON = [
    ("todesk", "ToDesk 远程桌面"), ("atrust", "aTrust 企业 VPN"),
    ("sangfor", "aTrust 企业 VPN"), ("baidunetdisk", "百度网盘"),
    ("netdisk_service", "百度网盘"), ("lemon", "腾讯柠檬清理"),
    ("clash", "Clash Verge 代理"), ("mihomo", "Clash Verge 代理"),
    ("wpsoffice", "WPS Office"), ("kingsoft", "WPS Office"),
    ("chrome", "Google Chrome"), ("keystone", "Google 更新器"),
    ("googleupdater", "Google 更新器"), ("sogou", "搜狗输入法"),
    ("logi", "Logi Options+"), ("adobe", "Adobe"),
    ("microsoft", "Microsoft"), ("office", "Microsoft"),
    ("leigod", "雷神加速器"), ("hedge.group", "刺猬VPN 残留助手"),
    ("wechat", "微信"), ("xinwechat", "微信"), ("qq", "QQ"),
    ("trafficboard", "流光拾账"), ("liuliangkanban", "流光拾账"),
    ("流光拾账", "流光拾账"), ("流量看板", "流光拾账"),
]

# 这些软件即便出现残留，也不在看板里提供「停止」：停了会断网 / 自杀 / 影响输入外设
PROTECT_NAME = ("流光拾账", "流量看板", "Clash Verge 代理", "Google Chrome", "WPS Office",
                "搜狗输入法", "Logi Options+", "雷神加速器", "WorkBuddy")
# 服务级保护用精确 label，避免误伤正在使用的代理、输入法与外设驱动
SVC_PROTECT_LABELS = {
    "com.liuliangkanban.app",
    "io.github.clash-verge-rev.clash-verge-rev.service",
    "com.logi.optionsplus", "com.logi.optionsplus.logivoice",
    "com.logi.optionsplus.updater", "com.logi.cp-dev-mgr",
    "com.logitech.LogiRightSight.Agent",
    "com.sogou.SogouServices", "com.sogou.SogouTaskManager",
    "com.microsoft.office.licensingV2.helper",
    "com.google.keystone.xpcservice",
}

# 外设驱动这类「主程序会依赖」的服务按前缀整族保护：
# Logi Options+ 升版本时会新增组件，逐个枚举迟早会再漏一个（updater 就是这样被漏掉的）。
SVC_PROTECT_PREFIXES = ("com.logi.", "com.logitech.")


def _svc_protected(label):
    return label in SVC_PROTECT_LABELS or label.startswith(SVC_PROTECT_PREFIXES)


def canon(s):
    t = (s or "").lower()
    for k, v in CANON:
        if k in t:
            return v
    return None


def _sh(args, timeout=20):
    try:
        r = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
        return r.stdout
    except Exception:
        return ""


def _admin(cmd, timeout=180):
    """通过系统授权窗口执行一次 root 命令。"""
    esc = cmd.replace("\\", "\\\\").replace('"', '\\"')
    script = 'do shell script "' + esc + '" with administrator privileges'
    try:
        r = subprocess.run(["osascript", "-e", script],
                           capture_output=True, text=True, timeout=timeout)
        return (r.returncode == 0), (r.stderr or r.stdout).strip()[:200]
    except subprocess.TimeoutExpired:
        return False, "授权窗口超时：没有输入管理员密码"
    except Exception as e:
        return False, str(e)[:200]


def _app_catalog():
    """扫描 /Applications，得到 App 包路径、中文名与主可执行文件路径。"""
    seen, out = set(), []
    for root in ("/Applications", os.path.expanduser("~/Applications")):
        for p in glob.glob(root + "/*.app") + glob.glob(root + "/*/*.app"):
            if p in seen:
                continue
            seen.add(p)
            pl = os.path.join(p, "Contents", "Info.plist")
            if not os.path.isfile(pl):
                continue
            try:
                d = plistlib.load(open(pl, "rb"))
            except Exception:
                continue
            exe = d.get("CFBundleExecutable")
            if not exe:
                continue
            # macOS 自带 App 不属于「非系统必需」的清理范围，别把 Safari 之类列成可停残留
            if str(d.get("CFBundleIdentifier", "")).startswith("com.apple."):
                continue
            name = (canon(p) or canon(str(d.get("CFBundleIdentifier", "")))
                    or d.get("CFBundleDisplayName") or d.get("CFBundleName")
                    or os.path.basename(p)[:-4])
            out.append({"path": p, "name": name,
                        "main": os.path.join(p, "Contents", "MacOS", exe)})
    return out


def _service_catalog():
    """读三个 LaunchAgents/Daemons 目录，得到自启服务及其所属域。"""
    out = []
    for root, domain in ((UA, "gui/" + UID), (LA, "gui/" + UID), (LD, "system")):
        for f in sorted(glob.glob(root + "/*.plist")):
            label = os.path.basename(f)[:-6]
            if label.startswith("com.apple.") or label.startswith("com.liuliangkanban"):
                continue
            try:
                d = plistlib.load(open(f, "rb"))
            except Exception:
                continue
            args = d.get("ProgramArguments") or []
            prog = args[0] if args else (d.get("Program") or "")
            out.append({"label": label, "domain": domain, "plist": f,
                        "prog": prog,
                        "name": canon(label) or canon(prog) or label,
                        "protected": _svc_protected(label)})
    return out


def _in_use_services(svcs):
    """找出「所属软件此刻正在使用」的服务。

    收工的本意是只停「软件已退出、后台还在跑」的残留。以前直接全停，
    结果把正在用的 Logi Options+ 常驻组件也停了，主程序卡在「正在配置」。
    这里用两个只读信号判断：① plist 里声明的关联 App 是否在运行；
    ② 该 App 路径下是否有主程序进程（Helper/Service/Agent 这类后台件不算）。
    """
    running = set(re.findall(r'bundleID="([^"]+)"',
                             _sh(["/usr/bin/lsappinfo", "list"], 15)))
    procs = (_sh(["/usr/bin/pgrep", "-fl", ".app"], 10) or "").splitlines()
    out = []
    for x in svcs:
        try:
            d = plistlib.load(open(x["plist"], "rb"))
        except Exception:
            d = {}
        if any(b in running for b in (d.get("AssociatedBundleIdentifiers") or [])):
            out.append(x)
            continue
        prog = x.get("prog", "") or ""
        mt = re.search(r'(.+\.app)/Contents/', prog)
        if not mt:
            continue
        app = mt.group(1)
        mains = [l for l in procs if app in l and not re.search(
            r'(Helper|Service|Agent|Updater|Uninstaller|Monitor|Watcher|'
            r'crashpad|daemon|Proxy)', l, re.I)]
        if mains:
            out.append(x)
    return out


def _disabled_maps():
    g, s = {}, {}
    for dom, store in (("gui/" + UID, g), ("system", s)):
        txt = _sh(["launchctl", "print-disabled", dom], 15)
        for k, v in re.findall(r'"([^"]+)"\s*=>\s*(enabled|disabled)', txt):
            store[k] = v
    return g, s


def power_state():
    txt = _sh(["pmset", "-g", "custom"], 15)
    sec, d = None, {}
    for line in txt.splitlines():
        if line.startswith("Battery Power:"):
            sec = "b"; d[sec] = {}
        elif line.startswith("AC Power:"):
            sec = "c"; d[sec] = {}
        elif sec and line.startswith(" "):
            p = line.split()
            if len(p) >= 2:
                d[sec][p[0]] = p[1]
    keys = ("powernap", "tcpkeepalive", "womp", "lowpowermode", "networkoversleep")
    vals = {k: {"b": d.get("b", {}).get(k, "-"), "c": d.get("c", {}).get(k, "-")}
            for k in keys}
    if vals["tcpkeepalive"]["c"] == "0" and vals["lowpowermode"]["c"] == "1":
        mode = "彻底"
    elif vals["tcpkeepalive"]["c"] == "0":
        mode = "标准"
    elif vals["powernap"]["c"] == "0":
        mode = "温和"
    else:
        mode = "默认"
    return {"values": vals, "mode": mode}


def service_state():
    g, s = _disabled_maps()
    # 系统级服务不再由看板管理，界面只统计用户级
    cat = [x for x in _service_catalog()
           if not x["protected"] and x["domain"] != "system"]
    st = _managed_load()
    managed = len(st.get("items", []))
    # 同一个 label 可能同时存在于 ~/Library/LaunchAgents 与 /Library/LaunchAgents，
    # 按 label 去重，别把一项数成两项。
    seen = set()
    for x in cat:
        seen.add(x["label"])
    disabled = sum(1 for label in seen
                   if g.get(label, "enabled") == "disabled")
    return {"total": len(seen), "disabled": disabled,
            "enabled": len(seen) - disabled, "managed": managed,
            "lastRelease": st.get("lastRelease")}


def _proc_entries():
    out = []
    for line in _sh(["pgrep", "-fl", "."], 25).splitlines():
        m = re.match(r"^(\d+)\s+(.+)$", line)
        if m:
            out.append((int(m.group(1)), m.group(2)))
    return out


_ASSEMBLE_CACHE = {"at": 0, "data": None}


def cached_assemble(ttl=10):
    """同一个进程里短时间复用一次组装结果，避免软件监控页每 8 秒重复全量扫描。"""
    now = time.time()
    if _ASSEMBLE_CACHE["data"] is not None and now - _ASSEMBLE_CACHE["at"] < ttl:
        return _ASSEMBLE_CACHE["data"]
    _ASSEMBLE_CACHE["data"] = assemble()
    _ASSEMBLE_CACHE["at"] = now
    return _ASSEMBLE_CACHE["data"]


def _today_traffic():
    """软件监控页的「今日流量」必须和主看板同一本账，逐项能相加。"""
    t = {}
    try:
        d = cached_assemble()
        day = d["today"]
        for a in d["userApps"].get(day, []) + d["system"].get(day, []):
            t[a["name"]] = a["total"]
        # 软件监控页用的是 CANON 里的显示名，两边对齐一下
        for disp, aliases in TRAFFIC_ALIAS.items():
            v = t.get(disp)
            if v is None:
                for al in aliases:
                    if al in t:
                        v = t[al]
                        break
            if v is not None:
                t.setdefault(disp, v)
                for al in aliases:
                    t.setdefault(al, v)
    except Exception:
        pass
    return t


TRAFFIC_ALIAS = {
    "Clash Verge 代理": ("Clash Verge · 代理内核", "Clash Verge"),
    "Google Chrome": ("Chrome 浏览器", "Google Chrome"),
    "WPS Office": ("WPS Office", "wpsoffice"),
    "aTrust 企业 VPN": ("aTrust", "系统·后台服务"),
}


def _always_note(g):
    """给「常驻后台服务」写清楚为什么不能停，以及是否属于待清理残留。

    v2.6.6：以前系统级 root 守护和 Finder 扩展被算成「软件已关」，
    于是页面给了「停止」按钮，但点了既没权限、launchd 还会把进程拉回来。
    现在统一放进常驻组，并把原因直接写在名称下面，不再给假按钮。
    """
    if g["protected"]:
        # 保护名单里的输入法 / 外设 / 宿主程序本来就该在这一组，
        # 标题已经说明，不再逐行加小字，免得整页都是重复解释。
        return ("", False)
    if g["sysProc"] and not g["path"]:
        return ("主程序已卸载 · 需管理员权限清理", True)
    if g["extProc"]:
        return ("Finder 扩展 · 随系统常驻", False)
    if g["sysProc"]:
        return ("系统级 root 守护 · 看板不代管", False)
    return ("", False)


def cmd_processes():
    """进程盘点：主可执行命中 = 软件在跑；只命中 helper = 软件已关但有残留。"""
    procs = _proc_entries()
    apps = _app_catalog()
    svcs = _service_catalog()
    traffic = _today_traffic()
    groups = {}

    def grp(name, path=""):
        return groups.setdefault(name, {
            "name": name, "path": path, "mains": [], "pids": [],
            "labels": [], "domains": {}, "protected": name in PROTECT_NAME,
            # v2.6.6：记录这一组里有没有「看板无权代管 / 没有主界面」的进程，
            # 用来避免把 root 守护和 Finder 扩展误列成可停的「软件已关」。
            "sysProc": False, "extProc": False})

    for a in apps:
        g = grp(a["name"], a["path"])
        if not g["path"]:
            g["path"] = a["path"]
    for s in svcs:
        g = grp(s["name"])
        # v2.6.4：系统级（root LaunchDaemon）整类不代管，进程页只列看板能
        # 在用户打开软件时无感放回的用户级服务，避免「显示 6 项、实际只动 2 项」。
        if s["protected"] or s["domain"] == "system":
            continue
        g["labels"].append(s["label"])
        g["domains"][s["label"]] = s["domain"]

    app_sorted = sorted(apps, key=lambda a: -len(a["path"]))
    for pid, cmd in procs:
        hit, ismain, src_domain = None, False, ""
        for a in app_sorted:
            if a["path"] in cmd:
                hit, ismain = a["name"], cmd.startswith(a["main"])
                break
        if hit is None:
            for s in svcs:
                if s["prog"] and len(s["prog"]) > 14 and s["prog"] in cmd:
                    hit, src_domain = s["name"], s["domain"]
                    break
        if hit is None:
            continue
        g = grp(hit)
        # system 域是 root LaunchDaemon，恢复时必须管理员密码，看板整类不代管；
        # .appex 是 Finder / 系统扩展，本来就没有主界面窗口，不算「软件已关」。
        if src_domain == "system":
            g["sysProc"] = True
        if ".appex/" in cmd:
            g["extProc"] = True
        if pid not in g["pids"]:
            g["pids"].append(pid)
        if ismain and pid not in g["mains"]:
            g["mains"].append(pid)

    gmap, smap = _disabled_maps()
    running, residual, always = [], [], []
    for name, g in groups.items():
        if not g["pids"]:
            continue
        en = 0
        for l in g["labels"]:
            m = smap if g["domains"].get(l) == "system" else gmap
            if m.get(l, "enabled") == "enabled":
                en += 1
        t = traffic.get(name, 0)
        if not t:
            for alias in TRAFFIC_ALIAS.get(name, ()):
                if alias in traffic:
                    t = traffic[alias]
                    break
        item = {"name": name, "procCount": len(g["pids"]),
                "pids": g["pids"][:20], "traffic": t,
                "trafficText": human(t) if t else "—",
                "services": g["labels"], "enabledServices": en,
                "protected": g["protected"], "path": g["path"],
                "noUserService": bool(g["sysProc"] and not g["labels"]),
                "note": "", "orphan": False}
        if g["mains"]:
            item["state"] = "running"
            running.append(item)
        elif (g["protected"] or (g["sysProc"] and not g["labels"])
              or g["extProc"]):
            # v2.6.6：输入法 / 外设驱动没有主界面；系统级 root 守护恢复要
            # 管理员密码、看板不代管；Finder 扩展随系统常驻。这三类都归
            # 「常驻后台服务」，不给停止按钮，避免点了却停不掉的假按钮。
            item["state"] = "always"
            item["note"], item["orphan"] = _always_note(g)
            always.append(item)
        else:
            item["state"] = "residual"
            residual.append(item)
    running.sort(key=lambda x: (-x["traffic"], x["name"]))
    residual.sort(key=lambda x: (-x["procCount"], x["name"]))
    always.sort(key=lambda x: x["name"])
    return {"generated": datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
            "running": running, "residual": residual, "always": always,
            "summary": {"running": len(running), "residual": len(residual),
                        "always": len(always),
                        "residualProcs": sum(x["procCount"] for x in residual)},
            "power": power_state(), "services": service_state()}


def _save_service_snapshot():
    """记录改动前的后台服务状态，供「恢复服务」精确还原。

    基线只写一次；之后这台电脑若新装了软件、清单里多出服务，把新项目
    按当时状态补进基线（不覆盖已有记录），避免快照过期导致漏恢复。
    换电脑 / 给别人时，基线会在新电脑上重新生成，不随 DMG 走。
    """
    g, s = _disabled_maps()
    cat = _service_catalog()
    try:
        os.makedirs(DATA_DIR, exist_ok=True)
        if os.path.exists(SNAP):
            with open(SNAP, encoding="utf-8") as f:
                snap = json.load(f)
            changed = False
            for x in cat:
                key = "system" if x["domain"] == "system" else "gui"
                m = s if x["domain"] == "system" else g
                if x["label"] not in snap.get(key, {}):
                    snap.setdefault(key, {})[x["label"]] = m.get(x["label"], "enabled")
                    changed = True
            if changed:
                with open(SNAP, "w", encoding="utf-8") as f:
                    json.dump(snap, f, ensure_ascii=False, indent=2)
            return
        with open(SNAP, "w", encoding="utf-8") as f:
            json.dump({"created": datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
                       "gui": {x["label"]: g.get(x["label"], "enabled")
                               for x in cat if x["domain"] != "system"},
                       "system": {x["label"]: s.get(x["label"], "enabled")
                                  for x in cat if x["domain"] == "system"}},
                      f, ensure_ascii=False, indent=2)
    except Exception:
        pass



# ==================== v2.6.4：按需放行 ====================
# 以前的「收工」用 launchctl disable 永久禁用自启，system 域要 root 才能恢复，
# 用户之后自己打开软件时就缺组件（Logi Options+ 卡在「正在配置」）。
# 现在只 bootout：plist 还在、没有写任何持久禁用标记，
# 用户一打开软件，bootstrap 就能瞬时放回，全程不需要管理员密码。


def _managed_load():
    try:
        with open(MANAGED, encoding="utf-8") as f:
            d = json.load(f)
        if isinstance(d.get("items"), list):
            return d
    except Exception:
        pass
    return {"version": 1, "items": [], "lastRelease": None}


def _managed_save(items, last=None):
    d = _managed_load()
    d["items"] = items
    d["updated"] = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    if last is not None:
        d["lastRelease"] = last
    try:
        os.makedirs(DATA_DIR, exist_ok=True)
        with open(MANAGED, "w", encoding="utf-8") as f:
            json.dump(d, f, ensure_ascii=False, indent=2)
    except Exception:
        pass
    return d


def _managed_item(s):
    """把服务目录项转成代管记录，存下「它属于哪个 App」的三种识别信号。"""
    try:
        d = plistlib.load(open(s["plist"], "rb"))
    except Exception:
        d = {}
    prog = s.get("prog", "") or ""
    mt = re.search(r'(.+\.app)/Contents/', prog)
    app = mt.group(1) if mt else ""
    bundles = list(d.get("AssociatedBundleIdentifiers") or [])
    # 没有 AssociatedBundleIdentifiers 时，用同名 App 的 bundleID 兜底
    if not app:
        for a in _app_catalog():
            if a["name"] == s["name"]:
                app = a["path"]
                break
    if app and not bundles:
        try:
            d2 = plistlib.load(open(os.path.join(app, "Contents", "Info.plist"), "rb"))
            if d2.get("CFBundleIdentifier"):
                bundles = [d2["CFBundleIdentifier"]]
        except Exception:
            pass
    return {"label": s["label"], "name": s["name"], "plist": s["plist"],
            "prog": prog, "app": app, "bundles": bundles,
            "at": datetime.now().strftime("%Y-%m-%d %H:%M:%S")}


def _managed_add(svcs):
    st = _managed_load()
    have = {x["label"] for x in st["items"]}
    for x in svcs:
        if x["label"] not in have:
            st["items"].append(_managed_item(x))
    _managed_save(st["items"])


def _bootstrap(label, plist):
    """把服务放回 launchd。只 bootstrap，不 enable：
    v2.6.4 起看板不再写 launchctl disable，所以这一步不需要管理员权限。"""
    if plist and os.path.isfile(plist):
        _sh(["/bin/launchctl", "bootstrap", "gui/" + UID, plist], 10)


def _running_signals():
    bundles = set(re.findall(r'bundleID="([^"]+)"',
                             _sh(["/usr/bin/lsappinfo", "list"], 15)))
    procs = (_sh(["/usr/bin/pgrep", "-fl", ".app"], 10) or "").splitlines()
    return bundles, procs


def _item_in_use(it, bundles, procs, launched_bundle="", launched_app=""):
    for b in (it.get("bundles") or []):
        if b and (b in bundles or b == launched_bundle):
            return True
    app = it.get("app") or ""
    if app:
        if launched_app and (launched_app == app
                             or launched_app.startswith(app + "/")):
            return True
        mains = [l for l in procs if app in l and not re.search(
            r'(Helper|Service|Agent|Updater|Uninstaller|Monitor|Watcher|'
            r'crashpad|daemon|Proxy)', l, re.I)]
        if mains:
            return True
    if launched_app:
        nm = (canon(launched_app)
              or os.path.basename(launched_app).replace(".app", ""))
        if it.get("name") == nm:
            return True
    return False


def release_services(payload):
    """用户自己打开软件时由菜单栏 App 即时调用，另有 20 秒兜底扫描。

    命中一个软件就整组放回：登录项、更新器、卸载助手往往互相依赖，
    只放回主服务仍可能让主程序缺组件（Logi 的教训）。
    """
    st = _managed_load()
    items = st.get("items", [])
    if not items:
        return {"ok": True, "released": [], "managed": 0,
                "msg": py_t("py.services.noneRelease")}
    bundles, procs = _running_signals()
    lb = str(payload.get("bundleId", "") or "")
    la = str(payload.get("appPath", "") or "")
    hits = [x for x in items if _item_in_use(x, bundles, procs, lb, la)]
    names = {x["name"] for x in hits}
    hit_labels = {x["label"] for x in hits}
    todo = [x for x in items
            if x["label"] in hit_labels or x["name"] in names]
    for x in todo:
        _bootstrap(x["label"], x.get("plist", ""))
    left = [x for x in items if x not in todo]
    last = None
    if todo:
        last = {"at": datetime.now().strftime("%H:%M:%S"),
                "names": sorted(names), "count": len(todo)}
    _managed_save(left, last)
    return {"ok": True, "released": sorted(names), "count": len(todo),
            "managed": len(left), "lastRelease": last,
            "msg": py_t("py.services.autoReleased", "、".join(sorted(names)), len(todo))
                   if todo else py_t("py.services.noneRelease")}


def restore_managed():
    """把看板临时收起的服务全部放回；App 启动与退出时都会调用。

    正常退出时清单已清空，所以下次启动是空操作；只有强退 / 崩溃留下的
    半残状态会被这一步兜住，绝不会出现「看板不在了、服务还是停的」。
    """
    st = _managed_load()
    items = st.get("items", [])
    for x in items:
        _bootstrap(x["label"], x.get("plist", ""))
    _managed_save([])
    return {"ok": True, "restored": len(items), "managed": 0,
            "msg": py_t("py.services.releasedAll", len(items))}

def _service_switch(mode, dry=False):
    # 系统级服务整类不碰：它的 enable 必须 root，做不到用户打开软件时无感恢复
    svcs = [x for x in _service_catalog()
            if not x["protected"] and x["domain"] != "system"]
    if mode == "status":
        return {"ok": True, "services": service_state()}
    if mode == "off":
        g, _ = _disabled_maps()
        # 用户原本就禁用的服务不要碰，不能借「收工」把人家关掉的东西启用回来
        svcs = [x for x in svcs if g.get(x["label"], "enabled") == "enabled"]
        skipped = _in_use_services(svcs)
        if skipped:
            hit_names = {x["name"] for x in skipped}
            skipped = [x for x in svcs if x["name"] in hit_names]
        skip_labels = {x["label"] for x in skipped}
        svcs = [x for x in svcs if x["label"] not in skip_labels]
        note = py_t("py.services.skipNote", len(skipped)) if skipped else ""
        if dry:
            return {"ok": True, "dryRun": True,
                    "msg": py_t("py.services.willStop", len(svcs), note),
                    "skipped": [x["label"] for x in skipped]}
        _save_service_snapshot()
        for x in svcs:
            _sh(["/bin/launchctl", "bootout", x["domain"] + "/" + x["label"]], 10)
        _managed_add(svcs)
        return {"ok": True,
                "msg": py_t("py.services.stopped", len(svcs), note),
                "skipped": [x["label"] for x in skipped],
                "services": service_state()}
    if mode == "restore":
        r = restore_managed()
        # 兼容 v2.6.3 及更早写下的持久 disable：只有仍为 disabled 的才需要提权
        g, sm = _disabled_maps()
        sysc = []
        if os.path.exists(SNAP):
            snap = json.load(open(SNAP, encoding="utf-8"))
            cat = {x["label"]: x for x in _service_catalog()}
            for label, stt in snap.get("gui", {}).items():
                if stt != "enabled" or g.get(label, "enabled") != "disabled":
                    continue
                _sh(["/bin/launchctl", "enable", "gui/" + UID + "/" + label], 10)
                if label in cat:
                    _sh(["/bin/launchctl", "bootstrap", "gui/" + UID,
                         cat[label]["plist"]], 10)
            for label, stt in snap.get("system", {}).items():
                if stt == "enabled" and sm.get(label, "enabled") == "disabled":
                    sysc.append("/bin/launchctl enable system/%s 2>/dev/null" % label)
        if sysc:
            _admin("; ".join(sysc) + "; true")
        return {"ok": True, "msg": r["msg"], "services": service_state()}
    return {"ok": False, "msg": py_t("py.services.unknown")}


def _stop_residual(name, dry=False):
    if name in PROTECT_NAME:
        return {"ok": False, "msg": py_t("py.stop.protected")}
    data = cmd_processes()
    target = next((x for x in data["residual"] if x["name"] == name), None)
    if not target:
        return {"ok": False, "msg": py_t("py.stop.notFound")}
    if target["protected"]:
        return {"ok": False, "msg": py_t("py.stop.protected")}
    # v2.6.6 兜底：万一又有一组只有系统级守护的东西混进「软件已关」，
    # 明确拒绝，而不是去 kill 一个 root 进程（没权限，launchd 还会拉起）。
    if target.get("noUserService"):
        return {"ok": False, "msg": py_t("py.stop.systemOnly")}
    cat = {x["label"]: x for x in _service_catalog()
           if not x["protected"] and x["domain"] != "system"}
    g, _ = _disabled_maps()
    todo = [cat[l] for l in target["services"] if l in cat
            and g.get(l, "enabled") == "enabled"]
    if dry:
        return {"ok": True, "dryRun": True,
                "msg": py_t("py.stop.confirm", len(todo), len(target["pids"])),
                "labels": [x["label"] for x in todo], "pids": target["pids"]}
    _save_service_snapshot()
    for x in todo:
        _sh(["/bin/launchctl", "bootout", x["domain"] + "/" + x["label"]], 10)
    _managed_add(todo)
    for pid in target["pids"]:
        _sh(["/bin/kill", "-TERM", str(pid)], 8)
    return {"ok": True,
            "msg": py_t("py.stop.done", len(todo), len(target["pids"])),
            "processes": cmd_processes()}


def _save_power_baseline():
    """第一次调整省电档位前，把这台电脑的原始 pmset 参数留底。

    只在没有任何备份时写一次：后面从「温和」切到「彻底」时，不能把
    「温和」误当成出厂值。换电脑 / 把安装包给别人时，这份基线会在
    新电脑上自动生成，不随 DMG 走，也不需要任何桌面脚本。
    """
    try:
        os.makedirs(DATA_DIR, exist_ok=True)
        if glob.glob(os.path.join(DATA_DIR, "电源设置-改动前-*.txt")):
            return True
        txt = _sh(["/usr/bin/pmset", "-g", "custom"], 15)
        # 台式 Mac 可能只有 AC Power 一段，两段都没有才算读取失败
        if "Battery Power:" not in txt and "AC Power:" not in txt:
            return False
        path = os.path.join(DATA_DIR, "电源设置-改动前-" +
                            datetime.now().strftime("%Y%m%d-%H%M%S") + ".txt")
        with open(path, "w", encoding="utf-8") as f:
            f.write(txt)
        return True
    except Exception:
        return False


def _power_mode(mode):
    base = ["/usr/bin/pmset -a powernap 0", "/usr/bin/pmset -a womp 0",
            "/usr/bin/pmset -a networkoversleep 0"]
    if mode in ("gentle", "standard", "full"):
        cmds = list(base)
        if mode in ("standard", "full"):
            cmds.append("/usr/bin/pmset -a tcpkeepalive 0")
        if mode == "full":
            cmds.append("/usr/bin/pmset -a lowpowermode 1")
        label = py_t("py.powerLabel." + mode)
        baseline = _save_power_baseline()
        ok, err = _admin("; ".join(cmds) + "; true")
        msg = py_t("py.power.set", label) if ok else err
        if ok and not baseline:
            msg += py_t("py.power.setNoBaseline")
        return {"ok": ok, "msg": msg, "power": power_state()}
    if mode == "restore":
        files = sorted(glob.glob(os.path.join(DATA_DIR, "电源设置-改动前-*.txt")))
        if not files:
            return {"ok": False, "msg": py_t("py.power.noneRestore")}
        # 取最早那份：它才是这台电脑的原始值，之后切档不会再写新备份
        txt = open(files[0], encoding="utf-8").read()
        sec, d = None, {}
        for line in txt.splitlines():
            if line.startswith("Battery Power:"):
                sec = "b"; d[sec] = {}
            elif line.startswith("AC Power:"):
                sec = "c"; d[sec] = {}
            elif sec and line.startswith(" "):
                p = line.split()
                if len(p) >= 2:
                    d[sec][p[0]] = p[1]
        cmds = []
        for flag, s in (("-b", "b"), ("-c", "c")):
            for k in ("powernap", "tcpkeepalive", "womp", "networkoversleep",
                      "lowpowermode", "sleep", "displaysleep", "standby", "hibernatemode"):
                if k in d.get(s, {}):
                    cmds.append("/usr/bin/pmset %s %s %s" % (flag, k, d[s][k]))
        if not cmds:
            return {"ok": False, "msg": py_t("py.power.badBackup")}
        ok, err = _admin("; ".join(cmds) + "; true")
        return {"ok": ok, "msg": py_t("py.power.restored") if ok else err,
                "power": power_state()}
    return {"ok": False, "msg": py_t("py.power.unknown")}



# ==================== 0.9.34：本机装过的应用 + 彻底卸载 ====================
# 用户要的是：软件监控页能列出这台机器装过哪些应用，并且能一次卸干净。
# 三条底线写死在代码里，宁可不删也不乱删：
#   1) 系统自带应用（/System 下的、com.apple.* 的）不进列表——删不掉也不该删；
#   2) 动手前把要删的每一条路径摆给用户看，二次确认之后才执行；
#   3) 每条路径必须落在白名单目录里、且不是目录本身，任一条对不上就整批放弃，
#      不做「尽力而为」的选择性删除，免得留下说不清的半截状态。
APP_ROOTS = ["/Applications", os.path.join(os.path.expanduser("~"), "Applications")]
# 需要管理员权限才能碰的位置：只报出来，不偷偷弹授权框
ROOT_LEVEL = ["/Library/Application Support", "/Library/Caches", "/Library/Preferences",
              "/Library/LaunchAgents", "/Library/LaunchDaemons", "/Library/Logs"]


def _app_meta(path):
    """读 .app 的 Info.plist，拿名字 / 版本 / bundle id。读不出来就用目录名兜底。"""
    info = {}
    try:
        with open(os.path.join(path, "Contents", "Info.plist"), "rb") as f:
            info = plistlib.load(f)
    except Exception:
        info = {}
    base = os.path.basename(path)
    if base.endswith(".app"):
        base = base[:-4]
    name = info.get("CFBundleDisplayName") or info.get("CFBundleName") or base
    return {"name": str(name), "bundle": str(info.get("CFBundleIdentifier") or ""),
            "ver": str(info.get("CFBundleShortVersionString") or ""),
            "exe": str(info.get("CFBundleExecutable") or "")}


def _is_system_app(path, bundle):
    return path.startswith("/System/") or bundle.startswith("com.apple.")


def _dir_sizes(paths):
    """批量算大小：du 分组并行跑，59 个应用从 4.5 秒降到 1.5 秒以内。"""
    if not paths:
        return {}
    chunks = [paths[i:i + 12] for i in range(0, len(paths), 12)]

    def one(chunk):
        got = {}
        try:
            r = run(["du", "-sk"] + chunk)
        except Exception:
            return got
        for line in r.splitlines():
            parts = line.split("\t")
            if len(parts) == 2:
                try:
                    got[parts[1]] = int(parts[0]) * 1024
                except ValueError:
                    pass
        return got

    out = {}
    with ThreadPoolExecutor(max_workers=min(8, len(chunks))) as ex:
        for part in ex.map(one, chunks):
            out.update(part)
    return out


# ---------- 0.9.58 应用简介库 ----------
# 一句话说明「这东西是干什么的」，用户据此判断要不要卸。
# 键是 bundle id；没有收录的应用不编造简介，界面上回落显示 bundle id。
APP_INFO = {
    # 设计与图像
    "com.adobe.Photoshop": ("专业图像处理软件，修图、合成、做海报", "设计"),
    "com.adobe.Illustrator": ("矢量绘图软件，做 logo、图标、印刷稿", "设计"),
    "com.adobe.InDesign": ("排版软件，做画册、杂志、印刷品", "设计"),
    "com.adobe.LightroomClassic": ("照片管理与调色，摄影师整理素材用", "设计"),
    "com.figma.Desktop": ("Figma 桌面版，多人协作的界面设计工具", "设计"),
    "com.bohemiancoding.sketch3": ("Sketch，Mac 上的界面设计工具", "设计"),
    "com.jgraph.drawio.desktop": ("画流程图、架构图、 UML 的开源工具", "设计"),
    "com.axure.AxureRP11": ("产品原型设计工具，做可点击的交互原型", "设计"),
    "net.xmind.vana.app": ("思维导图工具，梳理结构、做大纲", "效率"),
    "com.eteks.sweethome3d.SweetHome3D": ("免费家装设计，画户型、摆家具看 3D 效果", "设计"),
    "software.exposure.exposureX7": ("照片调色与胶片模拟，摄影师修图用", "设计"),
    "com.pixelport.app": ("把图片按比例缩放到指定像素尺寸的小工具", "工具"),
    "com.w.paper": ("4K 壁纸应用，自动换桌面壁纸", "美化"),
    "com.apple.FinalCut": ("苹果专业视频剪辑软件", "影音"),
    "com.blackmagic-design.DaVinciResolve": ("达芬奇，视频剪辑与专业调色", "影音"),
    "com.adobe.PremierePro": ("专业视频剪辑软件", "影音"),
    # 办公与文档
    "com.microsoft.Word": ("微软文字处理，写文档、合同、报告", "办公"),
    "com.microsoft.Excel": ("微软表格，数据处理与财务计算", "办公"),
    "com.microsoft.Powerpoint": ("微软演示文稿，做 PPT", "办公"),
    "com.microsoft.onenote.mac": ("微软笔记，手写与资料归档", "办公"),
    "com.microsoft.Outlook": ("微软邮件与日历客户端", "办公"),
    "com.kingsoft.wpsoffice.mac": ("金山 WPS，兼容 Office 的文档/表格/演示套件", "办公"),
    "com.bytedance.macos.feishu": ("飞书，企业协作：聊天、文档、日历、会议", "协作"),
    "com.electron.lark": ("飞书（Lark），企业协作套件", "协作"),
    "com.tencent.wecom": ("企业微信，公司内部沟通与审批", "协作"),
    "com.alibaba.DingTalkMac": ("钉钉，企业办公与审批", "协作"),
    "com.tinyspeck.slackmacgap": ("Slack，团队频道式沟通", "协作"),
    "com.Gsubo.Notepad": ("轻量文本编辑器，随手记东西", "效率"),
    "md.obsidian": ("Obsidian，本地 Markdown 笔记与知识库", "效率"),
    "abnerworks.Typora": ("Typora，所见即所得的 Markdown 编辑器", "效率"),
    "com.ulyssesapp.mac": ("Ulysses，长篇写作与 Markdown 管理", "效率"),
    "notion.id": ("Notion，文档、数据库、项目管理一体的笔记工具", "效率"),
    # 浏览器
    "com.google.Chrome": ("谷歌浏览器，网页浏览与扩展生态", "浏览器"),
    "org.mozilla.firefox": ("Firefox 浏览器，注重隐私与开源", "浏览器"),
    "com.microsoft.edgemac": ("微软 Edge 浏览器", "浏览器"),
    "com.brave.Browser": ("Brave 浏览器，自带广告拦截", "浏览器"),
    "company.thebrowser.Browser": ("Arc 浏览器，侧边栏式标签管理", "浏览器"),
    "com.apple.Safari": ("苹果自带浏览器", "浏览器"),
    # 开发
    "com.deepseek.dsh": ("DeepSeek Harness，本地 AI 桌面客户端", "开发"),
    "com.trae.app": ("字节的 AI 编程编辑器，带 AI 助手写代码", "开发"),
    "com.microsoft.VSCode": ("VS Code，最常用的代码编辑器", "开发"),
    "com.todesktop.230313mzl4w4u92": ("Cursor，内置 AI 的代码编辑器", "开发"),
    "dev.zed.Zed": ("Zed，高性能协作代码编辑器", "开发"),
    "com.apple.dt.Xcode": ("苹果官方开发工具，写 Mac/iOS 应用", "开发"),
    "com.jetbrains.intellij": ("IntelliJ IDEA，Java 开发 IDE", "开发"),
    "com.jetbrains.pycharm": ("PyCharm，Python 开发 IDE", "开发"),
    "com.jetbrains.WebStorm": ("WebStorm，前端开发 IDE", "开发"),
    "com.sublimetext.4": ("Sublime Text，轻量快速的文本/代码编辑器", "开发"),
    "com.googlecode.iterm2": ("iTerm2，比自带终端更强的命令行终端", "开发"),
    "dev.warp.Warp-Stable": ("Warp，带 AI 的现代终端", "开发"),
    "com.apple.Terminal": ("macOS 自带命令行终端", "开发"),
    "com.docker.docker": ("Docker Desktop，跑容器化开发环境", "开发"),
    "com.postmanlabs.mac": ("Postman，调试和测试 HTTP 接口", "开发"),
    "com.charlesproxy.charles": ("Charles，抓包分析网络请求", "开发"),
    "com.proxyman.NSProxy": ("Proxyman，原生抓包与接口调试工具", "开发"),
    "org.wireshark.Wireshark": ("Wireshark，网络协议抓包分析", "开发"),
    "com.github.GitHubClient": ("GitHub Desktop，图形化 Git 客户端", "开发"),
    "com.torusknot.SourceTreeNotMAS": ("Sourcetree，图形化 Git 客户端", "开发"),
    "com.fork.Fork": ("Fork，图形化 Git 客户端", "开发"),
    "com.panic.Transmit": ("Transmit，FTP/SFTP 文件传输工具", "开发"),
    # 通讯与会议
    "com.tencent.xinWeChat": ("微信，聊天、文件传输、视频通话", "通讯"),
    "com.tencent.qq": ("QQ，聊天与群文件", "通讯"),
    "ru.keepcoder.Telegram": ("Telegram，加密聊天工具", "通讯"),
    "net.whatsapp.WhatsApp": ("WhatsApp，国际聊天工具", "通讯"),
    "com.tencent.meeting": ("腾讯会议，音视频会议", "会议"),
    "us.zoom.xos": ("Zoom，视频会议", "会议"),
    "com.microsoft.teams2": ("Microsoft Teams，企业会议与协作", "会议"),
    "com.tencent.workbuddy.mac": ("腾讯的 AI 办公助理，桌面端智能助手", "效率"),
    "com.bot.neotix.doubao": ("豆包，字节的 AI 对话助手", "AI"),
    "com.openai.chat": ("ChatGPT 桌面客户端", "AI"),
    # 网络与代理
    "io.github.clash-verge-rev.clash-verge-rev": ("Clash Verge，代理客户端图形界面，规则分流", "网络"),
    "com.west2online.ClashX": ("ClashX，代理客户端", "网络"),
    "org.ikuuu.vpn": ("iKuuu VPN 客户端，科学上网工具", "网络"),
    "com.electron.atrust": ("深信服 aTrust，企业 VPN，连公司内网用", "网络"),
    "com.leigod.macacc": ("雷神加速器，游戏网络加速", "网络"),
    "com.youqu.todesk.mac": ("ToDesk 远程控制，远程操作另一台电脑", "远程"),
    "com.anydesk.AnyDesk": ("AnyDesk 远程桌面", "远程"),
    "com.teamviewer.TeamViewer": ("TeamViewer 远程控制", "远程"),
    # 下载与网盘
    "com.baidu.BaiduNetdisk-mac": ("百度网盘，云存储、备份与分享", "网盘"),
    "com.alibaba.teambitionbang": ("阿里云盘客户端", "网盘"),
    "com.microsoft.OneDrive": ("OneDrive，微软云盘同步", "网盘"),
    "com.xunlei.Thunder": ("迅雷下载器", "下载"),
    "com.downie.Downie": ("Downie，视频下载工具", "下载"),
    # 影音
    "com.apple.Music": ("苹果音乐", "影音"),
    "com.spotify.client": ("Spotify，在线音乐", "影音"),
    "com.netease.163music": ("网易云音乐", "影音"),
    "com.tencent.QQMusic": ("QQ 音乐", "影音"),
    "org.videolan.vlc": ("VLC，万能视频播放器", "影音"),
    "com.colliderli.iina": ("IINA，Mac 上最好用的视频播放器", "影音"),
    "com.obsproject.obs-studio": ("OBS Studio，录屏与直播推流", "影音"),
    # 游戏与平台
    "com.valvesoftware.steam": ("Steam 游戏平台", "游戏"),
    "com.epicgames.EpicGamesLauncher": ("Epic 游戏平台", "游戏"),
    "com.codeweavers.CrossOver": ("基于 Wine，在 Mac 上直接运行 Windows 程序，不用装虚拟机", "兼容"),
    # 系统与效率工具
    "com.logi.optionsplus": ("罗技键鼠驱动，设置快捷键、DPI、手势（没有罗技设备就用不上）", "驱动"),
    "com.logi.pluginservice": ("罗技插件服务，Options+ 的组件，随 Options+ 安装", "驱动"),
    "jacklandrin.OnlySwitch": ("菜单栏快捷开关合集，一键切深色模式、隐藏桌面等", "效率"),
    "cn.better365.iRightMouse": ("右键增强，给访达加新建文件、复制路径等菜单", "效率"),
    "com.ethanbills.DockDoor": ("鼠标悬停 Dock 图标时显示窗口缩略图", "效率"),
    "com.cardinal.one": ("启动器与菜单栏增强工具", "效率"),
    "com.aone.keka": ("Keka，压缩解压工具，支持 7z/rar/zip", "工具"),
    "com.better365.menubar": ("State，菜单栏图标收纳管理", "效率"),
    "cn.better365.Pane": ("窗口分屏管理，把窗口拖到边缘自动铺满半屏", "效率"),
    "load.AE------": ("某个 Photoshop 插件的卸载程序，插件卸完就可以删掉", "工具"),
    "com.caldis.Mos": ("让第三方鼠标滚轮顺滑、可反转方向", "效率"),
    "eu.exelban.Stats": ("菜单栏系统监控：CPU、内存、网络、温度", "监控"),
    "app.remixdesign.LaunchOS": ("启动台增强/替代工具", "效率"),
    "com.yeekyo.snipaste": ("Snipaste，截图并贴图对比", "效率"),
    "com.gwork.maceverything": ("全盘极速搜索文件（Everything 风格）", "效率"),
    "com.oliverpeate.Bluesnooze": ("合盖时自动断开蓝牙，防止 AirPods 乱连", "效率"),
    "com.wonderassembly.compositor": ("桌面图标与窗口布局整理工具", "效率"),
    "com.knollsoft.Rectangle": ("窗口拖拽分屏，快捷键吸附", "效率"),
    "com.fukai.MacCleanBox": ("磁盘清理工具，清缓存和垃圾文件", "清理"),
    "com.lihaoyun6.Topit": ("把任意窗口置顶显示", "效率"),
    "nf.onlyoffice.desktopeditors": ("ONLYOFFICE，开源办公套件", "办公"),
    "nl.postware.autoraise": ("鼠标悬停自动聚焦/置顶窗口", "效率"),
    "com.ntfstool.aile": ("让 Mac 能往 NTFS 移动硬盘里写文件", "工具"),
    "com.xiaomi.hyperConnect": ("小米互联服务，小米手机与 Mac 传文件、投屏", "互联"),
    "com.trendmicro.DrSafety": ("趋势科技 Antivirus One，macOS 杀毒软件", "安全"),
    "com.weaver.e-mobile": ("泛微 e-mobile，企业 OA 移动办公客户端", "办公"),
    "me.vkr.fg": ("浮引，剪贴板与悬浮引用小工具", "效率"),
    "netdcy.FlowVision": ("菜单栏实时显示网络上下行速率", "监控"),
    "com.trafficboard.app": ("流光拾账，本机流量统计工具（就是它自己）", "监控"),
    "com.apple.iWork.Pages": ("苹果 Pages，写文档", "办公"),
    "com.apple.iWork.Numbers": ("苹果 Numbers，做表格", "办公"),
    "com.apple.iWork.Keynote": ("苹果 Keynote，做演示文稿", "办公"),
    "com.apple.reminders": ("苹果提醒事项", "效率"),
    "com.app.Paste": ("Paste，剪贴板历史管理", "效率"),
    "com.runningwithcrayons.Alfred": ("Alfred，键盘启动器与工作流", "效率"),
    "com.raycast.macos": ("Raycast，键盘启动器与扩展", "效率"),
    "com.hegenberg.BetterTouchTool": ("BetterTouchTool，自定义手势、快捷键、窗口", "效率"),
    "com.surteesstudios.Bartender": ("Bartender，菜单栏图标管理", "效率"),
    "com.cleanmymac": ("CleanMyMac，系统清理与优化", "清理"),
    "com.macpaw.CleanMyMac": ("CleanMyMac，系统清理与优化", "清理"),
    "com.nektony.App-Cleaner-6-SII": ("AppCleaner，卸载时顺带删残留文件", "清理"),
    "com.apple.dt.instruments": ("苹果性能分析工具", "开发"),
}

# 没收录应用时的类别推断，按顺序匹配（bundle id + 名称一起看）
CAT_RULES = [
    ("浏览器", "chrome|safari|firefox|edge|brave|arc browser|opera|vivaldi"),
    ("开发", "code|xcode|jetbrains|idea|pycharm|webstorm|sublime|cursor|zed|terminal|iterm|docker|git|postman|charles|proxy|wireshark|dev|studio"),
    ("设计", "photoshop|illustrator|figma|sketch|draw|axure|xmind|pixel|adobe|design|blender|autodesk|cinema"),
    ("影音", "vlc|iina|player|music|spotify|obs|handbrake|davinci|premiere|capcut| JianYing|剪映|audio"),
    ("办公", "office|word|excel|powerpoint|wps|notion|obsidian|typora|note|onenote|pdf"),
    ("协作", "feishu|lark|slack|teams|dingtalk|wecom|meeting|zoom|会议"),
    ("通讯", "wechat|qq$|telegram|whatsapp|signal|ding"),
    ("网盘", "netdisk|onedrive|dropbox|drive|盘"),
    ("下载", "thunder|downie|aria2|download|下载|迅雷"),
    ("网络", "vpn|clash|surge|proxy|shadowsocks|wireguard|tailscale|加速"),
    ("远程", "todesk|anydesk|teamviewer|sunlogin|向日葵|远程"),
    ("安全", "antivirus|safety|security|杀毒|安全|firewall"),
    ("清理", "clean|cleaner|清"),
    ("驱动", "plugin|driver|options|logi|驱动"),
    ("游戏", "steam|epic|game|游戏"),
    ("AI", "ai|gpt|llm|chat|豆包|kimi"),
]


def _app_info(bundle, name=""):
    """返回 (一句话简介 or "", 类别 or "")；没收录就返回空，绝不编造。"""
    if bundle and bundle in APP_INFO:
        return APP_INFO[bundle]
    hay = ((bundle or "") + " " + (name or "")).lower()
    for cat, pat in CAT_RULES:
        if re.search(pat, hay):
            return "", cat
    return "", ""


def _last_used(paths):
    """最近一次打开的时间：Spotlight 记的 kMDItemLastUsedDate，比改文件时间准。
    没被索引、或从没打开过的应用就没有这一项，返回里直接缺省，UI 显示「没用过」。"""
    out = {}
    for i in range(0, len(paths), 30):
        chunk = paths[i:i + 30]
        try:
            r = run(["mdls", "-name", "kMDItemLastUsedDate"] + chunk)
        except Exception:
            continue
        lines = [l for l in r.splitlines() if l.strip()]
        for path, line in zip(chunk, lines):
            if "=" not in line:
                continue
            v = line.split("=", 1)[1].strip()
            if not v or v == "(null)":
                continue
            try:
                out[path] = int(datetime.strptime(v, "%Y-%m-%d %H:%M:%S %z").timestamp())
            except ValueError:
                pass
    return out


def installed_apps_full():
    """列出本机装过的应用：/Applications、~/Applications，系统应用直接跳过。"""
    paths = []
    for root in APP_ROOTS:
        if not os.path.isdir(root):
            continue
        for dirpath, dirnames, _files in os.walk(root):
            if dirpath[len(root):].count(os.sep) >= 2:
                dirnames[:] = []
                continue
            apps = [d for d in dirnames if d.endswith(".app")]
            for d in apps:
                paths.append(os.path.join(dirpath, d))
            dirnames[:] = [d for d in dirnames if not d.endswith(".app")]
    sizes = _dir_sizes(paths)
    used = _last_used(paths)
    out = []
    for path in paths:
        meta = _app_meta(path)
        if _is_system_app(path, meta["bundle"]):
            continue
        try:
            born = int(os.stat(path).st_birthtime)
        except Exception:
            born = 0
        info = _app_info(meta["bundle"], meta["name"])
        out.append({"name": meta["name"], "bundle": meta["bundle"], "ver": meta["ver"],
                    "path": path, "size": sizes.get(path, 0),
                    "running": bool(_app_pids(path)),
                    "installedAt": born, "lastUsed": used.get(path, 0),
                    "desc": info[0], "cat": info[1]})
    out.sort(key=lambda a: a["name"].lower())
    return out


def _app_pids(path):
    """按可执行文件路径找这个 app 的进程，只认精确前缀，避免误杀同名进程。"""
    try:
        r = run(["pgrep", "-f", path + "/Contents/MacOS/"])
    except Exception:
        return []
    return [int(x) for x in r.split() if x.isdigit()]


def _residue_list(path, bundle, name):
    """按 bundle id / 应用名 推残留。每一条都要真实存在才算数，绝不凭猜删除。"""
    home = os.path.expanduser("~")
    lib = os.path.join(home, "Library")
    cands = []
    seen = set()

    def add(p, kind):
        if p in seen:
            return
        seen.add(p)
        cands.append((p, kind))

    if bundle:
        add(os.path.join(lib, "Application Support", bundle), "配置与数据")
        add(os.path.join(lib, "Caches", bundle), "缓存")
        add(os.path.join(lib, "Preferences", bundle + ".plist"), "偏好设置")
        add(os.path.join(lib, "Saved Application State", bundle + ".savedState"), "窗口状态")
        add(os.path.join(lib, "Containers", bundle), "应用沙盒容器")
        add(os.path.join(lib, "Application Scripts", bundle), "应用脚本")
        add(os.path.join(lib, "HTTPStorages", bundle), "网络缓存")
        add(os.path.join(lib, "HTTPStorages", bundle + ".binarycookies"), "网络 Cookie")
        add(os.path.join(lib, "WebKit", bundle), "网页数据")
        add(os.path.join(lib, "Cookies", bundle + ".binarycookies"), "Cookie")
        add(os.path.join(lib, "Logs", bundle), "日志")
        add(os.path.join(lib, "LaunchAgents", bundle + ".plist"), "登录项")
        add(os.path.join(lib, "LaunchAgents", bundle + ".agent.plist"), "登录项")
    if name:
        add(os.path.join(lib, "Application Support", name), "配置与数据")
        add(os.path.join(lib, "Caches", name), "缓存")
        add(os.path.join(lib, "Preferences", name + ".plist"), "偏好设置")
        add(os.path.join(lib, "Logs", name), "日志")
        add(os.path.join(lib, "LaunchAgents", name + ".plist"), "登录项")
        add(os.path.join(lib, "Containers", name), "应用沙盒容器")

    gc = os.path.join(lib, "Group Containers")
    if bundle and os.path.isdir(gc):
        try:
            for d in os.listdir(gc):
                if d == bundle or d.endswith("." + bundle):
                    add(os.path.join(gc, d), "共享容器")
        except OSError:
            pass

    byhost = os.path.join(lib, "Preferences", "ByHost")
    if bundle and os.path.isdir(byhost):
        try:
            for d in os.listdir(byhost):
                if d.startswith(bundle + ".") or d.startswith(bundle + "-"):
                    add(os.path.join(byhost, d), "偏好设置（本机）")
        except OSError:
            pass

    return cands


def _safe_target(p):
    """只放行用户库与应用程序目录下的真实路径；目录本身、家目录、根目录一律拒绝。"""
    home = os.path.realpath(os.path.expanduser("~"))
    rp = os.path.realpath(p)
    allowed = [os.path.join(home, "Library"), os.path.join(home, "Applications"), "/Applications"]
    if rp in (home, "/", "/Applications", os.path.join(home, "Library")):
        return False
    for a in allowed:
        if rp == a or rp.startswith(a + os.sep):
            return True
    return False


def uninstall_preview(bundle, path):
    """列出这次会被删掉的全部东西，供二次确认用；这一步不删任何文件。"""
    if not path or not os.path.isdir(path) or not path.endswith(".app"):
        return {"ok": False, "msg": py_t("py.uninstall.notFound")}
    real = os.path.realpath(path)
    if not any(real.startswith(os.path.realpath(r) + os.sep) for r in APP_ROOTS):
        return {"ok": False, "msg": py_t("py.uninstall.notRemovable")}
    meta = _app_meta(real)
    bid = bundle or meta["bundle"]
    if _is_system_app(real, bid):
        return {"ok": False, "msg": py_t("py.uninstall.system")}
    name = meta["name"]
    items = [{"path": real, "kind": py_t("py.kind.app"), "bytes": _dir_sizes([real]).get(real, 0)}]
    for p, kind in _residue_list(real, bid, name):
        if not os.path.exists(p):
            continue
        items.append({"path": p, "kind": kind, "bytes": _path_size(p)})
    root_only = []
    for base in ROOT_LEVEL:
        for cand in (os.path.join(base, bid or ""), os.path.join(base, name)):
            if cand and os.path.exists(cand):
                root_only.append(cand)
    return {"ok": True, "name": name, "bundle": bid, "ver": meta["ver"],
            "running": bool(_app_pids(real)),
            "items": items, "needRoot": root_only,
            "total": sum(i["bytes"] for i in items)}


def _path_size(p):
    if os.path.isfile(p) or os.path.islink(p):
        try:
            return os.path.getsize(p)
        except OSError:
            return 0
    return _dir_sizes([p]).get(p, 0)


def _quit_app(real, bundle):
    """先礼后兵：请它正常退出，等 3 秒还不走再 TERM，再不走才 KILL。"""
    try:
        if bundle:
            run(["osascript", "-e", 'tell application id "%s" to quit' % bundle])
    except Exception:
        pass
    for _ in range(6):
        if not _app_pids(real):
            return True
        time.sleep(0.5)
    for p in _app_pids(real):
        try:
            os.kill(p, 15)
        except OSError:
            pass
    time.sleep(1.0)
    for p in _app_pids(real):
        try:
            os.kill(p, 9)
        except OSError:
            pass
    time.sleep(0.5)
    return not _app_pids(real)


def uninstall_run(bundle, path):
    """真正执行卸载。校验不过就整批放弃，删掉一部分反而更难收拾。"""
    pv = uninstall_preview(bundle, path)
    if not pv.get("ok"):
        return pv
    real = os.path.realpath(path)
    bad = [i["path"] for i in pv["items"] if not _safe_target(i["path"])]
    if bad:
        return {"ok": False, "msg": py_t("py.uninstall.outside") + "\n".join(bad[:5])}
    if not _quit_app(real, pv["bundle"]):
        return {"ok": False, "msg": py_t("py.uninstall.running", pv["name"])}
    removed, failed, freed = [], [], 0
    for item in pv["items"]:
        p = item["path"]
        try:
            if os.path.isdir(p) and not os.path.islink(p):
                shutil.rmtree(p)
            else:
                os.remove(p)
            removed.append(p)
            freed += item["bytes"]
        except Exception as e:
            failed.append("%s（%s）" % (p, e))
    left = [i["path"] for i in pv["items"] if os.path.exists(i["path"])]
    msg = py_t("py.uninstall.done", pv["name"], len(removed), _size_cn(freed))
    if failed or left:
        msg += py_t("py.uninstall.failed", len(failed or left))
    if pv["needRoot"]:
        msg += py_t("py.uninstall.needRoot", len(pv["needRoot"]))
    return {"ok": True, "msg": msg, "removed": removed, "failed": failed,
            "needRoot": pv["needRoot"], "freed": freed}


def _size_cn(n):
    for unit, div in (("GB", 1 << 30), ("MB", 1 << 20), ("KB", 1 << 10)):
        if n >= div:
            return "%.1f %s" % (n / float(div), unit)
    return "%d B" % n


ACTION_WHITELIST = {"getProcesses", "stopResidual", "serviceSwitch",
                    "powerMode", "getStatus", "residentSwitch",
                    "releaseServices", "restoreManaged",
                    "getAutostart", "setAutostart", "resetAutostart",
                    "getApps", "uninstallApp"}


def cmd_action(name, payload):
    """原生客户端唯一入口：动作白名单，绝不执行任意命令字符串。"""
    if name not in ACTION_WHITELIST:
        return {"ok": False, "msg": py_t("py.action.notAllowed")}
    dry = bool(payload.get("dryRun"))
    try:
        if name == "getProcesses":
            return {"ok": True, "processes": cmd_processes()}
        if name == "getAutostart":
            return {"ok": True, "autostart": autostart_groups()}
        if name == "setAutostart":
            if dry:
                return {"ok": True, "dryRun": True,
                        "msg": py_t("py.action.willSetAuto",
                                    py_t("py.autostart.verb.off") if payload.get("mode") == "off"
                                    else py_t("py.autostart.verb.on"),
                                    len(payload.get("labels") or []))}
            return set_autostart(payload.get("labels") or [], str(payload.get("mode", "")))
        if name == "resetAutostart":
            if dry:
                return {"ok": True, "dryRun": True, "msg": py_t("py.action.willRestoreAuto")}
            return reset_autostart()
        if name == "getApps":
            return {"ok": True, "apps": installed_apps_full()}
        if name == "uninstallApp":
            if dry:
                return uninstall_preview(str(payload.get("bundle", "")),
                                         str(payload.get("path", "")))
            return uninstall_run(str(payload.get("bundle", "")),
                                 str(payload.get("path", "")))
        if name == "getStatus":
            st = runtime_status()
            return {"ok": True, "power": power_state(), "services": service_state(),
                    "version": VERSION, "launchd": st["launchd"],
                    "plistExists": st["plistExists"]}
        if name == "releaseServices":
            return release_services(payload)
        if name == "restoreManaged":
            return restore_managed()
        if name == "stopResidual":
            return _stop_residual(str(payload.get("name", "")), dry)
        if name == "serviceSwitch":
            return _service_switch(str(payload.get("mode", "status")), dry)
        if name == "residentSwitch":
            if dry:
                return {"ok": True, "dryRun": True,
                        "msg": py_t("py.action.willResident", payload.get("name", ""),
                                    py_t("py.action.resident.stop") if payload.get("mode") != "on"
                                    else py_t("py.action.resident.on"))}
            return resident_switch(str(payload.get("name", "")),
                                   str(payload.get("mode", "off")))
        if name == "powerMode":
            if dry:
                return {"ok": True, "dryRun": True, "msg": py_t("py.action.willPower", str(payload.get("mode")))}
            return _power_mode(str(payload.get("mode", "")))
    except Exception as e:
        return {"ok": False, "msg": py_t("py.action.failed", str(e)[:200])}
    return {"ok": False, "msg": py_t("py.action.notImplemented")}



# ==================== v2.6：局域网文件互传 ====================
# 只用 Python 标准库。安卓不需要装任何 App：系统相机扫码、系统浏览器上传下载。
# 上传走原始二进制流（XHR 直接 send(File)），不用 multipart，
# 这样大文件不会进内存、中文文件名也不会被 multipart 编码搞乱。
import http.server
import urllib.parse
import shutil
import signal
import threading
import tempfile

SHARE_STATE = os.path.join(DATA_DIR, "文件互传状态.json")
# v2.6.7：「移除 / 清空」只改这份清单，绝不移动、重命名、删除共享文件夹里的文件。
SHARE_HIDDEN = os.path.join(DATA_DIR, "不显示清单.json")
SHARE_BASE_PORT = 8765
SHARE_PORT_TRIES = 12
SHARE_MAX_UPLOAD = 2 * 1024 * 1024 * 1024
_TOKEN = ""
_SHARE_DIR = ""
_FAILS = {}
# 上传“分配最终名 + 原子改名”的进程级写锁：同名并发上传串行落名，避免互相覆盖/重名。
_SHARE_WRITE_LOCK = threading.Lock()

PHONE_HTML = r"""<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>文件互传 · 流光拾账</title>
<style>
*{box-sizing:border-box}
body{margin:0;padding:16px 14px 32px;background:#f5f7fb;color:#20293a;
 font:15px/1.6 -apple-system,BlinkMacSystemFont,"Noto Sans CJK SC",sans-serif}
h1{font-size:18px;font-weight:600;margin:2px 0 2px}
.sub{font-size:12px;color:#7a869c;margin-bottom:16px}
.card{background:#fff;border:1px solid #e3e8f2;border-radius:14px;padding:16px;margin-bottom:14px}
h2{font-size:15px;font-weight:600;margin:0 0 4px}
.hint{font-size:12px;color:#7a869c;margin:0 0 14px}
.big{display:block;width:100%;padding:15px;border:0;border-radius:11px;
 background:#2563d9;color:#fff;font-size:16px;font-weight:600;text-align:center}
.big:active{background:#1d50b0}
.ghost{display:block;width:100%;margin-top:10px;padding:11px;border:1px solid #d7deeb;
 border-radius:10px;background:#fff;color:#3a4760;font-size:14px;text-align:center}
input[type=file]{display:none}
input.pin{display:block;width:100%;padding:13px 12px;border:1px solid #cfd8e8;border-radius:11px;font-size:17px;letter-spacing:1px;text-align:center;outline:none}
input.pin:focus{border-color:#2563d9;box-shadow:0 0 0 3px rgba(37,99,217,.14)}
.prog{margin-top:12px;font-size:13px}
.pi{display:flex;justify-content:space-between;gap:10px;padding:7px 0;border-bottom:1px solid #eef1f7}
.pi:last-child{border-bottom:0}
.pn{overflow:hidden;text-overflow:ellipsis;white-space:nowrap;max-width:70%}
.pv{color:#2563d9;font-variant-numeric:tabular-nums}
.pv.ok{color:#1a8a56}.pv.bad{color:#c0392b}
.row{display:flex;align-items:center;gap:10px;padding:11px 0;border-bottom:1px solid #eef1f7}
.row:last-child{border-bottom:0}
.rn{flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.rs{font-size:12px;color:#8b97ab;white-space:nowrap}
.dl{padding:7px 12px;border-radius:9px;background:#e8f0ff;color:#1d50b0;
 text-decoration:none;font-size:13px;white-space:nowrap}
.rm{padding:7px 9px;border:0;border-radius:9px;background:#fff0f0;
 color:#b23b3b;font-size:12px;white-space:nowrap;cursor:pointer}
.rm:disabled{opacity:.5}
.rm.arm{background:#fff0d9;color:#8a5a00}
.ft{margin-top:10px;font-size:12.5px;min-height:18px;text-align:center}
.empty{color:#8b97ab;font-size:13px;text-align:center;padding:14px 0}
.empty.bad{color:#c0392b}
.foot{font-size:12px;color:#8b97ab;text-align:center;margin-top:18px;line-height:1.8}
</style></head><body>
<h1>文件互传</h1>
<div class="sub">流光拾账 · 同一 WiFi · 无需安装 App</div>

<div class="card" id="pinGate" style="display:none">
  <h2>电脑之间互传</h2>
  <p class="hint" id="pinHint">在另一台电脑的浏览器打开这个地址，输入这台电脑显示的口令即可上传 / 下载文件</p>
  <input class="pin" id="pinInput" type="text" autocomplete="off" autocapitalize="off" spellcheck="false" placeholder="输入口令">
  <button class="big" id="pinGo" type="button" style="margin-top:10px">连接</button>
</div>

<div class="card">
  <h2>上传文件</h2>
  <p class="hint">可一次选多个文件，原文件不会改动<br>会打开系统文件选择器（电脑上选文件后直接上传）</p>
  <label class="big" for="picker">选择文件</label>
  <input type="file" id="picker" multiple>
  <div class="prog" id="prog"></div>
</div>

<div class="card">
  <h2>下载文件</h2>
  <p class="hint">点「下载」即可保存到本机</p>
  <div id="list"><div class="empty">读取中…</div></div>
  <button class="ghost" id="reload">刷新列表</button>
</div>

<div class="ft" id="ft"></div>
<div class="foot">数据只在这一个局域网里传，不经过云端<br>「移除」连点两次确认，只从共享列表去掉，文件仍留在电脑共享文件夹、不会删除<br>移除后可在电脑看板恢复显示；传完可以在电脑上看板上点「关闭」</div>

<script>
var K = new URLSearchParams(location.search).get('k') || '';
var picker = document.getElementById('picker');
var prog = document.getElementById('prog');
var listBox = document.getElementById('list');
var ft = document.getElementById('ft');
var reloadBtn = document.getElementById('reload');

function fmt(n){
  if(n < 1024) return n + ' B';
  if(n < 1048576) return (n/1024).toFixed(1) + ' KB';
  if(n < 1073741824) return (n/1048576).toFixed(1) + ' MB';
  return (n/1073741824).toFixed(2) + ' GB';
}
function esc(s){ return String(s).replace(/[&<>"']/g, function(c){
  return {'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]; }); }
function say(t, bad){
  ft.textContent = t; ft.style.color = bad ? '#c0392b' : '#1a8a56';
  setTimeout(function(){ if(ft.textContent === t) ft.textContent = ''; }, 4200);
}

/* ---------- 上传：进度节流 + 串行队列 ---------- */
var uploading = 0;
function row(name, text, cls){
  var d = document.createElement('div');
  d.className = 'pi';
  d.innerHTML = '<span class="pn">' + esc(name) + '</span><span class="pv ' +
    (cls||'') + '">' + esc(text) + '</span>';
  prog.insertBefore(d, prog.firstChild);
  // 进度行只留最近 8 条：一次选几十张照片也不会把 DOM 越堆越大
  while(prog.children.length > 8) prog.removeChild(prog.lastChild);
  return d.lastChild;
}
function uploadOne(file){
  return new Promise(function(resolve, reject){
    var r = row(file.name, '准备中…');
    var lastPct = -1, pendingPct = 0, timer = 0, lastAt = 0;
    function flush(){
      timer = 0; lastAt = Date.now(); lastPct = pendingPct;
      r.textContent = pendingPct + '%';
    }
    var x = new XMLHttpRequest();
    x.open('POST', '/upload?k=' + encodeURIComponent(K) + '&name=' + encodeURIComponent(file.name));
    x.setRequestHeader('Content-Type', 'application/octet-stream');
    // 局域网里 progress 每几十毫秒就来一次，逐个写 DOM 会让手机主线程抖；
    // 按 120ms 节流，百分比没变就完全不写。
    x.upload.onprogress = function(e){
      if(!e.lengthComputable) return;
      var pct = Math.round(e.loaded / e.total * 100);
      if(pct === lastPct) return;
      pendingPct = pct;
      var wait = 120 - (Date.now() - lastAt);
      if(wait > 0){ if(!timer) timer = setTimeout(flush, wait); return; }
      flush();
    };
    x.onload = function(){
      if(timer){ clearTimeout(timer); timer = 0; }
      try {
        var j = JSON.parse(x.responseText);
        if(j.ok){ r.textContent = '完成 ' + fmt(j.size); r.className = 'pv ok'; resolve(); }
        else { r.textContent = j.msg || '失败'; r.className = 'pv bad'; reject(); }
      } catch(e){ r.textContent = '响应异常'; r.className = 'pv bad'; reject(); }
    };
    x.onerror = function(){
      if(timer){ clearTimeout(timer); timer = 0; }
      r.textContent = '网络中断'; r.className = 'pv bad'; reject();
    };
    x.send(file);
  });
}
picker.onchange = function(){
  var files = Array.prototype.slice.call(picker.files || []);
  picker.value = '';   // 立刻清空：连续选同一批文件也能再次触发
  if(!files.length) return;
  uploading++;
  var chain = Promise.resolve();
  files.forEach(function(f){ chain = chain.then(function(){ return uploadOne(f); }).catch(function(){}); });
  chain.then(function(){
    uploading = Math.max(0, uploading - 1);
    if(!uploading) refresh(true);
  });
};

/* ---------- 列表：显式状态机 + 签名比对 ----------
   v2.6.8：以前靠「有没有 .empty」判断空态，可初始的「读取中…」也是 .empty，
   于是空列表永远停在读取中；签名短路又让后续刷新连 applyList 都不再调用。
   现在用 listState 明确区分 loading / ok / empty / error，不再猜 DOM。 */
var listSig = '', pending = false, wantAgain = false, wantForce = false;
var listState = 'loading', loadTimer = 0;
function showHint(text, state){
  var cur = listBox.querySelector('.empty');
  if(cur && cur.textContent === text && listState === state) return;
  listState = state;
  listBox.innerHTML = '<div class="empty' + (state === 'error' ? ' bad' : '') +
    '">' + esc(text) + '</div>';
  reloadBtn.textContent = state === 'error' ? '重试' : '刷新列表';
}
function applyList(files){
  if(!files.length){
    showHint('暂无文件，上传或让电脑端添加后会出现在这里', 'empty');
    return;
  }
  if(listState !== 'ok') listBox.innerHTML = '';   // 从提示态切回列表
  var old = {};
  Array.prototype.forEach.call(listBox.querySelectorAll('.row'), function(el){
    old[el.getAttribute('data-n')] = el;
  });
  var frag = document.createDocumentFragment(), keep = {};
  files.forEach(function(f){
    var el = old[f.name];
    if(el){
      var sz = el.querySelector('.rs'), t = fmt(f.size);
      if(sz.textContent !== t) sz.textContent = t;
    } else {
      el = document.createElement('div');
      el.className = 'row';
      el.setAttribute('data-n', f.name);
      el.innerHTML = '<span class="rn"></span><span class="rs"></span>' +
        '<button class="rm" type="button" data-n="' + esc(f.name) + '">移除</button>' +
        '<a class="dl">下载</a>';
      el.querySelector('.rn').textContent = f.name;
      el.querySelector('.rs').textContent = fmt(f.size);
      el.querySelector('.dl').textContent = '下载';
      el.querySelector('.dl').href = '/dl/' + encodeURIComponent(f.name) +
        '?k=' + encodeURIComponent(K);
    }
    keep[f.name] = 1;
    frag.appendChild(el);
  });
  Object.keys(old).forEach(function(n){ if(!keep[n]) old[n].remove(); });
  listBox.appendChild(frag);
  listState = 'ok';
  reloadBtn.textContent = '刷新列表';
}
function refresh(force){
  if(pending){ wantAgain = true; wantForce = wantForce || !!force; return; }
  pending = true;
  if(listState === 'loading'){
    clearTimeout(loadTimer);
    // 弱网下 fetch 可能一直挂着，不能让用户对着「读取中…」干等
    loadTimer = setTimeout(function(){
      if(listState === 'loading') showHint('连接较慢，点下方「重试」再试一次', 'error');
    }, 8000);
  }
  fetch('/list?k=' + encodeURIComponent(K), {cache:'no-store'})
    .then(function(r){ return r.json(); })
    .then(function(j){
      clearTimeout(loadTimer);
      if(!j.ok){ showHint(j.msg || '读取失败', 'error'); listSig = ''; return; }
      var sig = j.files.map(function(f){ return f.name + '|' + f.size; }).join('\n');
      if(!force && sig === listSig && listState === 'ok') return;
      listSig = sig;
      applyList(j.files);
    })
    .catch(function(){
      clearTimeout(loadTimer);
      showHint('连不上电脑，请确认看板还开着、文件互传已开启', 'error');
      listSig = '';
    })
    .then(function(){
      pending = false;
      if(wantAgain){
        wantAgain = false;
        var f = wantForce; wantForce = false;
        refresh(f);
      }
    });
}

/* ---------- 移除：页面内二次确认，不再弹浏览器原生 confirm ---------- */
var armed = '', armTimer = 0;
function disarm(){
  clearTimeout(armTimer); armTimer = 0; armed = '';
  Array.prototype.forEach.call(listBox.querySelectorAll('.rm.arm'), function(b){
    b.textContent = '移除'; b.classList.remove('arm');
  });
}
listBox.onclick = function(e){
  var b = e.target.closest ? e.target.closest('.rm') : null;
  if(!b) return;
  var n = b.getAttribute('data-n');
  if(armed !== n){
    disarm(); armed = n;
    b.textContent = '再点一次'; b.classList.add('arm');
    armTimer = setTimeout(disarm, 3500);
    return;
  }
  disarm();
  b.disabled = true;
  fetch('/remove?k=' + encodeURIComponent(K) + '&name=' + encodeURIComponent(n),
        {method:'POST'})
    .then(function(r){ return r.json(); })
    .then(function(j){
      if(j.ok){ say('已从共享列表移除，文件仍在电脑上'); refresh(true); }
      else { say(j.msg || '移除失败', true); b.disabled = false; }
    })
    .catch(function(){ say('连不上电脑，请确认还开着看板', true); b.disabled = false; });
};
reloadBtn.onclick = function(){ refresh(true); };
document.addEventListener('visibilitychange', function(){ if(!document.hidden && K) refresh(); });
if(K){ refresh(); }
else {
  // 电脑之间互传：另一台电脑打开地址后在页面里输入口令（口令在开启互传的电脑看板上「复制地址+口令」）。
  document.getElementById('pinGate').style.display = '';
  Array.prototype.forEach.call(document.querySelectorAll('.card'), function(c){ if(c.id !== 'pinGate') c.style.display = 'none'; });
  var pinGo = document.getElementById('pinGo'), pinInput = document.getElementById('pinInput'), pinHint = document.getElementById('pinHint');
  pinGo.onclick = function(){
    var v = (pinInput.value || '').trim().toLowerCase();
    if(!v){ pinHint.textContent = '请输入口令（在开启互传的电脑上看板里可复制）'; return; }
    pinGo.disabled = true;
    fetch('/list?k=' + encodeURIComponent(v), {cache:'no-store'})
      .then(function(r){ return r.json(); })
      .then(function(j){
        pinGo.disabled = false;
        if(!j.ok){ pinHint.textContent = '口令不对，请对照电脑上的口令重试'; return; }
        K = v;
        document.getElementById('pinGate').style.display = 'none';
        Array.prototype.forEach.call(document.querySelectorAll('.card'), function(c){ c.style.display = ''; });
        refresh(true);
      })
      .catch(function(){ pinGo.disabled = false; pinHint.textContent = '连不上，请确认两台电脑在同一局域网、电脑端互传已开启'; });
  };
  pinInput.addEventListener('keydown', function(e){ if(e.key === 'Enter') pinGo.click(); });
}
// 上传中不轮询，避免列表重排打断正在点的按钮；切回前台会立刻补一次
setInterval(function(){ if(!document.hidden && !uploading && K) refresh(); }, 20000);
</script></body></html>"""

# 手机互传页随界面语言切换。键是原文里精确出现的片段；先替长串，再替短词。
PHONE_I18N_EN = {
    '<html lang="zh-CN">': '<html lang="en-US">',
    '<title>文件互传 · 流光拾账</title>': '<title>File Transfer · Liuguang Shizhang</title>',
    '<h1>文件互传</h1>': '<h1>File Transfer</h1>',
    '流光拾账 · 同一 WiFi · 无需安装 App': 'Liuguang Shizhang · Same Wi-Fi · No app required',
    '<h2>上传文件</h2>': '<h2>Upload Files</h2>',
    '可一次选多个文件，原文件不会改动<br>会打开系统文件选择器（电脑上选文件后直接上传）':
        'Select multiple files at once; original files are not modified<br>Opens the system file picker (on a computer, selected files upload directly)',
    '<h2>电脑之间互传</h2>': '<h2>Computer-to-Computer Transfer</h2>',
    '在另一台电脑的浏览器打开这个地址，输入这台电脑显示的口令即可上传 / 下载文件': 'Open this address in a browser on another computer and enter the passcode shown on the host computer to upload or download files',
    'placeholder="输入口令"': 'placeholder="Enter passcode"',
    '>连接<': '>Connect<',
    "'请输入口令（在开启互传的电脑上看板里可复制）'": "'Enter the passcode (copy it from the dashboard on the host computer)'",
    "'口令不对，请对照电脑上的口令重试'": "'Wrong passcode. Check the passcode on the host computer and try again.'",
    "'连不上，请确认两台电脑在同一局域网、电脑端互传已开启'": "'Cannot connect. Make sure both computers are on the same local network and File Transfer is enabled on the host.'",
    '>选择文件<': '>Choose Files<',
    '<h2>下载文件</h2>': '<h2>Download Files</h2>',
    '点「下载」即可保存到本机': 'Click "Download" to save the file to this device',
    '<div class="empty">读取中…</div>': '<div class="empty">Loading…</div>',
    '>刷新列表<': '>Refresh List<',
    '数据只在这一个局域网里传，不经过云端<br>「移除」连点两次确认，只从共享列表去掉，文件仍留在电脑共享文件夹、不会删除<br>移除后可在电脑看板恢复显示；传完可以在电脑上看板上点「关闭」':
        'Data is transferred only within this local network; nothing goes through the cloud<br>Click "Remove" twice to confirm; this only removes the item from the shared list — the file stays on the computer and is not deleted<br>Removed items can be restored in the computer dashboard; when done, click "Close" in the dashboard',
    "'准备中…'": "'Preparing…'",
    "'完成 '": "'Done '",
    "j.msg || '失败'": "j.msg || 'Failed'",
    "'响应异常'": "'Invalid response'",
    "'网络中断'": "'Network interrupted'",
    "? '重试' : '刷新列表'": "? 'Retry' : 'Refresh List'",
    "'暂无文件，上传或让电脑端添加后会出现在这里'": "'No files yet. Files you upload or add from the computer will appear here.'",
    ">移除</button>": ">Remove</button>",
    "el.querySelector('.dl').textContent = '下载';": "el.querySelector('.dl').textContent = 'Download';",
    ">下载</a>": ">Download</a>",
    "'连接较慢，点下方「重试」再试一次'": "'Connection is slow. Tap \"Retry\" below to try again.'",
    "j.msg || '读取失败'": "j.msg || 'Failed to load'",
    "'连不上电脑，请确认看板还开着、文件互传已开启'": "'Cannot reach the computer. Make sure the dashboard is running and File Transfer is enabled.'",
    "b.textContent = '移除';": "b.textContent = 'Remove';",
    "b.textContent = '再点一次';": "b.textContent = 'Click again';",
    "'已从共享列表移除，文件仍在电脑上'": "'Removed from the shared list; the file is still on the computer'",
    "j.msg || '移除失败'": "j.msg || 'Failed to remove'",
    "'连不上电脑，请确认还开着看板'": "'Cannot reach the computer. Make sure the dashboard is still running.'",
    "reloadBtn.textContent = '刷新列表';": "reloadBtn.textContent = 'Refresh List';",
}


def phone_html():
    """手机互传页：英文模式输出英文文案。"""
    h = PHONE_HTML
    if ui_lang() == "en-US":
        for zh, en in sorted(PHONE_I18N_EN.items(), key=lambda kv: -len(kv[0])):
            h = h.replace(zh, en)
    return h


def _lan_ip():
    """优先取 Wi-Fi 网卡地址；VPN 的 utun 不算局域网地址。"""
    import socket
    for iface in ("en0", "en1"):
        try:
            r = subprocess.run(["/usr/sbin/ipconfig", "getifaddr", iface],
                               capture_output=True, text=True, timeout=5)
            v = (r.stdout or "").strip()
            if v and not v.startswith(("127.", "169.254.")) and \
                    re.match(r"^\d+\.\d+\.\d+\.\d+$", v):
                return v
        except Exception:
            pass
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            s.connect(("8.8.8.8", 80))
            return s.getsockname()[0]
        finally:
            s.close()
    except Exception:
        return "127.0.0.1"


def _default_iface():
    try:
        r = subprocess.run(["/usr/sbin/route", "-n", "get", "default"],
                           capture_output=True, text=True, timeout=5)
        for line in (r.stdout or "").splitlines():
            if "interface:" in line:
                return line.split("interface:")[-1].strip()
    except Exception:
        pass
    return ""


def _safe_name(name):
    name = (name or "").replace("\\", "/").split("/")[-1]
    name = "".join(c for c in name if ord(c) >= 32 and c not in "\x7f")
    name = name.strip().lstrip(".")[:180]
    return name or "未命名文件"


def _unique_path(d, name):
    p = os.path.join(d, name)
    if not os.path.exists(p):
        return p
    stem, ext = os.path.splitext(name)
    for i in range(2, 1000):
        p = os.path.join(d, "%s (%d)%s" % (stem, i, ext))
        if not os.path.exists(p):
            return p
    return os.path.join(d, "%s-%d%s" % (stem, int(time.time()), ext))


# ───────────────────────────────────────────────────────────────
# v2.6.7 不显示清单：列表 = 目录内容 − 清单。共享清单与文件实体彻底解耦。
#
# · 清单由 Mac 端 Swift 与这里的 HTTP 服务共用，写时原子替换（os.replace），
#   读时容错 + 惰性清理：文件已不在、或同名文件被替换（大小/秒级时间戳变了）
#   → 隐藏标记自动失效，避免清单无限增长、也避免以后同名新文件被误隐藏。
# · 键用 (文件名, 字节数, int(mtime))：整数秒避开 Swift / Python 浮点精度差异，
#   同名文件天然由 _unique_path 加序号，不会撞键。
def _hidden_key(name, size, mtime):
    return (name, int(size), int(mtime))


def _hidden_save(items):
    try:
        os.makedirs(DATA_DIR, exist_ok=True)
        tmp = SHARE_HIDDEN + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump({"version": 1, "items": items,
                       "updated": datetime.now().strftime("%Y-%m-%d %H:%M:%S")},
                      f, ensure_ascii=False)
        os.replace(tmp, SHARE_HIDDEN)
        return True
    except Exception:
        return False


def _hidden_load():
    try:
        with open(SHARE_HIDDEN, encoding="utf-8") as f:
            items = json.load(f).get("items", [])
    except Exception:
        return []
    out, changed = [], False
    for x in items:
        n = str(x.get("name", "") or "")
        if not n or n.startswith(".") or "/" in n or n != os.path.basename(n):
            changed = True
            continue
        try:
            st = os.stat(os.path.join(_SHARE_DIR, n))
            old = _hidden_key(n, x.get("size", -1), x.get("mtime", -1))
        except Exception:
            changed = True          # 文件已不在 / 记录损坏 → 不再占用清单
            continue
        k = _hidden_key(n, st.st_size, st.st_mtime)
        if k != old:
            changed = True          # 同名但被替换 → 当成新文件，重新可见
            continue
        out.append({"name": n, "size": k[1], "mtime": k[2]})
    if changed:
        _hidden_save(out)
    return out


class _ShareHTTPServer(http.server.ThreadingHTTPServer):
    # socketserver 默认 listen backlog 只有 5：多台设备同时上传（8 并发）时，
    # 未来得及 accept 的连接会被内核丢弃/重置（客户端 ConnectionResetError/BrokenPipeError）。
    # 调大等待队列，配合线程级写锁承受同名并发上传。
    daemon_threads = True
    request_queue_size = 128


def _hidden_keys():
    return {_hidden_key(x["name"], x["size"], x["mtime"]) for x in _hidden_load()}


def _hidden_add(keys):
    cur = {_hidden_key(x["name"], x["size"], x["mtime"]) for x in _hidden_load()}
    before = len(cur)
    cur.update(keys)
    items = [{"name": n, "size": s, "mtime": m} for n, s, m in sorted(cur)]
    return _hidden_save(items), len(cur) - before, len(cur)


def _cleanup_state():
    try:
        os.remove(SHARE_STATE)
    except Exception:
        pass


def _blocked(ip):
    rec = _FAILS.get(ip)
    if not rec:
        return False
    count, first = rec
    if time.time() - first > 30:
        _FAILS.pop(ip, None)
        return False
    return count >= 5


def _note_fail(ip):
    count, first = _FAILS.get(ip, (0, time.time()))
    _FAILS[ip] = (count + 1, first)


class _ShareHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "TrafficBoardShare"

    def log_message(self, fmt, *args):
        pass

    def _k(self):
        q = urllib.parse.urlparse(self.path).query
        return urllib.parse.parse_qs(q).get("k", [""])[0]

    def _send(self, code, body, ctype, extra=None):
        if isinstance(body, str):
            body = body.encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def _json(self, code, obj):
        self._send(code, json.dumps(obj, ensure_ascii=False),
                   "application/json; charset=utf-8")

    def _ok(self):
        if _blocked(self.client_address[0]):
            self.close_connection = True
            self._json(429, {"ok": False, "msg": py_t("py.share.tooMany")})
            return False
        if self._k().strip().lower() != _TOKEN.lower():   # 口令不区分大小写
            _note_fail(self.client_address[0])
            self.close_connection = True
            self._json(403, {"ok": False, "msg": py_t("py.share.badPin")})
            return False
        _FAILS.pop(self.client_address[0], None)
        return True

    def _path(self):
        return urllib.parse.urlparse(self.path).path

    def do_GET(self):
        p = self._path()
        if p == "/favicon.ico":
            self._send(204, b"", "image/x-icon")
            return
        # 电脑互传：根路径页面不校验口令（页面里输入口令后，/list、/upload、/dl、/remove 全部要口令）；
        # 这样「地址 + 口令」可以分开发，或直接打开地址在页面里输入口令。
        if p == "/":
            self._send(200, phone_html(), "text/html; charset=utf-8")
            return
        if not self._ok():
            return
        if p == "/list":
            files = []
            hidden = _hidden_keys()
            root = os.path.realpath(_SHARE_DIR) + os.sep
            try:
                for n in os.listdir(_SHARE_DIR):
                    if n.startswith(".") or n.endswith(".part"):
                        continue
                    fp = os.path.join(_SHARE_DIR, n)
                    # 与 /dl/、/remove、/clear 一致：符号链接按 realpath 校验，指向共享目录外的跳过
                    if not os.path.isfile(fp) or not os.path.realpath(fp).startswith(root):
                        continue
                    st = os.stat(fp)
                    if _hidden_key(n, st.st_size, st.st_mtime) in hidden:
                        continue          # 只是不显示，文件仍在磁盘上
                    files.append({"name": n, "size": st.st_size, "ts": st.st_mtime,
                                  "mtime": datetime.fromtimestamp(st.st_mtime).strftime("%m-%d %H:%M")})
                files.sort(key=lambda x: -x["ts"])
            except Exception as e:
                self._json(500, {"ok": False, "msg": str(e)})
                return
            self._json(200, {"ok": True, "files": files})
            return
        if p.startswith("/dl/"):
            name = urllib.parse.unquote(p[4:])
            safe = _safe_name(name)
            fp = os.path.join(_SHARE_DIR, safe)
            root = os.path.realpath(_SHARE_DIR) + os.sep
            if not os.path.isfile(fp) or not os.path.realpath(fp).startswith(root):
                self._json(404, {"ok": False, "msg": py_t("py.share.fileMissing")})
                return
            st = os.stat(fp)
            if _hidden_key(safe, st.st_size, st.st_mtime) in _hidden_keys():
                self._json(404, {"ok": False, "msg": py_t("py.share.fileRemoved")})
                return
            size = os.path.getsize(fp)
            disp = "attachment; filename=\"file\"; filename*=UTF-8''" + urllib.parse.quote(safe)
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(size))
            self.send_header("Content-Disposition", disp)
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            try:
                with open(fp, "rb") as f:
                    shutil.copyfileobj(f, self.wfile, 65536)
            except (BrokenPipeError, ConnectionResetError):
                pass
            return
        self._json(404, {"ok": False, "msg": py_t("py.share.notFound")})

    def do_POST(self):
        p = self._path()
        if p not in ("/upload", "/remove", "/clear"):
            self._json(404, {"ok": False, "msg": py_t("py.share.notFound")})
            return
        if not self._ok():
            return
        if p == "/upload":
            return self._upload()
        if p == "/remove":
            return self._remove()
        return self._clear()

    def _safe_file(self, name):
        """把请求里的文件名收敛到共享目录内，挡住路径穿越。"""
        safe = _safe_name(name)
        fp = os.path.join(_SHARE_DIR, safe)
        root = os.path.realpath(_SHARE_DIR) + os.sep
        if not os.path.isfile(fp) or not os.path.realpath(fp).startswith(root):
            return None
        return fp

    def _remove(self):
        """只把这一条记进不显示清单，磁盘上的文件一个字节都不动。"""
        q = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
        # parse_qs 已对 query 解码一次；不再 unquote，避免字面 %2F 等文本被当成路径分隔符
        name = _safe_name(q.get("name", [""])[0])
        fp = self._safe_file(name)
        if fp is None:
            self._json(404, {"ok": False, "msg": py_t("py.share.fileMissing")})
            return
        st = os.stat(fp)
        ok, _, _ = _hidden_add({_hidden_key(os.path.basename(fp), st.st_size, st.st_mtime)})
        self._json(200 if ok else 500, {
            "ok": ok,
            "msg": py_t("py.share.removedOne")
                   if ok else "移除失败：清单写入失败"})
        return

    def _clear(self):
        """把当前可见条目全部记进不显示清单；已隐藏的不重复记。"""
        try:
            names = os.listdir(_SHARE_DIR)
        except Exception as e:
            self._json(500, {"ok": False, "msg": str(e)})
            return
        hidden = _hidden_keys()
        keys = set()
        for name in names:
            if name.startswith(".") or name.endswith(".part"):
                continue
            fp = self._safe_file(name)
            if fp is None:
                continue
            st = os.stat(fp)
            k = _hidden_key(name, st.st_size, st.st_mtime)
            if k not in hidden:
                keys.add(k)
        ok, added, total = _hidden_add(keys)
        msg = py_t("py.share.removedMany", added) if added else py_t("py.share.emptyList")
        self._json(200 if ok else 500,
                   {"ok": ok, "removed": added, "hidden": total, "msg": msg})
        return

    def _upload(self):
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            length = 0
        if length <= 0 or length > SHARE_MAX_UPLOAD:
            self.close_connection = True
            self._json(413, {"ok": False, "msg": py_t("py.share.tooBig")})
            return
        q = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
        # parse_qs 已对 query 解码一次；不再 unquote，字面 %2F/%2f 保留为文件名文本
        name = _safe_name(q.get("name", [""])[0])
        # 每次上传用 mkstemp 的唯一临时名（.upload-…part），传完才改名；
        # 列表/清空过滤 .* 与 *.part，中途不会看到半截文件，同名并发也不会共用同一个 .part
        tmp = ""
        written = 0
        dest = ""
        try:
            fd, tmp = tempfile.mkstemp(dir=_SHARE_DIR, prefix=".upload-", suffix=".part")
            with os.fdopen(fd, "wb") as f:
                while written < length:
                    chunk = self.rfile.read(min(65536, length - written))
                    if not chunk:
                        break
                    f.write(chunk)
                    written += len(chunk)
            if written < length:
                raise IOError("传输中断")
            # 分配最终名与 os.replace 必须在同一个锁里完成：否则后一个线程可能拿到同一个 dest
            with _SHARE_WRITE_LOCK:
                dest = _unique_path(_SHARE_DIR, name)
                os.replace(tmp, dest)
                tmp = ""
        except Exception as e:
            if tmp:
                try:
                    os.remove(tmp)
                except Exception:
                    pass
            self._json(400 if written < length else 500,
                       {"ok": False, "msg": py_t("py.share.interrupted") if written < length
                        else "写入失败：" + str(e)})
            return
        self._json(200, {"ok": True, "name": os.path.basename(dest), "size": written})



def cmd_serve(token, share_dir):
    """常驻 HTTP 服务；由原生客户端用 Process 拉起，退出时 terminate。"""
    global _TOKEN, _SHARE_DIR
    _TOKEN = token
    _SHARE_DIR = share_dir
    os.makedirs(share_dir, exist_ok=True)
    ip = _lan_ip()
    srv = None
    port = 0
    for p in range(SHARE_BASE_PORT, SHARE_BASE_PORT + SHARE_PORT_TRIES):
        try:
            srv = _ShareHTTPServer((ip, p), _ShareHandler)
            port = p
            break
        except OSError:
            continue
    if srv is None:
        print(json.dumps({"ok": False, "msg": py_t("py.share.portBusy")}, ensure_ascii=False))
        return
    state = {
        "ok": True, "ip": ip, "port": port, "token": token,
        "url": "http://%s:%d/?k=%s" % (ip, port, urllib.parse.quote(token)),
        "dir": share_dir,
        "started": datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
        "tun": _default_iface().startswith("utun"),
        "pid": os.getpid(),
    }
    try:
        os.makedirs(DATA_DIR, exist_ok=True)
        with open(SHARE_STATE, "w", encoding="utf-8") as f:
            json.dump(state, f, ensure_ascii=False, indent=2)
    except Exception:
        pass
    print(json.dumps(state, ensure_ascii=False), flush=True)

    def _stop(*_):
        raise SystemExit(0)

    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)

    parent_pid = os.getppid()
    if parent_pid == 1:
        # 启动这一刻父 App 已经不在了：没人会来停自己，直接收摊，不留孤儿。
        _cleanup_state()
        os._exit(0)

    def _watch_parent():
        # App 被强制结束时不会走 applicationWillTerminate，子进程会变孤儿并占着端口。
        # 父进程一旦变化（被 launchd 或别的进程收养）就自己收摊，
        # 不写死 ==1：不同 macOS 环境下收养者不一定是 pid 1。
        while True:
            time.sleep(1)
            if os.getppid() != parent_pid:
                try:
                    srv.server_close()
                except Exception:
                    pass
                _cleanup_state()
                os._exit(0)

    threading.Thread(target=_watch_parent, daemon=True).start()
    try:
        srv.serve_forever(poll_interval=0.5)
    except (KeyboardInterrupt, SystemExit):
        pass
    finally:
        try:
            srv.server_close()
        except Exception:
            pass
        _cleanup_state()


def sample_with_retry(max_attempts=3):
    """并发采样时（例如应用重启瞬间，旧实例的采样进程还没退出、新实例已经开始采样）
    SQLite 写锁可能在 busy_timeout 内拿不到，整次采样回滚失败（database is locked）。
    这里对锁冲突做有限重试：成功返回；非锁错误或最后一次仍失败则原样抛出。"""
    last = None
    for i in range(max_attempts):
        try:
            return sample()
        except sqlite3.OperationalError as e:
            last = e
            if "locked" not in str(e).lower() or i == max_attempts - 1:
                raise
            time.sleep(1.5 + i * 1.5)
    raise last


def main():
    cmd = sys.argv[1] if len(sys.argv) > 1 else "sample"
    if cmd == "sample":
        sample_with_retry()
        print("采集完成:", datetime.now().strftime("%H:%M:%S"))
    elif cmd in ("daemon", "install", "configure"):
        # v2.2 起采集完全由菜单栏客户端自己的定时器驱动，不再提供后台守护进程
        print("当前版本由菜单栏客户端自行采集，无需后台守护进程。")
    elif cmd == "stop":
        # 退出看板：把 mihomo 的进程识别开关还原成原值，不留任何后台改动
        print(restore_process_attr())
    elif cmd == "report":
        write_report()
        print("看板已更新:", HTML_OUT)
    elif cmd == "export":
        print("已导出:", export_csv())
    elif cmd == "status":
        status()
    elif cmd == "brief":
        # 0.9.61：菜单栏不再自己另算一遍，直接读「生成看板 HTML 那一次」写下的
        # 今日总量，保证菜单栏数字与窗口首屏是同一个数。老数据目录还没有这份
        # 概览时回退到 assemble()，升级过程不会让菜单栏空白。
        try:
            with open(os.path.join(APP_SUPPORT, "今日概览.json"),
                      "r", encoding="utf-8") as f:
                o = json.load(f)
            print(human(o["total"]))
        except Exception:
            d = assemble()
            x = d["days"][-1] if d["days"] else None
            print(human(x["total"]) if x else "0 B")
    elif cmd == "processes":
        # v2.5：给原生客户端「进程监控」页用的实时清单
        print(json.dumps(cmd_processes(), ensure_ascii=False))
    elif cmd == "action":
        # v2.5：tbBridge 唯一入口，只接受白名单动作
        name = sys.argv[2] if len(sys.argv) > 2 else ""
        try:
            payload = json.loads(sys.argv[3]) if len(sys.argv) > 3 else {}
        except Exception:
            payload = {}
        print(json.dumps(cmd_action(name, payload), ensure_ascii=False))
    elif cmd == "serve":
        # v2.6：局域网文件互传，由原生客户端拉起常驻子进程，退出时 terminate
        cmd_serve(sys.argv[2] if len(sys.argv) > 2 else "",
                  sys.argv[3] if len(sys.argv) > 3 else "")
    else:
        print(__doc__)


if __name__ == "__main__":
    # 0.9.67：由原生 App 拉起时自成一个进程组，超时时 App 可以把 nettop 等
    # 子进程一起收掉，不留孤儿进程继续占资源。
    if os.environ.get("TRAFFICBOARD_NATIVE") == "1":
        try:
            os.setpgid(0, 0)
        except Exception:
            pass
    main()
