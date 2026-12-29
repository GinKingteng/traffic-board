(function () {
  'use strict';

  var DICT = {
    zh: {
      kicker: '实时网速',
      title: '实时网速',
      subtitle: '原生侧每秒采样一次，离开本页后采集仍会继续。',
      live: '实时',
      paused: '已暂停',
      offline: '离线',
      upload: '上传',
      download: '下载',
      uploadNow: '当前上传速率',
      downloadNow: '当前下载速率',
      iface: '网卡',
      updated: '更新于',
      totalUp: '累计上传',
      totalDown: '累计下载',
      sessionNote: '本次运行累计',
      trendTitle: '最近 60 秒趋势',
      trendSub: '每秒一个采样点，纵轴按 B/s 自动换算',
      legendUp: '上传',
      legendDown: '下载',
      waiting: '等待第一个采样点…',
      chartAria: '最近 60 秒上传与下载速率趋势图',
      statIface: '当前网卡',
      statIfaceHint: '只统计 en* / pdp_ip*，不含 lo0、utun',
      statUpHint: '本次运行累计',
      statDownHint: '本次运行累计',
      errorPrefix: '读取网速数据失败',
      retry: '重试',
      ago: '60 秒前',
      now: '现在',
      menuSettingLabel: '在菜单栏显示实时网速',
      menuSettingDesc: '在系统菜单栏显示紧凑的 ↑上传 ↓下载 速率；点击状态项可打开主窗口或隐藏网速。',
      noIface: '无活动网卡'
    },
    en: {
      kicker: 'Live Network Speed',
      title: 'Live network speed',
      subtitle: 'Sampled once per second on the native side; sampling continues even after you leave this page.',
      live: 'Live',
      paused: 'Paused',
      offline: 'Offline',
      upload: 'Upload',
      download: 'Download',
      uploadNow: 'Current upload rate',
      downloadNow: 'Current download rate',
      iface: 'Interface',
      updated: 'Updated',
      totalUp: 'Total upload',
      totalDown: 'Total download',
      sessionNote: 'This session',
      trendTitle: 'Last 60 seconds',
      trendSub: 'One sample per second; the axis converts B/s automatically',
      legendUp: 'Upload',
      legendDown: 'Download',
      waiting: 'Waiting for the first sample…',
      chartAria: 'Upload and download rate trend for the last 60 seconds',
      statIface: 'Active interface',
      statIfaceHint: 'Counts en* / pdp_ip* only, excluding lo0 and utun',
      statUpHint: 'This session',
      statDownHint: 'This session',
      errorPrefix: 'Failed to read network speed',
      retry: 'Retry',
      ago: '60s ago',
      now: 'Now',
      menuSettingLabel: 'Show live network speed in menu bar',
      menuSettingDesc: 'Show a compact ↑upload ↓download rate in the system menu bar. Click it to open the main window or hide it.',
      noIface: 'No active interface'
    }
  };

  var TEMPLATE = [
    '<div class="ns-page">',
    '  <section class="ns-hero">',
    '    <div class="ns-hero-head">',
    '      <div class="ns-hero-title">',
    '        <div class="ns-kicker" data-i18n="kicker">实时网速</div>',
    '        <h2 data-i18n="title">上传与下载，一眼看清</h2>',
    '        <p data-i18n="subtitle"></p>',
    '      </div>',
    '      <span class="ns-live"><i></i><span data-live>实时</span></span>',
    '    </div>',
    '    <div class="ns-rates">',
    '      <div class="ns-rate">',
    '        <div class="ns-rate-name"><span class="ns-arrow ns-arrow-up">↑</span><span data-i18n="upload">上传</span></div>',
    '        <div class="ns-rate-value"><span data-up>0</span><span class="ns-unit" data-up-unit>B/s</span></div>',
    '        <div class="ns-rate-hint" data-i18n="uploadNow">当前上传速率</div>',
    '      </div>',
    '      <div class="ns-rate">',
    '        <div class="ns-rate-name"><span class="ns-arrow ns-arrow-down">↓</span><span data-i18n="download">下载</span></div>',
    '        <div class="ns-rate-value"><span data-down>0</span><span class="ns-unit" data-down-unit>B/s</span></div>',
    '        <div class="ns-rate-hint" data-i18n="downloadNow">当前下载速率</div>',
    '      </div>',
    '    </div>',
    '    <div class="ns-hero-meta">',
    '      <span><span data-i18n="iface">网卡</span> <b data-iface>—</b></span>',
    '      <span><span data-i18n="updated">更新于</span> <b data-updated>—</b></span>',
    '      <span><span data-i18n="sessionNote">本次运行累计</span> ↑<b data-total-up>0 B</b> ↓<b data-total-down>0 B</b></span>',
    '    </div>',
    '  </section>',
    '  <div class="ns-error" data-error hidden>',
    '    <span data-error-text></span>',
    '    <button type="button" class="ns-retry" data-retry>重试</button>',
    '  </div>',
    '  <section class="ns-card ns-chart-card">',
    '    <div class="ns-card-head">',
    '      <div>',
    '        <h3 data-i18n="trendTitle">最近 60 秒趋势</h3>',
    '        <p data-i18n="trendSub"></p>',
    '      </div>',
    '      <div class="ns-legend">',
    '        <span><i class="ns-dot up"></i><span data-i18n="legendUp">上传</span></span>',
    '        <span><i class="ns-dot down"></i><span data-i18n="legendDown">下载</span></span>',
    '      </div>',
    '    </div>',
    '    <div class="ns-chart-wrap" data-chart-wrap><canvas data-chart role="img"></canvas></div>',
    '  </section>',
    '  <section class="ns-stats">',
    '    <div class="ns-stat">',
    '      <div class="ns-stat-label" data-i18n="statIface">当前网卡</div>',
    '      <div class="ns-stat-value ns-stat-iface" data-stat-iface>—</div>',
    '      <div class="ns-stat-hint" data-i18n="statIfaceHint"></div>',
    '    </div>',
    '    <div class="ns-stat">',
    '      <div class="ns-stat-label" data-i18n="totalUp">累计上传</div>',
    '      <div class="ns-stat-value" data-total-up2>0 B</div>',
    '      <div class="ns-stat-hint" data-i18n="statUpHint"></div>',
    '    </div>',
    '    <div class="ns-stat">',
    '      <div class="ns-stat-label" data-i18n="totalDown">累计下载</div>',
    '      <div class="ns-stat-value" data-total-down2>0 B</div>',
    '      <div class="ns-stat-hint" data-i18n="statDownHint"></div>',
    '    </div>',
    '  </section>',
    '</div>'
  ].join('\n');

  var state = {
    root: null,
    api: null,
    lang: 'zh',
    nodes: {},
    timer: null,
    loading: false,
    visible: false,
    latest: null,
    hasError: false,
    errorMsg: '',
    raf: 0,
    ro: null,
    resizeBound: false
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
    if (n < 0) n = 0;
    if (n < 1024) return Math.round(n) + ' B';
    var units = ['KB', 'MB', 'GB', 'TB'];
    var v = n / 1024, i = 0;
    while (v >= 1024 && i < units.length - 1) { v /= 1024; i++; }
    return trimNum(v) + ' ' + units[i];
  }

  function rateParts(bps) {
    var v = Number(bps) || 0;
    if (v < 0) v = 0;
    if (v < 1024) return { num: String(Math.round(v)), unit: 'B/s' };
    var units = ['KB/s', 'MB/s', 'GB/s', 'TB/s'];
    var x = v / 1024, i = 0;
    while (x >= 1024 && i < units.length - 1) { x /= 1024; i++; }
    var num;
    if (x >= 100) num = String(Math.round(x));
    else if (x >= 10) num = (Math.round(x * 10) / 10).toFixed(1);
    else num = x.toFixed(2);
    return { num: num, unit: units[i] };
  }

  function fmtAxis(v) {
    v = Number(v) || 0;
    if (v <= 0) return '0';
    if (v < 1024) return Math.round(v) + 'B';
    if (v < 1024 * 1024) return trimNum(v / 1024) + 'K';
    if (v < 1024 * 1024 * 1024) return trimNum(v / 1024 / 1024) + 'M';
    return trimNum(v / 1024 / 1024 / 1024) + 'G';
  }

  function formatClock(ts) {
    var ms = (Number(ts) || 0) * 1000;
    if (!ms) return '—';
    var d = new Date(ms);
    if (!isFinite(d.getTime())) return '—';
    return pad2(d.getHours()) + ':' + pad2(d.getMinutes()) + ':' + pad2(d.getSeconds());
  }

  function isDark() {
    try {
      var body = document.body, html = document.documentElement;
      if (body && (body.classList.contains('dark') || body.classList.contains('dark-mode') || body.getAttribute('data-theme') === 'dark')) return true;
      if (html && html.getAttribute('data-theme') === 'dark') return true;
      // 本轮锁定浅色：显式 light 时不跟随系统深色
      if ((body && body.getAttribute('data-theme') === 'light') || (html && html.getAttribute('data-theme') === 'light')) return false;
      return !!(window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches);
    } catch (e) { return false; }
  }

  function niceMax(v) {
    var target = Math.max((Number(v) || 0) * 1.2, 1024);
    var exp = Math.floor(Math.log(target) / Math.LN10);
    var base = Math.pow(10, exp);
    var f = target / base;
    var nice = f <= 1 ? 1 : f <= 2 ? 2 : f <= 5 ? 5 : 10;
    return nice * base;
  }

  function scheduleDraw() {
    if (state.raf) return;
    state.raf = window.requestAnimationFrame(function () {
      state.raf = 0;
      drawChart();
    });
  }

  function drawChart() {
    var cv = state.nodes.chart, wrap = state.nodes.chartWrap;
    if (!cv || !wrap) return;
    var rect = wrap.getBoundingClientRect();
    if (rect.width < 20 || rect.height < 20) return;
    var dpr = Math.min(3, window.devicePixelRatio || 1);
    var w = Math.max(20, Math.round(rect.width));
    var h = Math.max(20, Math.round(rect.height));
    if (cv.width !== Math.round(w * dpr) || cv.height !== Math.round(h * dpr)) {
      cv.width = Math.round(w * dpr);
      cv.height = Math.round(h * dpr);
    }
    var ctx = cv.getContext('2d');
    if (!ctx) return;
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, w, h);

    var dark = isDark();
    var muted = dark ? 'rgba(178,194,224,0.72)' : 'rgba(116,128,150,0.92)';
    var grid = dark ? 'rgba(150,175,225,0.16)' : 'rgba(60,90,140,0.10)';
    var upColor = '#36b9e6';
    var downColor = '#4f6ef7';
    var padL = 46, padR = 10, padT = 12, padB = 24;
    var plotW = Math.max(10, w - padL - padR);
    var plotH = Math.max(10, h - padT - padB);

    var hist = state.latest && Array.isArray(state.latest.history) ? state.latest.history : [];
    var pts = [];
    for (var i = 0; i < hist.length; i++) {
      var p = hist[i];
      if (!p || typeof p !== 'object') continue;
      var u = Number(p.up), d = Number(p.down);
      pts.push({
        up: isFinite(u) && u > 0 ? u : 0,
        down: isFinite(d) && d > 0 ? d : 0
      });
    }
    if (pts.length > 60) pts = pts.slice(-60);

    var maxV = 0;
    for (var j = 0; j < pts.length; j++) maxV = Math.max(maxV, pts[j].up, pts[j].down);
    var top = niceMax(maxV);

    ctx.font = '11px -apple-system, BlinkMacSystemFont, "PingFang SC", "Helvetica Neue", Arial, sans-serif';
    ctx.lineWidth = 1;
    var ticks = 4;
    for (var k = 0; k <= ticks; k++) {
      var val = top * k / ticks;
      var y = padT + plotH - (plotH * k / ticks);
      ctx.strokeStyle = grid;
      ctx.beginPath();
      ctx.moveTo(padL, Math.round(y) + 0.5);
      ctx.lineTo(padL + plotW, Math.round(y) + 0.5);
      ctx.stroke();
      ctx.fillStyle = muted;
      ctx.textAlign = 'right';
      ctx.textBaseline = 'middle';
      ctx.fillText(fmtAxis(val), padL - 8, y);
    }

    ctx.fillStyle = muted;
    ctx.textBaseline = 'alphabetic';
    ctx.textAlign = 'left';
    ctx.fillText(t('ago'), padL, h - 6);
    ctx.textAlign = 'right';
    ctx.fillText(t('now'), padL + plotW, h - 6);

    if (!pts.length) {
      ctx.fillStyle = muted;
      ctx.textAlign = 'center';
      ctx.textBaseline = 'middle';
      ctx.fillText(t('waiting'), padL + plotW / 2, padT + plotH / 2);
      return;
    }

    var slots = 60;
    var offset = slots - pts.length;
    function px(idx) { return padL + ((offset + idx) / (slots - 1)) * plotW; }
    function py(v) { return padT + plotH - Math.min(1, v / top) * plotH; }

    function series(key, color, fillTop) {
      if (pts.length > 1) {
        ctx.beginPath();
        ctx.moveTo(px(0), padT + plotH);
        for (var a = 0; a < pts.length; a++) ctx.lineTo(px(a), py(pts[a][key]));
        ctx.lineTo(px(pts.length - 1), padT + plotH);
        ctx.closePath();
        var grad = ctx.createLinearGradient(0, padT, 0, padT + plotH);
        grad.addColorStop(0, fillTop);
        grad.addColorStop(1, 'rgba(0,0,0,0)');
        ctx.fillStyle = grad;
        ctx.fill();
      }
      ctx.beginPath();
      for (var b = 0; b < pts.length; b++) {
        var x = px(b), yy = py(pts[b][key]);
        if (b === 0) ctx.moveTo(x, yy); else ctx.lineTo(x, yy);
      }
      ctx.strokeStyle = color;
      ctx.lineWidth = 2;
      ctx.lineJoin = 'round';
      ctx.lineCap = 'round';
      ctx.stroke();
      // 末端圆点，强调当前值
      var lx = px(pts.length - 1), ly = py(pts[pts.length - 1][key]);
      ctx.beginPath();
      ctx.arc(lx, ly, 3, 0, Math.PI * 2);
      ctx.fillStyle = color;
      ctx.fill();
      ctx.beginPath();
      ctx.arc(lx, ly, 5.5, 0, Math.PI * 2);
      ctx.fillStyle = dark ? 'rgba(255,255,255,0.14)' : 'rgba(79,110,247,0.14)';
      ctx.fill();
    }

    series('up', upColor, 'rgba(54,185,230,0.20)');
    series('down', downColor, 'rgba(79,110,247,0.20)');
  }

  function updateLive() {
    var n = state.nodes;
    if (!n.live) return;
    var label = !state.visible ? t('paused') : (state.hasError ? t('offline') : t('live'));
    n.live.textContent = label;
    var box = n.live.parentNode;
    if (box && box.classList) {
      box.classList.toggle('paused', !state.visible);
      box.classList.toggle('error', state.visible && state.hasError);
    }
  }

  function renderError() {
    var n = state.nodes;
    if (!n.error) return;
    if (!state.hasError) {
      n.error.hidden = true;
      return;
    }
    n.error.hidden = false;
    n.errorText.textContent = t('errorPrefix') + (state.errorMsg ? ' · ' + state.errorMsg : '');
  }

  function render() {
    var n = state.nodes;
    if (!n.up) return;
    var r = state.latest || {};
    var up = rateParts(r.up);
    var down = rateParts(r.down);
    n.up.textContent = up.num;
    n.upUnit.textContent = up.unit;
    n.down.textContent = down.num;
    n.downUnit.textContent = down.unit;

    var totalUp = fmtBytes(r.totalUp);
    var totalDown = fmtBytes(r.totalDown);
    n.totalUp.textContent = totalUp;
    n.totalDown.textContent = totalDown;
    n.totalUp2.textContent = totalUp;
    n.totalDown2.textContent = totalDown;

    var iface = r.interface || '';
    n.iface.textContent = iface || t('noIface');
    n.statIface.textContent = iface || '—';
    n.updated.textContent = r.updatedAt ? formatClock(r.updatedAt) : '—';
    updateLive();
    renderError();
    scheduleDraw();
  }

  function refresh() {
    if (!state.api || state.loading) return;
    state.loading = true;
    var p;
    try {
      p = state.api.call('netspeed.get', {});
    } catch (e) {
      state.loading = false;
      state.hasError = true;
      state.errorMsg = (e && e.message) || '';
      updateLive();
      renderError();
      return;
    }
    Promise.resolve(p).then(function (r) {
      state.loading = false;
      if (r && r.ok !== false) {
        state.latest = r;
        state.hasError = false;
        state.errorMsg = '';
        render();
      } else {
        state.hasError = true;
        state.errorMsg = (r && r.msg) || '';
        updateLive();
        renderError();
      }
    }, function (err) {
      state.loading = false;
      state.hasError = true;
      state.errorMsg = (err && err.msg) || (err && err.message) || '';
      updateLive();
      renderError();
    });
  }

  function startPolling() {
    stopPolling();
    refresh();
    state.timer = window.setInterval(function () {
      if (state.visible) refresh();
    }, 1000);
  }

  function stopPolling() {
    if (state.timer) {
      window.clearInterval(state.timer);
      state.timer = null;
    }
  }

  function applyLang() {
    var root = state.root;
    if (!root) return;
    var els = root.querySelectorAll('[data-i18n]');
    for (var i = 0; i < els.length; i++) {
      var key = els[i].getAttribute('data-i18n');
      els[i].textContent = t(key);
    }
    if (state.nodes.chart) state.nodes.chart.setAttribute('aria-label', t('chartAria'));
    if (state.nodes.retry) state.nodes.retry.textContent = t('retry');
    updateLive();
    renderError();
    if (state.latest) render(); else scheduleDraw();
  }

  function cacheNodes(root) {
    var q = function (sel) { return root.querySelector(sel); };
    state.nodes = {
      up: q('[data-up]'),
      upUnit: q('[data-up-unit]'),
      down: q('[data-down]'),
      downUnit: q('[data-down-unit]'),
      iface: q('[data-iface]'),
      updated: q('[data-updated]'),
      totalUp: q('[data-total-up]'),
      totalDown: q('[data-total-down]'),
      totalUp2: q('[data-total-up2]'),
      totalDown2: q('[data-total-down2]'),
      statIface: q('[data-stat-iface]'),
      live: q('[data-live]'),
      error: q('[data-error]'),
      errorText: q('[data-error-text]'),
      retry: q('[data-retry]'),
      chart: q('[data-chart]'),
      chartWrap: q('[data-chart-wrap]')
    };
  }

  function bindResize() {
    if (state.resizeBound) return;
    state.resizeBound = true;
    var onResize = function () { if (state.visible) scheduleDraw(); };
    if (window.ResizeObserver && state.nodes.chartWrap) {
      try {
        state.ro = new window.ResizeObserver(onResize);
        state.ro.observe(state.nodes.chartWrap);
      } catch (e) { state.ro = null; }
    }
    if (!state.ro) window.addEventListener('resize', onResize);
  }

  window.TBFeatures.register({
    id: 'netspeed',

    async mount(root, api) {
      state.root = root;
      state.api = api;
      state.lang = langOf(api);
      root.innerHTML = TEMPLATE;
      cacheNodes(root);
      if (state.nodes.retry) {
        state.nodes.retry.addEventListener('click', function () { refresh(); });
      }
      bindResize();
      applyLang();
    },

    async onShow() {
      state.visible = true;
      updateLive();
      startPolling();
      if (state.visible) scheduleDraw();
    },

    onHide() {
      state.visible = false;
      stopPolling();
      updateLive();
    },

    onLanguage(lang) {
      state.lang = String(lang || '').toLowerCase().indexOf('en') === 0 ? 'en' : 'zh';
      applyLang();
    }
  });
})();
