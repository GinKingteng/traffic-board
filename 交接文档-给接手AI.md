# 流量看板 · 交接文档（给接手的 AI）

> 写于 2026-11-23，当前版本 0.9.22。这份文档是给下一位接手本项目的 AI 看的。
> 目标：不用重新踩坑，先读懂用户的真实意图和禁区，再动手。

---

## 0. 接手第一件事：先读这段，再动手

这个项目被反复返工，根因几乎都不是技术，而是**方向理解偏差**。用户脾气直、对"自作聪明"零容忍。请务必先读完第 2、3 节再写任何代码。

三条铁律：

1. **方向性改动先说原因、给方案、等用户拍板。** 不要先斩后奏，不要"改个名字/加段说明"来掩盖根因。
2. **不要自行加新功能、新工具"凑数"。** 用户已明确否掉这条线（原话：「看你也干不出什么实用的工具」）。他没点名的，先问。
3. **说真话。** 数据口径、能力边界、没做到的事，都如实讲。错误的数据宁可标"未识别"，也不编造、不分摊、不伪装。

---

## 1. 项目地址与产物路径

| 用途 | 绝对路径 |
| --- | --- |
| 项目根目录（所有源码、数据、验收、产物都在这） | `/Users/jianqingteng/Library/Application Support/流量看板` |
| 版本唯一来源 | `…/流量看板/构建资源/VERSION`（当前 `0.9.22`） |
| 已安装 App | `/Applications/流量看板.app` |
| 安装包（DMG） | `/Users/jianqingteng/Desktop/流量看板-安装包.dmg`（约 597 KB） |
| 工作日志与长期约定 | `/Users/jianqingteng/WorkBuddy/2026-11-05-11-20-56/.workbuddy/memory/`（`MEMORY.md` + 按日期的 `.md`） |

> 注意：项目根目录路径含空格和中文，所有 shell 命令里必须加双引号。

### 目录结构

```
流量看板/
├── 构建资源/
│   ├── VERSION                 # 版本唯一来源，构建时同步到各处
│   ├── main.swift              # 原生 App：菜单栏、窗口、WebView、消息桥、文件互传
│   ├── monitor.py              # 数据层：采集、统计、动作后端、CSV 导出
│   ├── template.html           # 看板 UI 主体
│   ├── Info.plist              # LSUIElement=true 等 App 配置
│   ├── app.icns
│   ├── 安装说明.txt            # 面向用户的功能与技术口径说明
│   ├── 为Intel电脑编译.command
│   ├── 卸载.command
│   ├── TrafficBoard            # 编译出的可执行文件
│   └── 签名/                   # 固定自签名证书材料（见第 5 节）
│       ├── signing.crt / signing.key / signing.p12 / 说明.txt
├── 验收/
│   ├── 总验收.py               # 一键跑全部验收
│   ├── 各类回归.py             # 第一屏、多日期、软件监控、标签记忆、账本等
│   ├── 基线-文件零改动.json
│   └── 历史/                   # 归档的旧验收（如剪贴板回归）
├── 构建安装包.py               # 版本同步 → 编译 → 打包 → 固定签名 → DMG → 重启客户端
├── 流量记录.db                 # SQLite 主库
├── 流量明细.csv                # 导出结果（8 列）
├── 看板.html                   # 构建生成的前端成品
├── 应用上下文.json
├── 文件互传状态.json
├── 不显示清单.json             # 文件互传里"移除"只改这个清单，不动真实文件
├── 按需放行.json
├── 自启项设置.json
├── 剪贴板历史.json             # 历史遗留，代码已不引用；用户没要求删，所以保留
└── 备份-*                      # 历史版本备份
```

### 当前数据库概况（交接时点）

```
iface_daily: 27 行 / 19 天      # 网卡总账
net_daily:   687 行 / 8 天      # nettop 直连实测
proxy_daily: 787 行 / 8 天      # mihomo 代理连接实测
app_daily:   4366 行 / 19 天
数据范围: 2026-11-05 ~ 2026-11-23
```

---

## 2. 产品定位与用户真实需求

一句话：**一个简洁直观、说真话的 macOS 菜单栏「流量监控 + 软件管理」客户端，外加用户明确要保留的「文件互传」。**

### 用户到底要干什么（反复强调的核心）

> "我要看到真实哪个软件用的流量"、"这台电脑总共消耗了多少流量，分别是被哪些软件用的，就这么个简单的要求"

