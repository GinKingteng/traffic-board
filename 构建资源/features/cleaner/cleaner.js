(function () {
  'use strict';

  var DICT = {
    zh: {
      kicker: '软件清理',
      title: '清理 ~/Library/Caches 与 ~/Library/Logs 顶层条目',
      scope: '仅清理 ~/Library/Caches 与 ~/Library/Logs 中的应用缓存和日志，移到废纸篓可恢复，不碰系统文件和用户资料。',
      chipCaches: '~/Library/Caches',
      chipLogs: '~/Library/Logs',
      chipSafe: '仅顶层条目 · 可恢复 · 不碰系统文件',
      recoverLine1: '移到废纸篓',
      recoverLine2: '可恢复',
      listTitle: '可清理条目',
      listSub: '只列出 ~/Library/Caches 与 ~/Library/Logs 的顶层条目；符号链接、隐藏项与受保护项会被跳过。',
      scan: '开始扫描',
      scanning: '扫描中…',
      clean: '移到废纸篓',
      cleaning: '正在移到废纸篓…',
      sumTotal: '可清理总量',
      sumCount: '顶层条目',
      sumScan: '上次扫描',
      sumLastClean: '上次清理',
      colName: '名称',
      colKind: '类型',
      colSize: '大小',
      colModified: '修改时间',
      colAction: '操作',
      filterAll: '全部',
      filterCache: '缓存',
      filterLog: '日志',
      filterHint: '按大小倒序排列',
      itemsUnit: '项',
      selectedPrefix: '已选',
      selectedSize: '合计',
      selOther: '（其中 {n} 项不在当前筛选）',
      confirmBreakdown: '其中缓存 {cache} 项、日志 {log} 项',
      confirmOther: '；{n} 项不在当前筛选',
      kindCache: '缓存',
      kindLog: '日志',
      reveal: '在访达中显示',
      revealFailed: '无法在访达中显示该条目',
      scanFailedGeneric: '扫描失败，请重试',
      cleanFailed: '清理失败',
      notScannedTitle: '还没有扫描',
      notScannedSub: '点击「开始扫描」，查看 ~/Library/Caches 与 ~/Library/Logs 中可清理的顶层条目。',
      scanFailedTitle: '扫描失败',
      scanningTitle: '正在扫描…',
      scanningSub: '正在后台统计缓存与日志目录的大小，请稍候。',
      noItemsTitle: '没有可清理的条目',
      noItemsSub: '当前缓存与日志目录是干净的，没有找到顶层条目。',
      emptyFilterTitle: '当前筛选下没有条目',
      emptyFilterSub: '切换到其它类型查看可清理的条目。',
      historyTitle: '最近清理记录',
      historySub: '每次移到废纸篓的条目与释放空间，保留最近 20 条。',
      historyEmpty: '暂无清理记录。完成一次清理后会显示在这里。',
      historyFreed: '释放',
      historyCounts: '成功 {ok} 项 · 失败 {fail} 项',
      historyNames: '已清理：{names}',
      confirmText: '将把 {n} 个条目（合计 {size}）移到废纸篓，之后可在废纸篓中恢复。是否继续？',
      confirmTitle: '确认移到废纸篓',
      confirmOk: '移到废纸篓',
      confirmCancel: '取消',
      toastCleaned: '已移到废纸篓：{n} 项，释放 {freed}',
      toastPartial: '已清理 {ok} 项（释放 {freed}），{fail} 项失败',
      cleanFailTitle: '有 {n} 项未能清理：',
      warnDenied: '已跳过 {n} 个无权限读取的子目录，相关条目的大小可能不完整。',
      warnSymlinks: '已跳过 {n} 个符号链接（不跟随、不计入大小）。',
      warnProtected: '已跳过 {n} 个隐藏项或受保护项。',
      warnReadErrors: '目录读取提示：{errors}',
      partialTag: '部分子项无权限',
      itemsCount: '{n} 项',
      ago: ''
    },
    en: {
      kicker: 'App-level Cleanup',
      title: 'Clean top-level entries in ~/Library/Caches and ~/Library/Logs',
      scope: 'Only cleans app caches and logs under ~/Library/Caches and ~/Library/Logs. Items are moved to the Trash and can be restored; system files and user data are never touched.',
      chipCaches: '~/Library/Caches',
      chipLogs: '~/Library/Logs',
      chipSafe: 'Top-level only · Restorable · No system files',
      recoverLine1: 'Moved to Trash',
      recoverLine2: 'Restorable',
      listTitle: 'Items ready to clean',
      listSub: 'Lists only top-level items under ~/Library/Caches and ~/Library/Logs. Symlinks, hidden entries and protected entries are skipped.',
      scan: 'Start Scan',
      scanning: 'Scanning…',
      clean: 'Move to Trash',
      cleaning: 'Moving to Trash…',
      sumTotal: 'Total size',
      sumCount: 'Top-level items',
      sumScan: 'Last scan',
      sumLastClean: 'Last cleanup',
      colName: 'Name',
      colKind: 'Type',
      colSize: 'Size',
      colModified: 'Modified',
      colAction: 'Action',
      filterAll: 'All',
      filterCache: 'Caches',
      filterLog: 'Logs',
      filterHint: 'Sorted by size, largest first',
      itemsUnit: 'items',
      selectedPrefix: 'Selected',
      selectedSize: 'Total',
      selOther: ' ({n} not in the current filter)',
      confirmBreakdown: 'Caches: {cache}, logs: {log}',
      confirmOther: '; {n} not in the current filter',
      kindCache: 'Cache',
      kindLog: 'Log',
      reveal: 'Reveal in Finder',
      revealFailed: 'Could not reveal this item in Finder',
      scanFailedGeneric: 'Scan failed. Please try again.',
      cleanFailed: 'Cleanup failed',
      notScannedTitle: 'No scan yet',
      notScannedSub: 'Click “Start Scan” to see cleanable top-level items in ~/Library/Caches and ~/Library/Logs.',
      scanFailedTitle: 'Scan failed',
      scanningTitle: 'Scanning…',
      scanningSub: 'Measuring cache and log directories in the background. Please wait.',
      noItemsTitle: 'Nothing to clean',
      noItemsSub: 'The caches and logs directories are clean; no top-level items were found.',
      emptyFilterTitle: 'No items in this filter',
      emptyFilterSub: 'Switch to another type to see cleanable items.',
      historyTitle: 'Recent cleanup history',
      historySub: 'Items moved to Trash and space freed each time; the latest 20 are kept.',
      historyEmpty: 'No cleanup history yet. It will appear here after your first cleanup.',
      historyFreed: 'Freed',
      historyCounts: '{ok} succeeded · {fail} failed',
      historyNames: 'Cleaned: {names}',
      confirmText: 'Move {n} item(s) ({size}) to the Trash? You can restore them from the Trash afterwards. Continue?',
      confirmTitle: 'Move to Trash',
      confirmOk: 'Move to Trash',
      confirmCancel: 'Cancel',
      toastCleaned: 'Moved {n} item(s) to Trash, freed {freed}',
      toastPartial: 'Cleaned {ok} item(s) (freed {freed}); {fail} failed',
      cleanFailTitle: '{n} item(s) could not be cleaned:',
      warnDenied: 'Skipped {n} unreadable subfolder(s); sizes of affected items may be incomplete.',
      warnSymlinks: 'Skipped {n} symbolic link(s) (not followed, not counted).',
      warnProtected: 'Skipped {n} hidden or protected item(s).',
      warnReadErrors: 'Directory read notes: {errors}',
      partialTag: 'Some subitems unreadable',
      itemsCount: '{n} item(s)',
      ago: ''
    }
  };

  var TEMPLATE = [
    '<div class="cl-page">',
    '  <section class="cl-hero">',
    '    <div class="cl-hero-main">',
    '      <div class="cl-kicker" data-i18n="kicker">软件清理</div>',
    '      <h2 data-i18n="title">清理 ~/Library/Caches 与 ~/Library/Logs 顶层条目</h2>',
    '      <p data-i18n="scope"></p>',
    '      <div class="cl-chips">',
    '        <span class="cl-chip" data-i18n="chipCaches">~/Library/Caches</span>',
    '        <span class="cl-chip" data-i18n="chipLogs">~/Library/Logs</span>',
    '        <span class="cl-chip cl-chip-soft" data-i18n="chipSafe"></span>',
    '      </div>',
    '    </div>',
    '    <div class="cl-recover">',
    '      <span class="cl-recover-icon" aria-hidden="true">',
    '        <svg viewBox="0 0 24 24" width="22" height="22" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round">',
    '          <path d="M12 3l7 3v5.2c0 4.4-2.9 8.4-7 9.8-4.1-1.4-7-5.4-7-9.8V6l7-3z"></path>',
    '          <path d="M8.8 12.1l2.2 2.2 4.3-4.5"></path>',
    '        </svg>',
    '      </span>',
    '      <span class="cl-recover-text"><b data-i18n="recoverLine1"></b><i data-i18n="recoverLine2"></i></span>',
    '    </div>',
    '  </section>',
    '',
    '  <section class="cl-card">',
    '    <div class="cl-card-head">',
    '      <div>',
    '        <h3 data-i18n="listTitle"></h3>',
    '        <p data-i18n="listSub"></p>',
    '      </div>',
    '      <button type="button" class="cl-btn cl-btn-primary" data-scan>',
    '        <span class="cl-spinner" data-scan-spinner hidden></span><span data-scan-label></span>',
    '      </button>',
    '    </div>',
    '    <div class="cl-summary">',
    '      <div class="cl-summary-item"><div class="cl-summary-label" data-i18n="sumTotal"></div><div class="cl-summary-value" data-total>0 B</div></div>',
    '      <div class="cl-summary-item"><div class="cl-summary-label" data-i18n="sumCount"></div><div class="cl-summary-value" data-count>0</div></div>',
    '      <div class="cl-summary-item"><div class="cl-summary-label" data-i18n="sumScan"></div><div class="cl-summary-value cl-summary-small" data-scan-at>—</div></div>',
    '      <div class="cl-summary-item"><div class="cl-summary-label" data-i18n="sumLastClean"></div><div class="cl-summary-value cl-summary-small" data-last-clean>—</div></div>',
    '    </div>',
    '    <div class="cl-notice cl-notice-error" data-scan-error hidden></div>',
    '    <div class="cl-notice cl-notice-warn" data-warn hidden></div>',
    '    <div class="cl-notice cl-notice-warn cl-fail-notice" data-clean-fail hidden></div>',
    '    <div class="cl-filters" data-filters>',
    '      <div class="cl-tabs" role="tablist">',
    '        <button type="button" class="cl-tab" data-filter="all"><span data-filter-label>全部</span><em data-filter-count>0</em></button>',
    '        <button type="button" class="cl-tab" data-filter="cache"><span data-filter-label>缓存</span><em data-filter-count>0</em></button>',
    '        <button type="button" class="cl-tab" data-filter="log"><span data-filter-label>日志</span><em data-filter-count>0</em></button>',
    '      </div>',
    '      <span class="cl-filter-hint" data-i18n="filterHint"></span>',
    '    </div>',
    '    <div class="cl-table-wrap" data-table-wrap hidden>',
    '      <div class="cl-row cl-row-head">',
    '        <label class="cl-check"><input type="checkbox" data-select-all aria-label="select all"><span class="cl-box"></span></label>',
    '        <div data-i18n="colName"></div>',
    '        <div data-i18n="colKind"></div>',
    '        <div data-i18n="colSize"></div>',
    '        <div data-i18n="colModified"></div>',
    '        <div class="cl-col-action" data-i18n="colAction"></div>',
    '      </div>',
    '      <div data-rows></div>',
    '    </div>',
    '    <div class="cl-empty" data-empty>',
    '      <div class="cl-empty-icon" aria-hidden="true">',
    '        <svg viewBox="0 0 24 24" width="26" height="26" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round">',
    '          <path d="M4 7.5h16v11a1.5 1.5 0 0 1-1.5 1.5h-13A1.5 1.5 0 0 1 4 18.5v-11z"></path>',
    '          <path d="M3 7.5l1.6-3.2A1 1 0 0 1 5.5 3.7h13a1 1 0 0 1 .9.6l1.6 3.2"></path>',
    '          <path d="M9.5 12h5"></path>',
    '        </svg>',
    '      </div>',
    '      <div class="cl-empty-title" data-empty-title></div>',
    '      <div class="cl-empty-sub" data-empty-sub></div>',
    '      <button type="button" class="cl-btn cl-btn-primary" data-empty-scan></button>',
    '    </div>',
    '    <div class="cl-actionbar" data-actionbar hidden>',
    '      <div class="cl-actionbar-info"><span data-i18n="selectedPrefix"></span> <b data-sel-count>0</b> <span data-i18n="itemsUnit"></span><span class="cl-sel-other" data-sel-other hidden></span><i></i><span data-i18n="selectedSize"></span> <b data-sel-size>0 B</b></div>',
    '      <button type="button" class="cl-btn cl-btn-danger" data-clean disabled>',
    '        <span class="cl-spinner" data-clean-spinner hidden></span><span data-clean-label></span>',
    '      </button>',
    '    </div>',
    '  </section>',
    '',
    '  <section class="cl-card">',
    '    <div class="cl-card-head">',
    '      <div>',
    '        <h3 data-i18n="historyTitle"></h3>',
    '        <p data-i18n="historySub"></p>',
    '      </div>',
    '    </div>',
    '    <div class="cl-history" data-history></div>',
    '    <div class="cl-history-empty" data-history-empty></div>',
    '  </section>',
    '</div>'
  ].join('\n');

  var state = {
    root: null,
    api: null,
    lang: 'zh',
    nodes: {},
    rows: [],
    // 扫描结果
    items: [],
    totalSize: 0,
    totalCount: 0,
    scanDurationMs: 0,
    scannedAt: 0,
    deniedCount: 0,
    skippedSymlinks: 0,
    skippedProtected: 0,
    partial: false,
    errors: [],
    scanned: false,
    scanning: false,
    scanError: '',
    // 选择与筛选
    selected: {},
    selectedCount: 0,
    selectedSize: 0,
    filter: 'all',
    // 清理
    cleaning: false,
    cleanError: '',
    cleanFailures: [],
    // 历史
    historyRecords: [],
    lastCleanAt: 0,
    lastFreed: 0,
    historyError: ''
  };

  function t(key) {
    var table = DICT[state.lang] || DICT.zh;
    if (Object.prototype.hasOwnProperty.call(table, key)) return table[key];
    return DICT.zh[key] || key;
  }

  function langOf(a) {
    var v = a && a.lang;
    if (typeof v === 'function') {
      try { v = v(); } catch (e) { v = ''; }
    }
    return String(v || '').toLowerCase().indexOf('en') === 0 ? 'en' : 'zh';
  }

  function pad2(n) { return n < 10 ? '0' + n : '' + n; }

  function trimNum(x) {
    if (x >= 100) return String(Math.round(x));
    if (x >= 10) return String(Math.round(x * 10) / 10);
    return String(Math.round(x * 100) / 100);
  }

  function fmtBytes(n) {
    n = Number(n) || 0;
    if (n <= 0) return '0 B';
    if (n < 1024) return Math.round(n) + ' B';
    var units = ['KB', 'MB', 'GB', 'TB'];
    var v = n / 1024, i = 0;
    while (v >= 1024 && i < units.length - 1) { v /= 1024; i++; }
    return trimNum(v) + ' ' + units[i];
  }

  function fmtDateTime(sec, withSeconds) {
    sec = Number(sec) || 0;
    if (!sec) return '—';
    var d = new Date(sec * 1000);
    if (!isFinite(d.getTime())) return '—';
    var s = d.getFullYear() + '-' + pad2(d.getMonth() + 1) + '-' + pad2(d.getDate()) + ' ' + pad2(d.getHours()) + ':' + pad2(d.getMinutes());
    if (withSeconds) s += ':' + pad2(d.getSeconds());
    return s;
  }

  function fmtClock(sec) {
    sec = Number(sec) || 0;
    if (!sec) return '—';
    var d = new Date(sec * 1000);
    if (!isFinite(d.getTime())) return '—';
    return pad2(d.getHours()) + ':' + pad2(d.getMinutes()) + ':' + pad2(d.getSeconds());
  }

  function fmtDuration(ms) {
    ms = Number(ms) || 0;
    if (ms < 1000) return Math.round(ms) + ' ms';
    return (Math.round(ms / 100) / 10).toFixed(1) + ' s';
  }

  function tildePath(p) {
    var s = String(p || '');
    var i = s.indexOf('/Library/Caches/');
    if (i >= 0) return '~' + s.slice(i);
    i = s.indexOf('/Library/Logs/');
    if (i >= 0) return '~' + s.slice(i);
    return s;
  }

  function el(tag, cls) {
    var node = document.createElement(tag);
    if (cls) node.className = cls;
    return node;
  }

  function toast(msg, isError) {
    try {
      if (state.api && typeof state.api.toast === 'function') state.api.toast(msg, !!isError);
    } catch (e) { /* 提示失败不影响主流程 */ }
  }

  function normalizeItems(raw) {
    var out = [];
    if (!Array.isArray(raw)) return out;
    for (var i = 0; i < raw.length; i++) {
      var it = raw[i];
      if (!it || typeof it !== 'object') continue;
      if (typeof it.id !== 'string' || !it.id) continue;
      if (typeof it.name !== 'string' || !it.name) continue;
      var kind = it.kind === 'log' ? 'log' : 'cache';
      var size = Number(it.size);
      if (!isFinite(size) || size < 0) size = 0;
      var modifiedAt = Number(it.modifiedAt);
      if (!isFinite(modifiedAt) || modifiedAt < 0) modifiedAt = 0;
      var itemCount = Number(it.itemCount);
      if (!isFinite(itemCount) || itemCount < 0) itemCount = 1;
      out.push({
        id: it.id,
        name: it.name,
        path: typeof it.path === 'string' ? it.path : '',
        kind: kind,
        size: size,
        modifiedAt: modifiedAt,
        itemCount: itemCount,
        bundleId: typeof it.bundleId === 'string' ? it.bundleId : '',
        partial: !!it.partial || (Number(it.deniedCount) || 0) > 0,
        deniedCount: Number(it.deniedCount) || 0
      });
    }
    out.sort(function (a, b) { return b.size - a.size; });
    return out;
  }

  function visibleItems() {
    if (state.filter === 'all') return state.items;
    return state.items.filter(function (it) { return it.kind === state.filter; });
  }

  function selectedItems() {
    return state.items.filter(function (it) { return !!state.selected[it.id]; });
  }

  function recomputeSelection() {
    var count = 0, size = 0;
    for (var i = 0; i < state.items.length; i++) {
      var it = state.items[i];
      if (state.selected[it.id]) { count += 1; size += it.size; }
    }
    state.selectedCount = count;
    state.selectedSize = size;
  }

  // ---------- 渲染：摘要 ----------

  function renderSummary() {
    var n = state.nodes;
    if (!n.total) return;
    n.total.textContent = fmtBytes(state.totalSize);
    n.count.textContent = String(state.totalCount);
    n.scanAt.textContent = state.scannedAt ? (fmtClock(state.scannedAt) + ' · ' + fmtDuration(state.scanDurationMs)) : '—';
    n.lastClean.textContent = state.lastCleanAt ? (fmtDateTime(state.lastCleanAt, false) + ' · ' + fmtBytes(state.lastFreed)) : '—';
  }

  // ---------- 渲染：提示条 ----------

  function renderNotices() {
    var n = state.nodes;
    if (!n) return;
    // 扫描错误
    if (state.scanError) {
      n.scanError.hidden = false;
      n.scanError.textContent = state.scanError;
    } else {
      n.scanError.hidden = true;
      n.scanError.textContent = '';
    }
    // 扫描提示（权限/符号链接/跳过项/目录读取错误）
    var parts = [];
    if (state.scanned) {
      if (state.deniedCount > 0) parts.push(t('warnDenied').replace('{n}', String(state.deniedCount)));
      if (state.skippedSymlinks > 0) parts.push(t('warnSymlinks').replace('{n}', String(state.skippedSymlinks)));
      if (state.skippedProtected > 0) parts.push(t('warnProtected').replace('{n}', String(state.skippedProtected)));
      if (state.errors && state.errors.length) parts.push(t('warnReadErrors').replace('{errors}', state.errors.join(' ')));
      if (state.partial && state.deniedCount === 0 && (!state.errors || !state.errors.length)) parts.push(t('scanFailedGeneric'));
    }
    if (parts.length) {
      n.warn.hidden = false;
      n.warn.textContent = parts.join(' ');
    } else {
      n.warn.hidden = true;
      n.warn.textContent = '';
    }
    // 清理失败明细
    var fails = state.cleanFailures || [];
    if (fails.length || state.cleanError) {
      n.cleanFail.hidden = false;
      while (n.cleanFail.firstChild) n.cleanFail.removeChild(n.cleanFail.firstChild);
      if (fails.length) {
        var head = el('div', 'cl-fail-head');
        head.textContent = t('cleanFailTitle').replace('{n}', String(fails.length));
        n.cleanFail.appendChild(head);
        for (var i = 0; i < fails.length; i++) {
          var line = el('div', 'cl-fail-line');
          var nm = fails[i].name ? (fails[i].name + '：') : '';
          line.textContent = nm + (fails[i].msg || '');
          n.cleanFail.appendChild(line);
        }
      } else {
        var only = el('div', 'cl-fail-line');
        only.textContent = state.cleanError;
        n.cleanFail.appendChild(only);
      }
    } else {
      n.cleanFail.hidden = true;
      while (n.cleanFail.firstChild) n.cleanFail.removeChild(n.cleanFail.firstChild);
    }
  }

  // ---------- 渲染：筛选标签 ----------

  function renderFilters() {
    var n = state.nodes;
    if (!n.filters) return;
    var counts = { all: state.items.length, cache: 0, log: 0 };
    for (var i = 0; i < state.items.length; i++) {
      if (state.items[i].kind === 'log') counts.log += 1; else counts.cache += 1;
    }
    var keys = ['all', 'cache', 'log'];
    var tabs = n.filters.querySelectorAll('[data-filter]');
    for (var j = 0; j < tabs.length; j++) {
      var tab = tabs[j];
      var f = tab.getAttribute('data-filter');
      var label = tab.querySelector('[data-filter-label]');
      var cnt = tab.querySelector('[data-filter-count]');
      if (label) label.textContent = t(f === 'all' ? 'filterAll' : f === 'cache' ? 'filterCache' : 'filterLog');
      if (cnt) cnt.textContent = String(counts[f] || 0);
      if (f === state.filter) tab.classList.add('active'); else tab.classList.remove('active');
      tab.setAttribute('aria-selected', f === state.filter ? 'true' : 'false');
    }
    if (n.filterHint) n.filterHint.textContent = t('filterHint');
  }

  // ---------- 渲染：列表行 ----------

  function buildRow(item) {
    var row = el('div', 'cl-row');
    row.setAttribute('data-id', item.id);
    if (state.selected[item.id]) row.classList.add('is-selected');

    // 复选框
    var label = el('label', 'cl-check');
    var cb = document.createElement('input');
    cb.type = 'checkbox';
    cb.checked = !!state.selected[item.id];
    cb.setAttribute('aria-label', item.name);
    label.appendChild(cb);
    label.appendChild(el('span', 'cl-box'));
    row.appendChild(label);

    // 名称
    var nameCell = el('div', 'cl-name-cell');
    var name = el('div', 'cl-name');
    name.textContent = item.name;
    nameCell.appendChild(name);
    var meta = el('div', 'cl-meta');
    var metaText = tildePath(item.path);
    if (item.itemCount > 1) metaText += ' · ' + t('itemsCount').replace('{n}', String(item.itemCount));
    meta.textContent = metaText;
    meta.title = metaText;
    nameCell.appendChild(meta);
    if (item.partial) {
      var tag = el('div', 'cl-partial');
      tag.textContent = t('partialTag');
      nameCell.appendChild(tag);
    }
    row.appendChild(nameCell);

    // 类型
    var kindCell = el('div', 'cl-kind-cell');
    var badge = el('span', 'cl-badge ' + (item.kind === 'log' ? 'cl-badge-log' : 'cl-badge-cache'));
    badge.textContent = t(item.kind === 'log' ? 'kindLog' : 'kindCache');
    kindCell.appendChild(badge);
    row.appendChild(kindCell);

    // 大小
    var size = el('div', 'cl-size');
    size.textContent = fmtBytes(item.size);
    row.appendChild(size);

    // 修改时间
    var time = el('div', 'cl-time');
    time.textContent = fmtDateTime(item.modifiedAt, false);
    row.appendChild(time);

    // 操作
    var actionCell = el('div', 'cl-col-action');
    var reveal = el('button', 'cl-link');
    reveal.type = 'button';
    reveal.setAttribute('data-reveal', item.id);
    reveal.textContent = t('reveal');
    actionCell.appendChild(reveal);
    row.appendChild(actionCell);

    return row;
  }

  function renderRows() {
    var n = state.nodes;
    if (!n.rows) return;
    var visible = visibleItems();
    while (n.rows.firstChild) n.rows.removeChild(n.rows.firstChild);
    state.rows = [];
    for (var i = 0; i < visible.length; i++) {
      var row = buildRow(visible[i]);
      state.rows.push(row);
      n.rows.appendChild(row);
    }
    var showTable = visible.length > 0;
    var hasAny = state.items.length > 0;
    n.tableWrap.hidden = !showTable;
    n.empty.hidden = showTable;
    if (n.filters) n.filters.hidden = !hasAny;
    if (n.filterHint) n.filterHint.hidden = !hasAny;
    if (!showTable) renderEmptyState();
    updateSelectionUI();
  }

  function renderEmptyState() {
    var n = state.nodes;
    if (!n.emptyTitle) return;
    var scanning = state.scanning;
    var failed = !!state.scanError;
    var hasItems = state.items.length > 0;
    var filteredEmpty = state.scanned && hasItems;
    var title, sub, showBtn = false;
    if (scanning) {
      title = t('scanningTitle');
      sub = t('scanningSub');
    } else if (failed) {
      title = t('scanFailedTitle');
      sub = state.scanError;
      showBtn = true;
    } else if (!state.scanned) {
      title = t('notScannedTitle');
      sub = t('notScannedSub');
      showBtn = true;
    } else if (filteredEmpty) {
      title = t('emptyFilterTitle');
      sub = t('emptyFilterSub');
    } else {
      title = t('noItemsTitle');
      sub = t('noItemsSub');
    }
    n.emptyTitle.textContent = title;
    n.emptySub.textContent = sub;
    n.emptyScan.hidden = !showBtn;
    n.emptyScan.textContent = t('scan');
    n.emptyScan.disabled = scanning || state.cleaning;
  }

  // ---------- 渲染：选择状态 ----------

  function updateSelectionUI() {
    var n = state.nodes;
    if (!n.selectAll) return;
    recomputeSelection();
    var visible = visibleItems();
    var visSelected = 0;
    for (var i = 0; i < visible.length; i++) {
      if (state.selected[visible[i].id]) visSelected += 1;
    }
    n.selectAll.checked = visible.length > 0 && visSelected === visible.length;
    n.selectAll.indeterminate = visSelected > 0 && visSelected < visible.length;
    n.selectAll.disabled = visible.length === 0 || state.scanning || state.cleaning;

    for (var r = 0; r < state.rows.length; r++) {
      var row = state.rows[r];
      var id = row.getAttribute('data-id');
      var on = !!state.selected[id];
      if (on) row.classList.add('is-selected'); else row.classList.remove('is-selected');
      var cb = row.querySelector('input[type="checkbox"]');
      if (cb) {
        cb.checked = on;
        cb.disabled = state.scanning || state.cleaning;
      }
      var rv = row.querySelector('[data-reveal]');
      if (rv) rv.disabled = state.scanning || state.cleaning;
    }

    n.selCount.textContent = String(state.selectedCount);
    n.selSize.textContent = fmtBytes(state.selectedSize);
    // CLN-01：跨筛选保留已选，但明确告诉用户有多少项不在当前筛选里
    var otherN = Math.max(0, state.selectedCount - visSelected);
    if (n.selOther) {
      n.selOther.hidden = otherN <= 0;
      n.selOther.textContent = otherN > 0 ? t('selOther').replace('{n}', String(otherN)) : '';
    }
    n.actionbar.hidden = !(state.scanned && state.items.length > 0);
    updateControls();
  }

  function updateControls() {
    var n = state.nodes;
    if (!n.scan) return;
    var busy = state.scanning || state.cleaning;
    n.scan.disabled = busy;
    n.scanSpinner.hidden = !state.scanning;
    n.scanLabel.textContent = state.scanning ? t('scanning') : t('scan');
    n.clean.disabled = busy || state.selectedCount === 0;
    n.cleanSpinner.hidden = !state.cleaning;
    n.cleanLabel.textContent = state.cleaning ? t('cleaning') : t('clean');
  }

  // ---------- 渲染：历史 ----------

  function renderHistory() {
    var n = state.nodes;
    if (!n.history) return;
    while (n.history.firstChild) n.history.removeChild(n.history.firstChild);
    var records = state.historyRecords || [];
    n.historyEmpty.hidden = records.length > 0;
    n.historyEmpty.textContent = state.historyError ? state.historyError : t('historyEmpty');
    n.history.hidden = records.length === 0;
    for (var i = 0; i < records.length; i++) {
      var rec = records[i] || {};
      var row = el('div', 'cl-history-row');

      var time = el('div', 'cl-history-time');
      time.textContent = fmtDateTime(rec.at, true);
      row.appendChild(time);

      var freed = el('div', 'cl-history-freed');
      freed.textContent = t('historyFreed') + ' ' + fmtBytes(rec.freed);
      row.appendChild(freed);

      var counts = el('div', 'cl-history-counts');
      counts.textContent = t('historyCounts')
        .replace('{ok}', String(Number(rec.successCount) || 0))
        .replace('{fail}', String(Number(rec.failedCount) || 0));
      row.appendChild(counts);

      if (Array.isArray(rec.names) && rec.names.length) {
        var names = el('div', 'cl-history-names');
        names.textContent = t('historyNames').replace('{names}', rec.names.join(', '));
        names.title = rec.names.join(', ');
        row.appendChild(names);
      }
      n.history.appendChild(row);
    }
  }

  function renderAll() {
    renderSummary();
    renderNotices();
    renderFilters();
    renderRows();
    renderHistory();
    updateControls();
  }

  function applyLang() {
    var root = state.root;
    if (!root) return;
    var els = root.querySelectorAll('[data-i18n]');
    for (var i = 0; i < els.length; i++) {
      var key = els[i].getAttribute('data-i18n');
      els[i].textContent = t(key);
    }
    if (state.nodes.emptyScan) state.nodes.emptyScan.textContent = t('scan');
    renderAll();
  }

  // ---------- 动作 ----------

  async function refreshHistory() {
    try {
      var r = await state.api.call('cleaner.history', {});
      if (r && r.ok !== false) {
        state.historyRecords = Array.isArray(r.records) ? r.records : [];
        state.lastCleanAt = Number(r.lastCleanAt) || 0;
        state.lastFreed = Number(r.lastFreed) || 0;
        state.historyError = '';
      } else {
        state.historyError = (r && r.msg) || t('cleanFailed');
      }
    } catch (e) {
      state.historyError = (e && (e.msg || e.message)) || t('cleanFailed');
    }
    renderHistory();
    renderSummary();
  }

  async function runScan(preserveCleanResult) {
    if (state.scanning || state.cleaning) return;
    state.scanning = true;
    state.scanError = '';
    if (!preserveCleanResult) {
      state.cleanError = '';
      state.cleanFailures = [];
    }
    state.selected = {};
    state.selectedCount = 0;
    state.selectedSize = 0;
    // 立即反馈扫描中状态
    renderNotices();
    updateControls();
    updateSelectionUI();
    if (state.items.length === 0) {
      var n = state.nodes;
      n.tableWrap.hidden = true;
      n.empty.hidden = false;
      renderEmptyState();
    }
    try {
      var r = await state.api.call('cleaner.scan', {});
      if (!r || r.ok === false) {
        if (r && r.ok === false && Array.isArray(r.items)) {
          // 理论上不会出现；有结果仍按结果处理
        }
        state.scanError = (r && r.msg) || t('scanFailedGeneric');
        state.scanned = false;
        state.items = [];
        state.totalSize = 0;
        state.totalCount = 0;
        state.scannedAt = 0;
        state.scanDurationMs = 0;
        state.deniedCount = 0;
        state.skippedSymlinks = 0;
        state.skippedProtected = 0;
        state.partial = false;
        state.errors = (r && Array.isArray(r.errors)) ? r.errors : [];
      } else {
        state.items = normalizeItems(r.items);
        var sum = 0;
        for (var i = 0; i < state.items.length; i++) sum += state.items[i].size;
        state.totalSize = (typeof r.totalSize === 'number' && isFinite(r.totalSize)) ? r.totalSize : sum;
        state.totalCount = state.items.length;
        state.scanDurationMs = Number(r.scanDurationMs) || 0;
        state.scannedAt = Number(r.scannedAt) || Math.floor(Date.now() / 1000);
        state.deniedCount = Number(r.deniedCount) || 0;
        state.skippedSymlinks = Number(r.skippedSymlinks) || 0;
        state.skippedProtected = Number(r.skippedProtected) || 0;
        state.partial = !!r.partial;
        state.errors = Array.isArray(r.errors) ? r.errors : [];
        state.scanned = true;
        state.scanError = '';
        if (state.filter !== 'all' && state.items.length > 0 && visibleItems().length === 0) {
          // 保留筛选，空态会提示切换
        }
      }
    } catch (e) {
      state.scanError = (e && (e.msg || e.message)) || t('scanFailedGeneric');
      state.scanned = false;
      state.items = [];
      state.totalSize = 0;
      state.totalCount = 0;
      state.scannedAt = 0;
      state.scanDurationMs = 0;
    }
    state.scanning = false;
    renderAll();
    refreshHistory();
  }

  async function doClean() {
    if (state.cleaning || state.scanning) return;
    var items = selectedItems();
    if (!items.length) return;
    var size = state.selectedSize;
    // CLN-01：确认框列出缓存/日志两类数量，以及不在当前筛选里的已选数量，避免误清未见项
    var visNow = visibleItems();
    var visIds = {};
    for (var vi = 0; vi < visNow.length; vi++) visIds[visNow[vi].id] = true;
    var cacheN = 0, logN = 0, otherN = 0;
    for (var si = 0; si < items.length; si++) {
      if (items[si].kind === 'log') logN += 1; else cacheN += 1;
      if (!visIds[items[si].id]) otherN += 1;
    }
    var confirmMsg = t('confirmText').replace('{n}', String(items.length)).replace('{size}', fmtBytes(size))
      + ' ' + t('confirmBreakdown').replace('{cache}', String(cacheN)).replace('{log}', String(logN));
    if (otherN > 0) confirmMsg += t('confirmOther').replace('{n}', String(otherN));
    var ok = false;
    try {
      ok = await state.api.confirm(
        confirmMsg,
        {
          title: t('confirmTitle'),
          okText: t('confirmOk'),
          danger: true,
          focusCancel: true
        }
      );
    } catch (e) {
      ok = false;
    }
    if (!ok) return;

    state.cleaning = true;
    state.cleanError = '';
    state.cleanFailures = [];
    updateControls();

    var ids = items.map(function (it) { return it.id; });
    var toastMsg = '';
    var toastErr = false;
    try {
      var r = await state.api.call('cleaner.clean', { ids: ids });
      var errs = (r && Array.isArray(r.errors)) ? r.errors : [];
      state.cleanFailures = errs.map(function (x) {
        return { name: (x && x.name) || '', msg: (x && x.msg) || '' };
      });
      if (!r || r.ok === false) {
        state.cleanError = (r && r.msg) || t('cleanFailed');
        toastMsg = state.cleanError;
        toastErr = true;
      } else {
        var freed = Number(r.freed) || 0;
        var successCount = Number(r.successCount) || 0;
        var failedCount = Number(r.failedCount) || 0;
        if (failedCount > 0) {
          toastMsg = t('toastPartial')
            .replace('{ok}', String(successCount))
            .replace('{freed}', fmtBytes(freed))
            .replace('{fail}', String(failedCount));
          toastErr = true;
        } else {
          toastMsg = t('toastCleaned').replace('{n}', String(successCount)).replace('{freed}', fmtBytes(freed));
          toastErr = false;
        }
      }
    } catch (e) {
      state.cleanError = (e && (e.msg || e.message)) || t('cleanFailed');
      state.cleanFailures = [];
      toastMsg = state.cleanError;
      toastErr = true;
    }
    state.cleaning = false;
    if (toastMsg) toast(toastMsg, toastErr);
    // 清理后无条件刷新列表与历史，并保留失败明细以便查看
    await runScan(true);
  }

  async function revealItem(item) {
    if (!item || state.scanning || state.cleaning) return;
    try {
      var r = await state.api.call('cleaner.reveal', { id: item.id, path: item.path });
      if (r && r.ok === false) toast(r.msg || t('revealFailed'), true);
    } catch (e) {
      toast((e && (e.msg || e.message)) || t('revealFailed'), true);
    }
  }

  // ---------- 事件 ----------

  function bindEvents(root) {
    var n = state.nodes;
    n.scan.addEventListener('click', function () {
      // 手动扫描视为全新一次扫描，清空上次清理结果
      state.filter = 'all';
      runScan(false);
    });
    n.emptyScan.addEventListener('click', function () {
      state.filter = 'all';
      runScan(false);
    });

    n.filters.addEventListener('click', function (ev) {
      var target = ev.target;
      while (target && target !== n.filters && !(target.getAttribute && target.getAttribute('data-filter'))) {
        target = target.parentNode;
      }
      if (!target || target === n.filters) return;
      var f = target.getAttribute('data-filter');
      if (f !== 'all' && f !== 'cache' && f !== 'log') return;
      state.filter = f;
      renderFilters();
      renderRows();
    });

    n.selectAll.addEventListener('change', function () {
      var visible = visibleItems();
      var allOn = visible.length > 0;
      for (var i = 0; i < visible.length; i++) {
        if (!state.selected[visible[i].id]) { allOn = false; break; }
      }
      for (var j = 0; j < visible.length; j++) {
        if (allOn) delete state.selected[visible[j].id];
        else state.selected[visible[j].id] = true;
      }
      updateSelectionUI();
    });

    n.rows.addEventListener('change', function (ev) {
      var target = ev.target;
      if (!target || target.type !== 'checkbox') return;
      var row = target.parentNode;
      while (row && row !== n.rows && !(row.getAttribute && row.getAttribute('data-id'))) {
        row = row.parentNode;
      }
      if (!row || row === n.rows) return;
      var id = row.getAttribute('data-id');
      if (target.checked) state.selected[id] = true; else delete state.selected[id];
      updateSelectionUI();
    });

    n.rows.addEventListener('click', function (ev) {
      var target = ev.target;
      while (target && target !== n.rows && !(target.getAttribute && target.getAttribute('data-reveal'))) {
        target = target.parentNode;
      }
      if (!target || target === n.rows) return;
      var id = target.getAttribute('data-reveal');
      var item = null;
      for (var i = 0; i < state.items.length; i++) {
        if (state.items[i].id === id) { item = state.items[i]; break; }
      }
      if (item) revealItem(item);
    });

    n.clean.addEventListener('click', function () { doClean(); });
  }

  function cacheNodes(root) {
    var q = function (sel) { return root.querySelector(sel); };
    state.nodes = {
      scan: q('[data-scan]'),
      scanSpinner: q('[data-scan-spinner]'),
      scanLabel: q('[data-scan-label]'),
      total: q('[data-total]'),
      count: q('[data-count]'),
      scanAt: q('[data-scan-at]'),
      lastClean: q('[data-last-clean]'),
      scanError: q('[data-scan-error]'),
      warn: q('[data-warn]'),
      cleanFail: q('[data-clean-fail]'),
      filters: q('[data-filters]'),
      filterHint: q('.cl-filter-hint'),
      tableWrap: q('[data-table-wrap]'),
      selectAll: q('[data-select-all]'),
      rows: q('[data-rows]'),
      empty: q('[data-empty]'),
      emptyTitle: q('[data-empty-title]'),
      emptySub: q('[data-empty-sub]'),
      emptyScan: q('[data-empty-scan]'),
      actionbar: q('[data-actionbar]'),
      selCount: q('[data-sel-count]'),
      selSize: q('[data-sel-size]'),
      selOther: q('[data-sel-other]'),
      clean: q('[data-clean]'),
      cleanSpinner: q('[data-clean-spinner]'),
      cleanLabel: q('[data-clean-label]'),
      history: q('[data-history]'),
      historyEmpty: q('[data-history-empty]')
    };
  }

  window.TBFeatures.register({
    id: 'cleaner',

    async mount(root, api) {
      state.root = root;
      state.api = api;
      state.lang = langOf(api);
      root.innerHTML = TEMPLATE;
      cacheNodes(root);
      bindEvents(root);
      applyLang();
      renderEmptyState();
    },

    async onShow() {
      refreshHistory();
      if (!state.scanned && !state.scanning && !state.cleaning) {
        await runScan(false);
      }
    },

    onHide() {
      // 无轮询定时器；扫描/清理请求仍会在后台完成并更新界面
    },

    onLanguage(lang) {
      state.lang = String(lang || '').toLowerCase().indexOf('en') === 0 ? 'en' : 'zh';
      applyLang();
    },

    settings: []
  });
})();
