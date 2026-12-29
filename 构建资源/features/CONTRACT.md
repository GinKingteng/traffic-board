# 流光拾账 新功能模块开发契约

目标：在流光拾账（macOS 菜单栏 + WKWebView 看板，本地应用）中增加启动台、截图/长截图/标注/OCR、录屏、剪贴板、日历（农历+中国节假日/调休）、本地翻译、实时网速、软件级清理。
只做本地版本：不推送 git、不发布网站/GitHub。不要修改项目外的系统设置；不要删除用户文件；默认不启用自动联网。

## 目录与文件所有权
- 构建资源目录：`/Users/jianqingteng/Library/Application Support/流量看板/构建资源/`
- 每个模块只在自己的 `构建资源/features/<id>/` 下新增/修改文件；**禁止修改** `main.swift`、`template.html`、`monitor.py`、`构建安装包.py`、`i18n/`、`features/FeatureCore.swift`、`features/ModuleRegistry.swift`、`features/manifest.json`、其他模块目录。
- 每个模块的 Swift 文件会自动被编译（主代理会改构建脚本自动发现 `features/*/*.swift`），前端 JS/CSS 由 `features/manifest.json` 逐模块加载。
- 模块 id：`launcher`, `capture`, `recorder`, `clipboard`, `calendar`, `translate`, `netspeed`, `cleaner`。
- 必须实现的 Swift 入口：
  - 文件 `features/<id>/<Id>Module.swift`（如 `LauncherModule.swift`）
  - `final class <Id>Module: FeatureModule`，`static let shared = <Id>Module()`
  - 文件末尾顶层工厂函数：`func make<Id>Module() -> FeatureModule { <Id>Module.shared }`（如 `makeLauncherModule`、`makeCaptureModule`、`makeRecorderModule`、`makeClipboardModule`、`makeCalendarModule`、`makeTranslateModule`、`makeNetSpeedModule`、`makeCleanerModule`）
  - `func handle(action: String, params: [String: Any], reply: @escaping ([String: Any]) -> Void) -> Bool`：只处理自己前缀的动作（`launcher.*` 等），处理了返回 true 并稍后在主线程调用一次 `reply([...])`；不认识返回 false。响应建议包含 `ok: true/false` 与 `msg`。耗时操作放后台队列，完成后再 `DispatchQueue.main.async { reply(...) }`。
  - 可在 `startup()`/`shutdown()` 做全局监听（剪贴板/网速）；`reopenFromDock()` 在用户点 Dock 图标时被调用（启动台打开用）。
- `FeatureCore.swift` 已提供：`FeatureRouter.shared`、`featureDataDir(id)`（持久数据目录 `~/Library/Application Support/流量看板/feature_data/<id>/`）、`featureResourceDir(id)`（支持目录下 `features/<id>/`）。全局常量 `kSupport`、`kResDir`、`kPrefs`、`currentLanguage()` 可用。编译为 Swift 5，最低 macOS 12.0 (arm64)，必须兼容 `swiftc -typecheck -swift-version 5 -target arm64-apple-macos12.0`。较新 API 用 `@available` 保护。
- 可以读取 `main.swift` 的既有函数/变量（`showWindow()`、`tr()` 等）；如需通知主窗口/刷新，优先通过自己的前端 + 轮询/广播，避免改共享文件。

## 前端契约（JS/CSS）
- `features/manifest.json` 会加载你的 `<id>/<id>.js` 与 `<id>/<id>.css`。JS 必须调用一次：
```js
window.TBFeatures.register({
  id: 'capture',
  async mount(root, api) { /* 首次创建 DOM，root 是给你的容器元素 */ },
  async onShow() { /* 每次切到该页时调用，刷新/启动采集 */ },
  onHide() { /* 离开时暂停轮询/隐藏浮层，不要销毁 */ },
  onLanguage(lang) { /* 'zh' | 'en' 切换时重绘自己的文案 */ },
  settings: [
    // 可选：在设置页追加控件。label/desc 支持 {zh,en} 或函数 (api)=>({zh,en})
    { id:'xxx', label:{zh:'…', en:'…'}, desc:{zh:'…', en:'…'}, type:'toggle'|'number'|'select'|'text',
      default: false, min: 10, max: 5000, step: 10, options:[{value:'a',label:{zh:'',en:''}}],
      async get(api){ return ...; }, async set(value, api){ return ...; } }
  ]
});
```
- `api` 提供：`api.call(action, params)` → Promise，resolve 已解析的响应对象（原生 `tbCall` 的 Promise 包装）；`api.lang` → `'zh'|'en'`；`api.t(zh, en)` → 按当前语言返回；`api.toast(msg, isError)`；`api.confirm(msg, okText, cancelText)` → Promise<bool>；`api.featureDataDir` 不暴露；文件路径只通过原生动作获取/打开。
- 页签/工具箱：`launcher` 是顶层 Tab；其余 `kind: tool` 会出现在新增的「工具箱」页的侧栏/卡片里，由 host 统一创建容器并调用你的 `mount`。界面风格必须融入现有看板：蓝色渐变/白色卡片/圆角/无衬线字体、支持深色主题（用 CSS 变量或自查 `document.body` 类），禁止 emoji 装饰。
- 不要用 `document.write`；不要覆盖全局函数；切换语言时自己重绘文本（可用 `api.lang` + `api.t` 或自己字典）。
- 所有来自原生/用户/文件的字符串插入 DOM 必须转义/用 textContent；不要拼内联事件处理器；涉及 `innerHTML` 只放你自己生成的受控模板并转义数据。

## 视觉与产品要求
- 复用现有样式语言（蓝紫渐变标题、白卡片、小圆角、灰色说明文字、主按钮蓝色）；桌面 App 而非网页公文风；不留空的占位功能；所有动作必须有明确反馈（成功 toast/状态文字/错误原因）。
- 不要推送/发布；不新增外部统计；不写日志到仓库；临时测试文件放 `/tmp/<id>-*`。
- 用户高频功能要做扎实，低频功能可以简化，但不能做假按钮。每个模块至少做核心功能并在回复里写明：已实现、未实现/已知限制、如何手动验证。

## 构建与验证（主代理统一构建）
- 你只负责自己的模块文件，并尽量用 `swiftc -typecheck` 检查 Swift 语法（可把 `features/FeatureCore.swift` + 你的 Swift 文件 + 临时桩定义放一起检查）；JS 用 `node --check`。
- 如需构建验证，请先询问/等待主代理，因为共享构建脚本由主代理修改；不要运行 `构建安装包.py`（会重启用户正在用的 App）。