首屏回答三个问题即可：**总共用了多少 / 分别是谁用的 / 哪些应用用了多少**。不要堆说明、不要分析大屏、不要让页面越来越复杂。

### 各功能块的真实需求

- **流量看板**：首屏优先展示应用维度，按用量从大到小。每天总量不用首屏出现。
- **软件监控**（原始需求，别再跑偏）：
  - 监控软件**在不在运行中**；
  - 有没有**退出了但还有进程没关**（"已退出，后台还在跑"）；
  - 允许**手动关闭**这些残留进程；
  - 列出**开机自启动项**，能持久关闭 / 恢复；
  - "已退出，后台还在跑"这一段**必须常显**，0 条也要有空状态，不能让用户以为功能被删了。
- **文件互传**：本地 HTTP + 二维码传文件；"移除 / 清空"只是从列表隐藏，绝不碰真实文件；授权一次后不要再反复要授权。
- **设置**：不再和软件监控重复，已合并整理。

### 交互要求

- 真正客户端：`NSStatusItem` 菜单栏常驻，`LSUIElement=true`（不进 Dock / Cmd+Tab），关窗口不退出，只有菜单栏「退出流量看板（停止记录）」才真退出。
- 右键菜单必须中文（拷贝 / 全选 / 刷新）。
- 页面记住当前标签，定时刷新不要跳回首页。
- 界面**不放说明书式长文案**：标题 / 短副标题说清"这是啥、怎么用"，更细的口径放 hover（`title` / `data-tip`）、按钮文字、空状态、即时反馈；技术细节只写进 `安装说明.txt`。

---

## 3. 用户明确禁止 / 强烈否定过的事（务必遵守）

这些是血泪教训，每一条都对应一次返工和用户的怒火：

| 禁止 | 背景 / 用户原话 |
| --- | --- |
| ❌ 自行加小工具、新功能凑数 | 剪贴板历史已整体移除；原话「看你也干不出什么实用的工具」。没点名先问。 |
| ❌ 恢复剪贴板功能 | 0.9.20 已彻底删除（代码 + 标签 + 验收断言）。 |
| ❌ 用分摊/估算伪造逐应用实测 | 0.9.14 的 `_apportion` 最大余数分摊被否定："为了展示而展示"。已删。 |
| ❌ 统计回环(loopback)、把代理转发重复计入 | 只统计**对外**流量；`core` 内核转发不单独计。 |
| ❌ 只改名字来"解决"问题 | 把"系统下载"改名"系统代跑的后台传输"被痛骂："改个名字能解决什么问题"。要查根因。 |
| ❌ 把"未识别"置底 / 合并 / 藏起来 | 原话「这不是掩耳盗铃吗，看不到未识别就没问题」。按真实体量统一排序，不置底。 |
| ❌ "两套口径不能相加"这种说法 | 用户要的就是应用逐项实测值，能对上总账；不要拿口径当借口。 |
| ❌ 把软件监控做成"常驻治理台 / 临时停用"等自造概念 | 0.9.1 跑偏被否，回到"运行 / 后台残留 / 自启 / 不代管"四段清单。 |
| ❌ 删掉按天分析之外的东西当成"优化" | 用户要"正优化不是负优化"，别借简化之名删功能。 |
| ❌ 退回 adhoc 签名 | 每次编译 cdhash 变 → macOS 当新应用 → 文件夹/网络授权反复失效。必须用固定自签名证书。 |
| ❌ 减功能来修授权问题 | 用户原话「不减少功能的前提做，你什么脑回路，让我砍功能？」 |
| ❌ 交付物用预览面板打开 | 会导致文件被占用、在 WPS/Excel 里只读。交付只给绝对路径，先 `lsof` 查写句柄，有 `editor_sd`/`editor_sdk` 可 `kill -TERM`。脚本产物带 `com.apple.quarantine` 要 `xattr -d`。 |

---

## 4. 技术架构

三层：原生 App（Swift） + Web 看板（HTML/JS） + 数据层（Python）。

### 4.1 原生层 `main.swift`

- `NSStatusItem` 菜单栏 + `NSWindow` + `WKWebView`。
- `BoardWebView: WKWebView` 重写 `willOpenMenu(_:with:)` 实现中文右键菜单；`boardReload()` 避开 `reload` 重载歧义。
- Web ↔ Native 桥：网页调 `tbCall(action, params)` → `window.webkit.messageHandlers.tbBridge.postMessage`；Swift 端 `allowedActions` / `nativeActions` **白名单**，绝不执行任意命令字符串。
- 主要动作：`getProcesses`、`stopResidual`、`serviceSwitch`、`powerMode`、`getStatus`、`getAutostart`、`setAutostart`、`resetAutostart`、`setCurrentTab`、文件互传相关。
- 标签记忆：`var currentTab`，`loadHTML()` 用 `URLComponents` 给本地 file URL 加 fragment（如 `看板.html#resident`）。

