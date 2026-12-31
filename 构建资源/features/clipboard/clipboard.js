/* 剪贴板历史模块 - 前端（工具箱页面）。
 * 所有动态内容均通过 textContent 写入，模板只包含静态结构，避免 HTML 注入。
 * 时间、大小等展示文本由前端生成；数据保存与读取由 ClipboardModule.swift 负责。
 */
(function () {
  'use strict';
  if (!window.TBFeatures || typeof window.TBFeatures.register !== 'function') return;

  var PAGE = 30;
  var AUTO_REFRESH_MS = 4000;
  var SEARCH_DEBOUNCE_MS = 280;

  var DICT = {
    zh: {
      title: '剪贴板历史',
      desc: '自动记录复制过的文本、图片、文件与网页链接，置顶重要内容，随时一键复制。',
      hint: '可从顶部「流光菜单 › 剪贴板」或「流光拾账 › 工具箱 › 剪贴板」打开；保持应用运行即可在后台持续记录。本页不注册全局快捷键。',
      refresh: '刷新',
      searchPh: '搜索文本、文件名或链接…',
      kindAll: '全部',
      kindText: '文本',
      kindImage: '图片',
      kindFiles: '文件',
      kindUrl: '链接',
      pauseLabel: '暂停记录',
      pauseOn: '记录中',
      pauseOff: '已暂停',
      clearNonFav: '清空非收藏',
      clearAll: '全部清空',
      maxItems: '最大条数',
      keepDays: '保留天数',
      keepDaysHint: '最大条数 20–5000 条；保留天数 0–365 天，0 表示不按时间清理。超出条数时优先移除最旧的未置顶记录。',
      savePrefs: '保存设置',
      loadMore: '加载更多',
      loading: '加载中…',
      loadError: '加载失败，请稍后重试。',
      retry: '重试',
      copy: '复制',
      pin: '置顶',
      pinned: '已置顶',
      del: '删除',
      favTag: '已置顶',
      copied: '已复制到剪贴板',
      copyFail: '复制失败：',
      pinDone: '已置顶',
      unpinDone: '已取消置顶',
      pinFail: '置顶操作失败：',
      deleted: '已删除',
      delFail: '删除失败：',
      confirmClearNonFav: '确定清空所有未置顶的记录吗？置顶项会保留，此操作不可恢复。',
      confirmClearAll: '确定清空全部剪贴板历史（包括已置顶的记录）吗？此操作不可恢复。',
      confirmOk: '清空',
      confirmCancel: '取消',
      clearFail: '清空失败：',
      clearedNonFav: '已清空未置顶记录',
      clearedAll: '已清空全部记录',
      saved: '设置已保存',
      saveFail: '保存设置失败：',
      prefsInvalid: '最大条数需为 20–5000 的整数，保留天数需为 0–365 的整数。',
      pauseSavedOn: '已暂停记录，新复制的内容不会保存',
      pauseSavedOff: '已恢复记录',
      pauseFail: '切换暂停状态失败：',
      emptyTitle: '还没有剪贴板记录',
      emptyHint: '复制任意文本、图片、文件或网页链接后会自动出现在这里。请保持流光拾账在运行，并确认记录未暂停。',
      emptyPausedTitle: '记录已暂停',
      emptyPausedHint: '关闭上方「暂停记录」开关后，新复制的文本、图片、文件和链接会显示在这里。',
      emptyFilterTitle: '没有找到匹配的记录',
      emptyFilterHint: '试试其他关键词，或切换到「全部」类型查看。',
      errorTitle: '加载失败',
      statsLine: '共 {total} 条 · 已置顶 {favorites} 条 · 文本 {text} / 图片 {image} / 文件 {files} / 链接 {url} · 占用 {size}',
      allShown: '已显示全部 {n} 条',
      tagText: '文本',
      tagImage: '图片',
      tagFiles: '文件',
      tagUrl: '链接',
      richTag: '富文本',
      noThumb: '图片（暂无缩略图）',
      moreFiles: '另有 {n} 个文件',
      more: '更多',
      copyAria: '复制：{name}',
      moreAria: '更多操作：{name}',
      pinAria: '置顶或取消置顶：{name}',
      delAria: '删除：{name}',
      emptyPreview: '（无文本预览）',
      today: '今天',
      yesterday: '昨天',
      charCount: '{n} 字',
      multiLine: '多行文本'
    },
    en: {
      title: 'Clipboard History',
      desc: 'Automatically keeps copied text, images, files and web links. Pin what matters and copy it back with one click.',
      hint: 'Open it from the menu bar menu (Menu › Clipboard) or from Toolbox › Clipboard. Keep the app running to record in the background. This page registers no global hotkey.',
      refresh: 'Refresh',
      searchPh: 'Search text, file names or links…',
      kindAll: 'All',
      kindText: 'Text',
      kindImage: 'Images',
      kindFiles: 'Files',
      kindUrl: 'Links',
      pauseLabel: 'Pause recording',
      pauseOn: 'Recording',
      pauseOff: 'Paused',
      clearNonFav: 'Clear unpinned',
      clearAll: 'Clear all',
      maxItems: 'Max items',
      keepDays: 'Keep days',
      keepDaysHint: 'Items: 20–5000. Keep days: 0–365, 0 disables time-based cleanup. Over the limit, the oldest unpinned items are removed first.',
      savePrefs: 'Save settings',
      loadMore: 'Load more',
      loading: 'Loading…',
      loadError: 'Failed to load. Try again later.',
      retry: 'Retry',
      copy: 'Copy',
      pin: 'Pin',
      pinned: 'Pinned',
      del: 'Delete',
      favTag: 'Pinned',
      copied: 'Copied to clipboard',
      copyFail: 'Copy failed: ',
      pinDone: 'Pinned',
      unpinDone: 'Unpinned',
      pinFail: 'Pin failed: ',
      deleted: 'Deleted',
      delFail: 'Delete failed: ',
      confirmClearNonFav: 'Clear all unpinned clipboard items? Pinned items are kept. This cannot be undone.',
      confirmClearAll: 'Clear the entire clipboard history, including pinned items? This cannot be undone.',
      confirmOk: 'Clear',
      confirmCancel: 'Cancel',
      clearFail: 'Clear failed: ',
      clearedNonFav: 'Unpinned items cleared',
      clearedAll: 'Clipboard history cleared',
      saved: 'Settings saved',
      saveFail: 'Failed to save settings: ',
      prefsInvalid: 'Max items must be 20–5000 and keep days 0–365.',
      pauseSavedOn: 'Recording paused; new copies are not saved',
      pauseSavedOff: 'Recording resumed',
      pauseFail: 'Failed to toggle pause: ',
      emptyTitle: 'No clipboard history yet',
      emptyHint: 'Copy any text, image, file or link and it will appear here. Keep Liuguang running and make sure recording is not paused.',
      emptyPausedTitle: 'Recording is paused',
      emptyPausedHint: 'Turn off "Pause recording" above and new copied text, images, files and links will show up here.',
      emptyFilterTitle: 'No matching items',
      emptyFilterHint: 'Try another keyword or switch the type filter back to All.',
      errorTitle: 'Failed to load',
      statsLine: '{total} items · {favorites} pinned · Text {text} / Images {image} / Files {files} / Links {url} · {size}',
      allShown: 'All {n} items shown',
      tagText: 'Text',
      tagImage: 'Image',
      tagFiles: 'Files',
      tagUrl: 'Link',
      richTag: 'Rich text',
      noThumb: 'Image (thumbnail unavailable)',
      moreFiles: '+ {n} more files',
      more: 'More',
      copyAria: 'Copy: {name}',
      moreAria: 'More actions: {name}',
      pinAria: 'Pin or unpin: {name}',
      delAria: 'Delete: {name}',
      emptyPreview: '(no text preview)',
      today: 'Today',
      yesterday: 'Yesterday',
      charCount: '{n} chars',
      multiLine: 'Multiline text'
    }
  };

  var TEMPLATE = [
    '<div class="clb-root" id="clbRoot">',
    '  <div class="clb-hero">',
    '    <div class="clb-hero-main">',
    '      <h2 class="clb-title" data-i18n="title">剪贴板历史</h2>',
    '      <p class="clb-desc" data-i18n="desc"></p>',
    '      <p class="clb-hint" data-i18n="hint"></p>',
    '    </div>',
    '    <div class="clb-hero-side">',
    '      <span class="clb-status" id="clbStatus"><i class="clb-dot"></i><span id="clbStatusText"></span></span>',
    '      <button type="button" class="clb-btn clb-btn-ghost-light" id="clbRefresh" data-i18n="refresh"></button>',
    '    </div>',
    '  </div>',
    '  <div class="clb-panel clb-search-row">',
    '    <input id="clbSearch" class="clb-search" type="search" autocomplete="off" spellcheck="false" data-i18n-placeholder="searchPh">',
    '    <div class="clb-kinds" id="clbKinds" role="tablist">',
    '      <button type="button" class="clb-kind-btn" data-kind="all" data-i18n="kindAll"></button>',
    '      <button type="button" class="clb-kind-btn" data-kind="text" data-i18n="kindText"></button>',
    '      <button type="button" class="clb-kind-btn" data-kind="image" data-i18n="kindImage"></button>',
    '      <button type="button" class="clb-kind-btn" data-kind="files" data-i18n="kindFiles"></button>',
    '      <button type="button" class="clb-kind-btn" data-kind="url" data-i18n="kindUrl"></button>',
    '    </div>',
    '  </div>',
    '  <div class="clb-panel clb-controls">',
    '    <div class="clb-control-line">',
    '      <label class="clb-pause-wrap">',
    '        <button type="button" class="clb-switch" id="clbPause" role="switch" aria-checked="false"><span class="clb-knob"></span></button>',
    '        <span class="clb-pause-label" data-i18n="pauseLabel"></span>',
    '      </label>',
    '      <span class="clb-grow"></span>',
    '      <button type="button" class="clb-btn" id="clbClearNonFav" data-i18n="clearNonFav"></button>',
    '      <button type="button" class="clb-btn clb-btn-danger" id="clbClearAll" data-i18n="clearAll"></button>',
    '    </div>',
    '    <div class="clb-prefs-line">',
    '      <label class="clb-field"><span data-i18n="maxItems"></span>',
    '        <input id="clbMaxItems" type="number" min="20" max="5000" step="10" inputmode="numeric">',
    '      </label>',
    '      <label class="clb-field"><span data-i18n="keepDays"></span>',
    '        <input id="clbKeepDays" type="number" min="0" max="365" step="1" inputmode="numeric">',
    '      </label>',
    '      <span class="clb-field-hint" data-i18n="keepDaysHint"></span>',
    '    </div>',
    '  </div>',
    '  <div class="clb-stats" id="clbStats"></div>',
    '  <div class="clb-list" id="clbList"></div>',
    '  <div class="clb-more-wrap"><button type="button" class="clb-btn clb-more" id="clbMore" hidden></button></div>',
    '</div>'
  ].join('\n');

  var rootEl = null;
  var api = null;
  var el = {};
  var searchTimer = null;

  var S = {
    lang: 'zh',
    query: '',
    kind: 'all',
    items: [],
    total: 0,
    hasMore: false,
    prefs: { maxItems: 300, keepDays: 30, paused: false, ranges: { maxItems: [20, 5000], keepDays: [0, 365] } },
    stats: null,
    loading: false,
    loadingMore: false,
    clearing: false,
    prefsDirty: false,
    visible: false,
    mounted: false,
    seq: 0,
    lastError: '',
    timer: null
  };

  /* ---------------- 基础工具 ---------------- */

  function langKey(l) {
    if (typeof l === 'function') {
      try { l = l(); } catch (e) { l = ''; }
    }
    var s = String(l == null ? '' : l).toLowerCase();
    return s.indexOf('en') === 0 ? 'en' : 'zh';
  }

  function t(key) {
    var d = DICT[S.lang] || DICT.zh;
    if (d[key] != null) return d[key];
    if (DICT.zh[key] != null) return DICT.zh[key];
    return key;
  }

  function tf(key, vars) {
    var s = t(key);
    Object.keys(vars || {}).forEach(function (k) {
      s = s.split('{' + k + '}').join(String(vars[k]));
    });
    return s;
  }

  function toast(msg, isErr) {
    try {
      if (api && typeof api.toast === 'function') api.toast(String(msg), !!isErr);
    } catch (e) { /* 宿主提示失败不影响主流程 */ }
  }

  function errMsg(e) {
    if (!e) return '';
    if (typeof e === 'string') return e;
    if (e.msg) return String(e.msg);
    if (e.message && e.message !== 'error') return String(e.message);
    return '';
  }

  function $(selector) {
    return rootEl ? rootEl.querySelector(selector) : null;
  }

  function make(tag, cls, text) {
    var n = document.createElement(tag);
    if (cls) n.className = cls;
    if (text != null) n.textContent = String(text);
    return n;
  }

  function pad2(n) { return n < 10 ? '0' + n : '' + n; }

  function fmtBytes(n) {
    n = Number(n) || 0;
    if (n < 1024) return n + ' B';
    if (n < 1024 * 1024) return (n / 1024).toFixed(n < 10240 ? 1 : 0) + ' KB';
    if (n < 1024 * 1024 * 1024) return (n / 1024 / 1024).toFixed(1) + ' MB';
    return (n / 1024 / 1024 / 1024).toFixed(2) + ' GB';
  }

  function fmtTime(ms) {
    var d = new Date(Number(ms) || 0);
    if (isNaN(d.getTime())) return '';
    var now = new Date();
    var hm = pad2(d.getHours()) + ':' + pad2(d.getMinutes());
    var sameDay = d.getFullYear() === now.getFullYear() && d.getMonth() === now.getMonth() && d.getDate() === now.getDate();
    if (sameDay) return t('today') + ' ' + hm;
    var y = new Date(now.getFullYear(), now.getMonth(), now.getDate() - 1);
    if (d.getFullYear() === y.getFullYear() && d.getMonth() === y.getMonth() && d.getDate() === y.getDate()) {
      return t('yesterday') + ' ' + hm;
    }
    var md = pad2(d.getMonth() + 1) + '-' + pad2(d.getDate());
    if (d.getFullYear() === now.getFullYear()) return md + ' ' + hm;
    return d.getFullYear() + '-' + md + ' ' + hm;
  }

  function kindLabel(kind) {
    var map = { text: 'tagText', image: 'tagImage', files: 'tagFiles', url: 'tagUrl' };
    return t(map[kind] || 'tagText');
  }

  function kindClass(kind) {
    return 'k-' + String(kind || 'text');
  }

  function mergePrefs(oldP, r) {
    var p = {};
    var src = oldP || {};
    ['maxItems', 'keepDays', 'paused', 'ranges'].forEach(function (k) {
      if (src[k] != null) p[k] = src[k];
    });
    if (r && typeof r === 'object') {
      ['maxItems', 'keepDays', 'paused', 'ranges'].forEach(function (k) {
        if (r[k] != null) p[k] = r[k];
      });
    }
    if (typeof p.maxItems !== 'number') p.maxItems = 300;
    if (typeof p.keepDays !== 'number') p.keepDays = 30;
    p.paused = !!p.paused;
    if (!p.ranges || !Array.isArray(p.ranges.maxItems)) p.ranges = { maxItems: [20, 5000], keepDays: [0, 365] };
    return p;
  }

  /* ---------------- 动作调用 ---------------- */

  function rawCall(action, params, hostApi) {
    var a = hostApi || api;
    if (!a || typeof a.call !== 'function') return Promise.reject({ ok: false, msg: '' });
    return a.call(action, params || {});
  }

  function call(action, params) {
    return rawCall(action, params).then(function (r) {
      if (!r || r.ok === false) {
        var e = new Error((r && r.msg) || 'error');
        e.msg = (r && r.msg) || '';
        throw e;
      }
      return r;
    });
  }

  /* ---------------- 渲染 ---------------- */

  function renderStatus() {
    if (!el.status || !el.statusText) return;
    var paused = !!(S.prefs && S.prefs.paused);
    el.status.classList.toggle('is-paused', paused);
    el.statusText.textContent = paused ? t('pauseOff') : t('pauseOn');
    if (el.pause) {
      el.pause.setAttribute('aria-checked', paused ? 'true' : 'false');
      el.pause.setAttribute('aria-label', t('pauseLabel'));
    }
  }

  function updateClearButtons() {
    var any = !!(S.stats && Number(S.stats.total) > 0);
    var busy = !!S.clearing || !!S.loading;
    if (el.clearNonFav) el.clearNonFav.disabled = busy || !any;
    if (el.clearAll) el.clearAll.disabled = busy || !any;
  }

  function renderPrefs() {
    if (!el.maxItems || !el.keepDays) return;
    var p = S.prefs || {};
    var rg = p.ranges || { maxItems: [20, 5000], keepDays: [0, 365] };
    var mi = Array.isArray(rg.maxItems) && rg.maxItems.length === 2 ? rg.maxItems : [20, 5000];
    var kd = Array.isArray(rg.keepDays) && rg.keepDays.length === 2 ? rg.keepDays : [0, 365];
    el.maxItems.min = String(mi[0]);
    el.maxItems.max = String(mi[1]);
    el.keepDays.min = String(kd[0]);
    el.keepDays.max = String(kd[1]);
    if (!S.prefsDirty) {
      if (document.activeElement !== el.maxItems && typeof p.maxItems === 'number') el.maxItems.value = String(p.maxItems);
      if (document.activeElement !== el.keepDays && typeof p.keepDays === 'number') el.keepDays.value = String(p.keepDays);
    }
    renderStatus();
    updateClearButtons();
  }

  function renderStats() {
    if (!el.stats) return;
    var st = S.stats;
    if (!st) {
      el.stats.textContent = '';
      return;
    }
    var by = st.byKind || {};
    el.stats.textContent = tf('statsLine', {
      total: Number(st.total) || 0,
      favorites: Number(st.favorites) || 0,
      text: Number(by.text) || 0,
      image: Number(by.image) || 0,
      files: Number(by.files) || 0,
      url: Number(by.url) || 0,
      size: fmtBytes(st.storageBytes || 0)
    });
  }

  function applyKindButtons() {
    if (!rootEl) return;
    Array.prototype.forEach.call(rootEl.querySelectorAll('.clb-kind-btn'), function (b) {
      var on = b.getAttribute('data-kind') === S.kind;
      b.classList.toggle('is-on', on);
      b.setAttribute('aria-pressed', on ? 'true' : 'false');
    });
  }

  function applyI18n() {
    if (!rootEl) return;
    Array.prototype.forEach.call(rootEl.querySelectorAll('[data-i18n]'), function (n) {
      n.textContent = t(n.getAttribute('data-i18n'));
    });
    Array.prototype.forEach.call(rootEl.querySelectorAll('[data-i18n-placeholder]'), function (n) {
      n.setAttribute('placeholder', t(n.getAttribute('data-i18n-placeholder')));
    });
    applyKindButtons();
    renderPrefs();
    renderStats();
    renderList();
  }

  function textPreview(it) {
    var raw = String(it.text == null ? '' : it.text);
    var len = Number(it.length) || 0;
    var text = raw;
    if (!text) text = t('emptyPreview');
    else if (len > raw.length && !/…$/.test(raw)) text += '…';
    var d = make('div', 'clb-preview clb-text-preview', text);
    return d;
  }

  function imagePreview(it) {
    var wrap = make('div', 'clb-img-wrap');
    var thumb = String(it.thumb || '');
    if (/^data:image\/(png|jpeg);base64,/.test(thumb)) {
      var img = document.createElement('img');
      img.className = 'clb-thumb';
      img.alt = t('tagImage');
      img.draggable = false;
      img.src = thumb;
      img.addEventListener('error', function () { img.style.display = 'none'; });
      wrap.appendChild(img);
    }
    var meta = make('div', null);
    if (!thumb) meta.appendChild(make('div', 'clb-preview', t('noThumb')));
    var w = Number(it.width) || 0;
    var h = Number(it.height) || 0;
    var dims = (w && h) ? (w + ' × ' + h) : '';
    var size = it.byteSize ? fmtBytes(it.byteSize) : '';
    var line = [dims, size].filter(Boolean).join(' · ');
    if (line) meta.appendChild(make('div', 'clb-sub', line));
    wrap.appendChild(meta);
    return wrap;
  }

  function filesPreview(it) {
    var wrap = make('div', null);
    var names = Array.isArray(it.files) ? it.files : [];
    var paths = Array.isArray(it.paths) ? it.paths : [];
    names.slice(0, 3).forEach(function (name, idx) {
      var item = make('div', 'clb-file');
      item.appendChild(make('div', 'clb-file-name', String(name || '')));
      var p = paths[idx] ? String(paths[idx]) : '';
      var dir = p.indexOf('/') >= 0 ? p.substring(0, p.lastIndexOf('/')) : '';
      if (dir) item.appendChild(make('div', 'clb-file-path', dir));
      wrap.appendChild(item);
    });
    if (names.length > 3) wrap.appendChild(make('div', 'clb-sub', tf('moreFiles', { n: names.length - 3 })));
    return wrap;
  }

  function previewLabel(it) {
    var kind = String(it.kind || 'text');
    if (kind === 'url') return String(it.host || it.url || '');
    if (kind === 'image') return t('tagImage');
    if (kind === 'files') {
      var names = Array.isArray(it.files) ? it.files : [];
      return names.slice(0, 2).join(', ');
    }
    return String(it.text || '').replace(/\s+/g, ' ').slice(0, 60);
  }

  function buildRow(it) {
    var kind = String(it.kind || 'text');
    var row = make('div', 'clb-row' + (it.favorite ? ' is-pin' : ''));
    row.setAttribute('data-id', String(it.id || ''));
    // 整行用 group；只有主内容区是「复制」按钮。以前整行 role=button 且内部再放
    // 复制/置顶/删除三个按钮，WebKit 会把嵌套按钮从无障碍树里吞掉（VoiceOver 到不了置顶/删除）。
    row.setAttribute('role', 'group');
    row.setAttribute('aria-label', previewLabel(it));

    var main = make('div', 'clb-row-main');
    main.setAttribute('role', 'button');
    main.setAttribute('tabindex', '0');
    main.setAttribute('aria-label', t('copy') + ': ' + previewLabel(it));
    var top = make('div', 'clb-row-top');
    top.appendChild(make('span', 'clb-kind ' + kindClass(kind), kindLabel(kind)));
    if (it.favorite) top.appendChild(make('span', 'clb-fav-tag', t('favTag')));
    if (kind === 'text' && it.hasHtml) top.appendChild(make('span', 'clb-rich-tag', t('richTag')));
    top.appendChild(make('span', 'clb-time', fmtTime(it.createdAt)));
    main.appendChild(top);

    if (kind === 'url') {
      var u = String(it.url || it.text || '');
      main.appendChild(make('div', 'clb-url-host', String(it.host || u)));
      main.appendChild(make('div', 'clb-url-full', u));
      if (it.text && it.text !== u) main.appendChild(make('div', 'clb-sub clb-text-preview', String(it.text)));
    } else if (kind === 'image') {
      main.appendChild(imagePreview(it));
    } else if (kind === 'files') {
      main.appendChild(filesPreview(it));
    } else {
      main.appendChild(textPreview(it));
    }

    // CLIP-01：行内只保留 1 个主操作（复制）+「更多」菜单（置顶/删除）；三能力全保留、键盘可达、读屏名含对象。
    var objName = String(it.name || (kind === 'text' ? String(it.text || '').replace(/\s+/g, ' ').slice(0, 24)
      : (kind === 'url' ? String(it.url || it.text || '') : t(kind === 'image' ? 'kindImage' : kind === 'files' ? 'kindFiles' : 'kindText')))).trim();
    if (!objName) objName = t(kind === 'image' ? 'kindImage' : kind === 'files' ? 'kindFiles' : 'kindText');
    var side = make('div', 'clb-row-side');
    var bCopy = make('button', 'clb-btn clb-btn-primary clb-copy', t('copy'));
    bCopy.type = 'button';
    bCopy.setAttribute('aria-label', tf('copyAria', { name: objName }));
    bCopy.title = t('copy');
    var more = make('details', 'clb-morebox');
    var sum = make('summary', 'clb-morebtn', '⋯');
    sum.setAttribute('aria-label', tf('moreAria', { name: objName }));
    sum.title = t('more');
    var menu = make('div', 'clb-moremenu');
    menu.setAttribute('role', 'menu');
    var bPin = make('button', 'clb-moreitem clb-pin' + (it.favorite ? ' clb-btn-pin-on' : ''), it.favorite ? t('pinned') : t('pin'));
    var bDel = make('button', 'clb-moreitem clb-del clb-more-danger', t('del'));
    bPin.type = 'button';
    bDel.type = 'button';
    bPin.setAttribute('role', 'menuitem');
    bDel.setAttribute('role', 'menuitem');
    bPin.setAttribute('aria-pressed', it.favorite ? 'true' : 'false');
    bPin.setAttribute('aria-label', tf('pinAria', { name: objName }));
    bDel.setAttribute('aria-label', tf('delAria', { name: objName }));
    menu.appendChild(bPin);
    menu.appendChild(bDel);
    more.appendChild(sum);
    more.appendChild(menu);
    side.appendChild(bCopy);
    side.appendChild(more);
    row.appendChild(main);
    row.appendChild(side);

    bCopy.addEventListener('click', function (ev) { ev.stopPropagation(); doCopy(it, row); });
    bPin.addEventListener('click', function (ev) { ev.stopPropagation(); more.open = false; doPin(it, row); });
    bDel.addEventListener('click', function (ev) { ev.stopPropagation(); more.open = false; doDelete(it, row); });
    main.addEventListener('click', function (ev) {
      if (ev.target && ev.target.closest && ev.target.closest('button')) return;
      doCopy(it, row);
    });
    main.addEventListener('keydown', function (ev) {
      if (ev.target !== main) return;
      if (ev.key === 'Enter' || ev.key === ' ') {
        ev.preventDefault();
        doCopy(it, row);
      }
    });
    return row;
  }

  function renderList() {
    if (!el.list) return;
    el.list.innerHTML = '';

    if (S.loading && S.items.length === 0) {
      var boxL = make('div', 'clb-empty');
      boxL.appendChild(make('div', 'clb-empty-title', t('loading')));
      el.list.appendChild(boxL);
      if (el.more) el.more.hidden = true;
      return;
    }

    if (S.items.length === 0) {
      var box = make('div', 'clb-empty');
      if (S.lastError) {
        box.appendChild(make('div', 'clb-empty-title', t('errorTitle')));
        box.appendChild(make('div', 'clb-empty-hint', S.lastError));
        var retry = make('button', 'clb-btn', t('retry'));
        retry.type = 'button';
        retry.addEventListener('click', function () { load({ reset: true }); });
        box.appendChild(retry);
      } else {
        var filtered = !!S.query || S.kind !== 'all';
        var paused = !!(S.prefs && S.prefs.paused);
        var titleKey = 'emptyTitle';
        var hintKey = 'emptyHint';
        if (filtered) { titleKey = 'emptyFilterTitle'; hintKey = 'emptyFilterHint'; }
        else if (paused) { titleKey = 'emptyPausedTitle'; hintKey = 'emptyPausedHint'; }
        box.appendChild(make('div', 'clb-empty-title', t(titleKey)));
        box.appendChild(make('div', 'clb-empty-hint', t(hintKey)));
      }
      el.list.appendChild(box);
      if (el.more) el.more.hidden = true;
      return;
    }

    S.items.forEach(function (it) {
      el.list.appendChild(buildRow(it));
    });

    if (el.more) {
      el.more.hidden = !S.hasMore;
      el.more.disabled = !!S.loadingMore;
      el.more.textContent = S.loadingMore ? t('loading') : t('loadMore');
    }
    if (!S.hasMore && S.items.length) {
      el.list.appendChild(make('div', 'clb-end', tf('allShown', { n: S.items.length })));
    }
  }

  /* ---------------- 数据加载 ---------------- */

  async function load(opts) {
    opts = opts || {};
    var seq = ++S.seq;
    var append = !!opts.append;
    if (append) S.loadingMore = true;
    else S.loading = true;
    if (!opts.silent) updateClearButtons();
    if (append && el.more) {
      el.more.disabled = true;
      el.more.textContent = t('loading');
    }
    if (!append && S.items.length === 0) renderList();

    try {
      var params = {
        query: S.query,
        kind: S.kind,
        offset: append ? S.items.length : 0,
        limit: PAGE
      };
      var results = await Promise.all([call('clipboard.list', params), call('clipboard.stats', {})]);
      if (seq !== S.seq) return;
      var lr = results[0] || {};
      var sr = results[1] || null;
      var incoming = Array.isArray(lr.items) ? lr.items : [];
      S.items = append ? S.items.concat(incoming) : incoming;
      S.total = Number(lr.total) || 0;
      S.hasMore = !!lr.hasMore;
      if (lr.prefs) S.prefs = mergePrefs(S.prefs, lr.prefs);
      S.stats = sr;
      S.lastError = '';
      S.loading = false;
      S.loadingMore = false;
      renderPrefs();
      renderStats();
      renderList();
    } catch (e) {
      if (seq !== S.seq) return;
      S.loading = false;
      S.loadingMore = false;
      S.lastError = errMsg(e) || t('loadError');
      if (!opts.silent) toast(t('loadError') + (errMsg(e) ? ' ' + errMsg(e) : ''), true);
      renderList();
      updateClearButtons();
    }
  }

  /* ---------------- 交互动作 ---------------- */

  async function doCopy(it, row) {
    if (row && row.classList.contains('is-busy')) return;
    if (row) row.classList.add('is-busy');
    try {
      var r = await call('clipboard.copy', { id: it.id });
      if (row) {
        row.classList.add('is-copied');
        setTimeout(function () {
          row.classList.remove('is-copied');
        }, 1400);
      }
      toast((r && r.msg) || t('copied'), false);
    } catch (e) {
      toast(t('copyFail') + errMsg(e), true);
    } finally {
      if (row) row.classList.remove('is-busy');
    }
  }

  async function doPin(it, row) {
    if (row && row.classList.contains('is-busy')) return;
    if (row) row.classList.add('is-busy');
    try {
      var r = await call('clipboard.togglePin', { id: it.id });
      toast((r && r.msg) || (r && r.favorite ? t('pinDone') : t('unpinDone')), false);
      await load({ reset: true, silent: true });
    } catch (e) {
      toast(t('pinFail') + errMsg(e), true);
      if (row) row.classList.remove('is-busy');
    }
  }

  async function doDelete(it, row) {
    if (row && row.classList.contains('is-busy')) return;
    if (row) row.classList.add('is-busy');
    try {
      var r = await call('clipboard.delete', { id: it.id });
      toast((r && r.msg) || t('deleted'), false);
      await load({ reset: true, silent: true });
    } catch (e) {
      toast(t('delFail') + errMsg(e), true);
      if (row) row.classList.remove('is-busy');
    }
  }

  async function doClear(keepFavorites) {
    if (S.clearing) return;
    var msg = t(keepFavorites ? 'confirmClearNonFav' : 'confirmClearAll');
    var yes = false;
    try {
      if (api && typeof api.confirm === 'function') {
        yes = await api.confirm(msg, { okText: t('confirmOk'), danger: true, focusCancel: true });
      } else {
        yes = window.confirm(msg);
      }
    } catch (e) {
      yes = false;
    }
    if (!yes) return;
    S.clearing = true;
    updateClearButtons();
    try {
      var r = await call('clipboard.clear', { keepFavorites: !!keepFavorites });
      toast((r && r.msg) || t(keepFavorites ? 'clearedNonFav' : 'clearedAll'), false);
      await load({ reset: true, silent: true });
    } catch (e) {
      toast(t('clearFail') + errMsg(e), true);
    } finally {
      S.clearing = false;
      updateClearButtons();
    }
  }

  async function togglePause() {
    if (el.pause && el.pause.dataset.busy === '1') return;
    if (el.pause) el.pause.dataset.busy = '1';
    var next = !(S.prefs && S.prefs.paused);
    try {
      var r = await call('clipboard.setPaused', { paused: next });
      S.prefs = mergePrefs(S.prefs, r);
      renderPrefs();
      toast((r && r.msg) || (next ? t('pauseSavedOn') : t('pauseSavedOff')), false);
      await load({ reset: true, silent: true });
    } catch (e) {
      toast(t('pauseFail') + errMsg(e), true);
    } finally {
      if (el.pause) delete el.pause.dataset.busy;
    }
  }

  var prefsSaving = false, prefsTimer = null;
  function scheduleSavePrefs() {
    clearTimeout(prefsTimer);
    prefsTimer = setTimeout(function () { prefsTimer = null; savePrefs(); }, 600);
  }
  // 非法/保存失败时把输入框回滚到上一次真正生效的值，别让界面显示一个没保存成的数字。
  function rollbackPrefs() {
    S.prefsDirty = false;
    var p = S.prefs || {};
    if (el.maxItems && typeof p.maxItems === 'number') el.maxItems.value = String(p.maxItems);
    if (el.keepDays && typeof p.keepDays === 'number') el.keepDays.value = String(p.keepDays);
    renderPrefs();
  }
  async function savePrefs() {
    if (!el.maxItems || !el.keepDays) return;
    if (prefsSaving) { S.prefsDirty = true; return; }
    var rawMi = String(el.maxItems.value == null ? '' : el.maxItems.value).trim();
    var rawKd = String(el.keepDays.value == null ? '' : el.keepDays.value).trim();
    if (!/^\d+$/.test(rawMi) || !/^\d+$/.test(rawKd)) {
      rollbackPrefs();
      toast(t('prefsInvalid'), true);
      return;
    }
    var mi = parseInt(rawMi, 10);
    var kd = parseInt(rawKd, 10);
    var rg = (S.prefs && S.prefs.ranges) || { maxItems: [20, 5000], keepDays: [0, 365] };
    var miR = Array.isArray(rg.maxItems) ? rg.maxItems : [20, 5000];
    var kdR = Array.isArray(rg.keepDays) ? rg.keepDays : [0, 365];
    if (mi < miR[0] || mi > miR[1] || kd < kdR[0] || kd > kdR[1]) {
      rollbackPrefs();
      toast(t('prefsInvalid'), true);
      return;
    }
    // 与设置页共用同一个 native setPrefs：页面不再有独立的「保存设置」按钮，
    // 输入后 600ms 或离开输入框即保存；设置页修改后返回也会重读同一个值。
    prefsSaving = true;
    try {
      var r = await call('clipboard.setPrefs', { maxItems: mi, keepDays: kd });
      S.prefs = mergePrefs(S.prefs, r);
      S.prefsDirty = false;
      renderPrefs();
      toast((r && r.msg) || t('saved'), false);
      await load({ reset: true, silent: true });
    } catch (e) {
      rollbackPrefs();
      toast(t('saveFail') + errMsg(e), true);
    } finally {
      prefsSaving = false;
      if (S.prefsDirty) scheduleSavePrefs();
    }
  }

  /* ---------------- 自动刷新 ---------------- */

  function stopTimer() {
    if (S.timer) {
      clearInterval(S.timer);
      S.timer = null;
    }
  }

  function startTimer() {
    stopTimer();
    S.timer = setInterval(function () {
      if (!S.visible || !S.mounted) return;
      if (S.loading || S.loadingMore || S.clearing) return;
      if (S.hasMore) return;
      if (S.items.length > PAGE) return;
      if (S.items.length === 0 && S.lastError) return;
      if (rootEl && rootEl.querySelector('.clb-row.is-copied')) return;
      load({ reset: true, silent: true });
    }, AUTO_REFRESH_MS);
  }

  /* ---------------- 事件绑定 ---------------- */

  function bindEvents() {
    if (el.search) {
      el.search.addEventListener('input', function () {
        if (searchTimer) clearTimeout(searchTimer);
        searchTimer = setTimeout(function () {
          var q = String(el.search.value == null ? '' : el.search.value).trim();
          if (q === S.query) return;
          S.query = q;
          load({ reset: true });
        }, SEARCH_DEBOUNCE_MS);
      });
      el.search.addEventListener('keydown', function (ev) {
        if (ev.key === 'Enter') {
          if (searchTimer) clearTimeout(searchTimer);
          var q = String(el.search.value == null ? '' : el.search.value).trim();
          if (q !== S.query) {
            S.query = q;
            load({ reset: true });
          }
        }
      });
    }

    if (rootEl) {
      Array.prototype.forEach.call(rootEl.querySelectorAll('.clb-kind-btn'), function (btn) {
        btn.addEventListener('click', function () {
          var k = btn.getAttribute('data-kind');
          if (!k || k === S.kind) return;
          S.kind = k;
          applyKindButtons();
          load({ reset: true });
        });
      });
    }

    if (el.refresh) {
      el.refresh.addEventListener('click', function () {
        if (el.refresh.disabled) return;
        el.refresh.disabled = true;
        load({ reset: true }).then(function () {
          if (el.refresh) el.refresh.disabled = false;
        }, function () {
          if (el.refresh) el.refresh.disabled = false;
        });
      });
    }

    if (el.pause) {
      el.pause.addEventListener('click', function () { togglePause(); });
    }

    if (el.clearNonFav) {
      el.clearNonFav.addEventListener('click', function () { doClear(true); });
    }
    if (el.clearAll) {
      el.clearAll.addEventListener('click', function () { doClear(false); });
    }

    if (el.maxItems) {
      el.maxItems.addEventListener('input', function () { S.prefsDirty = true; scheduleSavePrefs(); });
      el.maxItems.addEventListener('change', function () { S.prefsDirty = true; clearTimeout(prefsTimer); prefsTimer = null; savePrefs(); });
      el.maxItems.addEventListener('keydown', function (ev) {
        if (ev.key === 'Enter') { ev.preventDefault(); clearTimeout(prefsTimer); prefsTimer = null; savePrefs(); }
      });
    }
    if (el.keepDays) {
      el.keepDays.addEventListener('input', function () { S.prefsDirty = true; scheduleSavePrefs(); });
      el.keepDays.addEventListener('change', function () { S.prefsDirty = true; clearTimeout(prefsTimer); prefsTimer = null; savePrefs(); });
      el.keepDays.addEventListener('keydown', function (ev) {
        if (ev.key === 'Enter') { ev.preventDefault(); clearTimeout(prefsTimer); prefsTimer = null; savePrefs(); }
      });
    }

    if (el.more) {
      el.more.addEventListener('click', function () {
        if (S.loadingMore || !S.hasMore) return;
        load({ append: true });
      });
    }
  }

  /* ---------------- 生命周期 ---------------- */

  async function mount(root, apiObj) {
    rootEl = root;
    api = apiObj;
    S.lang = langKey((api && api.lang) || document.documentElement.lang || 'zh');
    rootEl.innerHTML = TEMPLATE;
    el = {
      root: $('#clbRoot'),
      search: $('#clbSearch'),
      kinds: $('#clbKinds'),
      pause: $('#clbPause'),
      refresh: $('#clbRefresh'),
      status: $('#clbStatus'),
      statusText: $('#clbStatusText'),
      clearNonFav: $('#clbClearNonFav'),
      clearAll: $('#clbClearAll'),
      maxItems: $('#clbMaxItems'),
      keepDays: $('#clbKeepDays'),
      savePrefs: $('#clbSavePrefs'),
      stats: $('#clbStats'),
      list: $('#clbList'),
      more: $('#clbMore')
    };
    S.query = '';
    S.kind = 'all';
    S.items = [];
    S.total = 0;
    S.hasMore = false;
    S.stats = null;
    S.lastError = '';
    S.loading = false;
    S.loadingMore = false;
    S.clearing = false;
    S.prefsDirty = false;
    S.seq = 0;
    S.visible = true;
    S.mounted = true;
    bindEvents();
    applyI18n();
    startTimer();
    await load({ reset: true, silent: true });
  }

  async function onShow() {
    if (!rootEl || !S.mounted) return;
    S.visible = true;
    startTimer();
    await load({ reset: true, silent: true });
  }

  function onHide() {
    S.visible = false;
    stopTimer();
  }

  function onLanguage(lang) {
    S.lang = langKey(lang || (api && api.lang));
    if (rootEl) applyI18n();
  }

  /* ---------------- 宿主设置页条目 ---------------- */

  // 宿主的设置页条目前缀为 title/desc，get()/set() 不传参；同时兼容旧约定（label、get(api)、set(v, api)）。
  function settingsApi(a) {
    return a || api || (window.TBFeatures && window.TBFeatures.api) || null;
  }

  async function settingsGetPrefs(a) {
    var r = await rawCall('clipboard.getPrefs', {}, settingsApi(a));
    if (!r || r.ok === false) throw new Error((r && r.msg) || 'getPrefs failed');
    return r;
  }

  async function settingsSave(a, action, params) {
    var r = await rawCall(action, params || {}, settingsApi(a));
    if (!r || r.ok === false) {
      var e = new Error((r && r.msg) || 'save failed');
      e.msg = (r && r.msg) || '';
      throw e;
    }
    // 若剪贴板页面已经挂载，同步刷新其中的设置回填、暂停开关与列表。
    if (S.mounted) { try { await load({ reset: true, silent: true }); } catch (e2) { /* 列表刷新失败不影响设置保存结果 */ } }
    return r;
  }

  function settingsErr(e, fallback) {
    if (e && e.msg) return e.msg;
    if (e && e.message) return e.message;
    return fallback || '';
  }

  var SETTINGS = [
    {
      id: 'clipboard.maxItems',
      label: { zh: '最大保存条数', en: 'Max items' },
      title: { zh: '最大保存条数', en: 'Max items' },
      desc: {
        zh: '20–5000 条，默认 300。超出后优先移除最旧的未置顶记录；修改后立即清理超出的记录。',
        en: '20–5000, default 300. Oldest unpinned items are removed first; saving trims the excess.'
      },
      type: 'number',
      default: 300,
      min: 20,
      max: 5000,
      step: 10,
      get: async function (a) {
        try {
          var r = await settingsGetPrefs(a);
          return typeof r.maxItems === 'number' ? r.maxItems : 300;
        } catch (e) {
          return 300;
        }
      },
      set: async function (value, a) {
        var raw = String(value == null ? '' : value).trim();
        var n = /^\d+$/.test(raw) ? parseInt(raw, 10) : NaN;
        if (!isFinite(n) || n < 20 || n > 5000) return { ok: false, msg: t('prefsInvalid') };
        try {
          await settingsSave(a, 'clipboard.setPrefs', { maxItems: n });
          return { ok: true };
        } catch (e) {
          return { ok: false, msg: settingsErr(e, t('saveFail')) };
        }
      }
    },
    {
      id: 'clipboard.keepDays',
      label: { zh: '保留天数', en: 'Keep days' },
      title: { zh: '保留天数', en: 'Keep days' },
      desc: {
        zh: '0–365 天，默认 30；0 表示不按时间清理。超期只清理未置顶记录；修改后立即生效。',
        en: '0–365 days, default 30; 0 disables time-based cleanup. Only unpinned items expire; applies immediately.'
      },
      type: 'number',
      default: 30,
      min: 0,
      max: 365,
      step: 1,
      get: async function (a) {
        try {
          var r = await settingsGetPrefs(a);
          return typeof r.keepDays === 'number' ? r.keepDays : 30;
        } catch (e) {
          return 30;
        }
      },
      set: async function (value, a) {
        var raw = String(value == null ? '' : value).trim();
        var n = /^\d+$/.test(raw) ? parseInt(raw, 10) : NaN;
        if (!isFinite(n) || n < 0 || n > 365) return { ok: false, msg: t('prefsInvalid') };
        try {
          await settingsSave(a, 'clipboard.setPrefs', { keepDays: n });
          return { ok: true };
        } catch (e) {
          return { ok: false, msg: settingsErr(e, t('saveFail')) };
        }
      }
    },
    {
      id: 'clipboard.paused',
      label: { zh: '暂停记录', en: 'Pause recording' },
      title: { zh: '暂停记录', en: 'Pause recording' },
      desc: {
        zh: '开启后不再记录新的剪贴板内容，已有历史保留。',
        en: 'When on, new clipboard contents are not recorded; existing history is kept.'
      },
      type: 'toggle',
      default: false,
      get: async function (a) {
        try {
          var r = await settingsGetPrefs(a);
          return !!r.paused;
        } catch (e) {
          return false;
        }
      },
      set: async function (value, a) {
        try {
          await settingsSave(a, 'clipboard.setPaused', { paused: !!value });
          return { ok: true };
        } catch (e) {
          return { ok: false, msg: settingsErr(e, t('saveFail')) };
        }
      }
    }
  ];

  window.TBFeatures.register({
    id: 'clipboard',
    mount: mount,
    onShow: onShow,
    onHide: onHide,
    onLanguage: onLanguage,
    settings: SETTINGS
  });
})();
