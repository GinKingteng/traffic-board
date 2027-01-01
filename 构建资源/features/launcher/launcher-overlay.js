/* 流光拾账 · 启动台（Launchpad 风格，全屏浮层）
   同一份核心逻辑同时用于全屏浮层（本文件，IS_TAB=false）与主窗口「启动台」页签（launcher.js，IS_TAB=true）。
   浮层原生通信：window.webkit.messageHandlers.launcherBridge.postMessage({ id, action, ...params })
   原生回调：window.__launcherCallback(id, base64Utf8Json)；页签走 host 的 api.call。 */
(function () {
  'use strict';

  var IS_TAB = false; // launcher.js 中为 true

  var SVG_NS = 'http://www.w3.org/2000/svg';
  var ICONS = {
    search: 'M10 2a8 8 0 1 0 4.9 14.32l4.39 4.39 1.42-1.42-4.39-4.39A8 8 0 0 0 10 2zm0 2a6 6 0 1 1 0 12 6 6 0 0 1 0-12z',
    folder: 'M3 5a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5z',
    expand: 'M4 9V4h5v2H6v3H4zm11-5h5v5h-2V6h-3V4zM4 15h2v3h3v2H4v-5zm14 0h2v5h-5v-2h3v-3z'
  };

  var api = null;
  var lang = 'zh';
  var root = null;
  var pageEl = null;
  var refs = {};
  var dragInfo = null, suppressClick = false;
  var visible = false;
  var overlayEntranceShown = false; // 浮层本次显示是否已播放入场（同一轮显示里重复 __launcherShow 不重播，避免闪一下）
  var mounted = false;
  var listenersBound = false;
  var pollTimer = null;
  var pendingTimers = [];
  var loadSeq = 0;
  var lastLoadSig = '';
  var openGuard = {};
  var ctxOpen = false;
  var ctxReturnEl = null;    // 右键菜单关闭后回到的原焦点
  var modalState = null;
  var modalReturnEl = null;  // 弹窗关闭后回到的原焦点
  var folderReturnEl = null; // 文件夹面板关闭后回到的文件夹图标
  var uninstalling = false;
  var creatingGroup = false;
  var toastTimer = null;
  var resizeTimer = null;
  var wheelAcc = 0;
  var searchRenderTimer = null;
  var wheelIdle = null;
  var wheelCooldownUntil = 0;
  var scrollSyncRAF = 0;
  var scrollSyncTimer = null;
  var forwardActive = false;
  var forwardIdle = null;
  var forwardStartLeft = 0;
  var forwardAcc = 0;
  var forwardSnapped = false;
  var lastWheelAt = 0;
  var lastSnapAt = 0;
  var programmaticTarget = null;
  var programmaticUntil = 0;
  // 2027-01-01 翻页重构任务 3：settleTo 进行中、commitScrollLeft 尚未提交的目标（内部状态 + 诊断；不参与 onScroll 守卫）
  var settleInFlightTarget = null;
  var settleCallCount = 0;       // settleTo 调用计数（诊断；测试断言「新路径是否被调用」）
  var legacyCallCount = 0;       // legacyStartTransformPaging 调用计数（诊断；hybrid=false 回退路径）
  var lastSettle = null;         // 最近一次 settleTo 的提交记录（诊断：target/ok/visualNow/got/tx0/dur）
  var snapRestoreTimer = null;
  var pagingToken = 0;
  var pagingTimer = null;
  // 2027-01-01 修复（48 号评审）：动画调度句柄 + 只读诊断计数（不改任何判定/视觉逻辑）
  var pagingRun = null;          // 当前 transform 动画的调度：{ token, target, delta, animMs, ended, onEnd, poll, hard, grace }
  var finishRetryCount = 0;      // finish 读回校验失败重试次数（诊断）
  var finishLast = null;         // 最近一次 finish 的读回记录（诊断：target/w/scrollWidth/before/afterWrite/txAtFinish）
  var cancelPagingCount = 0;     // cancelPagingToScroll 调用计数（诊断）
  var gestureEndCount = 0;       // __lpGestureEnd 进入计数（诊断）
  var finishAttempt = 0;         // 当前动画已做的失败重试次数（0..2；51 号核实：必须有上限，防持续失败无限重试/锁死）
  var PAGING_DEBUG_LOG = false;  // 诊断 console 开关：默认关闭（零字符串构造）；真机验收/排障经 __lpPagingDebugLog(true) 打开
  // ===== 方案 C：原生 NSEvent phase 闸门 + JS 单次 transform 收尾（默认关闭；打开前不改变既有行为）=====
  // 2026-12-31 用户要求启用方案 C：Launchpad 式立即翻页（原生跟手 + 松手立即收尾 180ms，不再被惯性拖长）。
  // 保留开关：__lpPagingHybrid(false) 仍可退回原生 scroll-snap。
  var HYBRID_PAGING_DEFAULT = true;
  var hybridPaging = HYBRID_PAGING_DEFAULT;
  var gestureActive = false;       // 横向手势进行中（WebKit 原生跟手滚动），页码/圆点暂停随 scrollLeft 同步
  var gestureBasePage = 0;         // 手势开始时的基准页
  var gestureStartLeft = 0;        // 手势开始时的 scrollLeft（松手位移 = 当前 scrollLeft - 它）
  var gestureStartTime = 0;        // 手势开始时刻（performance.now 单调时钟；53 号速度判据用）
  var lastPagingStateMsg = '';     // 最近一次上报原生的 pagingState 去重键
  var lastKeyEscapeAt = 0;
  var pending = new Map();
  var nextCallId = 1;

  var collator;
  try { collator = new Intl.Collator('zh-Hans-CN', { numeric: true, sensitivity: 'base' }); }
  catch (e) { collator = { compare: function (a, b) { return a < b ? -1 : (a > b ? 1 : 0); } }; }

  function resetModel() {
    return {
      apps: [],
      state: { groups: [], order: [], sortMode: 'name', recent: {} },
      search: '',
      page: 0,
      pages: 1,
      items: [],
      layout: { cols: 8, rows: 5, perPage: 40 },
      folderId: null,
      loaded: false,
      loading: false,
      error: '',
      busy: false,
      drag: null,
      lastLoadedAt: 0
    };
  }
  var model = resetModel();

  function t(zh, en) { return lang === 'en' ? en : zh; }

  // ---------- 原生桥 ----------
  window.__launcherCallback = function (id, b64) {
    var resolve = pending.get(id);
    if (!resolve) return;
    pending.delete(id);
    try {
      var bin = atob(b64);
      var bytes = new Uint8Array(bin.length);
      for (var i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
      var json = new TextDecoder('utf-8').decode(bytes);
      resolve(JSON.parse(json));
    } catch (e) {
      resolve({ ok: false, msg: '响应解析失败' });
    }
  };

  function bridgeAvailable() {
    if (api && typeof api.call === 'function') return true;
    if (IS_TAB) return false;
    return !!(window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.launcherBridge);
  }

  // 2027-01-01 翻页重构任务 0（仪表）：仅 JS 调试开关打开时，把翻页诊断经 launcherBridge 回传 native 落盘
  // （native 侧只在 LIUGUANG_LAUNCHER_DEBUG_LOG=1 时写 /tmp/launcher_click_debug.log）。默认关闭、零字符串构造。
  function pagingLog(text) {
    if (!PAGING_DEBUG_LOG) return;
    try {
      var h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.launcherBridge;
      if (h) h.postMessage({ action: 'pagingLog', text: String(text) });
    } catch (e) { /* ignore */ }
    try { if (window.console && console.log) console.log('[lpPaging] ' + text); } catch (e2) { /* ignore */ }
  }

  function call(action, params) {
    params = params || {};
    if (api && typeof api.call === 'function') {
      return Promise.resolve(api.call(action, params)).then(function (r) {
        return (r && typeof r === 'object') ? r : { ok: false, msg: t('原生返回为空', 'Empty native response') };
      }).catch(function (e) {
        return { ok: false, msg: t('调用失败：', 'Call failed: ') + ((e && e.message) ? e.message : String(e)) };
      });
    }
    return new Promise(function (resolve) {
      if (!bridgeAvailable()) { resolve({ ok: false, msg: t('原生桥不可用', 'Native bridge unavailable') }); return; }
      var id = nextCallId++;
      pending.set(id, resolve);
      var msg = { __rid: id, action: action };
      Object.keys(params).forEach(function (k) { msg[k] = params[k]; });
      try {
        window.webkit.messageHandlers.launcherBridge.postMessage(msg);
      } catch (e) {
        pending.delete(id);
        resolve({ ok: false, msg: t('原生桥调用失败：', 'Native bridge failed: ') + ((e && e.message) ? e.message : String(e)) });
      }
    });
  }

  // ---------- DOM 工具 ----------
  function h(tag, props) {
    var node = document.createElement(tag);
    if (props) {
      Object.keys(props).forEach(function (k) {
        var v = props[k];
        if (v === null || v === undefined || v === false) return;
        if (k === 'class') node.className = v;
        else if (k === 'text') node.textContent = v;
        else if (k === 'style') node.style.cssText = v;
        else if (k === 'dataset') { Object.keys(v).forEach(function (dk) { if (v[dk] !== null && v[dk] !== undefined) node.dataset[dk] = String(v[dk]); }); }
        else if (k === 'on' && v && typeof v === 'object') { Object.keys(v).forEach(function (evk) { node.addEventListener(evk, v[evk]); }); }
        else if (v === true) node.setAttribute(k, '');
        else node.setAttribute(k, String(v));
      });
    }
    for (var i = 2; i < arguments.length; i++) {
      var kid = arguments[i];
      if (kid === null || kid === undefined || kid === false) continue;
      if (Array.isArray(kid)) {
        kid.forEach(function (k2) { if (k2 !== null && k2 !== undefined && k2 !== false) node.append(k2.nodeType ? k2 : document.createTextNode(String(k2))); });
      } else {
        node.append(kid.nodeType ? kid : document.createTextNode(String(kid)));
      }
    }
    return node;
  }

  function svgIcon(name) {
    var svg = document.createElementNS(SVG_NS, 'svg');
    svg.setAttribute('viewBox', '0 0 24 24');
    svg.setAttribute('fill', 'currentColor');
    svg.setAttribute('aria-hidden', 'true');
    var p = document.createElementNS(SVG_NS, 'path');
    p.setAttribute('d', ICONS[name] || ICONS.folder);
    svg.appendChild(p);
    return svg;
  }

  function firstChar(name) {
    var s = String(name || '').trim();
    if (!s) return 'A';
    return Array.from(s)[0].toUpperCase();
  }

  function hueFor(name) {
    var str = String(name || ''), sum = 0;
    for (var i = 0; i < str.length; i++) sum = (sum * 31 + str.charCodeAt(i)) % 360;
    return sum;
  }

  function showToast(msg, isError) {
    if (!msg || !refs.toast) return;
    refs.toast.textContent = String(msg);
    refs.toast.classList.toggle('is-error', !!isError);
    refs.toast.classList.add('is-show');
    clearTimeout(toastTimer);
    toastTimer = setTimeout(function () { if (refs.toast) refs.toast.classList.remove('is-show'); }, isError ? 4000 : 2600);
  }

  // ---------- L-09 方案 A：启动台底部一次性非阻塞引导条（独立节点 + 独立函数） ----------
  // 条件：launchOSConflict && choice==nil。不拦截 Esc/点击/翻页、不主动 focus、不切 Space/不激活 App；
  // 选择后写 choice 并隐藏；这里不改任何翻页阈值/计时/finish 逻辑。
  var hotkeyGuideBusy = false;
  var hotkeyGuideSeq = 0;

  function hotkeyGuideEls() {
    return {
      box: document.getElementById('loHotkeyGuide'),
      text: document.getElementById('loHkGuideText'),
      use: document.getElementById('loHkGuideUse'),
      keep: document.getElementById('loHkGuideKeep')
    };
  }

  function positionHotkeyGuide() {
    var els = hotkeyGuideEls();
    if (!els.box) return;
    var inset = 90;
    try {
      if (root) {
        var v = parseFloat(getComputedStyle(root).getPropertyValue('--lo-inset-bottom'));
        if (isFinite(v) && v > 0) inset = v;
      }
    } catch (e) { /* ignore */ }
    els.box.style.bottom = (inset + 56) + 'px';
  }

  function updateHotkeyGuideTexts() {
    var els = hotkeyGuideEls();
    if (!els.box) return;
    if (els.text) els.text.textContent = t('⌥Space 可能被 LaunchOS 占用；可改用 ⌥⇧Space，或保留 ⌥Space（不再主动提示）。',
      '⌥Space may be taken by LaunchOS. Use ⌥⇧Space instead, or keep ⌥Space (we won\'t ask again).');
    if (els.use) els.use.textContent = t('改用 ⌥⇧Space', 'Use ⌥⇧Space instead');
    if (els.keep) els.keep.textContent = t('保留 ⌥Space', 'Keep ⌥Space');
  }

  function showHotkeyGuide() {
    var els = hotkeyGuideEls();
    if (!els.box) return;
    positionHotkeyGuide();
    updateHotkeyGuideTexts();
    els.box.hidden = false;
  }

  function hideHotkeyGuide() {
    var els = hotkeyGuideEls();
    if (els.box) els.box.hidden = true;
  }

  // 只读 hotkeys.get：launchOSConflict（绑定 ⌥Space 且 LaunchOS 运行）且 choice 未设置才显示。
  function refreshHotkeyGuide() {
    if (IS_TAB) return;
    var seq = ++hotkeyGuideSeq;
    if (!bridgeAvailable()) { hideHotkeyGuide(); return; }
    call('hotkeys.get', {}).then(function (r) {
      if (seq !== hotkeyGuideSeq) return; // 只采用最近一次查询结果
      var items = (r && Array.isArray(r.items)) ? r.items : [];
      var launcher = null;
      for (var i = 0; i < items.length; i++) {
        if (items[i] && items[i].id === 'launcher') { launcher = items[i]; break; }
      }
      var stillSpace = !!launcher && launcher.keyCode === 49 && launcher.modifiers === 2048;
      var conflict = !!(r && r.ok && r.launchOSConflict === true && stillSpace);
      var choice = (r && (r.launchOSChoice === 'kept' || r.launchOSChoice === 'switched')) ? r.launchOSChoice : '';
      if (conflict && !choice) showHotkeyGuide();
      else hideHotkeyGuide();
    }).catch(function () { hideHotkeyGuide(); });
  }

  // 用户明确点「改用」才改键：走同一个 hotkeys.set；只有 ok==true 才写 choice=switched。
  function useAlternativeHotkeyFromGuide() {
    if (hotkeyGuideBusy) return;
    hotkeyGuideBusy = true;
    call('hotkeys.set', { id: 'launcher', keyCode: 49, modifiers: 2560 }).then(function (r) {
      if (!(r && r.ok === true)) {
        showToast((r && r.msg) || t('快捷键未生效', 'Could not set shortcut'), true);
        return null;
      }
      return call('hotkeys.setLaunchOSChoice', { choice: 'switched' }).then(function (saved) {
        if (!(saved && saved.ok === true)) {
          showToast((saved && saved.msg) || t('快捷键已改，但选择未保存', 'Shortcut changed, but the choice was not saved'), true);
          refreshHotkeyGuide(); // 键已改、choice 未写：按最新绑定重新判定（引导条不再适用时隐藏）
          return;
        }
        hideHotkeyGuide();
        showToast(t('已改用 ⌥⇧Space', 'Now using ⌥⇧Space'), false);
      });
    }).catch(function () {
      showToast(t('快捷键未生效', 'Could not set shortcut'), true);
    }).then(function () { hotkeyGuideBusy = false; });
  }

  // 点「保留」写 kept，不改任何绑定；之后不再主动提示。
  function keepHotkeyConflictFromGuide() {
    if (hotkeyGuideBusy) return;
    hotkeyGuideBusy = true;
    call('hotkeys.setLaunchOSChoice', { choice: 'kept' }).then(function (r) {
      if (r && r.ok === true) {
        hideHotkeyGuide();
      } else {
        showToast((r && r.msg) || t('选择未保存', 'Could not save your choice'), true);
      }
    }).catch(function () {
      showToast(t('选择未保存', 'Could not save your choice'), true);
    }).then(function () { hotkeyGuideBusy = false; });
  }

  function bindHotkeyGuide() {
    if (IS_TAB) return;
    var els = hotkeyGuideEls();
    if (els.use) els.use.addEventListener('click', useAlternativeHotkeyFromGuide);
    if (els.keep) els.keep.addEventListener('click', keepHotkeyConflictFromGuide);
  }

  function focusSearch() {
    if (!refs.search) return;
    try { refs.search.focus({ preventScroll: true }); } catch (e) { try { refs.search.focus(); } catch (e2) { /* ignore */ } }
  }

  function focusSearchSoon() {
    focusSearch();
    setTimeout(focusSearch, 40);
  }

  // ---------- 模型工具 ----------
  function applyState(r) {
    var s = (r && r.state && typeof r.state === 'object') ? r.state : (r || {});
    var gs = Array.isArray(s.groups) ? s.groups : (Array.isArray(r && r.groups) ? r.groups : null);
    if (gs) {
      model.state.groups = gs.map(function (g) {
        return {
          id: String((g && g.id) || ''),
          name: String((g && g.name) || ''),
          apps: Array.isArray(g && g.apps) ? g.apps.filter(function (x) { return typeof x === 'string'; }) : []
        };
      }).filter(function (g) { return !!g.id; });
    }
    if (Array.isArray(s.order)) model.state.order = s.order.filter(function (x) { return typeof x === 'string'; });
    else if (Array.isArray(r && r.order)) model.state.order = r.order.filter(function (x) { return typeof x === 'string'; });
    if (typeof s.sortMode === 'string') model.state.sortMode = s.sortMode;
    if (s.recent && typeof s.recent === 'object') model.state.recent = s.recent;
    if (['name', 'recent', 'custom'].indexOf(model.state.sortMode) < 0) model.state.sortMode = 'name';
  }

  function appMap() {
    var m = new Map();
    model.apps.forEach(function (a) { if (a && a.path) m.set(a.path, a); });
    return m;
  }

  function appByPath(path) {
    if (!path) return null;
    for (var i = 0; i < model.apps.length; i++) if (model.apps[i].path === path) return model.apps[i];
    return null;
  }

  function groupById(gid) {
    if (!gid) return null;
    for (var i = 0; i < model.state.groups.length; i++) if (model.state.groups[i].id === gid) return model.state.groups[i];
    return null;
  }

  function groupContaining(path) {
    for (var i = 0; i < model.state.groups.length; i++) {
      if (model.state.groups[i].apps.indexOf(path) >= 0) return model.state.groups[i];
    }
    return null;
  }

  function groupApps(g) {
    if (!g) return [];
    var m = appMap();
    var out = [];
    g.apps.forEach(function (p) { var a = m.get(p); if (a) out.push(a); });
    return out;
  }

  function sortAll(list) {
    var st = model.state;
    var arr = list.slice();
    if (st.sortMode === 'recent') {
      arr.sort(function (a, b) {
        var ra = st.recent[a.path] || 0, rb = st.recent[b.path] || 0;
        if (ra !== rb) return rb - ra;
        return collator.compare(a.name, b.name) || (a.path < b.path ? -1 : 1);
      });
    } else if (st.sortMode === 'custom') {
      var idx = new Map();
      st.order.forEach(function (p, i) { if (!idx.has(p)) idx.set(p, i); });
      arr.sort(function (a, b) {
        var ia = idx.has(a.path) ? idx.get(a.path) : 1e9;
        var ib = idx.has(b.path) ? idx.get(b.path) : 1e9;
        if (ia !== ib) return ia - ib;
        return collator.compare(a.name, b.name) || (a.path < b.path ? -1 : 1);
      });
    } else {
      arr.sort(function (a, b) { return collator.compare(a.name, b.name) || (a.path < b.path ? -1 : 1); });
    }
    return arr;
  }

  function groupedPaths() {
    var out = {};
    model.state.groups.forEach(function (g) {
      g.apps.forEach(function (p) { if (!(p in out)) out[p] = g.id; });
    });
    return out;
  }

  // 主网格的自定义顺序里，应用和文件夹共用一条序列；文件夹用 #g:<id> 记录。
  function folderToken(id) { return '#g:' + id; }
  function isFolderToken(t) { return typeof t === 'string' && t.indexOf('#g:') === 0; }
  function folderIdFromToken(t) { return t.slice(3); }
  function mainTokens() {
    // 整理（移出文件夹/新建文件夹等）必须基于完整主网格顺序，不能被搜索过滤后的空列表覆盖。
    // 以前搜索态返回 []，右键「移出文件夹/新建文件夹并移入」会把自定义顺序写没。
    var savedSearch = model.search;
    model.search = '';
    var built = buildItems();
    model.search = savedSearch;
    return built.map(function (it) {
      if (it.kind === 'folder') return folderToken(it.group.id);
      if (it.kind === 'spacer') return '#s';
      return it.app.path;
    });
  }

  function matchesQuery(app, q) {
    return ((app.name || '') + ' ' + (app.bundleId || '') + ' ' + (app.path || '')).toLowerCase().indexOf(q) >= 0;
  }

  // 网格内容：应用（不在文件夹里的）+ 文件夹（分组）排在末尾；搜索时跨页过滤全部应用与文件夹。
  function buildItems() {
    var q = model.search.trim().toLowerCase();
    if (q) {
      var found = sortAll(model.apps.filter(function (a) { return matchesQuery(a, q); }));
      var fg = model.state.groups.filter(function (g) { return String(g.name || '').toLowerCase().indexOf(q) >= 0; });
      return found.map(function (a) { return { kind: 'app', app: a }; })
        .concat(fg.map(function (g) { return { kind: 'folder', group: g }; }));
    }
    var gp = groupedPaths();
    var mainApps = model.apps.filter(function (a) { return !gp[a.path]; });
    if (model.state.sortMode === 'custom') {
      // 自定义顺序：按 order 里的应用/文件夹标记依次排；没在 order 里的应用按名称补在后面，缺标记的文件夹最后补。
      var items = [];
      var usedApps = {}, usedGroups = {};
      var byPath = {};
      mainApps.forEach(function (a) { byPath[a.path] = a; });
      // 兼容旧数据：没有 #g 标记的文件夹，按成员应用在原顺序里最靠前的那个位置放回主网格，
      // 不再一律堆到最后。新数据会直接带 #g 标记。
      var orderIndex = {}, tokenGroups = {};
      model.state.order.forEach(function (tok, i) {
        if (orderIndex[tok] === undefined) orderIndex[tok] = i;
        if (isFolderToken(tok)) tokenGroups[folderIdFromToken(tok)] = true;
      });
      var implicitAt = {};
      model.state.groups.forEach(function (g) {
        if (tokenGroups[g.id]) return;
        var best = -1;
        g.apps.forEach(function (p) {
          var i = orderIndex[p];
          if (i !== undefined && (best < 0 || i < best)) best = i;
        });
        if (best >= 0) {
          if (!implicitAt[best]) implicitAt[best] = [];
          implicitAt[best].push(g);
        }
      });
      model.state.order.forEach(function (tok, i) {
        if (implicitAt[i]) implicitAt[i].forEach(function (g) {
          if (!usedGroups[g.id]) { usedGroups[g.id] = true; items.push({ kind: 'folder', group: g }); }
        });
        if (tok === '#s') {
          // 不可见占位：迁移来的布局用它保留原来的分页断点
          items.push({ kind: 'spacer' });
        } else if (isFolderToken(tok)) {
          var gid = folderIdFromToken(tok);
          var g = groupById(gid);
          if (g && !usedGroups[gid]) { usedGroups[gid] = true; items.push({ kind: 'folder', group: g }); }
        } else {
          var a = byPath[tok];
          if (a && !usedApps[tok]) { usedApps[tok] = true; items.push({ kind: 'app', app: a }); }
        }
      });
      mainApps.filter(function (a) { return !usedApps[a.path]; })
        .sort(function (a, b) { return collator.compare(a.name, b.name) || (a.path < b.path ? -1 : 1); })
        .forEach(function (a) { items.push({ kind: 'app', app: a }); });
      model.state.groups.forEach(function (g) {
        if (!usedGroups[g.id]) items.push({ kind: 'folder', group: g });
      });
      return items;
    }
    var sorted = sortAll(mainApps);
    var items2 = sorted.map(function (a) { return { kind: 'app', app: a }; });
    model.state.groups.forEach(function (g) { items2.push({ kind: 'folder', group: g }); });
    return items2;
  }

  function mainAppPaths() {
    var gp = groupedPaths();
    return sortAll(model.apps.filter(function (a) { return !gp[a.path]; })).map(function (a) { return a.path; });
  }

  function signature(apps, state) {
    try {
      return JSON.stringify({
        a: apps.map(function (a) {
          return [a.path, a.name, a.version || '', a.running ? 1 : 0, a.uninstallable ? 1 : 0, a.system ? 1 : 0, a.icon ? a.icon.length : 0];
        }),
        s: state,
        l: lang
      });
    } catch (e) { return '' + Date.now(); }
  }

  function genGroupId() {
    return 'g_' + Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
  }

  function validateGroupName(val, excludeId) {
    if (!val) return t('文件夹名称不能为空', 'Folder name cannot be empty');
    if (Array.from(val).length > 40) return t('名称最多 40 个字', 'Name must be at most 40 characters');
    var low = val.toLowerCase();
    var dup = model.state.groups.some(function (g) {
      return g.id !== excludeId && String(g.name || '').trim().toLowerCase() === low;
    });
    if (dup) return t('已有同名文件夹，请换一个名称', 'A folder with this name already exists');
    return '';
  }

  // ---------- 骨架 ----------
  function buildSkeleton() {
    refs.searchIco = svgIcon('search');
    refs.searchIco.setAttribute('class', 'lp-search-ico');
    refs.search = h('input', {
      class: 'lp-search', id: IS_TAB ? 'lchSearch' : 'loSearch', type: 'search',
      autocomplete: 'off', spellcheck: 'false', placeholder: '', 'aria-label': ''
    });
    refs.searchClear = h('button', {
      class: 'lp-search-clear', type: 'button', 'data-act': 'clearSearch',
      hidden: true, title: '', 'aria-label': ''
    }, '×');
    refs.searchbar = h('div', { class: 'lp-searchbar' }, refs.searchIco, refs.search, refs.searchClear);
    var topKids = [refs.searchbar];
    if (IS_TAB) {
      refs.overlayBtn = h('button', {
        class: 'lp-glass-btn', type: 'button', 'data-act': 'overlayOpen', title: '', 'aria-label': ''
      }, svgIcon('expand'));
      topKids.push(refs.overlayBtn);
    }
    refs.top = h('header', { class: 'lp-top' }, topKids);

    refs.track = h('div', { class: 'lp-track' });
    refs.viewport = h('div', { class: 'lp-viewport' + (hybridPaging ? ' lp-hybrid-paging' : '') }, refs.track);
    refs.empty = h('div', { class: 'lp-empty', hidden: true });
    refs.loadingText = h('span', { class: 'lp-loading-text', text: '' });
    refs.loading = h('div', { class: 'lp-loading', hidden: true }, h('span', { class: 'lp-spinner' }), refs.loadingText);
    refs.stage = h('main', { class: 'lp-stage' }, refs.viewport, refs.empty, refs.loading);
    refs.dots = h('nav', { class: 'lp-dots', 'aria-label': '' });

    refs.folderMask = h('div', { class: 'lp-folder-mask' });
    refs.folderPanel = h('div', { class: 'lp-folder-panel', role: 'dialog', 'aria-modal': 'true', tabindex: '-1' });
    refs.folderLayer = h('div', { class: 'lp-folder-layer', hidden: true }, refs.folderMask, refs.folderPanel);

    refs.ctx = h('div', { class: 'lp-ctx', role: 'menu', tabindex: '-1', hidden: true });

    refs.modalTitle = h('div', { class: 'lp-modal-title', id: 'lpModalTitle' });
    refs.modalDesc = h('div', { class: 'lp-modal-desc', id: 'lpModalDesc' });
    refs.modalInput = h('input', { class: 'lp-input', type: 'text', maxlength: '40', autocomplete: 'off', spellcheck: 'false', 'aria-label': t('输入', 'Input') });
    refs.modalErr = h('div', { class: 'lp-modal-err', role: 'alert' });
    refs.modalCancel = h('button', { class: 'lp-btn lp-btn-ghost', type: 'button', 'data-act': 'modalCancel', text: t('取消', 'Cancel') });
    refs.modalOk = h('button', { class: 'lp-btn lp-btn-primary', type: 'button', 'data-act': 'modalOk', text: t('确定', 'OK') });
    refs.modalBox = h('div', { class: 'lp-modal-box', role: 'dialog', 'aria-modal': 'true', tabindex: '-1', 'aria-labelledby': 'lpModalTitle', 'aria-describedby': 'lpModalDesc' },
      refs.modalTitle, refs.modalDesc, refs.modalInput, refs.modalErr,
      h('div', { class: 'lp-modal-actions' }, refs.modalCancel, refs.modalOk)
    );
    refs.modal = h('div', { class: 'lp-modal', hidden: true },
      h('div', { class: 'lp-modal-mask', 'data-act': 'modalMask' }), refs.modalBox
    );

    refs.toast = h('div', { class: 'lp-toast', role: 'status', 'aria-live': 'polite' });

    root.replaceChildren(refs.top, refs.stage, refs.dots, refs.folderLayer, refs.ctx, refs.modal, refs.toast);
  }

  function applyTexts() {
    if (!refs.search) return;
    refs.search.placeholder = t('搜索应用', 'Search apps');
    refs.search.setAttribute('aria-label', t('搜索应用', 'Search apps'));
    refs.searchClear.title = t('清空搜索', 'Clear search');
    refs.searchClear.setAttribute('aria-label', t('清空搜索', 'Clear search'));
    refs.dots.setAttribute('aria-label', t('页面', 'Pages'));
    if (refs.overlayBtn) {
      refs.overlayBtn.title = t('全屏启动台', 'Open full-screen Launcher');
      refs.overlayBtn.setAttribute('aria-label', t('全屏启动台', 'Open full-screen Launcher'));
    }
    // 列表加载后语言可能由 zh 切到 en：若底部冲突引导条正在显示，同步其文案（不改变显示条件）。
    var guideEl = document.getElementById('loHotkeyGuide');
    if (guideEl && !guideEl.hidden) updateHotkeyGuideTexts();
  }

  function renderEmpty(q) {
    refs.empty.replaceChildren();
    if (model.error && !model.loaded) {
      refs.empty.appendChild(h('div', { class: 'lp-empty-title', text: t('无法读取应用列表', 'Couldn\'t load apps') }));
      refs.empty.appendChild(h('div', { class: 'lp-empty-sub', text: model.error }));
      refs.empty.appendChild(h('button', { class: 'lp-btn', type: 'button', 'data-act': 'retry', text: t('重试', 'Retry') }));
    } else if (q) {
      refs.empty.appendChild(h('div', { class: 'lp-empty-title', text: t('没有找到“' + q + '”', 'No results for "' + q + '"') }));
      refs.empty.appendChild(h('div', { class: 'lp-empty-sub', text: t('试试更短的关键词，或按 Esc 清空搜索', 'Try a shorter keyword, or press Esc to clear the search') }));
    } else {
      refs.empty.appendChild(h('div', { class: 'lp-empty-title', text: t('没有找到应用', 'No apps found') }));
      refs.empty.appendChild(h('div', { class: 'lp-empty-sub', text: t('启动台会读取 /Applications、~/Applications、/System/Applications（最多两层子目录）里的有效 .app；如果这里为空，请确认这些位置有应用，损坏或重复的包不会收录。', 'The Launcher scans /Applications, ~/Applications and /System/Applications (up to two folder levels) for valid .app bundles. If this is empty, make sure apps exist there; damaged or duplicate bundles are skipped.') }));
      refs.empty.appendChild(h('button', { class: 'lp-btn', type: 'button', 'data-act': 'retry', text: t('重新读取', 'Reload') }));
    }
  }

  function appCell(app, scope, gid) {
    // 提示只挂在图标盒/名称上：单元格空白处不再出现 tooltip（命中区只认图标+名称）
    var box = h('div', { class: 'lp-icon-box', title: app.name });
    if (app.icon) {
      var img = h('img', { class: 'lp-icon', alt: '', draggable: 'false', decoding: 'async' });
      img.src = app.icon;
      box.appendChild(img);
    } else {
      box.appendChild(h('div', {
        class: 'lp-icon lp-icon-fallback', style: '--lp-h:' + hueFor(app.name), 'aria-hidden': 'true',
        text: firstChar(app.name)
      }));
    }
    if (app.running) box.appendChild(h('span', { class: 'lp-run-dot' }));
    var props = {
      class: 'lp-cell lp-app-cell', role: 'button', tabindex: '-1',
      'data-kind': 'app', 'data-path': app.path, 'data-scope': scope || 'main',
      // 分隔符也随语言：英文下用 ", "，不能用中文全角逗号。
      'aria-label': app.name + (app.running ? t('，', ', ') + t('运行中', 'running') : '')
    };
    if (gid) props['data-gid'] = gid;
    return h('div', props, box, h('div', { class: 'lp-name', text: app.name, title: app.name }));
  }

  function folderCell(group) {
    var apps = groupApps(group);
    var tile = h('div', { class: 'lp-folder-tile' + (apps.length ? '' : ' lp-folder-tile--empty') });
    if (apps.length === 0) {
      tile.appendChild(svgIcon('folder'));
      tile.firstChild.setAttribute('class', 'lp-folder-glyph');
    } else {
      apps.slice(0, 9).forEach(function (a) {
        var mini = h('div', { class: 'lp-folder-mini' });
        if (a.icon) {
          var im = h('img', { alt: '', draggable: 'false', decoding: 'async' });
          im.src = a.icon;
          mini.appendChild(im);
        } else {
          mini.appendChild(h('div', { class: 'lp-folder-mini-fallback', style: '--lp-h:' + hueFor(a.name), text: firstChar(a.name) }));
        }
        tile.appendChild(mini);
      });
    }
    var box = h('div', { class: 'lp-icon-box lp-icon-box--folder', title: group.name }, tile);
    return h('div', {
      class: 'lp-cell lp-folder-cell', role: 'button', tabindex: '-1',
      'data-kind': 'folder', 'data-gid': group.id,
      'aria-label': t('文件夹 ', 'Folder ') + group.name + t('，', ', ') + apps.length + t(' 款应用', ' apps')
    }, box, h('div', { class: 'lp-name', text: group.name, title: group.name }));
  }

  function buildDots(pages) {
    var frag = document.createDocumentFragment();
    for (var i = 0; i < pages; i++) {
      frag.appendChild(h('button', {
        class: 'lp-dot' + (i === model.page ? ' is-active' : ''),
        type: 'button', 'data-act': 'page', 'data-page': String(i),
        'aria-label': (i + 1) + ' / ' + pages,
        'aria-current': i === model.page ? 'page' : null
      }));
    }
    refs.dots.replaceChildren(frag);
  }

  function prefersReducedMotion() {
    try { return !!(window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches); }
    catch (e) { return false; }
  }

  function syncDots() {
    if (!refs.dots) return;
    Array.prototype.forEach.call(refs.dots.children, function (dot, i) {
      var on = i === model.page;
      dot.classList.toggle('is-active', on);
      dot.setAttribute('aria-current', on ? 'page' : 'false');
    });
  }

  // 翻页完全交给 .lp-viewport 的原生横向滚动（scroll-snap）。这里只在代码发起翻页时滚动到目标页。
  // 程序化平滑滚动期间暂关 scroll-snap，避免多页 scrollTo 途中被吸附点截住。
  function clearProgrammatic() {
    cancelForwardScroll();
    gestureActive = false;
    var wasPaging = programmaticTarget != null;
    programmaticTarget = null;
    programmaticUntil = 0;
    pagingToken++;
    if (snapRestoreTimer) { clearTimeout(snapRestoreTimer); snapRestoreTimer = null; }
    stopPagingRun();
    if (refs.track) {
      refs.track.style.transition = '';
      refs.track.style.transform = '';
      refs.track.style.willChange = '';
    }
    if (refs.viewport) refs.viewport.classList.remove('is-paging');
    if (wasPaging || hybridPaging) reportPagingState();
  }

  // 2027-01-01 修复（48 号评审 4.1/4.2）：停掉当前 transform 动画的所有调度（轮询/硬上限/transitionend 监听）。
  // pagingTimer 仍作「动画中」标志（applyScrollSync 与 __lpPagingDebug.paging 依赖它）。
  function stopPagingRun() {
    var run = pagingRun;
    if (pagingTimer) { clearTimeout(pagingTimer); pagingTimer = null; }
    if (run) {
      if (run.poll) { clearTimeout(run.poll); run.poll = null; }
      if (run.hard) { clearTimeout(run.hard); run.hard = null; }
      if (run.grace) { clearTimeout(run.grace); run.grace = null; }
      if (run.onEnd && refs.track) {
        try { refs.track.removeEventListener('transitionend', run.onEnd); } catch (e) { /* ignore */ }
      }
      run.onEnd = null;
      run.ended = true;
    }
    pagingRun = null;
    pagingTimer = null;
  }

  // 读 .lp-track 当前 transform 的 X 位移（matrix/matrix3d 第 5/13 项；无 transform 时为 0）
  function readTrackTx(track) {
    var tx = 0;
    try {
      var m = window.getComputedStyle(track).transform;
      if (m && m !== 'none') {
        if (m.indexOf('matrix3d') === 0) {
          var a3 = m.replace('matrix3d(', '').replace(')', '').split(',');
          tx = parseFloat(a3[12]) || 0;
        } else if (m.indexOf('matrix') === 0) {
          var a2 = m.replace('matrix(', '').replace(')', '').split(',');
          tx = parseFloat(a2[4]) || 0;
        }
      }
    } catch (e) { tx = 0; }
    return tx;
  }

  // 2027-01-01 翻页重构任务 3（v3 C2）：把旧 finishPaging 的「提交」拆成不发任何状态的事务函数：
  //   先清 transform 并强制布局（解除它对滚动溢出范围的收缩 → 写目标值不被 clamp，LP-02）→ 写 vp.scrollLeft=target*w →
  //   读回 |got-target*w|≤1 → 失败最多重试 2 次（每次 16ms 后重来）。期间不写 model.page、不 syncDots、不改
  //   programmaticTarget、不 report、不 stopPagingRun。返回 {ok, got, attempts}；被新的 settle/Begin 打断时 aborted:true。
  // 诊断 finishLast 保留（token/target/w/left/scrollWidth/before/afterWrite/txAtFinish/retry/attempt/aborted）。
  function commitScrollLeft(target, cb, tokenArg) {
    var vp = refs.viewport, track = refs.track;
    if (!vp || !track) { if (cb) cb({ ok: false, got: 0, attempts: 0, aborted: true }); return; }
    var w = vp.clientWidth || 0;
    var left = target * w;
    var token = (typeof tokenArg === 'number') ? tokenArg : pagingToken;
    var attempt = 0;
    var before = vp.scrollLeft;
    var txAtStart = readTrackTx(track);
    function tryWrite() {
      if (token !== pagingToken) {
        if (finishLast) finishLast.aborted = true;
        if (cb) cb({ ok: false, got: vp.scrollLeft, attempts: attempt, aborted: true });
        return;
      }
      // ① 先清 transform（解除对可滚范围的收缩）并强制重算几何：必须在写 scrollLeft 之前（47/48 号根因）
      track.style.transition = 'none';
      track.style.transform = '';
      void vp.scrollWidth;
      // ② 再交还 scrollLeft，并读回校验（LP-02：读回 ≤1px 才算到位）
      vp.scrollLeft = left;
      var got = vp.scrollLeft;
      finishLast = { ts: Date.now(), token: token, target: target, w: w, left: left, scrollWidth: vp.scrollWidth, before: before, afterWrite: got, txAtFinish: txAtStart, retry: finishRetryCount, attempt: attempt };
      if (PAGING_DEBUG_LOG) {
        pagingLog('commit target=' + target + ' w=' + w + ' left=' + left + ' scrollWidth=' + vp.scrollWidth +
          ' before=' + before + ' got=' + got + ' attempt=' + attempt + ' txBefore=' + txAtStart + ' retry=' + finishRetryCount);
      }
      if (Math.abs(got - left) > 1) {
        finishRetryCount++;
        finishLast.retry = finishRetryCount;
        finishLast.attempt = attempt;
        if (PAGING_DEBUG_LOG) pagingLog('settle fail readback target=' + target + ' want=' + left + ' got=' + got + ' retry=' + finishRetryCount + ' attempt=' + attempt);
        // 51 号核实（必改）：重试必须有上限。最多重试 2 次；等待期间不提交、不发状态。
        if (attempt < 2) {
          attempt++;
          finishAttempt = attempt;
          finishLast.attempt = attempt;
          pagingTimer = setTimeout(tryWrite, 16);
          return;
        }
        finishLast.aborted = true;
        finishLast.attempt = attempt;
        if (PAGING_DEBUG_LOG) pagingLog('settle fail aborted target=' + target + ' got=' + got + ' want=' + left + ' attempts=' + attempt + ' retry=' + finishRetryCount);
        if (cb) cb({ ok: false, got: got, attempts: attempt });
        return;
      }
      if (cb) cb({ ok: true, got: got, attempts: attempt });
    }
    tryWrite();
  }

  // 2027-01-01 翻页重构任务 3（v3 C2/C4）：旧 finishPaging 改名 legacyFinishPaging，仅 __lpPagingHybrid(false) 回退与旧测试使用；
  // 内部改用 commitScrollLeft（读回/重试/到位才 finish 的 LP-02 语义保留），成功/失败清理保持旧行为，不再自行写 scrollLeft。
  function legacyFinishPaging(token, target) {
    if (token !== pagingToken) return;
    var vp = refs.viewport, track = refs.track;
    if (!vp || !track) return;
    commitScrollLeft(target, function (res) {
      if (token !== pagingToken) return;   // 已被新的动画/收尾接管
      if (!res || !res.ok) {
        // 达到重试上限（2 次）仍失败：放弃 target，按当前 scrollLeft 对齐页码/圆点并释放锁（不无限重试、不锁死手势）
        if (finishLast) { finishLast.aborted = true; finishLast.attempt = finishAttempt; }
        if (PAGING_DEBUG_LOG) pagingLog('legacy finish aborted target=' + target + ' scrollLeft=' + vp.scrollLeft + ' w=' + (vp.clientWidth || 0) + ' attempt=' + finishAttempt);
        track.style.transition = '';
        track.style.transform = '';
        track.style.willChange = '';
        vp.classList.remove('is-paging');
        programmaticTarget = null;
        programmaticUntil = 0;
        stopPagingRun();
        forwardActive = false;
        forwardSnapped = false;
        if (forwardIdle) { clearTimeout(forwardIdle); forwardIdle = null; }
        vp.classList.remove('is-forwarding');
        syncPageFromScroll();   // 按当前 scrollLeft 就近页对齐（model.page 以实际位置为准）
        syncDots();
        reportPagingState();
        return;
      }
      // ③ 校验通过，才结束动画状态（到位才 finish，旧语义）
      track.style.transition = '';
      track.style.transform = '';
      track.style.willChange = '';
      vp.classList.remove('is-paging');
      programmaticTarget = null;
      programmaticUntil = 0;
      stopPagingRun();
      // 2026-12-31 17:44 实测「往左滑一页就翻不动了」：吸附后若一直保持 forwardActive&&forwardSnapped，
      // 后续惯性事件被无限忽略（惯性可能持续 1–2 秒，用户紧接着再滑也被吞）。动画一结束就复位手势状态。
      forwardActive = false;
      forwardSnapped = false;
      if (forwardIdle) { clearTimeout(forwardIdle); forwardIdle = null; }
      vp.classList.remove('is-forwarding');
      syncPageFromScroll();
      syncDots();
      reportPagingState();
      if (PAGING_DEBUG_LOG) pagingLog('legacy finish ok target=' + target + ' got=' + res.got + ' attempts=' + res.attempts);
    }, token);
  }

  // 2027-01-01 修复（48 号评审 4.2）：到位才 finish —— transitionend + 每 16ms 读 tx 校验 + 硬上限 animMs+400。
  // 2027-01-01 翻页重构任务 3（C4）：改名为 legacyStartTransformPaging，只在 __lpPagingHybrid(false) 回退路径使用
  // （hybrid=true 的手势/程序化全部走 settleTo 残差收尾）。时长/曲线/到位判定保持原样；finish 改调 legacyFinishPaging。
  function legacyStartTransformPaging(target, durationMs) {
    var animMs = (typeof durationMs === 'number' && durationMs > 0) ? durationMs : 240;
    var vp = refs.viewport, track = refs.track;
    if (!vp || !track) return false;
    var w = vp.clientWidth || 0;
    if (!w) return false;
    var left = target * w;
    var from = vp.scrollLeft;
    if (Math.abs(from - left) <= 1) return false;
    legacyCallCount++;
    stopPagingRun();
    finishAttempt = 0;         // 新一次动画：重试计数归零
    pagingToken++;
    var token = pagingToken;
    programmaticTarget = target;
    programmaticUntil = Date.now() + 900;
    gestureActive = false;
    reportPagingState();
    vp.classList.add('is-paging');
    var delta = from - left;   // 视觉位置 = scrollLeft - tx；从 from 到 left，需要 tx 从 0 到 from-left
    track.style.willChange = 'transform';
    track.style.transition = 'none';
    track.style.transform = 'translate3d(0px,0,0)';
    void track.offsetWidth;
    track.style.transition = 'transform ' + animMs + 'ms cubic-bezier(.2,.78,.22,1)';
    track.style.transform = 'translate3d(' + delta + 'px,0,0)';
    var run = { token: token, target: target, delta: delta, animMs: animMs, ended: false, onEnd: null, poll: null, hard: null, grace: null };
    pagingRun = run;
    // 到位判定：tx 与 delta 差 <= 0.5px 才算到位，通过才调 finishPaging（不在过渡未到位时清 transform）
    var check = function () {
      if (run.ended || token !== pagingToken || pagingRun !== run) return true;
      var tx = readTrackTx(track);
      if (Math.abs(tx - delta) > 0.5) return false;
      run.ended = true;
      legacyFinishPaging(token, target);
      return true;
    };
    var onEnd = function (e) {
      if (e && e.target && e.target !== track) return;
      if (e && e.propertyName && e.propertyName !== 'transform') return;
      check();
    };
    run.onEnd = onEnd;
    try { track.addEventListener('transitionend', onEnd); } catch (e) { /* ignore */ }
    var poll = function () {
      if (run.ended || token !== pagingToken || pagingRun !== run) return;
      if (check()) return;
      run.poll = setTimeout(poll, 16);
      pagingTimer = run.poll;
    };
    run.poll = setTimeout(poll, 16);
    pagingTimer = run.poll;
    var hard = function () {
      if (run.ended || token !== pagingToken || pagingRun !== run) return;
      // 硬上限到点仍未到位：先在下一帧把 tx 直接补到 delta 再 finish（避免「中途清」）
      var applied = false;
      var apply = function () {
        if (applied || run.ended || token !== pagingToken || pagingRun !== run) return;
        applied = true;
        if (run.grace) { clearTimeout(run.grace); run.grace = null; }
        track.style.transition = 'none';
        track.style.transform = 'translate3d(' + delta + 'px,0,0)';
        void track.offsetWidth;
        run.ended = true;
        legacyFinishPaging(token, target);
      };
      if (typeof requestAnimationFrame === 'function') {
        requestAnimationFrame(apply);
        run.grace = setTimeout(apply, 34);   // 离屏/后台 rAF 不跑时的一帧兜底（否则离屏测试永远等不到）
      } else { apply(); }
    };
    run.hard = setTimeout(hard, animMs + 400);
    syncDots();
    return true;
  }

  /// 新手势打断程序化翻页：把当前 transform 对应的「视觉位置」写回 scrollLeft，再从那里继续原生滚动。
  function cancelPagingToScroll() {
    if (programmaticTarget == null) return;
    cancelPagingCount++;
    var vp = refs.viewport, track = refs.track;
    if (!vp || !track) { clearProgrammatic(); return; }
    var tx = 0;
    try {
      var m = window.getComputedStyle(track).transform;
      if (m && m !== 'none') {
        if (m.indexOf('matrix3d') === 0) {
          var a3 = m.replace('matrix3d(', '').replace(')', '').split(',');
          tx = parseFloat(a3[12]) || 0;
        } else if (m.indexOf('matrix') === 0) {
          var a2 = m.replace('matrix(', '').replace(')', '').split(',');
          tx = parseFloat(a2[4]) || 0;
        }
      }
    } catch (e) { tx = 0; }
    var visual = vp.scrollLeft - tx;
    clearProgrammatic();
    vp.scrollLeft = Math.max(0, visual);
    syncPageFromScroll();
  }

  function syncPageFromScroll() {
    var vp = refs.viewport;
    if (!vp || vp.hidden) return;
    // 2027-01-01 翻页重构任务 3（onScroll 守卫）：手势跟手 / 收尾（提交或残差动画，programmaticTarget 非空）期间
    // 绝不写 model.page；显式收尾与失败对齐都在清锁之后再调用这里。只在两者都空闲时按 scrollLeft 同步。
    if (gestureActive || programmaticTarget != null) return;
    var w = vp.clientWidth || 0;
    if (!w) return;
    var pages = model.pages || 1;
    var p = Math.max(0, Math.min(pages - 1, Math.round(vp.scrollLeft / w)));
    if (p !== model.page) { model.page = p; syncDots(); }
  }

  function applyPageTransform(opts) {
    var vp = refs.viewport;
    if (!vp) { syncDots(); return; }
    var smooth = !!(opts && opts.smooth) && !prefersReducedMotion();
    if (smooth) {
      // 2027-01-01 翻页重构任务 3（C4）：hybrid=true 程序化（圆点/方向键/搜索/垂直滚轮）走 settleTo(240ms)；
      // hybrid=false 完整回退旧 startTransformPaging/finishPaging（legacy 240ms transform 收尾 + scroll-snap）。
      if (hybridPaging) { if (settleTo(model.page, 240)) return; }
      else if (legacyStartTransformPaging(model.page)) { return; }
    }
    clearProgrammatic();
    var left = model.page * (vp.clientWidth || 0);
    if (Math.abs(vp.scrollLeft - left) > 1) vp.scrollLeft = left;
    syncDots();
  }

  function setPage(p) {
    var pages = model.pages || 1;
    p = Math.max(0, Math.min(pages - 1, p));
    if (p === model.page) { applyPageTransform(); return false; }
    model.page = p;
    applyPageTransform({ smooth: true });
    return true;
  }

  function turnPage(dir) {
    if (model.folderId) return false;
    return setPage(model.page + dir);
  }

  // ---------- 方案 C：混合模式（原生跟手 + 单次收尾）状态机（默认关闭） ----------
  function pagingEnabledNow() {
    return hybridPaging && !IS_TAB && visible && !!refs.viewport &&
      !model.folderId && !modalState && !ctxOpen && (model.pages || 1) > 1;
  }

  // 把「是否分页 / 是否锁定 / 目标页」上报原生（launcherBridge.pagingState）。原生只缓存，不反向阻塞。
  function postPagingState() {
    var locked = programmaticTarget != null;
    var payload = { action: 'pagingState', enabled: pagingEnabledNow(), locked: locked, target: locked ? programmaticTarget : null };
    var key = payload.enabled + '|' + locked + '|' + payload.target;
    if (key === lastPagingStateMsg) return;
    lastPagingStateMsg = key;
    try {
      var h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.launcherBridge;
      if (h) h.postMessage(payload);
    } catch (e) { /* ignore */ }
  }
  function reportPagingState() { if (hybridPaging) postPagingState(); }

  // 纯函数：由「基准页 + 移动量 + 阈值（+ 可选速度判据）」决定目标页（每次手势最多 ±1 页、边界夹住；取消则不提交）。
  // 2027-01-01（53 号评审定稿）：位移 + 速度双判据——
  //   翻页 = |moved| ≥ minMoved 且（|moved| ≥ threshold 或 |dx|/max(dt,16) ≥ velocityThreshold）；
  //   未传新参数（dx/elapsedMs/minMoved/velocityThreshold）时保持旧语义（|moved| ≥ threshold）；
  //   cancelled 不翻；方向用 moved 符号；速度分子用 native 累计 dx；dt ≤ 0 不启用速度。
  function decidePagingTarget(opts) {
    opts = opts || {};
    var pages = Math.max(1, opts.pages || 1);
    var base = Math.max(0, Math.min(pages - 1, Number(opts.base) || 0));
    if (opts.cancelled) return base;
    var moved = Number(opts.moved) || 0;
    var threshold = Number(opts.threshold) || 0;
    var dx = Number(opts.dx) || 0;
    var dt = Number(opts.elapsedMs) || 0;
    var minMoved = Number(opts.minMoved) || 0;
    var vT = Number(opts.velocityThreshold) || 0;
    var S = Math.abs(moved);
    var useVelocity = (vT > 0) && (dt > 0) && (dx !== 0);
    if (useVelocity) {
      if (S < minMoved) return base;                     // 抖动/微移：即使很快也不翻
      if (!(S >= threshold)) {
        var v = Math.abs(dx) / Math.max(dt, 16);         // dt 下限 16ms 防除零/高估
        if (v < vT) return base;                         // 慢拖且位移不够：回弹
      }
    } else {
      if (moved === 0 || S < threshold) return base;     // 旧语义（无新参数 / dt≤0 / dx=0）
    }
    var dir = moved > 0 ? 1 : -1;
    return Math.max(0, Math.min(pages - 1, base + dir));
  }
  // 静态位移阈值（2027-01-01 53 号：0.10w → 0.08w；1920→153.6、1440→115.2、400→48）
  function gestureThreshold(w) { return Math.max(48, w * 0.08); }
  // 速度路径的最小位移（防误触/抖动）：0.03w，下限 24px（1920→57.6、1440→43.2、400→24）
  function gestureMinMoved(w) { return Math.max(24, w * 0.03); }
  var GESTURE_VELOCITY_THRESHOLD = 0.6;   // px/ms（≈600px/s；53 号定稿初值，真机采样校准 0.5–0.7）

  // 2027-01-01 翻页重构任务 3（v3 C1/C2）：统一收尾 settleTo(target, dur)。
  // 1) 进入时记 txBefore=readTrackTx(track)、visualNow=vp.scrollLeft − txBefore（现行约定：视觉 = scrollLeft − tx）；
  // 2) commitScrollLeft 完成「清 transform→强制布局→写 scrollLeft=target*w→读回≤1px→失败有界重试」；
  // 3) ok 的同一 task 内提交 model.page=target、syncDots、programmaticTarget=target，并用 tx0=got−visualNow 写残差
  //    （got − tx0 = visualNow，视觉不跳），强制 reflow 后 transition 到 0；transitionend（propertyName 含 transform）
  //    或硬超时兜底（max(260, dur+80)ms）结束 → 清 transform/锁/is-paging/forward，syncPageFromScroll/syncDots/report(locked=false)；
  // 4) 失败不启动残差动画、不把 model 更新成 target：按 got 就近对齐（syncPageFromScroll/syncDots）、清锁/定时器/forward、report；
  // 5) prefersReducedMotion 或残差≈0：commit ok 后直接到位（不动画）。手势松手 180ms；程序化 240ms。
  // 残差符号纯函数（C1 数值反例：w=1920、from=2120、target=2→got=3840 → tx0=+1720，首帧视觉 3840−1720=2120）。
  function residualTx(got, visualNow) { return got - visualNow; }
  function visualAt(scrollLeft, tx) { return scrollLeft - tx; }

  function settleTo(target, dur) {
    var vp = refs.viewport, track = refs.track;
    if (!vp || !track) return false;
    var w = vp.clientWidth || 0;
    if (!w) return false;
    var pages = model.pages || 1;
    target = Math.max(0, Math.min(pages - 1, Number(target) || 0));
    var animMs = (typeof dur === 'number' && dur > 0) ? dur : 240;
    gestureActive = false;
    settleCallCount++;
    var txBefore = readTrackTx(track);
    var visualNow = vp.scrollLeft - txBefore;
    var reduced = prefersReducedMotion();
    stopPagingRun();                 // 取消上一段收尾的调度（不清 transform：commit 自己清）
    finishAttempt = 0;               // 新一次收尾：重试计数归零
    pagingToken++;                   // 旧 transitionend/定时器回调全部失效
    var token = pagingToken;
    settleInFlightTarget = target;
    commitScrollLeft(target, function (res) {
      if (token !== pagingToken) return;   // 被新的 settle/Begin 打断，不再处理
      settleInFlightTarget = null;
      if (!res || !res.ok) {
        // 失败：不启动残差动画、不把 model 更新成 target；按 got（当前 scrollLeft）就近对齐、清锁/定时器/forward、report
        if (finishLast) { finishLast.aborted = true; finishLast.attempt = finishAttempt; }
        track.style.transition = '';
        track.style.transform = '';
        track.style.willChange = '';
        programmaticTarget = null;
        programmaticUntil = 0;
        stopPagingRun();
        vp.classList.remove('is-paging');
        vp.classList.remove('is-forwarding');
        forwardActive = false;
        forwardSnapped = false;
        if (forwardIdle) { clearTimeout(forwardIdle); forwardIdle = null; }
        syncPageFromScroll();
        syncDots();
        reportPagingState();
        lastSettle = { token: token, target: target, ok: false, visualNow: visualNow, got: (res && res.got), tx0: null, dur: animMs, reduced: reduced, attempts: (res && res.attempts) };
        if (PAGING_DEBUG_LOG) pagingLog('settle fail target=' + target + ' dur=' + animMs + ' visualNow=' + visualNow + ' got=' + (res && res.got) + ' aborted=' + !!(res && res.aborted));
        return;
      }
      var got = res.got;
      var tx0 = residualTx(got, visualNow);   // C1：视觉 = scrollLeft − tx → 起点 tx0 使 got − tx0 = visualNow
      model.page = target;
      syncDots();
      programmaticTarget = target;
      programmaticUntil = Date.now() + 900;
      lastSettle = { token: token, target: target, ok: true, visualNow: visualNow, got: got, tx0: tx0, dur: animMs, reduced: reduced, attempts: res.attempts };
      if (finishLast) { finishLast.visualNow = visualNow; finishLast.tx0 = tx0; finishLast.animMs = animMs; }
      if (PAGING_DEBUG_LOG) pagingLog('settle ok target=' + target + ' dur=' + animMs + ' visualNow=' + visualNow + ' got=' + got + ' tx0=' + tx0 + ' reduced=' + reduced);
      if (reduced || Math.abs(tx0) < 0.5) {
        // 不做残差动画：直接到位（scrollLeft 已由 commit 提交；残差为 0 时 0→0 过渡不会触发 transitionend，直接结束免锁等待）
        track.style.transition = '';
        track.style.transform = '';
        track.style.willChange = '';
        programmaticTarget = null;
        programmaticUntil = 0;
        stopPagingRun();
        vp.classList.remove('is-paging');
        vp.classList.remove('is-forwarding');
        forwardActive = false;
        forwardSnapped = false;
        if (forwardIdle) { clearTimeout(forwardIdle); forwardIdle = null; }
        syncPageFromScroll();
        syncDots();
        reportPagingState();
        if (PAGING_DEBUG_LOG) pagingLog('settle direct target=' + target + ' scrollLeft=' + vp.scrollLeft + ' tx0=' + tx0 + ' reduced=' + reduced);
        return;
      }
      vp.classList.add('is-paging');
      reportPagingState();           // 同 task 上报 locked=true（programmaticTarget 已提交）
      track.style.willChange = 'transform';
      track.style.transition = 'none';
      track.style.transform = 'translate3d(' + tx0 + 'px,0,0)';
      void track.offsetWidth;        // 强制 reflow：残差起点落地后再起过渡
      track.style.transition = 'transform ' + animMs + 'ms cubic-bezier(.2,.78,.22,1)';
      track.style.transform = 'translate3d(0px,0,0)';
      var run = { token: token, target: target, delta: 0, tx0: tx0, animMs: animMs, ended: false, onEnd: null, hard: null };
      pagingRun = run;
      var finish = function () {
        if (run.ended || token !== pagingToken || pagingRun !== run) return;
        run.ended = true;
        track.style.transition = '';
        track.style.transform = '';
        track.style.willChange = '';
        vp.classList.remove('is-paging');
        vp.classList.remove('is-forwarding');
        programmaticTarget = null;
        programmaticUntil = 0;
        stopPagingRun();
        forwardActive = false;
        forwardSnapped = false;
        if (forwardIdle) { clearTimeout(forwardIdle); forwardIdle = null; }
        syncPageFromScroll();
        syncDots();
        reportPagingState();
        if (PAGING_DEBUG_LOG) pagingLog('settle done target=' + target + ' scrollLeft=' + vp.scrollLeft + ' tx=' + readTrackTx(track));
      };
      var onEnd = function (e) {
        if (e && e.target && e.target !== track) return;
        if (e && e.propertyName && String(e.propertyName).indexOf('transform') < 0) return;
        finish();
      };
      run.onEnd = onEnd;
      try { track.addEventListener('transitionend', onEnd); } catch (e) { /* ignore */ }
      // 硬超时兜底：手势 180ms → 260ms；程序化 240ms → 320ms（dur+80，且不低于 260ms）
      run.hard = setTimeout(finish, Math.max(260, animMs + 80));
      pagingTimer = run.hard;
    }, token);
    return true;
  }

  // 2027-01-01 翻页重构任务 3（C4）：旧手势收尾（legacy），仅 hybrid=false 回退路径使用。
  // 若当前正在动画（排队手势），先冻结视觉位置（cancelPagingToScroll）再从那里重新动画，视觉不跳。
  function legacySettleGestureTo(target) {
    var vp = refs.viewport, track = refs.track;
    var w = vp.clientWidth || 0;
    var pages = model.pages || 1;
    target = Math.max(0, Math.min(pages - 1, Number(target) || 0));
    gestureActive = false;
    if (programmaticTarget != null) cancelPagingToScroll();
    var left = target * w;
    if (!prefersReducedMotion() && Math.abs(vp.scrollLeft - left) > 1) {
      model.page = target;
      if (legacyStartTransformPaging(target, 180)) { pagingLog('legacy settle ok target=' + target + ' started=180ms'); return true; }
    }
    clearProgrammatic();
    if (Math.abs(vp.scrollLeft - left) > 1) vp.scrollLeft = left;
    model.page = target;
    syncDots();
    reportPagingState();
    if (PAGING_DEBUG_LOG) pagingLog('legacy settle ok target=' + target + ' started=direct scrollLeft=' + vp.scrollLeft);
    return true;
  }

  // 收尾到目标页的统一入口：hybrid=true 走新 settleTo(180ms) 残差收尾；hybrid=false 走旧 legacy 路径。
  function settleGestureTo(target) {
    var vp = refs.viewport, track = refs.track;
    if (!vp || !track) { pagingLog('settle fail target=' + target + ' reason=no-viewport'); return false; }
    var w = vp.clientWidth || 0;
    if (!w) { pagingLog('settle fail target=' + target + ' reason=zero-width'); return false; }
    var pages = model.pages || 1;
    target = Math.max(0, Math.min(pages - 1, Number(target) || 0));
    gestureActive = false;
    if (!hybridPaging) return legacySettleGestureTo(target);
    return settleTo(target, 180);   // 手势松手：180ms 立即收尾（Launchpad 式），不等惯性
  }

  // 隐藏/失焦/异常（以及 __lpPagingHybrid(false) 回退时）：立即把当前收尾目标交还为 scrollLeft（防止下次显示停半页）。
  // 2027-01-01 翻页重构任务 3：覆盖「残差动画中」与「commit 重试等待中」（settleInFlightTarget）两种情形。
  function finishPagingNow() {
    gestureActive = false;
    var vp = refs.viewport, track = refs.track;
    var t = programmaticTarget != null ? programmaticTarget : settleInFlightTarget;
    if (t != null) {
      if (track) {
        track.style.transition = 'none';
        track.style.transform = '';
        track.style.willChange = '';
      }
      if (vp) {
        vp.scrollLeft = t * (vp.clientWidth || 0);
        vp.classList.remove('is-paging');
        vp.classList.remove('is-forwarding');
      }
      programmaticTarget = null;
      programmaticUntil = 0;
      settleInFlightTarget = null;
      pagingToken++;
      stopPagingRun();
      forwardActive = false;
      forwardSnapped = false;
      if (forwardIdle) { clearTimeout(forwardIdle); forwardIdle = null; }
      model.page = t;
      syncDots();
    } else if (pagingRun || pagingTimer) {
      // 没有目标但仍有调度残留：清干净，避免锁/定时器悬空
      if (track) { track.style.transition = ''; track.style.transform = ''; track.style.willChange = ''; }
      if (vp) { vp.classList.remove('is-paging'); }
      stopPagingRun();
      programmaticTarget = null;
      programmaticUntil = 0;
    }
    reportPagingState();
  }

  function render() {
    if (!root) return;
    applyTexts();
    var items = buildItems();
    model.items = items;
    var per = Math.max(1, model.layout.perPage || 40);
    var pages = Math.max(1, Math.ceil(items.length / per));
    model.pages = pages;
    if (model.page > pages - 1) model.page = pages - 1;
    if (model.page < 0) model.page = 0;
    if (model.folderId && !groupById(model.folderId)) model.folderId = null;
    var loading = model.loading && !model.loaded;
    var q = model.search.trim();
    refs.loading.hidden = !loading;
    if (loading) refs.loadingText.textContent = t('正在读取应用…', 'Reading apps…');
    refs.viewport.hidden = loading || items.length === 0;
    refs.empty.hidden = loading || items.length > 0;
    refs.dots.hidden = loading || items.length === 0 || pages <= 1;   // W6/W5-P2：与页签版对齐，搜索命中多页也显示分页指示
    refs.searchClear.hidden = !model.search;
    if (!loading && items.length === 0) renderEmpty(q);
    else if (loading) refs.empty.replaceChildren();
    if (loading || items.length === 0) {
      refs.track.replaceChildren();
      refs.dots.replaceChildren();
      clearProgrammatic();
      if (refs.viewport) refs.viewport.scrollLeft = 0;
    } else {
      var frag = document.createDocumentFragment();
      for (var p = 0; p < pages; p++) {
        var pageNode = h('div', { class: 'lp-page', 'data-page': String(p) });
        var grid = h('div', { class: 'lp-grid' });
        items.slice(p * per, (p + 1) * per).forEach(function (it) {
          grid.appendChild(it.kind === 'folder' ? folderCell(it.group)
            : (it.kind === 'spacer' ? h('div', { class: 'lp-cell lp-spacer', 'aria-hidden': 'true' }) : appCell(it.app, 'main', null)));
        });
        pageNode.appendChild(grid);
        frag.appendChild(pageNode);
      }
      refs.track.replaceChildren(frag);
      buildDots(pages);
      applyPageTransform();   // 重建后把滚动位置对齐到当前页（即时，不播动画）
    }
    renderFolder();
    applyRovingFocus();
  }

  // ---------- 文件夹面板 ----------
  function renderFolder() {
    if (!refs.folderLayer) return;
    var g = model.folderId ? groupById(model.folderId) : null;
    if (!g) {
      if (model.folderId) model.folderId = null;
      if (!refs.folderLayer.hidden) {
        refs.folderLayer.hidden = true;
        refs.folderLayer.classList.remove('is-drag-out', 'is-drop');
        refs.folderPanel.replaceChildren();
      }
      return;
    }
    var apps = groupApps(g);
    refs.folderLayer.hidden = false;
    refs.folderLayer.classList.remove('is-drop');
    refs.folderMask.setAttribute('data-hint', t('拖到文件夹外移出', 'Drop outside to remove from folder'));
    refs.folderPanel.setAttribute('aria-label', g.name);
    var fcols = apps.length <= 4 ? Math.max(1, apps.length) : (apps.length <= 12 ? 4 : 5);
    var maxW = Math.min((window.innerWidth || 1200) * 0.86, 720);
    var pitch = Math.max(74, Math.min(112, Math.floor((maxW - 56) / Math.max(1, fcols))));
    var icon = Math.max(44, Math.min(72, pitch - 30));
    refs.folderPanel.style.setProperty('--lp-pitch', pitch + 'px');
    refs.folderPanel.style.setProperty('--lp-icon', icon + 'px');
    refs.folderPanel.style.setProperty('--lp-cell-h', (icon + 34) + 'px');
    var content = [];
    if (apps.length === 0) {
      content.push(h('div', { class: 'lp-folder-empty', text: t('这个文件夹是空的', 'This folder is empty') }));
    } else {
      var grid = h('div', { class: 'lp-folder-grid', style: 'grid-template-columns: repeat(' + fcols + ', var(--lp-pitch, 104px))' });
      apps.forEach(function (a) { grid.appendChild(appCell(a, 'folder', g.id)); });
      content.push(grid);
    }
    content.push(h('div', { class: 'lp-folder-title', text: g.name, title: g.name }));
    refs.folderPanel.replaceChildren.apply(refs.folderPanel, content);
    applyRovingFocus();
  }

  function openFolder(gid) {
    if (!groupById(gid)) return;
    closeCtx(true);
    var trig = document.activeElement;
    folderReturnEl = (trig && trig.closest && trig.closest('.lp-cell')) ? trig : null;
    model.folderId = gid;
    reportPagingState();
    renderFolder();
    var first = refs.folderPanel.querySelector('.lp-folder-grid .lp-cell');
    if (first) setTimeout(function () { focusCell(first); }, 0);
    else setTimeout(function () { try { refs.folderPanel.focus({ preventScroll: true }); } catch (e) { try { refs.folderPanel.focus(); } catch (e2) { /* ignore */ } } }, 0);
  }

  function closeFolder() {
    if (!model.folderId) return;
    model.folderId = null;
    reportPagingState();
    renderFolder();
    var back = folderReturnEl;
    folderReturnEl = null;
    setTimeout(function () {
      // 关闭文件夹回到打开它的那个文件夹图标；找不到时才退回搜索框。
      if (back && document.contains(back) && !back.disabled) {
        try { back.focus({ preventScroll: true }); return; } catch (e) { try { back.focus(); return; } catch (e2) { /* ignore */ } }
      }
      focusSearch();
    }, 0);
  }

  // ---------- 布局 ----------
  // 8 列大图标；宽度不够时自动减列；每页行数按可用高度计算（最多 5 行，宁少勿挤）。
  function measureLayout() {
    if (!refs.viewport) return false;
    var w = refs.viewport.clientWidth || root.clientWidth || window.innerWidth || 1200;
    // .lp-viewport 的热区已延伸到整屏（top/bottom 负偏移），行数/每页数量必须按舞台（.lp-stage）高度算，
    // 否则会多算出行、改变每页应用数。
    var h = (refs.stage && refs.stage.clientHeight) || refs.viewport.clientHeight;
    if (!h || h <= 0) {
      h = Math.max(200, (root.clientHeight || window.innerHeight || 700) - 110);
    }
    var cols, pitch, icon, labelH, cellH;
    if (!IS_TAB) {
      // 全屏启动台：对齐 LaunchOS 实测布局（1920×1243 屏幕为 7 列 × 5 行，图标框 108px）。
      // 图标已裁掉系统留白并撑满框，108px 框的可见约 104px，与 LaunchOS 的图标一致。
      // 参考 1920 宽实测：列距 240px（左右各留 120px），7 列总宽 1680
      var sidePad = Math.max(24, Math.round(w * 0.0625));
      var availW = Math.max(160, w - sidePad * 2);
      cols = w >= 1500 ? 7 : Math.max(4, Math.min(8, Math.floor(w / 170)));
      cols = Math.max(1, cols);
      pitch = Math.max(74, Math.min(300, Math.floor(availW / cols)));
      icon = Math.max(56, Math.min(108, Math.round(w * 0.05625)));
      icon = Math.min(icon, pitch - 54);
      labelH = 38;
      cellH = icon + 84;
      var rowsF = Math.max(1, Math.min(5, Math.floor((h - 8) / cellH)));
      var perPageF = Math.max(1, cols * rowsF);
      var nextF = { cols: cols, rows: rowsF, perPage: perPageF };
      var changedF = !model.layout || model.layout.perPage !== nextF.perPage || model.layout.cols !== nextF.cols || model.layout.rows !== nextF.rows;
      model.layout = nextF;
      root.style.setProperty('--lp-cols', String(cols));
      root.style.setProperty('--lp-pitch', pitch + 'px');
      root.style.setProperty('--lp-icon', icon + 'px');
      root.style.setProperty('--lp-cell-h', cellH + 'px');
      return changedF;
    }
    var sidePad = Math.max(20, Math.round(w * 0.05));
    var availW = Math.max(160, w - sidePad * 2);
    // 页签画布也用 7 列（与全屏启动台保持同一套视觉）：1072px 宽时 7 列、图标约 96px。
    cols = w >= 760 ? 7 : Math.max(3, Math.min(7, Math.floor(availW / 118)));
    if (w < 430) cols = Math.max(2, Math.min(cols, Math.floor(availW / 88)));
    cols = Math.max(1, cols);
    pitch = Math.max(58, Math.min(180, Math.floor(availW / cols)));
    icon = Math.max(40, Math.min(96, pitch - 40));
    labelH = 38;
    cellH = icon + labelH;
    var rows = Math.max(1, Math.min(5, Math.floor((h - 8) / cellH)));
    var perPage = Math.max(1, cols * rows);
    var next = { cols: cols, rows: rows, perPage: perPage };
    var changed = !model.layout || model.layout.perPage !== next.perPage || model.layout.cols !== next.cols || model.layout.rows !== next.rows;
    model.layout = next;
    root.style.setProperty('--lp-cols', String(cols));
    root.style.setProperty('--lp-pitch', pitch + 'px');
    root.style.setProperty('--lp-icon', icon + 'px');
    root.style.setProperty('--lp-cell-h', cellH + 'px');
    return changed;
  }

  function onResize() {
    clearTimeout(resizeTimer);
    resizeTimer = setTimeout(function () {
      if (!root) return;
      closeCtx();
      var changed = measureLayout();
      if (changed) render();
      else applyPageTransform();   // 宽度变化但布局未变：重新对齐每页宽度，当前页不漂移
      if (model.folderId) renderFolder();
    }, 90);
  }

  // ---------- 弹窗 ----------
  // 弹窗内可 Tab 到的元素（prompt 模式才有输入框）。
  function modalFocusables() {
    return [refs.modalInput, refs.modalCancel, refs.modalOk].filter(function (el) {
      return el && !el.hidden && !el.disabled;
    });
  }

  function openModal(opts) {
    return new Promise(function (resolve) {
      var ae0 = document.activeElement;
      modalReturnEl = (ae0 && ae0 !== document.body) ? ae0 : null;
      modalState = {
        mode: opts.mode, resolve: resolve, validate: opts.validate || null,
        okText: opts.okText || t('确定', 'OK'), cancelText: opts.cancelText || t('取消', 'Cancel')
      };
      refs.modalTitle.textContent = opts.title || '';
      refs.modalDesc.textContent = opts.desc || '';
      refs.modalDesc.hidden = !opts.desc;
      if (opts.mode === 'prompt') {
        refs.modalInput.hidden = false;
        refs.modalInput.value = opts.initial || '';
        refs.modalInput.placeholder = opts.placeholder || '';
        refs.modalInput.maxLength = 40;
        // 输入框自身的可读名称取弹窗标题（如「新建文件夹」「重命名文件夹」）。
        refs.modalInput.setAttribute('aria-label', opts.title || t('输入', 'Input'));
      } else {
        refs.modalInput.hidden = true;
      }
      refs.modalErr.textContent = '';
      refs.modalCancel.textContent = modalState.cancelText;
      refs.modalOk.textContent = modalState.okText;
      refs.modalCancel.setAttribute('aria-label', modalState.cancelText);
      refs.modalOk.setAttribute('aria-label', modalState.okText);
      refs.modalOk.className = 'lp-btn ' + (opts.danger ? 'lp-btn-danger' : 'lp-btn-primary');
      refs.modalOk.disabled = false;
      refs.modal.hidden = false;
      reportPagingState();
      closeCtx();
      setTimeout(function () {
        try {
          if (opts.mode === 'prompt') { refs.modalInput.focus(); refs.modalInput.select(); }
          // 危险操作（卸载应用、删除文件夹等）默认焦点落在「取消」：回车不会误确认。
          else if (opts.danger || opts.focusCancel) refs.modalCancel.focus();
          else refs.modalOk.focus();
        } catch (e) { /* ignore */ }
      }, 20);
    });
  }

  function modalSubmit() {
    if (!modalState) return;
    var st = modalState;
    if (st.mode === 'prompt') {
      var val = refs.modalInput.value.trim();
      var err = st.validate ? st.validate(val) : '';
      if (err) {
        refs.modalErr.textContent = err;
        try { refs.modalInput.focus(); } catch (e) { /* ignore */ }
        return;
      }
      finishModal(val);
    } else {
      finishModal(true);
    }
  }

  function finishModal(value) {
    if (!modalState) return;
    var st = modalState;
    modalState = null;
    refs.modal.hidden = true;
    reportPagingState();
    var back = modalReturnEl;
    modalReturnEl = null;
    if (back && document.contains(back) && !back.disabled) {
      try { back.focus({ preventScroll: true }); } catch (e) { try { back.focus(); } catch (e2) { /* ignore */ } }
    }
    try { st.resolve(value); } catch (e) { /* ignore */ }
  }

  function cancelModal() {
    finishModal(modalState && modalState.mode === 'prompt' ? null : false);
  }

  function askConfirm(msg, okText, cancelText, danger, title) {
    if (IS_TAB && api && typeof api.confirm === 'function') {
      try {
        return Promise.resolve(api.confirm(msg, okText || t('确定', 'OK'), cancelText || t('取消', 'Cancel')))
          .then(function (v) { return !!v; }).catch(function () { return false; });
      } catch (e) { /* fall through */ }
    }
    return openModal({ mode: 'confirm', title: title || t('请确认', 'Please confirm'), desc: msg, okText: okText, cancelText: cancelText, danger: !!danger });
  }

  // ---------- 原生动作 ----------
  function dbgClick(m) { try { if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.launcherBridge) window.webkit.messageHandlers.launcherBridge.postMessage({ __rid: 0, action: 'launcher.debugClick', m: String(m) }); } catch (e) {} }

  function closeOverlay() {
    if (!bridgeAvailable()) return;
    call('launcher.overlay.close', {});
  }

  function openApp(path) {
    dbgClick('openApp ' + path);
    if (!path) return;
    var app = appByPath(path);
    var now = Date.now();
    if (openGuard[path] && now - openGuard[path] < 1500) return;
    openGuard[path] = now;
    call('launcher.open', { path: path }).then(function (r) {
      if (r && r.ok) {
        if (IS_TAB) {
          showToast(r.msg || t('已打开', 'Opened'));
          if (model.folderId) closeFolder();
        }
        scheduleRefresh(1200, false);
        scheduleRefresh(3000, false);
      } else {
        if (openGuard[path]) delete openGuard[path];
        showToast((r && r.msg) || t('打开失败', 'Failed to open'), true);
      }
    });
  }

  function quitApp(path) {
    var app = appByPath(path);
    if (!app) return;
    if (!app.running) { showToast(t('应用当前未在运行', 'The app is not running'), true); return; }
    call('launcher.quit', { path: path, bundleId: app.bundleId || '' }).then(function (r) {
      showToast((r && r.msg) || (r && r.ok ? t('已请求退出', 'Quit requested') : t('退出失败', 'Quit failed')), !(r && r.ok));
      scheduleRefresh(900, false);
      scheduleRefresh(2400, false);
    });
  }

  function addToDock(path) {
    call('launcher.addToDock', { path: path }).then(function (r) {
      showToast((r && r.msg) || (r && r.ok ? t('已添加到程序坞', 'Added to Dock') : t('添加失败', 'Failed to add')), !(r && r.ok));
    });
  }

  function revealApp(path) {
    var app = appByPath(path);
    if (!app) return;
    call('launcher.reveal', { path: path }).then(function (r) {
      showToast((r && r.msg) || (r && r.ok ? t('已在访达中显示', 'Revealed in Finder') : t('在访达中显示失败', 'Could not reveal in Finder')), !(r && r.ok));
    });
  }

  function uninstallApp(path) {
    if (uninstalling) return;
    var app = appByPath(path);
    if (!app) return;
    if (!app.uninstallable) {
      showToast(t('只允许卸载 /Applications 或 ~/Applications 下的第三方应用；系统应用、流光拾账自身和其它位置不受支持。',
        'Only third-party apps in /Applications or ~/Applications can be uninstalled; system apps, this app itself and other locations are not supported.'), true);
      return;
    }
    if (app.running) {
      showToast(t('应用正在运行，请先退出后再卸载', 'The app is running; quit it before uninstalling'), true);
      return;
    }
    var msg = t('确定要卸载「' + app.name + '」吗？\n只会把应用本身移到废纸篓（可恢复），不会删除它的个人数据；仅支持第三方应用，系统自带应用和正在运行的应用不会被卸载。',
      'Uninstall "' + app.name + '"?\nOnly the app itself is moved to the Trash (recoverable); its personal data is not deleted. Only third-party apps are supported; system apps and running apps are never uninstalled.');
    askConfirm(msg, t('卸载', 'Uninstall'), t('取消', 'Cancel'), true, t('卸载确认', 'Confirm uninstall')).then(function (ok) {
      if (!ok) return;
      uninstalling = true;
      call('launcher.uninstall', { path: path }).then(function (r) {
        uninstalling = false;
        if (r && r.ok) {
          showToast(r.msg || t('已移到废纸篓', 'Moved to Trash'));
          fetchList({ full: true });
        } else {
          showToast((r && r.msg) || t('卸载失败', 'Uninstall failed'), true);
          scheduleRefresh(400, false);
        }
      });
    });
  }

  // ---------- 状态保存与文件夹（分组数据） ----------
  function saveState(patch, quiet) {
    if (model.busy) {
      if (!quiet) showToast(t('正在保存上一个操作，请稍候', 'Saving previous change, please wait'), true);
      return Promise.resolve(null);
    }
    model.busy = true;
    return call('launcher.state.set', patch).then(function (r) {
      model.busy = false;
      if (!r || r.ok === false) {
        showToast((r && r.msg) || t('保存失败，请检查数据目录写入权限', 'Save failed; check write permission for the data directory'), true);
        return null;
      }
      applyState(r);
      closeCtx();
      render();
      return r;
    }).catch(function () { model.busy = false; return null; });
  }

  function cloneGroups() {
    return model.state.groups.map(function (g) { return { id: g.id, name: g.name, apps: g.apps.slice() }; });
  }

  function findGroup(groups, id) {
    for (var i = 0; i < groups.length; i++) if (groups[i].id === id) return groups[i];
    return null;
  }

  function assignToGroup(path, groupId) {
    var g = findGroup(model.state.groups, groupId);
    if (!g) return Promise.resolve(null);
    if (g.apps.indexOf(path) >= 0) {
      showToast(t('该应用已在文件夹「' + g.name + '」中', 'The app is already in folder "' + g.name + '"'));
      return Promise.resolve(null);
    }
    var groups = cloneGroups();
    groups.forEach(function (x) { x.apps = x.apps.filter(function (p) { return p !== path; }); });
    var tgt = findGroup(groups, groupId);
    if (!tgt) return Promise.resolve(null);
    tgt.apps.push(path);
    var order = model.state.order.filter(function (x) { return x !== path; });
    return saveState({ groups: groups, order: order }).then(function (saved) {
      if (saved) showToast(t('已移到文件夹「' + g.name + '」', 'Moved to folder "' + g.name + '"'));
      return saved;
    });
  }

  function removeFromGroup(path, groupId) {
    var g = findGroup(model.state.groups, groupId);
    if (!g || g.apps.indexOf(path) < 0) return Promise.resolve(null);
    var tokens = mainTokens();
    var fi = tokens.indexOf(folderToken(groupId));
    var groups = cloneGroups();
    groups.forEach(function (x) { x.apps = x.apps.filter(function (p) { return p !== path; }); });
    if (fi >= 0) tokens.splice(fi + 1, 0, path); else tokens.push(path);
    return saveState({ groups: groups, order: tokens, sortMode: 'custom' }).then(function (saved) {
      if (saved) showToast(t('已移出文件夹「' + g.name + '」', 'Removed from folder "' + g.name + '"'));
      return saved;
    });
  }

  function reorderPaths(paths, dragPath, targetPath, after) {
    var from = paths.indexOf(dragPath);
    var to = paths.indexOf(targetPath);
    if (from < 0 || to < 0 || from === to) return paths.slice();
    var arr = paths.slice();
    arr.splice(from, 1);
    var ti = arr.indexOf(targetPath);
    arr.splice(after ? ti + 1 : ti, 0, dragPath);
    return arr;
  }

  function reorderMainDrop(dragPath, targetPath) {
    var list = mainTokens();
    var from = list.indexOf(dragPath);
    var to = list.indexOf(targetPath);
    if (from < 0 || to < 0 || from === to) return Promise.resolve(null);
    var arr = reorderPaths(list, dragPath, targetPath, from < to);
    var rest = model.state.order.filter(function (p) { return arr.indexOf(p) < 0; });
    return saveState({ order: arr.concat(rest), sortMode: 'custom' }, true).then(function (saved) {
      if (saved) showToast(t('已调整为自定义顺序', 'Custom order updated'));
      return saved;
    });
  }

  function reorderFolderDrop(groupId, dragPath, targetPath) {
    var g = groupById(groupId);
    if (!g) return Promise.resolve(null);
    var list = groupApps(g).map(function (a) { return a.path; });
    var from = list.indexOf(dragPath);
    var to = list.indexOf(targetPath);
    if (from < 0 || to < 0 || from === to) return Promise.resolve(null);
    var arr = reorderPaths(list, dragPath, targetPath, from < to);
    var rest = g.apps.filter(function (p) { return arr.indexOf(p) < 0; });
    var groups = cloneGroups();
    var tgt = findGroup(groups, groupId);
    if (!tgt) return Promise.resolve(null);
    tgt.apps = arr.concat(rest);
    return saveState({ groups: groups }, true).then(function (saved) {
      if (saved) showToast(t('已调整文件夹内顺序', 'Folder order updated'));
      return saved;
    });
  }

  function setSort(mode) {
    if (['name', 'recent', 'custom'].indexOf(mode) < 0) return;
    if (model.busy) return;
    if (model.state.sortMode === mode) return;
    saveState({ sortMode: mode }, { quiet: true }).then(function (r) {
      if (!r) return;
      if (mode === 'custom') showToast(t('已切换为自定义排序，拖拽图标即可调整顺序', 'Custom order enabled: drag icons to reorder'));
      else if (mode === 'recent') showToast(t('已按最近使用排序', 'Sorted by recently used'));
      else showToast(t('已按名称排序', 'Sorted by name'));
    });
  }

  function createFolderWithApps(pathA, pathB) {
    if (!appByPath(pathA) || !appByPath(pathB)) return Promise.resolve(null);
    var groups = cloneGroups();
    groups.forEach(function (g) {
      g.apps = g.apps.filter(function (p) { return p !== pathA && p !== pathB; });
    });
    var base = t('文件夹', 'Folder'), name = base, n = 2;
    while (groups.some(function (g) { return g.name === name; })) { name = base + ' ' + (n++); }
    var id = genGroupId();
    groups.push({ id: id, name: name, apps: [pathA, pathB] });
    // 和 LaunchOS 一样就地建夹：文件夹落在松手的目标应用原来的格位，源应用从原位置移除。
    var oldTokens = mainTokens();
    var bIdx = oldTokens.indexOf(pathB);
    var aIdx = oldTokens.indexOf(pathA);
    var tokens = oldTokens.filter(function (x) { return x !== pathA && x !== pathB; });
    var insertAt = bIdx;
    if (aIdx >= 0 && aIdx < bIdx) insertAt -= 1;
    if (insertAt < 0) insertAt = tokens.length;
    if (insertAt > tokens.length) insertAt = tokens.length;
    tokens.splice(insertAt, 0, folderToken(id));
    return saveState({ groups: groups, order: tokens, sortMode: 'custom' }).then(function (saved) {
      if (saved) showToast(t('已创建文件夹「' + name + '」；右键可重命名', 'Folder "' + name + '" created — right-click to rename'));
      return saved;
    });
  }

  function createFolderFlow(withAppPath) {
    if (creatingGroup) return;
    var app = withAppPath ? appByPath(withAppPath) : null;
    var initial = '';
    var title = t('新建文件夹', 'New folder');
    if (withAppPath) {
      initial = app ? String(app.name).slice(0, 40) : '';
      title = t('新建文件夹并移入「' + (app ? app.name : '') + '」', 'New folder for "' + (app ? app.name : '') + '"');
      if (initial && validateGroupName(initial, null)) initial = '';
    }
    openModal({
      mode: 'prompt', title: title, initial: initial,
      desc: t('文件夹只是启动台里的归类，不会移动磁盘上的应用；名称最多 40 字。', 'Folders only group apps in the Launcher; apps on disk are not moved. Names can be up to 40 characters.'),
      placeholder: t('例如：工作、影音、开发', 'e.g. Work, Media, Dev'),
      okText: t('创建', 'Create'), cancelText: t('取消', 'Cancel'),
      validate: function (val) { return validateGroupName(val, null); }
    }).then(function (name) {
      if (name === null || name === undefined) return;
      creatingGroup = true;
      var id = genGroupId();
      var groups = cloneGroups();
      if (withAppPath) groups.forEach(function (g) { g.apps = g.apps.filter(function (p) { return p !== withAppPath; }); });
      groups.push({ id: id, name: name, apps: withAppPath ? [withAppPath] : [] });
      // 手动新建的文件夹放在当前页的空位；带应用的，放在应用原来的位置。
      var tokens = mainTokens();
      var insertAt;
      if (withAppPath) {
        var ai = tokens.indexOf(withAppPath);
        if (ai >= 0) {
          tokens.splice(ai, 1);
          insertAt = ai;
        } else {
          var oldGroup = groupContaining(withAppPath);
          var gi = oldGroup ? tokens.indexOf(folderToken(oldGroup.id)) : -1;
          insertAt = gi >= 0 ? gi + 1 : tokens.length;
        }
      } else {
        var per = Math.max(1, model.layout.perPage || 9999);
        var pageStart = Math.max(0, model.page) * per;
        var pageEnd = Math.min(tokens.length, pageStart + per);
        // 当前页里不可见的占位就是一个空位：直接把它换成文件夹，留在本页。
        var slot = -1;
        for (var si = pageStart; si < pageEnd; si++) {
          if (tokens[si] === '#s') { slot = si; break; }
        }
        if (slot >= 0) {
          tokens[slot] = folderToken(id);
          insertAt = -1;   // 已经放好，不再 splice
        } else {
          insertAt = pageEnd;   // 本页没有空位：紧接页尾；若本页满，就自然成了下一页开头
        }
      }
      if (insertAt >= 0) tokens.splice(insertAt, 0, folderToken(id));
      saveState({ groups: groups, order: tokens, sortMode: 'custom' }).then(function (saved) {
        creatingGroup = false;
        if (!saved) return;
        if (!withAppPath) {
          var items = buildItems();
          for (var i = 0; i < items.length; i++) {
            if (items[i].kind === 'folder' && items[i].group.id === id) {
              setPage(Math.floor(i / Math.max(1, model.layout.perPage)));
              break;
            }
          }
          showToast(t('已创建文件夹「' + name + '」', 'Created folder "' + name + '"'));
        } else {
          showToast(t('已创建文件夹「' + name + '」并移入应用', 'Created folder "' + name + '" and moved the app in'));
        }
      });
    });
  }

  function renameFolderFlow(gid) {
    var g = groupById(gid);
    if (!g) return;
    openModal({
      mode: 'prompt', title: t('重命名文件夹', 'Rename folder'), initial: g.name,
      placeholder: t('文件夹名称，最多 40 字', 'Folder name, up to 40 characters'),
      okText: t('保存', 'Save'), cancelText: t('取消', 'Cancel'),
      validate: function (val) { return validateGroupName(val, gid); }
    }).then(function (name) {
      if (name === null || name === undefined || name === g.name) return;
      var groups = cloneGroups();
      var tgt = findGroup(groups, gid);
      if (!tgt) return;
      tgt.name = name;
      saveState({ groups: groups }).then(function (saved) {
        if (saved) showToast(t('已重命名为「' + name + '」', 'Renamed to "' + name + '"'));
      });
    });
  }

  function deleteFolderFlow(gid) {
    var g = groupById(gid);
    if (!g) return;
    askConfirm(
      t('删除文件夹「' + g.name + '」？\n只会删除文件夹本身，不会卸载或移动其中的应用；里面的应用会回到主网格。',
        'Delete folder "' + g.name + '"?\nOnly the folder itself is deleted; apps inside are not uninstalled and will return to the main grid.'),
      t('删除文件夹', 'Delete folder'), t('取消', 'Cancel'), true, t('删除文件夹', 'Delete folder')
    ).then(function (ok) {
      if (!ok) return;
      var tokens = mainTokens();
      var fi = tokens.indexOf(folderToken(gid));
      var appsBack = g.apps.slice();
      if (fi >= 0) tokens.splice.apply(tokens, [fi, 1].concat(appsBack));
      else tokens = tokens.concat(appsBack);
      var groups = cloneGroups().filter(function (x) { return x.id !== gid; });
      if (model.folderId === gid) model.folderId = null;
      saveState({ groups: groups, order: tokens, sortMode: 'custom' }).then(function (saved) {
        if (saved) showToast(t('已删除文件夹「' + g.name + '」', 'Deleted folder "' + g.name + '"'));
      });
    });
  }

  // ---------- 右键菜单 ----------
  function closeCtx(restoreFocus) {
    if (!refs.ctx) return;
    var wasOpen = ctxOpen;
    refs.ctx.hidden = true;
    refs.ctx.style.overflow = '';
    refs.ctx.replaceChildren();
    ctxOpen = false;
    reportPagingState();
    var back = ctxReturnEl;
    ctxReturnEl = null;
    if (restoreFocus && wasOpen && back && document.contains(back) && !back.disabled) {
      try { back.focus({ preventScroll: true }); } catch (e) { try { back.focus(); } catch (e2) { /* ignore */ } }
    }
  }

  function ctxEnabledItems() {
    if (!refs.ctx) return [];
    return Array.prototype.slice.call(refs.ctx.querySelectorAll('.lp-ctx-item:not([disabled])'));
  }

  function overlayInsets() {
    var t = 0, b = 0;
    try {
      var cs = getComputedStyle(root);
      t = parseFloat(cs.getPropertyValue('--lo-inset-top')) || 0;
      b = parseFloat(cs.getPropertyValue('--lo-inset-bottom')) || 0;
    } catch (e) { /* ignore */ }
    return { top: t, bottom: b };
  }

  function showCtxAt(x, y) {
    refs.ctx.hidden = false;
    ctxOpen = true;
    reportPagingState();
    var ae = document.activeElement;
    ctxReturnEl = (ae && ae !== document.body && !refs.ctx.contains(ae)) ? ae : null;
    // 2026-12-31 15:39 用户反馈：右键菜单被屏幕底部/Dock 遮挡、不自适应。
    // 原因：① lpPopIn 动画从 scale(.96) 开始，此刻 getBoundingClientRect 量到的是缩小的尺寸，算出来的
    // top 在动画结束后就超出下边界；② 只按 window.innerHeight 夹紧，没有扣掉菜单栏/Dock（inset）。
    // 修法：测量时先停掉动画、量真实尺寸；按「菜单栏下沿 ~ Dock 上沿」的可见区夹紧，并限制 max-height 内部滚动。
    var prevAnim = refs.ctx.style.animation;
    refs.ctx.style.animation = 'none';
    var ins = overlayInsets();
    var pad = 8;
    var vw = window.innerWidth || 1440;
    var vh = window.innerHeight || 900;
    var minTop = ins.top + pad;
    var maxBottom = vh - ins.bottom - pad;
    var availH = Math.max(120, maxBottom - minTop);
    refs.ctx.style.maxHeight = availH + 'px';
    var r = refs.ctx.getBoundingClientRect();
    var left = Math.min(Math.max(pad, x), Math.max(pad, vw - r.width - pad));
    var top = Math.min(Math.max(minTop, y), Math.max(minTop, maxBottom - r.height));
    refs.ctx.style.left = left + 'px';
    refs.ctx.style.top = top + 'px';
    // 先强制一次布局再恢复动画（让 lpPopIn 从最终位置正常播放）
    void refs.ctx.offsetWidth;
    refs.ctx.style.animation = prevAnim || '';
    // 菜单打开后焦点进首个可用项（键盘 Shift+F10 / 菜单键与鼠标右键一致），方向键即接管。
    var firstItem = ctxEnabledItems()[0];
    if (firstItem) {
      try { firstItem.focus({ preventScroll: true }); } catch (e) { try { firstItem.focus(); } catch (e2) { /* ignore */ } }
    }
  }

  function menuItem(label, opts, onClick) {
    opts = opts || {};
    var btn = h('button', {
      class: 'lp-ctx-item' + (opts.danger ? ' lp-ctx-danger' : ''),
      type: 'button', role: 'menuitem', disabled: !!opts.disabled, title: opts.title || ''
    }, h('span', { text: label }));
    if (!opts.disabled) {
      btn.addEventListener('click', function (ev) {
        ev.stopPropagation();
        closeCtx(true);
        if (typeof onClick === 'function') onClick();
      });
    }
    return btn;
  }

  function menuSep() { return h('div', { class: 'lp-ctx-sep' }); }
  function menuLabel(text) { return h('div', { class: 'lp-ctx-label', text: text }); }

  /// 带子菜单的右键项（如「移动到文件夹 ▸」）：悬停/点击展开子菜单。
  function menuSub(label, nodes) {
    var wrap = h('div', { class: 'lp-ctx-subwrap' });
    var btn = h('button', {
      class: 'lp-ctx-item lp-ctx-has-sub', type: 'button', role: 'menuitem',
      'aria-haspopup': 'menu', 'aria-expanded': 'false'
    }, h('span', { text: label }), h('span', { class: 'lp-ctx-arrow', text: '›' }));
    var panel = h('div', { class: 'lp-ctx-sub', role: 'menu', hidden: true });
    nodes.forEach(function (n) { if (n) panel.appendChild(n); });
    wrap.appendChild(btn);
    wrap.appendChild(panel);
    function openSub() {
      if (!panel.hidden) return;
      panel.hidden = false;
      btn.setAttribute('aria-expanded', 'true');
      if (refs.ctx) refs.ctx.style.overflow = 'visible';
      // 2026-12-31 用户反馈：子菜单底部被 Dock 遮挡。按可见区（菜单栏下沿~Dock 上沿）限高并上移/翻左。
      try {
        var ins = overlayInsets();
        var pad = 8;
        var vw = window.innerWidth || 1440;
        var vh = window.innerHeight || 900;
        var minTop = ins.top + pad;
        var maxBottom = vh - ins.bottom - pad;
        panel.classList.remove('is-left');
        panel.style.maxHeight = Math.max(120, maxBottom - minTop) + 'px';
        panel.style.top = '';
        var r = panel.getBoundingClientRect();
        if (r.right > vw - 6) panel.classList.add('is-left');
        r = panel.getBoundingClientRect();
        var topVal = -6;
        if (r.bottom > maxBottom) topVal -= (r.bottom - maxBottom);
        if (r.top + topVal < minTop) topVal += minTop - (r.top + topVal);
        panel.style.top = topVal + 'px';
      } catch (e) { /* ignore */ }
    }
    function closeSub() {
      panel.hidden = true;
      btn.setAttribute('aria-expanded', 'false');
      panel.classList.remove('is-left');
    }
    btn.addEventListener('mouseenter', openSub);
    btn.addEventListener('click', function (ev) { ev.stopPropagation(); openSub(); });
    wrap.addEventListener('mouseleave', closeSub);
    return wrap;
  }

  function openAppMenu(path, x, y) {
    var app = appByPath(path);
    if (!app) return;
    var items = [];
    items.push(menuItem(t('打开', 'Open'), {}, function () { openApp(path); }));
    if (app.running) {
      items.push(menuItem(t('退出应用', 'Quit app'), {}, function () { quitApp(path); }));
    }
    items.push(menuItem(t('在访达中显示', 'Show in Finder'), {}, function () { revealApp(path); }));
    items.push(menuItem(t('添加到程序坞', 'Add to Dock'), {}, function () { addToDock(path); }));
    if (app.uninstallable) {
      items.push(menuItem(t('卸载…', 'Uninstall…'), { danger: true }, function () { uninstallApp(path); }));
    }
    items.push(menuSep());
    var cur = groupContaining(path);
    if (cur) {
      items.push(menuItem(t('移出文件夹「' + cur.name + '」', 'Remove from folder "' + cur.name + '"'), {}, function () {
        removeFromGroup(path, cur.id);
      }));
    }
    // 2026-12-31 用户反馈：右键菜单底部一长串「未命名/文件夹」看不懂。文件夹列表收进「移动到文件夹 ▸」子菜单；
    // 没在运行的退出项不再显示成灰色「退出（未运行）」；
    // 参考成熟启动台（LaunchOS）的右键设计：文件夹按所在页分组（第 1 页…），
    // 当前应用所在页的标题打 ✓；文件夹名后标「（当前）」表示它已包含这个应用。
    var subNodes = [];
    var per = Math.max(1, model.layout.perPage || 40);
    var itemList = model.items || [];
    var appIdx = -1;
    itemList.forEach(function (it, i) { if (it.kind === 'app' && it.app && it.app.path === path) appIdx = i; });
    var appPage = appIdx >= 0 ? Math.floor(appIdx / per) : (model.page || 0);
    var pagesN = Math.max(1, Math.ceil(itemList.length / per));
    var folderNodes = 0;
    for (var pi = 0; pi < pagesN; pi++) {
      var pageFolders = [];
      itemList.forEach(function (it, i) {
        if (Math.floor(i / per) !== pi || it.kind !== 'folder' || !it.group) return;
        var g = it.group;
        var inGroup = g.apps.indexOf(path) >= 0;
        pageFolders.push(menuItem(g.name + (inGroup ? t('（当前）', ' (current)') : ''), { disabled: inGroup }, function () {
          assignToGroup(path, g.id);
        }));
      });
      if (!pageFolders.length) continue;
      folderNodes += pageFolders.length;
      subNodes.push(menuLabel((pi === appPage ? '✓ ' : '') + t('第 ' + (pi + 1) + ' 页', 'Page ' + (pi + 1))));
      pageFolders.forEach(function (n) { subNodes.push(n); });
    }
    if (!folderNodes) subNodes.push(menuItem(t('还没有文件夹', 'No folders yet'), { disabled: true }, null));
    if (folderNodes) subNodes.push(menuSep());
    subNodes.push(menuItem(t('新建文件夹…', 'New folder…'), {}, function () { createFolderFlow(path); }));
    items.push(menuSub(t('移动到文件夹', 'Move to folder'), subNodes));
    refs.ctx.replaceChildren.apply(refs.ctx, items);
    showCtxAt(x, y);
  }

  function openFolderMenu(gid, x, y) {
    var g = groupById(gid);
    if (!g) return;
    var items = [
      menuItem(t('打开文件夹', 'Open folder'), {}, function () { openFolder(gid); }),
      menuItem(t('重命名文件夹…', 'Rename folder…'), {}, function () { renameFolderFlow(gid); }),
      menuItem(t('删除文件夹…', 'Delete folder…'), { danger: true }, function () { deleteFolderFlow(gid); })
    ];
    refs.ctx.replaceChildren.apply(refs.ctx, items);
    showCtxAt(x, y);
  }

  function openBgMenu(x, y) {
    var mode = model.state.sortMode;
    var items = [];
    items.push(menuLabel(t('排序方式', 'SORT BY')));
    items.push(menuItem(t('名称', 'Name') + (mode === 'name' ? t('（当前）', ' (current)') : ''), { disabled: mode === 'name' }, function () { setSort('name'); }));
    items.push(menuItem(t('最近使用', 'Recently used') + (mode === 'recent' ? t('（当前）', ' (current)') : ''), { disabled: mode === 'recent' }, function () { setSort('recent'); }));
    items.push(menuItem(t('自定义', 'Custom') + (mode === 'custom' ? t('（当前）', ' (current)') : ''), { disabled: mode === 'custom' }, function () { setSort('custom'); }));
    items.push(menuSep());
    items.push(menuItem(t('新建文件夹…', 'New folder…'), {}, function () { createFolderFlow(); }));
    items.push(menuItem(t('刷新应用列表', 'Refresh apps'), {}, function () { manualRefresh(); }));
    refs.ctx.replaceChildren.apply(refs.ctx, items);
    showCtxAt(x, y);
  }

  // ---------- 数据加载 ----------
  function fetchList(opts) {
    opts = opts || {};
    var full = opts.full !== false;
    var seq = ++loadSeq;
    if (!model.loaded && !model.loading) {
      model.loading = true;
      model.error = '';
      render();
    }
    if (!full && model.busy) { loadSeq--; return Promise.resolve(false); }
    var prevIcons = new Map();
    model.apps.forEach(function (a) { if (a.icon) prevIcons.set(a.path, a.icon); });
    return call('launcher.list', { icons: full, sort: model.state.sortMode }).then(function (r) {
      if (seq !== loadSeq) return false;
      if (!r || r.ok === false) {
        model.loading = false;
        if (!model.loaded) model.error = (r && r.msg) || t('读取应用列表失败', 'Failed to load apps');
        else if (!opts.silent) showToast((r && r.msg) || t('刷新失败', 'Refresh failed'), true);
        render();
        return false;
      }
      var langNext = (r.lang === 'en') ? 'en' : ((r.lang === 'zh') ? 'zh' : lang);
      var langChanged = langNext !== lang;
      if (langChanged) lang = langNext;
      var apps = Array.isArray(r.apps) ? r.apps.filter(function (a) { return a && typeof a.path === 'string'; }) : [];
      apps.forEach(function (a) {
        a.name = String(a.name || a.path.split('/').pop() || 'App');
        a.icon = a.icon || prevIcons.get(a.path) || '';
        a.running = !!a.running;
        a.system = !!a.system;
        a.uninstallable = !!a.uninstallable;
      });
      model.loading = false;
      if (opts.silent && model.busy) {
        model.apps = apps;
        return true;
      }
      model.apps = apps;
      applyState(r);
      model.loaded = true;
      model.error = '';
      model.lastLoadedAt = Date.now();
      if (opts.silent && (model.drag || modalState || ctxOpen)) return true;
      var sig = signature(model.apps, model.state);
      if (opts.silent && sig === lastLoadSig && !langChanged) return true;
      lastLoadSig = sig;
      render();
      if (!full && apps.some(function (a) { return !a.icon; })) scheduleRefresh(260, true);
      return true;
    });
  }

  function scheduleRefresh(ms, full) {
    var timer = setTimeout(function () {
      pendingTimers = pendingTimers.filter(function (x) { return x !== timer; });
      if (visible && !model.busy) fetchList({ full: !!full, silent: true });
    }, ms);
    pendingTimers.push(timer);
  }

  function startPoll() {
    stopPoll();
    pollTimer = setInterval(function () {
      if (!visible || document.hidden || model.busy) return;
      fetchList({ full: false, silent: true });
    }, 5000);
  }

  function stopPoll() {
    if (pollTimer) { clearInterval(pollTimer); pollTimer = null; }
  }

  function manualRefresh() {
    fetchList({ full: true }).then(function (ok) {
      if (ok) showToast(t('已刷新应用列表', 'App list refreshed'));
    });
  }

  // ---------- 交互 ----------
  function clearSearch() {
    model.search = '';
    model.page = 0;
    if (refs.search) refs.search.value = '';
    if (refs.searchClear) refs.searchClear.hidden = true;
    render();
    focusSearch();
  }

  function handleEscape() {
    if (modalState) { cancelModal(); return true; }
    if (ctxOpen) { closeCtx(true); return true; }
    if (model.folderId) { closeFolder(); return true; }
    if (model.search) { clearSearch(); return true; }
    if (IS_TAB) return false;
    if (!bridgeAvailable()) return false;
    closeOverlay();
    return true;
  }

  function blankClick() {
    if (IS_TAB) focusSearch();
    else closeOverlay();
  }

  // 命中区只认图标盒/名称本身（或其内部元素）。140×134 单元格的空白不是交互区：
  // 悬停放大、按下轻缩、点击、右键、拖拽起点都以此为准（键盘焦点环/拖放落点解析不受影响）。
  // 合成事件（测试/自动化）target 可能是 .lp-cell，此时按坐标落在图标盒/名称矩形内再判定。
  function isItemArtHit(e, cell) {
    var t = e && e.target;
    if (t && t.closest && t.closest('.lp-icon-box, .lp-name')) return true;
    if (!cell) return false;
    var x = e ? e.clientX : 0, y = e ? e.clientY : 0;
    if (!x && !y) return false;
    var r;
    var box = cell.querySelector('.lp-icon-box');
    if (box) {
      r = box.getBoundingClientRect();
      if (x >= r.left && x <= r.right && y >= r.top && y <= r.bottom) return true;
    }
    var nm = cell.querySelector('.lp-name');
    if (nm) {
      r = nm.getBoundingClientRect();
      if (x >= r.left && x <= r.right && y >= r.top && y <= r.bottom) return true;
    }
    return false;
  }

  function handleCell(cell) {
    dbgClick('handleCell kind=' + (cell && cell.dataset ? cell.dataset.kind : 'null') + ' path=' + (cell && cell.dataset ? cell.dataset.path : ''));
    if (!cell) return;
    if (cell.dataset.kind === 'folder') { openFolder(cell.dataset.gid); return; }
    if (cell.dataset.kind === 'app') {
      openApp(cell.dataset.path);
      if (IS_TAB && model.folderId) closeFolder();
    }
  }

  function handleAct(actEl, e) {
    var act = actEl.dataset.act;
    switch (act) {
      case 'clearSearch': clearSearch(); break;
      case 'retry': model.error = ''; fetchList({ full: true }); break;
      case 'page': setPage(Number(actEl.dataset.page) || 0); break;
      case 'overlayOpen':
        e.stopPropagation();
        call('launcher.overlay.open', {}).then(function (r) {
          if (r && r.ok === false) showToast(r.msg || t('打开启动台浮层失败', 'Could not open the overlay'), true);
        });
        break;
      case 'modalCancel': case 'modalMask': cancelModal(); break;
      case 'modalOk': modalSubmit(); break;
      default: break;
    }
  }

  // 顶部栏/圆点栏的空白已通过 pointer-events:none 穿透给 .lp-viewport（为了整屏都能原生横滑），
  // 点击/右键命中的会是 .lp-page。这里按原来的命中区域还原语义：这些空白不算背景 blankClick。
  function inChromeBand(e, includeDots) {
    var y = e && e.clientY;
    if (typeof y !== 'number') return false;
    if (refs.top && refs.top.getBoundingClientRect) {
      var t = refs.top.getBoundingClientRect();
      if (y >= t.top && y <= t.bottom) return true;
    }
    if (includeDots && refs.dots && !refs.dots.hidden && refs.dots.getBoundingClientRect) {
      var d = refs.dots.getBoundingClientRect();
      if (y >= d.top && y <= d.bottom) return true;
    }
    return false;
  }

  function onRootClick(e) {
    var target = e.target;
    dbgClick('rootClick target=' + (target && target.className) + ' xy=' + e.clientX + ',' + e.clientY + ' suppress=' + suppressClick);
    if (refs.modal && !refs.modal.hidden) {
      var act0 = target.closest ? target.closest('[data-act]') : null;
      if (act0 && refs.modal.contains(act0)) handleAct(act0, e);
      return;
    }
    if (ctxOpen) {
      if (refs.ctx.contains(target)) return;
      closeCtx();
      return;
    }
    var actEl = target.closest ? target.closest('[data-act]') : null;
    if (actEl && root.contains(actEl)) { handleAct(actEl, e); return; }
    if (model.folderId) {
      var fcell = target.closest ? target.closest('.lp-cell') : null;
      if (fcell && refs.folderPanel.contains(fcell) && isItemArtHit(e, fcell)) { handleCell(fcell); return; }
      if (target.closest && target.closest('.lp-folder-panel')) return;
      closeFolder();
      return;
    }
    var cell = target.closest ? target.closest('.lp-cell') : null;
    if (cell && isItemArtHit(e, cell)) { handleCell(cell); return; }
    if (target.closest && target.closest('.lp-top,.lp-dots,.lp-folder-layer')) return;
    if (inChromeBand(e, true)) return;
    blankClick();
  }

  function onRootContextMenu(e) {
    if (refs.modal && !refs.modal.hidden) return;
    var target = e.target;
    if (model.folderId) {
      var fc = target.closest ? target.closest('.lp-cell[data-kind="app"]') : null;
      if (fc && refs.folderPanel.contains(fc) && isItemArtHit(e, fc)) {
        e.preventDefault();
        try { fc.focus({ preventScroll: true }); } catch (e2) { /* ignore */ }
        openAppMenu(fc.dataset.path, e.clientX, e.clientY);
      }
      return;
    }
    var cell = target.closest ? target.closest('.lp-cell') : null;
    if (cell && isItemArtHit(e, cell)) {
      e.preventDefault();
      try { cell.focus({ preventScroll: true }); } catch (e2) { /* ignore */ }
      if (cell.dataset.kind === 'folder') openFolderMenu(cell.dataset.gid, e.clientX, e.clientY);
      else openAppMenu(cell.dataset.path, e.clientX, e.clientY);
      return;
    }
    if (target.closest && target.closest('.lp-top')) return;
    if (inChromeBand(e, false)) return;
    e.preventDefault();
    openBgMenu(e.clientX, e.clientY);
  }

  function onRootInput(e) {
    if (e.target !== refs.search) return;
    model.search = refs.search.value || '';
    model.page = 0;
    closeCtx();
    // 输入防抖：每敲一个字都重建全部页的 DOM 会让搜索发涩；120ms 合并后再渲染
    if (searchRenderTimer) clearTimeout(searchRenderTimer);
    searchRenderTimer = setTimeout(function () { searchRenderTimer = null; render(); }, 120);
  }

  function onDocMouseDown(e) {
    if (!ctxOpen) return;
    if (refs.ctx && refs.ctx.contains(e.target)) return;
    closeCtx();
  }


  // ---------- 键盘可达：网格内 roving tabindex + 方向键 ----------
  function cellKeyOf(el) {
    return el.dataset.kind === 'folder' ? ('g:' + (el.dataset.gid || '')) : ('p:' + (el.dataset.path || ''));
  }
  function gridOf(el) {
    if (!el || !el.closest) return null;
    var fg = el.closest('.lp-folder-grid'); if (fg) return fg;
    var pg = el.closest('.lp-page'); return pg ? pg.querySelector('.lp-grid') : null;
  }
  function focusableCells(grid) {
    if (!grid) return [];
    return Array.prototype.slice.call(grid.querySelectorAll('.lp-cell:not(.lp-spacer)'));
  }
  function focusCell(el) {
    if (!el) return;
    var grid = gridOf(el);
    if (grid) focusableCells(grid).forEach(function (c) { c.tabIndex = -1; });
    el.tabIndex = 0;
    try { el.focus({ preventScroll: true }); } catch (e) { try { el.focus(); } catch (e2) { /* ignore */ } }
    try { el.scrollIntoView({ block: 'nearest', inline: 'nearest' }); } catch (e) { /* ignore */ }
  }
  function applyRovingFocus() {
    if (!root) return;
    var all = Array.prototype.slice.call(root.querySelectorAll('.lp-cell:not(.lp-spacer)'));
    all.forEach(function (c) { c.tabIndex = -1; });
    var grid = null;
    if (model.folderId) grid = refs.folderPanel ? refs.folderPanel.querySelector('.lp-folder-grid') : null;
    else {
      var page = refs.track ? refs.track.querySelector('.lp-page[data-page="' + model.page + '"]') : null;
      grid = page ? page.querySelector('.lp-grid') : null;
    }
    var cells = focusableCells(grid);
    if (!cells.length) return;
    var target = null;
    if (model.keyFocus) target = cells.filter(function (c) { return cellKeyOf(c) === model.keyFocus; })[0] || null;
    (target || cells[0]).tabIndex = 0;
  }
  function handleCellKey(e, cell) {
    var grid = gridOf(cell);
    if (!grid) return false;
    var cells = focusableCells(grid);
    var i = cells.indexOf(cell);
    if (i < 0) return false;
    var cols = 1;
    try { cols = getComputedStyle(grid).gridTemplateColumns.split(' ').filter(Boolean).length || 1; } catch (err) { /* ignore */ }
    var j = -1;
    if (e.key === 'ArrowLeft') j = i - 1;
    else if (e.key === 'ArrowRight') j = i + 1;
    else if (e.key === 'ArrowUp') j = i - cols;
    else if (e.key === 'ArrowDown') j = i + cols;
    else if (e.key === 'Home') j = 0;
    else if (e.key === 'End') j = cells.length - 1;
    else if (e.key === 'Enter' || e.key === ' ') { cell.click(); return true; }
    else if (e.key === 'ContextMenu' || (e.shiftKey && e.key === 'F10')) {
      var r = cell.getBoundingClientRect();
      var x = r.left + r.width / 2, y = r.top + r.height / 2;
      closeCtx();
      if (cell.dataset.kind === 'folder') openFolderMenu(cell.dataset.gid, x, y);
      else openAppMenu(cell.dataset.path, x, y);
      return true;
    } else if (e.key === 'Escape') {
      if (model.folderId) return false; // 让全局 Esc 关闭文件夹
      if (IS_TAB) { focusSearch(); return true; }
      return false;
    }
    // 这里只处理方向键/Home/End；Tab、字母等其它键必须交回默认处理。
    // 以前任何未识别的键都会被当成 j=0，导致 Tab 在文件夹里永远跳回第一格、字母无法触发搜索。
    if (j < 0) return false;
    if (j >= cells.length) j = cells.length - 1;
    focusCell(cells[j]);
    return true;
  }
  function onRootFocusIn(e) {
    var c = e.target && e.target.closest ? e.target.closest('.lp-cell') : null;
    if (!c) return;
    model.keyFocus = cellKeyOf(c);
    var g = gridOf(c);
    if (g) focusableCells(g).forEach(function (x) { x.tabIndex = -1; });
    c.tabIndex = 0;
  }

  function onDocKeyDown(e) {
    if (!visible) return;
    var ae = document.activeElement;
    var focusedCell = ae && ae.closest ? ae.closest('.lp-cell') : null;
    if (!(e.metaKey || e.ctrlKey || e.altKey)) {
      if (focusedCell) {
        if (handleCellKey(e, focusedCell)) { e.preventDefault(); e.stopPropagation(); return; }
      } else if (ae === refs.search && e.key === 'ArrowDown' && model.items.length) {
        // 搜索框按 ↓ 进入结果网格
        var rg = model.folderId ? refs.folderPanel.querySelector('.lp-grid') : (refs.track.querySelector('.lp-page[data-page="' + model.page + '"] .lp-grid'));
        var rc = focusableCells(rg);
        if (rc.length) { e.preventDefault(); focusCell(rc[0]); return; }
      }
    }
    // 右键菜单：↑/↓/Home/End 在可用项间移动；Tab 关闭并回到原焦点；Esc 由下面统一处理。
    if (ctxOpen) {
      var items = ctxEnabledItems();
      if (items.length && (e.key === 'ArrowDown' || e.key === 'ArrowUp' || e.key === 'Home' || e.key === 'End')) {
        e.preventDefault(); e.stopPropagation();
        var mi = items.indexOf(ae);
        var mnext = 0;
        if (e.key === 'ArrowDown') mnext = (mi + 1) % items.length;
        else if (e.key === 'ArrowUp') mnext = (mi - 1 + items.length) % items.length;
        else if (e.key === 'End') mnext = items.length - 1;
        try { items[mnext].focus(); } catch (errA) { /* ignore */ }
        return;
      }
      if (e.key === 'Tab') {
        e.preventDefault(); e.stopPropagation();
        closeCtx(true);
        return;
      }
      // Enter / Space 交给菜单按钮原生点击；其它按键不外泄到背后的网格。
      if (e.key !== 'Escape' && e.key !== 'Esc' && e.key !== 'Enter' && e.key !== ' ' && ae !== refs.ctx) return;
    }
    if (dragInfo && dragInfo.active) {
      if (e.key === 'Escape' || e.key === 'Esc') { e.preventDefault(); cleanupDrag(); }
      return;
    }
    if (e.key === 'Escape' || e.key === 'Esc') {
      var handledEsc = false;
      if (e.target === refs.search || modalState || ctxOpen || model.folderId || model.search || !IS_TAB) {
        handledEsc = handleEscape();
      }
      if (handledEsc) {
        lastKeyEscapeAt = Date.now();
        e.preventDefault();
        e.stopPropagation();
      }
      return;
    }
    if (modalState) {
      if (e.key === 'Tab') {
        // 焦点陷阱：Tab / Shift+Tab 只在弹窗内可用元素间循环，不再跑到背后的启动台。
        var mf = modalFocusables();
        if (mf.length) {
          e.preventDefault();
          var mj = mf.indexOf(ae);
          var mn = mj < 0 ? 0 : mj + (e.shiftKey ? -1 : 1);
          if (mn < 0) mn = mf.length - 1;
          if (mn >= mf.length) mn = 0;
          try { mf[mn].focus(); } catch (errB) { /* ignore */ }
        }
        return;
      }
      if (e.key === 'Enter' && modalState.mode === 'prompt' && e.target === refs.modalInput) {
        e.preventDefault();
        modalSubmit();
      }
      return;
    }
    if (ctxOpen) return;
    if (model.folderId) {
      if (e.key === 'Tab') {
        // 文件夹面板是 aria-modal 对话框：Tab 在文件夹内图标间循环（空文件夹时停在面板本身）。
        e.preventDefault();
        var fgrid = refs.folderPanel ? refs.folderPanel.querySelector('.lp-folder-grid') : null;
        var fcells = focusableCells(fgrid);
        if (!fcells.length) {
          try { refs.folderPanel.focus({ preventScroll: true }); } catch (errC) { /* ignore */ }
          return;
        }
        var fj = fcells.indexOf(ae);
        var fn = fj < 0 ? 0 : fj + (e.shiftKey ? -1 : 1);
        if (fn < 0) fn = fcells.length - 1;
        if (fn >= fcells.length) fn = 0;
        focusCell(fcells[fn]);
      }
      return;
    }
    if (e.metaKey || e.ctrlKey || e.altKey) return;
    var target = e.target;
    var inInput = target === refs.search || (target && (target.tagName === 'INPUT' || target.tagName === 'TEXTAREA'));
    if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') {
      if (inInput) {
        try {
          var s = refs.search.selectionStart, s2 = refs.search.selectionEnd, len = refs.search.value.length;
          if (s !== s2) return;
          if (e.key === 'ArrowLeft' && s > 0) return;
          if (e.key === 'ArrowRight' && s < len) return;
        } catch (err) { return; }
      }
      if (model.pages <= 1) return;
      if (turnPage(e.key === 'ArrowRight' ? 1 : -1)) e.preventDefault();
      return;
    }
    if (e.key === 'Enter') {
      if (model.search.trim() && model.items.length) {
        var first = model.items[0];
        e.preventDefault();
        if (first.kind === 'folder') openFolder(first.group.id);
        else openApp(first.app.path);
      }
      return;
    }
    if (!inInput && !e.isComposing && e.key && e.key.length === 1) {
      e.preventDefault();
      focusSearch();
      refs.search.value = refs.search.value + e.key;
      model.search = refs.search.value;
      model.page = 0;
      render();
    }
  }

  // ---------- 拖拽 ----------
  function clearDropIndicators() {
    if (!root) return;
    Array.prototype.forEach.call(root.querySelectorAll('.is-dragover,.is-drop,.is-folder-target'), function (n) {
      // 以前漏删 is-folder-target：拖到某个应用图标上（准备建文件夹）后，
      // 白边大框会一直留在那个格子上，看起来像悬停框没去掉。
      n.classList.remove('is-dragover', 'is-drop', 'is-folder-target');
    });
    // 文件夹面板的拖入高亮也一起清掉
    if (refs.folderLayer) refs.folderLayer.classList.remove('is-drop');
    if (refs.viewport) refs.viewport.classList.remove('is-drop');
  }

  function cleanupDrag() {
    model.drag = null;
    if (dragInfo) {
      if (dragInfo.ghost && dragInfo.ghost.parentNode) dragInfo.ghost.parentNode.removeChild(dragInfo.ghost);
      dragInfo = null;
    }
    clearDropIndicators();
    if (!root) return;
    Array.prototype.forEach.call(root.querySelectorAll('.is-dragging'), function (n) { n.classList.remove('is-dragging'); });
    if (refs.folderLayer) refs.folderLayer.classList.remove('is-drag-out');
  }

  function markDrop(el, cls) {
    if (!el.classList.contains(cls)) {
      clearDropIndicators();
      el.classList.add(cls);
    }
  }

  // ---------- 指针拖拽（不用 HTML5 DnD；WKWebView 里更稳，松手在图标或名字上都算落在这个格子） ----------
  function onSuppressAfterDrag(e) {
    dbgClick('capture-click suppress=' + suppressClick + ' target=' + (e.target && e.target.className));
    if (!suppressClick) return;
    e.preventDefault();
    e.stopPropagation();
    suppressClick = false;
  }

  function dragGhostFor(cell) {
    var g = h('div', { class: 'lp-drag-ghost' });
    var box = cell.querySelector('.lp-icon-box');
    if (box) g.appendChild(box.cloneNode(true));
    return g;
  }

  function resolveDropTarget(x, y, info) {
    var t = document.elementFromPoint(x, y);
    if (!t || !t.closest) return null;
    var folderCell = t.closest('.lp-cell[data-kind="folder"]');
    if (folderCell) {
      var fid = folderCell.dataset.gid;
      if (info.kind === 'folder') {
        if (info.scope !== 'main' || !fid || fid === info.gid) return null;
        return { el: folderCell, mode: 'reorder', token: folderToken(fid) };
      }
      return { el: folderCell, mode: 'folder', gid: fid };
    }
    var appCellEl = t.closest('.lp-cell[data-kind="app"]');
    if (appCellEl && appCellEl.dataset.path !== info.path) {
      if (info.kind === 'folder' && info.scope === 'main' && appCellEl.dataset.scope === 'main') {
        return { el: appCellEl, mode: 'reorder', token: appCellEl.dataset.path };
      }
      if (info.scope === 'main' && appCellEl.dataset.scope === 'main') {
        var onIcon = false;
        try {
          var rb = appCellEl.querySelector('.lp-icon-box').getBoundingClientRect();
          onIcon = x >= rb.left && x <= rb.right && y >= rb.top && y <= rb.bottom;
          if (!onIcon) {
            var nb = appCellEl.querySelector('.lp-name');
            if (nb) {
              var nbRect = nb.getBoundingClientRect();
              onIcon = x >= nbRect.left && x <= nbRect.right && y >= nbRect.top && y <= nbRect.bottom;
            }
          }
        } catch (err) { /* ignore */ }
        return { el: appCellEl, mode: onIcon ? 'folder-target' : 'reorder', path: appCellEl.dataset.path, token: appCellEl.dataset.path };
      }
      if (info.scope === 'folder' && appCellEl.dataset.scope === 'folder' && appCellEl.dataset.gid === info.gid) {
        return { el: appCellEl, mode: 'folder-reorder', path: appCellEl.dataset.path };
      }
    }
    if (info.scope === 'folder' && model.folderId && !t.closest('.lp-folder-panel')) {
      return { el: refs.folderLayer, mode: 'remove-from-folder', gid: model.folderId };
    }
    return null;
  }

  function onPointerDown(e) {
    dbgClick('pointerdown button=' + e.button + ' xy=' + e.clientX + ',' + e.clientY);
    if (e.button !== 0 || e.isPrimary === false) return;
    if (ctxOpen || (refs.modal && !refs.modal.hidden)) return;
    var cell = e.target && e.target.closest ? e.target.closest('.lp-cell') : null;
    if (!cell) return;
    if (!isItemArtHit(e, cell)) return;   // 从格子空白按下不拖动图标
    var kind = cell.dataset.kind;
    if (kind !== 'app' && kind !== 'folder') return;
    if (model.search.trim()) return;
    var path = cell.dataset.path || '';
    var gid0 = cell.dataset.gid || '';
    if (kind === 'app' && !path) return;
    if (kind === 'folder' && !gid0) return;
    cleanupDrag();
    dragInfo = {
      cell: cell, kind: kind, path: path,
      token: kind === 'folder' ? folderToken(gid0) : path,
      scope: cell.dataset.scope || 'main',
      gid: gid0 || (cell.dataset.scope === 'folder' ? model.folderId : null),
      pointerId: e.pointerId, startX: e.clientX, startY: e.clientY,
      active: false, ghost: null, dropKey: '', edgeDir: 0, edgeAt: 0
    };
  }

  function onPointerMove(e) {
    if (!dragInfo || e.pointerId !== dragInfo.pointerId) return;
    if (!dragInfo.active) {
      if (Math.abs(e.clientX - dragInfo.startX) < 10 && Math.abs(e.clientY - dragInfo.startY) < 10) return;
      dragInfo.active = true;
      model.drag = { path: dragInfo.path, scope: dragInfo.scope, gid: dragInfo.gid };
      dragInfo.cell.classList.add('is-dragging');
      if (dragInfo.scope === 'folder' && refs.folderLayer) refs.folderLayer.classList.add('is-drag-out');
      dragInfo.ghost = dragGhostFor(dragInfo.cell);
      root.appendChild(dragInfo.ghost);
      closeCtx();
      try { dragInfo.cell.setPointerCapture(e.pointerId); } catch (err) { /* ignore */ }
    }
    e.preventDefault();
    if (dragInfo.ghost) {
      dragInfo.ghost.style.left = e.clientX + 'px';
      dragInfo.ghost.style.top = e.clientY + 'px';
    }
    // 拖到左右边缘停留：翻页，文件夹和应用都能跨页拖
    var edgeDir = e.clientX < 36 ? -1 : (e.clientX > (window.innerWidth - 36) ? 1 : 0);
    if (edgeDir) {
      var nowEdge = Date.now();
      if (dragInfo.edgeDir !== edgeDir) { dragInfo.edgeDir = edgeDir; dragInfo.edgeAt = nowEdge; }
      else if (nowEdge - dragInfo.edgeAt > 420) {
        if (setPage(model.page + edgeDir)) dragInfo.dropKey = '';
        dragInfo.edgeAt = nowEdge;
      }
    } else { dragInfo.edgeDir = 0; dragInfo.edgeAt = 0; }
    var res = resolveDropTarget(e.clientX, e.clientY, dragInfo);
    var key = res ? (res.mode + '|' + (res.path || res.gid || res.token || '')) : '';
    if (key === dragInfo.dropKey) return;
    dragInfo.dropKey = key;
    clearDropIndicators();
    if (!res) return;
    if (res.mode === 'folder' || res.mode === 'remove-from-folder') markDrop(res.el, 'is-drop');
    else if (res.mode === 'folder-target') markDrop(res.el, 'is-folder-target');
    else markDrop(res.el, 'is-dragover');
  }

  function onPointerUp(e) {
    dbgClick('pointerup pid=' + e.pointerId + ' drag=' + (dragInfo ? 'yes' : 'no') + ' active=' + (dragInfo ? dragInfo.active : '') + ' xy=' + e.clientX + ',' + e.clientY);
    if (!dragInfo || e.pointerId !== dragInfo.pointerId) return;
    var info = dragInfo;
    if (!info.active) { dragInfo = null; return; }
    e.preventDefault();
    var res = resolveDropTarget(e.clientX, e.clientY, info);
    cleanupDrag();
    suppressClick = true;
    setTimeout(function () { suppressClick = false; }, 80);
    if (!res) return;
    if (res.mode === 'folder' && info.kind === 'app') assignToGroup(info.path, res.gid);
    else if (res.mode === 'folder-target') createFolderWithApps(info.path, res.path);
    else if (res.mode === 'reorder') reorderMainDrop(info.token, res.token);
    else if (res.mode === 'folder-reorder') reorderFolderDrop(info.gid, info.path, res.path);
    else if (res.mode === 'remove-from-folder') removeFromGroup(info.path, res.gid);
  }

  function onPointerCancel(e) {
    if (!dragInfo || e.pointerId !== dragInfo.pointerId) return;
    cleanupDrag();
  }

  function onDragStart(e) {
    var cell = e.target && e.target.closest ? e.target.closest('.lp-cell') : null;
    if (!cell) return;
    if (cell.dataset.kind !== 'app' || model.search.trim()) { e.preventDefault(); return; }
    var path = cell.dataset.path;
    if (!path) return;
    var scope = cell.dataset.scope || 'main';
    model.drag = { path: path, scope: scope, gid: cell.dataset.gid || (scope === 'folder' ? model.folderId : null) };
    cell.classList.add('is-dragging');
    if (scope === 'folder' && refs.folderLayer) refs.folderLayer.classList.add('is-drag-out');
    try {
      if (e.dataTransfer) {
        e.dataTransfer.effectAllowed = 'move';
        e.dataTransfer.setData('text/plain', path);
      }
    } catch (err) { /* ignore */ }
    closeCtx();
  }

  function onDragOver(e) {
    var drag = model.drag;
    if (!drag) return;
    var target = e.target;
    if (!target || !target.closest) return;
    var folderCell = target.closest('.lp-cell[data-kind="folder"]');
    if (folderCell) {
      e.preventDefault();
      try { if (e.dataTransfer) e.dataTransfer.dropEffect = 'move'; } catch (err) { /* ignore */ }
      markDrop(folderCell, 'is-drop');
      return;
    }
    var appCellEl = target.closest('.lp-cell[data-kind="app"]');
    if (appCellEl && appCellEl.dataset.path !== drag.path) {
      if (drag.scope === 'main' && appCellEl.dataset.scope === 'main') {
        e.preventDefault();
        var targetBox = appCellEl.querySelector('.lp-icon-box');
        var onIcon = false;
        try {
          var rb = targetBox.getBoundingClientRect();
          onIcon = e.clientX >= rb.left && e.clientX <= rb.right && e.clientY >= rb.top && e.clientY <= rb.bottom;
        } catch (err) { /* ignore */ }
        markDrop(appCellEl, onIcon ? 'is-folder-target' : 'is-dragover');
        return;
      }
      if (drag.scope === 'folder' && appCellEl.dataset.scope === 'folder' && appCellEl.dataset.gid === drag.gid) {
        e.preventDefault();
        markDrop(appCellEl, 'is-dragover');
        return;
      }
    }
    if (drag.scope === 'folder' && model.folderId && !target.closest('.lp-folder-panel')) {
      e.preventDefault();
      try { if (e.dataTransfer) e.dataTransfer.dropEffect = 'move'; } catch (err) { /* ignore */ }
      markDrop(refs.folderLayer, 'is-drop');
    }
  }

  function onDragLeave(e) {
    var target = e.target;
    if (!target || !target.closest) return;
    var cell = target.closest('.lp-cell');
    if (cell && !(e.relatedTarget && cell.contains(e.relatedTarget))) cell.classList.remove('is-dragover', 'is-drop');
    if (refs.folderLayer && target.closest('.lp-folder-layer') && !(e.relatedTarget && refs.folderLayer.contains(e.relatedTarget))) {
      refs.folderLayer.classList.remove('is-drop');
    }
  }

  function onDrop(e) {
    var drag = model.drag;
    if (!drag) return;
    var target = e.target;
    if (!target || !target.closest) return;
    var folderCell = target.closest('.lp-cell[data-kind="folder"]');
    if (folderCell) {
      e.preventDefault();
      var gid = folderCell.dataset.gid;
      cleanupDrag();
      assignToGroup(drag.path, gid);
      return;
    }
    var appCellEl = target.closest('.lp-cell[data-kind="app"]');
    if (appCellEl && appCellEl.dataset.path !== drag.path) {
      if (drag.scope === 'main' && appCellEl.dataset.scope === 'main') {
        e.preventDefault();
        var tp = appCellEl.dataset.path;
        var tbox = appCellEl.querySelector('.lp-icon-box');
        var droppedOnIcon = false;
        try {
          var rr = tbox.getBoundingClientRect();
          droppedOnIcon = e.clientX >= rr.left && e.clientX <= rr.right && e.clientY >= rr.top && e.clientY <= rr.bottom;
        } catch (err) { /* ignore */ }
        cleanupDrag();
        // 拖到另一个应用图标上 = 自动新建文件夹（Launchpad/LaunchOS 行为）；
        // 拖到图标外沿的单元区域 = 调整顺序。
        if (droppedOnIcon) createFolderWithApps(drag.path, tp);
        else reorderMainDrop(drag.path, tp);
        return;
      }
      if (drag.scope === 'folder' && appCellEl.dataset.scope === 'folder' && appCellEl.dataset.gid === drag.gid) {
        e.preventDefault();
        var tp2 = appCellEl.dataset.path, gid2 = drag.gid;
        cleanupDrag();
        reorderFolderDrop(gid2, drag.path, tp2);
        return;
      }
    }
    if (drag.scope === 'folder' && model.folderId && !target.closest('.lp-folder-panel')) {
      e.preventDefault();
      var gid3 = model.folderId;
      cleanupDrag();
      removeFromGroup(drag.path, gid3);
    }
  }

  // ---------- 横向翻页 = 原生滚动；这里只做垂直鼠标滚轮兜底 ----------
  // 横向触控板手势一律不拦截（不 preventDefault），交给 .lp-viewport 的原生 scroll-snap：
  // WebKit 自己处理 phase/惯性/橡皮筋/吸附与手势排队。只监听 passive，不吞任何后续事件。
  // 垂直方向（鼠标滚轮）容器本身不可滚，作为分页兜底；不锁定整段动画，连续档位按顺序翻页。
  function applyScrollSync() {
    var vp = refs.viewport;
    if (!vp || vp.hidden) return;
    // 2027-01-01 翻页重构任务 3（onScroll 守卫）：手势跟手（gestureActive）或收尾（programmaticTarget 非空，含残差动画）
    // 期间不写 model.page（只保留诊断读取），避免 scrollLeft 赋值/跟手把页码改回旧页；两者都空闲才按 scrollLeft 同步。
    if (gestureActive || programmaticTarget != null) return;
    syncPageFromScroll();
  }

  // scroll 事件用 rAF 合并（每帧最多一次；不读布局、不重建 DOM）。
  // rAF 在窗口不可见/离屏时可能暂停：80ms 兜底保证页码/圆点仍能同步（可见时不会走到兜底）。
  function onViewportScroll() {
    if (!scrollSyncRAF && !scrollSyncTimer) {
      scrollSyncRAF = requestAnimationFrame(function () {
        scrollSyncRAF = 0;
        if (scrollSyncTimer) { clearTimeout(scrollSyncTimer); scrollSyncTimer = null; }
        applyScrollSync();
      });
      scrollSyncTimer = setTimeout(function () {
        scrollSyncTimer = null;
        if (scrollSyncRAF) { cancelAnimationFrame(scrollSyncRAF); scrollSyncRAF = 0; }
        applyScrollSync();
      }, 80);
    }
  }

  // 指针直接落在搜索框/圆点按钮等交互控件上时，横向手势仍会命中控件而非 .lp-viewport（顶部/圆点容器的空白处
  // 已通过 pointer-events:none 穿透到滚动容器）：这里把位移转交给同一个 .lp-viewport。
  // 逐事件跟随、不 preventDefault、不锁；期间临时关吸附，停手后恢复 mandatory 由浏览器吸附。
  // 不再限制「单次手势最多跨一页」：松手后由吸附落到最近页，长滑可以连续跨页，更接近原生。
  function cancelForwardScroll() {
    if (forwardIdle) { clearTimeout(forwardIdle); forwardIdle = null; }
    forwardActive = false;
    forwardAcc = 0;
    forwardSnapped = false;
    if (refs.viewport) refs.viewport.classList.remove('is-forwarding');
  }

  function endForwardScroll() {
    if (forwardIdle) { clearTimeout(forwardIdle); forwardIdle = null; }
    if (!forwardActive) return;
    var wasSnapped = forwardSnapped;
    forwardActive = false;
    forwardAcc = 0;
    forwardSnapped = false;
    var vp = refs.viewport;
    if (vp) vp.classList.remove('is-forwarding');
    if (!vp || wasSnapped) return;   // 已经在滑动途中吸附了：不要再重复翻页
    var w = vp.clientWidth || 0;
    var pages = model.pages || 1;
    var p = Math.max(0, Math.min(pages - 1, Math.round(vp.scrollLeft / Math.max(1, w))));
    model.page = p;
    if (!legacyStartTransformPaging(p)) syncPageFromScroll();
    syncDots();
  }

  function forwardHorizontal(dx, k) {
    var vp = refs.viewport;
    if (!vp) return;
    var w = vp.clientWidth || 0;
    if (!w) return;
    if (!forwardActive) {
      forwardActive = true;
      forwardSnapped = false;
      forwardStartLeft = vp.scrollLeft;
      forwardAcc = 0;
      vp.classList.add('is-forwarding');
    }
    clearTimeout(forwardIdle);
    // 2026-12-31 17:21 浮引 60fps 录屏逐帧分析：原来触控板抬起后的惯性(momentum) wheel 事件也会被累计，
    // 一直累计到惯性结束(80ms 无事件)才吸附 → 两次 0.73/0.78s 的长翻页；快的两次 0.27–0.35s。
    // 改为：手滑累计位移一过阈值（页宽 18%，≥60px）就立刻吸附到下一页，并忽略剩下的惯性事件
    //（否则惯性继续把 scrollLeft 推过头）。停手 90ms 无事件后复位。
    forwardIdle = setTimeout(endForwardScroll, 90);
    if (forwardSnapped) return;
    var pages = model.pages || 1;
    var lo = 0;
    var hi = Math.max(0, (pages - 1) * w);
    forwardAcc += dx * k;
    vp.scrollLeft = Math.max(lo, Math.min(hi, forwardStartLeft + forwardAcc));
    // 页宽 10%（1920 屏约 192px）翻页；吸附后 420ms 内阈值提到 35%，避免触控板残留惯性又触发一次翻页。
    var sinceSnap = Date.now() - lastSnapAt;
    var threshold = sinceSnap < 420 ? Math.max(120, w * 0.35) : Math.max(48, w * 0.10);
    if (Math.abs(forwardAcc) >= threshold) {
      var dir = forwardAcc > 0 ? 1 : -1;
      var target = Math.max(0, Math.min(pages - 1, model.page + dir));
      forwardSnapped = true;
      lastSnapAt = Date.now();
      if (target !== model.page) {
        model.page = target;
        legacyStartTransformPaging(target);
        syncDots();
      }
    }
  }

  function onWheel(e) {
    if (!visible || model.folderId || modalState || ctxOpen) return;
    if (e.ctrlKey) return;   // 触控板捏合缩放
    var dx = e.deltaX || 0, dy = e.deltaY || 0;
    // 横向（或偏横向）手势：完全不处理，不阻止默认行为，让原生滚动接手。
    if (Math.abs(dx) > 0 && Math.abs(dx) >= Math.abs(dy) * 0.5) {
      // 方案 C 打开后：横向手势完全交给原生 NSEvent 闸门 + __lpGestureBegin/End（不在这里逐事件转发/取消动画）
      if (hybridPaging) return;
      // 2026-12-31 18:40：JS 接管横向手势（自己写状态机）反复出现「滑一页翻不动 / 不能来回滑」，
      // 已回退为稳定的原生横向滚动 + scroll-snap（之前一直能来回滑）。程序化翻页（圆点/方向键/滚轮）
      // 仍走 transform 240ms 合成动画，不受影响。
      if (programmaticTarget != null) cancelPagingToScroll();
      wheelAcc = 0;
      var kk = e.deltaMode === 1 ? 16 : (e.deltaMode === 2 ? 360 : 1);
      if (refs.viewport && !refs.viewport.contains(e.target)) {
        // 指针在顶部搜索区/底部圆点等非滚动区域：把横向位移交给同一滚动容器
        forwardHorizontal(dx, kk);
      } else if (forwardActive) {
        endForwardScroll();
      }
      return;
    }
    if (!dy) return;
    if (forwardActive) endForwardScroll();
    var now = Date.now();
    if (now < wheelCooldownUntil) return;   // 只合并过密的垂直档位，不拦截事件
    var k = e.deltaMode === 1 ? 16 : (e.deltaMode === 2 ? 360 : 1);
    var d = dy * k;
    if (wheelAcc && (d > 0) !== (wheelAcc > 0)) wheelAcc = 0;   // 方向反转重新累计
    wheelAcc += d;
    clearTimeout(wheelIdle);
    wheelIdle = setTimeout(function () { wheelAcc = 0; }, 180);
    if (Math.abs(wheelAcc) >= 36) {
      var dir = wheelAcc > 0 ? 1 : -1;
      wheelAcc = 0;
      if (turnPage(dir)) wheelCooldownUntil = now + 140;
    }
  }

  // ---------- 事件绑定 ----------
  function bindRootEvents() {
    root.addEventListener('click', onRootClick);
    root.addEventListener('contextmenu', onRootContextMenu);
    root.addEventListener('focusin', onRootFocusIn);
    root.addEventListener('input', onRootInput);
    root.addEventListener('pointerdown', onPointerDown);
    // LAU-04：按下轻缩（只在命中图标/名称时；整格空白不触发）
    root.addEventListener('pointerdown', function (e) {
      var c = e.target && e.target.closest && e.target.closest('.lp-cell');
      if (c && c.dataset.kind !== 'spacer' && isItemArtHit(e, c)) c.classList.add('is-pressed');
    }, true);
    var clearPressed = function () {
      Array.prototype.forEach.call(root.querySelectorAll('.lp-cell.is-pressed'), function (c) { c.classList.remove('is-pressed'); });
    };
    root.addEventListener('pointerup', clearPressed, true);
    root.addEventListener('pointercancel', clearPressed, true);
    document.addEventListener('pointerup', clearPressed, true);
    root.addEventListener('pointermove', onPointerMove);
    // 名称 hover 同步放大图标（由 JS 加 class，不依赖 :has；macOS 12 也生效）
    root.addEventListener('pointerover', function (e) {
      var n = e.target && e.target.closest && e.target.closest('.lp-name');
      if (!n) return;
      var cell = n.closest('.lp-cell');
      var ic = cell && cell.querySelector('.lp-icon-box');
      if (ic) ic.classList.add('is-name-hover');
    });
    root.addEventListener('pointerout', function (e) {
      var n = e.target && e.target.closest && e.target.closest('.lp-name');
      if (!n) return;
      if (e.relatedTarget && n.contains(e.relatedTarget)) return;
      var cell = n.closest('.lp-cell');
      var ic = cell && cell.querySelector('.lp-icon-box');
      if (ic) ic.classList.remove('is-name-hover');
    });
    root.addEventListener('pointerup', onPointerUp);
    root.addEventListener('pointercancel', onPointerCancel);
    root.addEventListener('click', onSuppressAfterDrag, true);
    if (refs.viewport) refs.viewport.addEventListener('scroll', onViewportScroll, { passive: true });
    root.addEventListener('wheel', onWheel, { passive: true });
  }

  function bindGlobalEvents() {
    if (listenersBound) return;
    listenersBound = true;
    document.addEventListener('mousedown', onDocMouseDown, true);
    document.addEventListener('keydown', onDocKeyDown, true);
    document.addEventListener('dragend', cleanupDrag);
    window.addEventListener('resize', onResize);
    window.addEventListener('blur', cleanupDrag);
  }

  function bootRoot(rootEl, apiObj) {
    root = rootEl;
    pageEl = rootEl;
    api = apiObj || null;
    model = resetModel();
    buildSkeleton();
    bindRootEvents();
    applyTexts();
    measureLayout();
    render();
  }

  // 原生按当前屏幕 visibleFrame 注入菜单栏 / 程序坞的上下占用（逻辑像素）。
  // 浮层是整屏窗口、层级低于 Dock(20) 与菜单栏(24)：两者会盖在窗口之上，搜索框与分页点必须让开。
  // CSS 变量同时驱动 .lp-top/.lp-dots 的 padding、滚动热区高度（--lp-top-h/--lp-dots-h）与每页行数计算。
  window.__launcherSetInsets = function (top, bottom) {
    if (IS_TAB || !root) return;
    var t = Math.max(0, Number(top) || 0);
    var b = Math.max(0, Number(bottom) || 0);
    root.style.setProperty('--lo-inset-top', t + 'px');
    root.style.setProperty('--lo-inset-bottom', b + 'px');
    var changed = measureLayout();
    if (changed) render();
    else applyPageTransform();
  };

  // 全屏浮层生命周期（原生在窗口显示/网页加载完成时调用）
  window.__launcherShow = function () {
    if (IS_TAB || !root) return;
    visible = true;
    // 入场：先移除 is-open 让内容回到 opacity:0 / scale(1.04)，再把 is-open 加上触发 .18s 过渡
    // （原生窗口同时做 alpha 0→1）。先强制一次样式计算，确保连续打开/关闭也能重新播放。
    if (!overlayEntranceShown) {
      overlayEntranceShown = true;
      root.classList.remove('is-open');
      void root.offsetWidth;
      requestAnimationFrame(function () { if (root) root.classList.add('is-open'); });
    }
    closeCtx();
    if (modalState) cancelModal();
    cleanupDrag();
    var hadSearch = !!(model.search || (refs.search && refs.search.value));
    var hadFolder = !!model.folderId;
    model.search = '';
    if (refs.search) refs.search.value = '';
    model.page = 0;
    model.folderId = null;
    measureLayout();
    // 已加载过且没有搜索/文件夹要清：不要每次打开都重建全部页的 DOM（几百张图标同时解码是打开卡顿主因）
    if (!model.loaded || hadSearch || hadFolder) render();
    else { applyPageTransform(); renderFolder(); applyRovingFocus(); }
    focusSearchSoon();
    // 每次打开都全量取列表 + 全部图标 base64 是卡顿主因之一；30 秒内再次打开直接用内存结果
    if (bridgeAvailable() && (!model.loaded || Date.now() - model.lastLoadedAt > 30000)) {
      fetchList({ full: true, silent: model.loaded });
    }
    if (hybridPaging) { lastPagingStateMsg = ''; reportPagingState(); }
    refreshHotkeyGuide();
  };

  // 关闭：原生在开始窗口淡出（~0.11s）前调用，让内容同步淡出
  window.__launcherHide = function () {
    if (IS_TAB || !root) return;
    overlayEntranceShown = false;
    if (hybridPaging) finishPagingNow();
    root.classList.remove('is-open');
    // 2026-12-31：隐藏时复位搜索框的输入焦点上报，否则下次 ⌥Space 会被「输入中」抑制掉。
    try { if (window.__launcherReportFocus) window.__launcherReportFocus(false); } catch (e) {}
  };

  // Esc：先让网页处理（弹窗/菜单/文件夹/搜索），网页没处理时原生兜底关闭。
  window.__launcherEscape = function () {
    if (Date.now() - lastKeyEscapeAt < 160) return true; // 同一次按键的重复通知
    return handleEscape();
  };

  function initOverlay() {
    var el = document.getElementById('loRoot');
    if (!el) return;
    visible = true;
    bootRoot(el, null);
    bindGlobalEvents();
    bindHotkeyGuide();
    if (!bridgeAvailable()) {
      model.loading = false;
      model.error = t('原生桥不可用：请从流光拾账中打开启动台浮层。', 'Native bridge unavailable: open the Launcher from 流光拾账.');
      render();
      return;
    }
    fetchList({ full: true });
    focusSearchSoon();
  }

  // ---------- 主窗口页签生命周期 ----------
  function mount(rootEl, a) {
    api = a || {};
    lang = String((api && api.lang) || 'zh').toLowerCase().indexOf('en') === 0 ? 'en' : 'zh';
    mounted = true;
    visible = true;
    var canvas = h('div', { class: 'lch-page lp-root' });
    rootEl.replaceChildren(canvas);
    bootRoot(canvas, api);
    bindGlobalEvents();
    return fetchList({ full: true });
  }

  function onShow() {
    visible = true;
    if (!mounted || !root) return;
    var changed = measureLayout();
    if (changed) render();
    else applyPageTransform();
    focusSearchSoon();
    if (!model.loaded) {
      if (!model.loading) fetchList({ full: true });
    } else if (Date.now() - model.lastLoadedAt > 30000) {
      fetchList({ full: true, silent: true });
    }
    startPoll();
  }

  function onHide() {
    visible = false;
    stopPoll();
    closeCtx();
    if (modalState) cancelModal();
    pendingTimers.forEach(function (x) { clearTimeout(x); });
    pendingTimers = [];
    cleanupDrag();
    if (model.folderId) { model.folderId = null; renderFolder(); }
  }

  function onLanguage(l) {
    var next = l ? String(l) : String((api && api.lang) || '');
    lang = next.toLowerCase().indexOf('en') === 0 ? 'en' : 'zh';
    if (!mounted || !root) return;
    if (modalState) cancelModal();
    closeCtx();
    applyTexts();
    render();
  }

  // ---------- 设置项（挂到看板设置页，与浮层/页签共用原生 prefs） ----------
  function settingsToast(a, r, fallback) {
    try {
      if (a && typeof a.toast === 'function') a.toast((r && r.msg) || fallback, !!(r && r.ok === false));
    } catch (e) { /* ignore */ }
  }

  var settings = [
    {
      id: 'showDockIcon',
      label: { zh: '在程序坞显示图标', en: 'Show icon in Dock' },
      desc: { zh: '默认开启。开启后流光拾账会像普通应用一样出现在程序坞，点击程序坞图标即可打开启动台浮层；关闭后恢复菜单栏常驻应用（打开浮层期间会临时显示 Dock 图标，关闭浮层后自动隐藏）。',
        en: 'On by default. 流光拾账 appears in the Dock and clicking its Dock icon opens the Launcher overlay. Turn off to return to a menu-bar-only app; the Dock icon is shown temporarily while the overlay is open and hidden again when it closes.' },
      type: 'toggle',
      default: true,
      async get(a) {
        try {
          var r = await a.call('launcher.prefs.get', {});
          if (r && r.prefs && typeof r.prefs.showDockIcon === 'boolean') return r.prefs.showDockIcon;
        } catch (e) { /* ignore */ }
        return true;
      },
      async set(v, a) {
        try {
          var r = await a.call('launcher.prefs.set', { showDockIcon: !!v });
          settingsToast(a, r, v ? '已显示程序坞图标' : '已隐藏程序坞图标');
          return !!(r && r.ok !== false);
        } catch (e) { return false; }
      }
    },
  ];

  function registerFeature() {
    if (!window.TBFeatures || typeof window.TBFeatures.register !== 'function') return;
    window.TBFeatures.register({
      id: 'launcher',
      kind: 'tab',
      mount: mount,
      onShow: onShow,
      onHide: onHide,
      onLanguage: onLanguage,
      settings: settings
    });
  }

  // ---------- 方案 C 对外接口与只读调试面 ----------
  // 混合分页开关（默认关闭，见 HYBRID_PAGING_DEFAULT）：true 时 .lp-viewport 取消 scroll-snap，
  // 由原生 NSEvent 闸门 + 下面的 __lpGestureBegin/End 单次收尾驱动；仅独立浮层生效（页签版没有原生 monitor）。
  window.__lpPagingHybrid = function (on) {
    if (IS_TAB) return false;
    var next = !!on;
    if (refs.viewport) refs.viewport.classList.toggle('lp-hybrid-paging', next);
    var changed = next !== hybridPaging;
    hybridPaging = next;
    if (!hybridPaging) {
      gestureActive = false;
      // 2027-01-01 翻页重构任务 3（C4 完整回退）：切回旧路径时把进行中的新收尾（残差动画/commit 重试）立即落位并清锁，
      // 避免动画悬空/锁残留；之后手势走原生 scroll-snap、程序化走 legacyStartTransformPaging/legacyFinishPaging。
      if (programmaticTarget != null || settleInFlightTarget != null || pagingRun || pagingTimer) finishPagingNow();
    }
    if (changed) { lastPagingStateMsg = ''; }
    if (hybridPaging) reportPagingState();
    else postPagingState();   // 关闭时也要让原生知道 enabled=false
    return hybridPaging;
  };

  // 原生 monitor 在首次判横时调用一次：记录手势基准页与起始 scrollLeft（跟手由 WebKit 原生滚动完成）。
  // 2027-01-01 翻页重构任务 2（C6）：若 programme 收尾/残差动画进行中（programmaticTarget!=null），新手势可打断：
  //   先读当前 computed tx（getComputedStyle）→ transition='none' → 把 tx 写回 inline（冻结当前帧，不跳变）→
  //   base=programmaticTarget、model.page=base、gestureStartLeft=vp.scrollLeft（已是 target*w）→ 清 programmaticTarget/定时器/token →
  //   gestureActive=true。冻结的残差在整段手势期间保持不变（visual = scrollLeft − tx）。
  window.__lpGestureBegin = function () {
    if (!hybridPaging || !pagingEnabledNow()) return false;
    if (gestureActive) return true;
    var vp = refs.viewport, track = refs.track;
    var nowMs = (window.performance && performance.now) ? performance.now() : Date.now();
    if (programmaticTarget != null) {
      var txNow = track ? readTrackTx(track) : 0;
      var frozenBase = programmaticTarget;
      if (track) {
        track.style.transition = 'none';
        track.style.transform = 'translate3d(' + txNow + 'px,0,0)';   // 与现行 translate3d 约定等价，冻结在当前残差
      }
      model.page = frozenBase;
      gestureBasePage = frozenBase;
      gestureStartLeft = vp ? vp.scrollLeft : 0;
      gestureStartTime = nowMs;
      programmaticTarget = null;
      programmaticUntil = 0;
      settleInFlightTarget = null;
      stopPagingRun();          // 停旧动画的轮询/监听/兜底（不清 transform：残差冻结在 inline 值）
      pagingToken++;            // 旧 transitionend/timer 回调全部失效
      gestureActive = true;
      if (PAGING_DEBUG_LOG) pagingLog('gestureBegin interrupt enabled=' + pagingEnabledNow() + ' base=' + gestureBasePage + ' txNow=' + txNow + ' scrollLeft=' + gestureStartLeft + ' dx=0 moved=0 elapsed=0 v=0 target=none');
      return true;
    }
    gestureActive = true;
    gestureBasePage = model.page;
    gestureStartLeft = vp ? vp.scrollLeft : 0;
    gestureStartTime = nowMs;
    if (PAGING_DEBUG_LOG) pagingLog('gestureBegin enabled=' + pagingEnabledNow() + ' base=' + gestureBasePage + ' scrollLeft=' + gestureStartLeft + ' programmaticTarget=' + programmaticTarget + ' dx=0 moved=0 elapsed=0 v=0 target=none');
    return true;
  };

  // 原生 monitor 在手势 ended/cancelled 时调用一次：settle 到目标页（±1 页、按位移阈值；取消回弹基准页）
  // 2027-01-01 P0（翻页速度口径一致）：第 4 个可选参数 elapsedMs 由 native 从手势 .began 起算（不再只从首个横向
  // changed 的 JS Begin 起算，避免 dt 偏小速度高估）；缺省（旧调用/未传）回退自身 gestureStartTime（向后兼容，3 参数语义不变）。
  window.__lpGestureEnd = function (dir, dx, cancelled, elapsedMs) {
    if (!hybridPaging || !pagingEnabledNow()) { gestureActive = false; return false; }
    var vp = refs.viewport;
    if (!vp) return false;
    var w = vp.clientWidth || 0;
    if (!w) return false;
    // 2027-01-01（53 号）：耗时缺省时用 Begin/End 的单调时钟差；无 Begin → 0 → 不启用速度判据
    var nowMs = (window.performance && performance.now) ? performance.now() : Date.now();
    var fallbackElapsed = gestureStartTime ? Math.max(0, nowMs - gestureStartTime) : 0;
    gestureStartTime = 0;
    var hasNativeElapsed = (typeof elapsedMs === 'number' && isFinite(elapsedMs));
    var elapsed = hasNativeElapsed ? Math.max(0, elapsedMs) : fallbackElapsed;
    var base;
    var moved;
    var velocityDx = 0;
    var velocityElapsed = 0;
    if (programmaticTarget != null) {
      base = programmaticTarget;            // 动画中排队的手势：以 pendingTarget 为基准
      moved = Number(dx) || 0;              // 原生累计 scrollingDeltaX（动画中 WebKit 未滚动）
      // 2027-01-01 P0：排队路径也用 native 传来的 elapsedMs（从 .began 起算）做速度判据；
      // 缺省 elapsedMs（旧 3 参数调用）→ elapsed=0 → 不启用速度 → 只走静态阈值 0.08w（向后兼容，53 号 §五）
      velocityDx = Number(dx) || 0;
      velocityElapsed = elapsed;
    } else if (gestureActive) {
      base = gestureBasePage;
      // 2027-01-01 翻页重构 v4（22:30 真机日志）：WebKit 原生 scrollLeft 与 NSEvent.scrollingDeltaX 方向相反
      // （dx=-489 → scrollLeft +483；dx=+378 → scrollLeft -374）。方向必须取实际视觉位移 Δ=scrollLeft−gestureStartLeft
      // 的符号；Δ<1（边界被夹住/未滚动）→ 不翻页；幅度=max(|Δ|,|dx|)（Begin 晚到少算由 dx 兜底）；
      // |dx|<1 时沿用 Δ（旧 3 参语义）。速度仍用 |dx|/max(elapsedMs,16)，阈值不变。
      var deltaLeft = vp.scrollLeft - gestureStartLeft;
      var nativeDx = Number(dx) || 0;
      if (Math.abs(nativeDx) < 1) {
        moved = deltaLeft;
      } else {
        var visualMag = Math.abs(deltaLeft);
        if (visualMag >= 1) {
          var dirSign = deltaLeft > 0 ? 1 : -1;
          moved = dirSign * Math.max(visualMag, Math.abs(nativeDx));
        } else {
          moved = 0;   // 边界无视觉位移：不翻
        }
      }
      velocityDx = Number(dx) || 0;
      velocityElapsed = elapsed;
    } else {
      base = model.page;
      moved = Number(dx) || 0;
      velocityDx = Number(dx) || 0;
      velocityElapsed = elapsed;
    }
    gestureActive = false;
    var target = decidePagingTarget({
      base: base, moved: moved, threshold: gestureThreshold(w), minMoved: gestureMinMoved(w),
      dx: velocityDx, elapsedMs: velocityElapsed, velocityThreshold: GESTURE_VELOCITY_THRESHOLD,
      pages: model.pages || 1, cancelled: !!cancelled
    });
    gestureEndCount++;
    if (PAGING_DEBUG_LOG) {
      pagingLog('gestureEnd enabled=' + pagingEnabledNow() + ' base=' + base + ' moved=' + moved + ' target=' + target +
        ' dx=' + dx + ' elapsed=' + elapsed + ' v=' + (elapsed > 0 ? (Math.abs(velocityDx) / Math.max(elapsed, 16)).toFixed(3) : '0') +
        ' cancelled=' + !!cancelled + ' cancelPagingCount=' + cancelPagingCount);
    }
    settleGestureTo(target);
    return true;
  };

  // 无 phase 的鼠标横向滚轮档位（native 侧按冷却合并后调用一次），走同一个收尾状态机
  window.__lpWheelStep = function (dir) {
    if (!hybridPaging || !pagingEnabledNow()) return false;
    var base = programmaticTarget != null ? programmaticTarget : model.page;
    var d = (Number(dir) || 0) > 0 ? 1 : -1;
    settleTo(base + d, 240);   // 程序化（鼠标横向滚轮步进）：240ms 残差收尾（C4：hybrid=true 走新路径）
    return true;
  };

  // 诊断日志开关（默认关闭，零字符串构造成本）：真机验收/排障时在 Web Inspector 执行 __lpPagingDebugLog(true)
  // 打开 finish 读回日志与 gestureEnd 日志；内存诊断（lastFinish/finishRetry 等）始终保留在 __lpPagingDebug 里（只读）。
  window.__lpPagingDebugLog = function (on) {
    PAGING_DEBUG_LOG = !!on;
    return PAGING_DEBUG_LOG;
  };

  // 只读纯函数（无 DOM、无副作用），供测试表驱动
  window.__lpPagingCore = {
    decideTarget: decidePagingTarget,
    gestureThreshold: gestureThreshold,
    gestureMinMoved: gestureMinMoved,
    VELOCITY_THRESHOLD: GESTURE_VELOCITY_THRESHOLD,
    // 2027-01-01 翻页重构任务 3（C1 纯函数）：残差符号 tx0=got−visualNow；视觉=scrollLeft−tx
    residualTx: residualTx,
    visualAt: visualAt
  };

  // 2027-01-01 翻页重构任务 3：新收尾函数的测试钩子（供 launcher-paging 定向驱动/读取；不改变产品默认路径）。
  window.__lpPagingTest = {
    commitScrollLeft: commitScrollLeft,
    settleTo: settleTo,
    applyScrollSync: applyScrollSync,
    residualTx: residualTx,
    visualAt: visualAt
  };

  // 只读调试面：getter，零写入、零定时器、不注册事件（只在被读取时读取内存态；clientWidth 一次布局读在读取时发生）
  try {
    Object.defineProperty(window, '__lpPagingDebug', {
      configurable: true,
      get: function () {
        var vp = refs.viewport, track = refs.track;
        var w = vp ? vp.clientWidth : 0;
        return {
          ts: Date.now(),
          visible: !!visible,
          page: model.page, pages: model.pages,
          scrollLeft: vp ? vp.scrollLeft : null,
          pageWidth: w,
          alignError: vp ? Math.abs(vp.scrollLeft - model.page * w) : null,
          paging: !!pagingTimer,
          pagingToken: pagingToken,
          programmaticTarget: programmaticTarget,
          transform: track ? track.style.transform : null,
          transition: track ? track.style.transition : null,
          vpClass: vp ? String(vp.className) : null,
          forwardActive: forwardActive, forwardSnapped: forwardSnapped,
          forwardAcc: forwardAcc, wheelAcc: wheelAcc,
          lastSnapAt: lastSnapAt, wheelCooldownUntil: wheelCooldownUntil,
          reducedMotion: prefersReducedMotion(),
          hybridPaging: hybridPaging,
          pagingEnabled: pagingEnabledNow(),
          gestureActive: gestureActive,
          gestureBasePage: gestureBasePage,
          gestureStartLeft: gestureStartLeft,
          gestureStartTime: gestureStartTime,
          finishRetry: finishRetryCount,
          cancelPagingCount: cancelPagingCount,
          gestureEndCount: gestureEndCount,
          finishAttempt: finishAttempt,
          debugLog: PAGING_DEBUG_LOG,
          lastFinish: finishLast,
          settleCallCount: settleCallCount,
          legacyCallCount: legacyCallCount,
          settleInFlightTarget: settleInFlightTarget,
          lastSettle: lastSettle,
          pagingRun: pagingRun ? { token: pagingRun.token, target: pagingRun.target, delta: pagingRun.delta, tx0: pagingRun.tx0, animMs: pagingRun.animMs, ended: pagingRun.ended } : null
        };
      }
    });
  } catch (e) { /* 调试面缺失不影响功能 */ }

  if (IS_TAB) {
    registerFeature();
  } else if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', initOverlay);
  } else {
    initOverlay();
  }

  // 启动台搜索框的输入焦点上报（独立浮层）：聚焦时原生热键不再触发，字符正常输入。
  if (!IS_TAB) (function () {
    function isTextControl(t) {
      if (!t || !t.tagName) return false;
      var tag = t.tagName.toLowerCase();
      if (tag === 'textarea') return true;
      if (tag === 'input') {
        var ty = (t.getAttribute('type') || 'text').toLowerCase();
        return ['text', 'search', 'email', 'number', 'password', 'url', 'tel'].indexOf(ty) >= 0;
      }
      return !!t.isContentEditable;
    }
    var last = null;
    function report(on) {
      if (on === last) return;
      last = on;
      try {
        var h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.launcherBridge;
        if (h) h.postMessage({ action: 'setTextInputFocus', focused: on });
      } catch (e) { /* ignore */ }
    }
    window.__launcherReportFocus = report;
    document.addEventListener('focusin', function (e) { report(isTextControl(e.target)); }, true);
    document.addEventListener('focusout', function () {
      setTimeout(function () { report(isTextControl(document.activeElement)); }, 0);
    }, true);
    window.addEventListener('focus', function () { report(isTextControl(document.activeElement)); });
    window.addEventListener('blur', function () { report(false); });
    window.addEventListener('pagehide', function () { report(false); });
  })();
})();