### 4.2 数据层 `monitor.py`

关键表：
```sql
net_daily(day, hour, app, down, up)        -- nettop 直连实测
proxy_daily(day, hour, app, down, up)      -- 代理连接按应用实测
iface_daily / iface_hourly                 -- 网卡物理累计差值，总账
proxy_state(cid, down, up), net_state(...)  -- 增量基准
app_daily / app_state                      -- 应用上下文（历史）
```

流量口径（**核心，别改错**）：
- 总账：`iface_daily`/`iface_hourly`，`netstat -ibn` 物理网卡累计差值。
- 对外应用实测：
  - `nettop -t external -P -L 1 -n -J bytes_in,bytes_out`：macOS 自带，只看非回环，按进程真实字节；跳过 `core`。
  - `mihomo /connections`：Unix socket 读 Clash Verge / mihomo 连接，按连接 ID 差值累计。
  - `lsof -iTCP:7897`：`127.0.0.1:srcPort -> 127.0.0.1:7897` 源端口配对 PID / 进程名，归回 `.app` 中文名。
  - 不依赖 `find-process-mode: always`（会改用户代理配置）；用 `lsof` 源端口配对。
- `loopback` 不计，`core` 不重复计。
- `assemble()` 组装 `userApps`/`system`/`days`/`today`/`catalog`/`gaps`；差额如实进"未识别"，按真实体量参与统一排序。

软件管理：
- 主可执行命中 = 在跑；只命中 helper/后台服务 = "已退出但后台还在跑"；系统常驻归 `always` 不代管。
- 临时收起/放回：`launchctl bootout` + `bootstrap`，写 `按需放行.json`。
- 持久自启：`launchctl disable/enable` + `bootout/bootstrap`，写 `自启项设置.json` 的 `byMe`；只动 `gui/<UID>`，系统级 root daemon 只计数不代管。
- `autostart_groups()` 用 `seen_labels` 去重（同名 label 可能同时在 `~/Library/LaunchAgents` 和 `/Library/LaunchAgents`）。

文件互传：
- 共享目录 `~/Downloads/流量看板-互传`；`NSOpenPanel` 添加文件，复制进共享目录，原文件不动。
- 本地 HTTP 服务 `monitor.py serve <token> <dir>` + 二维码；状态写 `文件互传状态.json`。
- "移除/清空"只改 `不显示清单.json`，绝不删/移/改真实文件。

### 4.3 前端 `template.html`

- 四个标签：看板 / 软件监控 / 文件互传 / 设置（无剪贴板）。
- 统一排序：用户应用 + 系统项合并后 `sort((x,y) => y.total - x.total)`，"未识别"按真实体量排前；`LIMIT = 40`，过滤 `<1024` 字节零碎项。
- 应用联动点选、时段悬浮提示（即时，无延迟）、区间合计。
- 标签记忆：启动按 `location.hash` → `localStorage('tbTab')` → 默认看板；切换时 `setTab()` 写本地并 `tbCall('setCurrentTab')` 通知原生。
- 前端测试用 Chrome headless + `__TB_TEST_DATA__` + `PROBE` base64 注入假数据。

---

## 5. 固定签名（重要，别退回 adhoc）

- 材料在 `构建资源/签名/`：`signing.crt` / `signing.key` / `signing.p12` / `说明.txt`。
- 主题：`/CN=TrafficBoard Local Signing/O=TrafficBoard Local Tools`；有效期到 2036-11-14。
- `构建安装包.py` 的 `sign_bundle()`：建临时钥匙串 → 导入 `.p12`（密码 `trafficboard-local`）→ `codesign --force --sign "TrafficBoard Local Signing" --keychain …` 签主可执行 + 整个 App → `codesign --verify --deep --strict` → 删除临时钥匙串。
- 稳定 designated requirement：`identifier "com.trafficboard.app" and certificate root = H"b838b1e108caebb4a4ef2d0db39f7a9283026b68"`。
- 证书随源码走，换电脑一起拷。
- 本机 `codesign` 不支持 `--passphrase`，必须用临时钥匙串 + `--keychain`。
- 自检签名要用 `codesign -dv --verbose=4 <APP>`，否则看不到 `Authority=`，会误判失败。

