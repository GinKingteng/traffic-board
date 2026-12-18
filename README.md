<div align="center">
  <img src="screenshots/icon.png" width="120" alt="流光拾账图标" />
  <h1>流光拾账</h1>
  <p>菜单栏里的流量、软件、文件，一处管完</p>
  <p>
    <a href="https://www.jianqingteng.com/qingtengfang/app/liuguang?c=gh"><b>官网下载（最新版）</b></a>
    ·
    <a href="https://github.com/GinKingteng/traffic-board/releases">历史版本</a>
    ·
    <a href="https://github.com/GinKingteng/traffic-board/issues">问题反馈</a>
  </p>
</div>

流光拾账是一个常驻 macOS 菜单栏的系统工具：看实时网速、查清是哪个应用在跑流量、管理后台进程与开机自启、彻底卸载软件、在局域网里和手机互传文件，还能调整省电与合盖设置。

界面支持简体中文与 English，可在「设置 → 语言与隐私」里切换，默认跟随系统语言，切换后立即生效并持久保存。

## 截图

![看板](screenshots/01-看板.png)
![软件监控](screenshots/02-软件监控.png)
![文件互传](screenshots/03-文件互传.png)
![省电与合盖](screenshots/04-省电与合盖.png)

## 功能

- **菜单栏实时速率**：上传、下载速度常驻菜单栏，不开窗口也知道网络在干什么。
- **流量拆到应用**：查看今日与本月的累计流量，以及是哪个应用在跑；回环与代理流量不重复计算，识别不了的部分单列为「未识别」，不估算。
- **后台残留看得见**：哪些软件退出后进程还在、哪些开机自启，集中在一张表里处理。
- **卸载先列清单**：删除前列出每一条路径，确认后才动手；系统自带应用不在卸载列表里。
- **扫码传文件**：同一 WiFi 下，手机或平板扫码用浏览器传文件，不装 App、不经云端；也可以开共享文件夹。
- **省电档位可回退**：温和、标准、彻底三档，改动前自动记录原设置，一键恢复。
- **双语界面**：简体中文 / English 随系统或手动切换；关于页、更新提示、错误提示同步双语。

## 下载与系统要求

- 最新版本：官网下载 → https://www.jianqingteng.com/qingtengfang/app/liuguang?c=gh
- 历史版本 / 备用下载：GitHub Releases → https://github.com/GinKingteng/traffic-board/releases
- 系统要求：macOS 12.0 及以上，Apple Silicon（M 系列）；仓库内提供 Intel 编译脚本。

## 隐私说明

- 流量只统计每个应用的进出字节数，不解析内容、不记录访问网址、不做用户画像。
- 流量与使用明细保存在本机，不上传服务器；仅匿名使用统计会发送下述轻量事件。
- 匿名使用统计（默认开启，可在「设置 → 语言与隐私」关闭）：仅在启动和退出时记录一条事件，发送应用版本、系统版本、平台/架构、界面语言、时区、随机安装 ID 及本次运行时长，用于了解大致使用规模；不采集流量明细、访问内容、文件路径、搜索词、文档内容、剪贴板、账号或 IP 地址。断网或发送失败时暂存在本机（最多 200 条、保留 30 天），联网后下次启动补报，同一事件不重复计数；关闭后立即清空待发送队列并停止采集。
- 检查更新只在手动点击「检查更新」时联网（`c=liuguang` 渠道参数）；菜单栏与看板不因检查更新后台联网；匿名使用统计按上一节说明独立发送。
- 官网下载入口按来源带渠道参数：GitHub README 使用 `c=gh`，App 内使用 `c=liuguang`。

## 从源码构建

构建脚本位于仓库根目录 `构建安装包.py`，源码在 `构建资源/`：

```bash
python3 构建安装包.py
```

需要 macOS、Xcode 命令行工具（`swiftc`）和 `hdiutil`。构建产物为本机 App 与桌面上的 DMG。签名材料不随仓库分发；未提供签名材料时脚本会使用临时签名。

## 反馈

- 使用问题与建议：请开 [Issue](https://github.com/GinKingteng/traffic-board/issues)
- 官网：https://www.jianqingteng.com/qingtengfang/?c=gh

## 许可

本仓库公开用于查看、构建与反馈；未附开源许可证，版权归作者所有。