---

## 6. 构建与验收流程

标准流程（改源码后必走）：

```
改源码 → 运行 构建安装包.py → 运行 验收/总验收.py
```

- 版本唯一来源是 `构建资源/VERSION`；构建脚本会同步到 `monitor.py`、`main.swift`、`Info.plist`、`安装说明.txt`。**不要在多个文件里手改版本号。**
- 构建脚本含失败回滚，不会把系统留在坏状态。
- `验收/总验收.py` 一键跑主验收 + 多个子验收（第一屏、多日期、软件页合并、软件监控、区间合计、应用联动、悬浮提示、标签记忆、实测账本、构建回滚演练）。
- 当前状态（0.9.22）：总验收全通过，10 个子验收合计 118 项全绿，固定签名 7 项全过，DMG/App 无 quarantine、无写句柄、客户端单实例、源码与已装 App 资源 md5 一致。

---

## 7. 历史版本演进与关键教训

- **0.9.1**：把软件监控做成"常驻治理台/临时停用" → 被否，回到原始四段清单。
- **0.9.13**：剪贴板历史上线。
- **0.9.14**：为对齐总账引入 `_apportion` 最大余数分摊 → 被否（伪造实测）。
- **0.9.15–0.9.16**："系统后台下载"黑箱，改名"系统代跑的后台传输" → 被痛骂，改名字不解决根因。
- **0.9.17**：查清 nsurlsessiond 520MB 多为 loopback + 分摊放大；删除分摊，改用 `nettop -t external` + mihomo `/connections` + `lsof`；未识别按体量排序不置底。
- **0.9.18**：未识别不置底，统一排序。
- **0.9.19**：UI 大幅简化，删掉长说明、`.hbox`、`.hbtn`，交互自解释。
- **0.9.20**：按用户要求彻底移除剪贴板（含验收断言）；软件监控与设置合并。
- **0.9.21**：标签记忆（fragment + 原生 + 桥），刷新不跳首页；文件零改动验收放宽为只查基线文件。
- **0.9.22**：固定自签名证书，修复文件互传反复授权问题。

---

## 8. 已知遗留问题 / 待用户确认

1. **首屏两条"未识别"**：「未识别（代理转发 / 口径差）」和「未识别（代理连接）」来源不同，当前各自按体量排序、**未合并**。若要合并需先和用户确认口径。
2. **`剪贴板历史.json`**（约 11 KB）留在数据目录，代码不引用；用户没要求删，保留。
3. **文件互传**重建后默认关闭，要用时点"开启文件互传"重新扫码。
4. **固定签名新身份首次**仍需用户允许一次（macOS 机制），之后升级不再弹。
5. **页面重载后回到顶部**：数据约 60 秒刷新且当前页不跳，但重载会回顶；用户未要求保留滚动位置。
6. **更彻底的代理归因**可选方案（**动前必须问用户**）：持久开 `find-process-mode: always`（改用户代理配置）；或 `NEFilterDataProvider` / System Extension（需 entitlement、用户批准、公证）。

---

## 9. 接手 AI 行动指南

**先读**：本文 → `构建资源/安装说明.txt` → `构建资源/monitor.py` 的 `assemble()` / `sample_external()` / `sample_proxy()` → `template.html` 的 `setTab()` 与排序段 → `main.swift` 的桥接白名单 → `.workbuddy/memory/MEMORY.md` 和最近的日志。

**改任何东西前自问**：
- 这是用户点名要的吗？不是就先问。
- 会不会把"未识别"藏起来 / 伪造数据 / 加长说明？会就别做。
- 是方向性改动吗？是就先讲原因和方案，等用户点头。

**做完必走**：`构建安装包.py` → `验收/总验收.py` → 交付前 `lsof` 查占用 + `xattr -d com.apple.quarantine`（如有）→ 只给绝对路径，不用预览面板打开成品。

**一句话总结用户的雷区**：他要的是"这台电脑总共用了多少流量、分别是哪些软件用的"，用真实实测值、按用量排序、说人话、别自作聪明。任何偏离这句的"优化"大概率会被打回。

## 0.9.34–0.9.36：软件监控页新增「本机安装的应用」与彻底卸载

- 入口：软件监控页最下方「本机安装的应用」，切到该页自动扫描 `/Applications` 与 `~/Applications`。
- 系统自带应用一律不进列表：路径在 `/System` 下、或 bundle id 以 `com.apple.` 开头，两条命中任一即跳过。
- 行信息：名称、版本、bundle id、路径、占用、是否运行中；数据来自 `monitor.py action getApps`。
- 卸载分两步，绝不一步到位：`uninstallApp` + `dryRun:true` 只算清单不删文件，用户在确认框里看完逐条路径才执行。
- 清理范围：应用本体、Application Support、Caches、Preferences（含 ByHost）、Saved Application State、
  Containers、Group Containers（含 TEAMID 前缀）、Application Scripts、HTTPStorages、WebKit、Cookies、Logs、LaunchAgents。
- 运行中的应用先 osascript quit，3 秒不退 TERM，再 1.5 秒才 KILL。
- 安全底线（`_safe_target`）：只允许 `/Applications`、`~/Applications`、`~/Library` 下的路径，
  目录本身 / 家目录 / 根目录一律拒绝；清单里任一条越界就整批放弃，不做选择性删除。
- `/Library` 下需要管理员权限的残留只列出来提示，不弹授权框、不偷偷提权。
- 测试记录：用 `~/Applications/FakeTest.app` + 6 处假残留端到端验证，6 项全清无残留；
  `/System/Applications/Safari.app`、`/Applications` 目录本身、`/etc`、Documents 下的 app 全部被拒绝。

## 0.9.37–0.9.41：软件监控页两栏 + 时间字段（2026-11-23）

**用户要求**：应用要显示装于哪天、最近哪天用过；不要整页一根长滚动。

**改了什么**
- 后端 `installed_apps_full()` 每项加 `installedAt`（`os.stat().st_birthtime`）、`lastUsed`（新增 `_last_used()` 走 `mdls -name kMDItemLastUsedDate`，30 个一批，59 个应用约 2.9 秒；返回 0 表示从没打开过或被 Spotlight 排除）。
- 前端 `#tabResident` 改成两栏 `.pcols`（左：已退出/正在运行；右：开机自启动/本机安装的应用），四个 section 加 `.panel.sc`，`.sc{max-height:34vh;overflow:auto}` + 表头 sticky，面板内部各自滚动。
- 应用行第二行显示「bundle · 装于 YYYY-MM-DD · 最近使用 YYYY-MM-DD/没用过」，完整路径进 data-tip；卡片头部加排序（名称 / 最近使用 / 占用）与重新扫描。

**两个坑，别再踩**
1. 类名 `.cols/.col` 与柱状图已有的 `.col`（template.html:145）冲突，会把面板宽度压成内容宽度。已改成 `.pcols/.pcol`。
2. 用字符串切片改 template.html 的 JS 时，`old_end` 算错会整段删掉 402 行 JS（renderRank/setTab/tbCall 全没），页面表现为「HTML 在、数据空、tab 点不动」。恢复源是 `/tmp/tb_100_tip.html`（0.9.36 验收时的完整渲染快照，含正确 `const DATA = __DATA_JSON__;`）。改 template 后必须确认 `<script>` 第一行仍是 `const DATA = __DATA_JSON__;`，否则生成的 看板.html 只有 87KB、全站空白。

**验收**：`python3 验收/总验收.py` 全部通过。

## 0.9.43–0.9.55：软件监控页改单列 + 分页（2026-11-23）

**两栏被否**（用户：「我让你支持滚动，没让你两个卡片并列」）：并列把表格挤到 552px 宽，「后台进程 / 自启服务」列被截断还要横向拖。已改回单列。

**滚动只留一条**：`body.noscroll` 在软件监控页生效，整页不滚；只有 `#tabResident` 一个滚动容器（高度由 `fitResident()` 按视口实测，切页后 30ms 再量）。三层吸顶：`.rtoolbar` top:0 → `.sc .head` top:52px → `.iapp-h` top 由 JS 算 `52 + headHeight`。

**应用列表**：改成真表格六列 `minmax(260px,400px) 96px 96px 88px 72px 70px 1fr`——应用 / 装于 / 上次使用 / 占用 / 状态 / 操作，日期独立成列、13.5px 深色（原来是挤在名称下的 12.5px 灰字）。名称列不撑满，空白挪到最右，消除中间大留白。每页 12 个，底部 `‹ 上一页 第 X / Y 页 · 共 N 个 下一页 ›`，翻页后滚回列表顶部。

**踩过的坑**：`sec.offsetTop` 是相对 offsetParent 的，不能直接当容器 scrollTop；要用 `box.scrollTop += sec.getBoundingClientRect().top - box.getBoundingClientRect().top`。
