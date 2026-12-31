/* 流光拾账 · 日历与节假日（calendar）
 * 前端模块：只通过 window.TBFeatures.register 暴露；所有原生数据走 calendar.* 动作。
 * 日期始终按本机时区；服务端返回的 today / weekday / lunar 为准，不自行换算 UTC。
 */
(function () {
  'use strict';

  var state = {
    api: null,
    root: null,
    wrapper: null,
    lang: 'zh',
    weekStart: 'sunday',
    year: 0,
    month: 0,
    today: '',
    payload: null,
    monthError: null,
    loading: false,
    seq: 0,
    eventsByDate: {},
    monthEventsError: null,
    dayEvents: [],
    dayEventsError: null,
    daySeq: 0,
    selected: null,
    draftText: '',
    draftTime: '',
    saving: false,
    deleting: false,
    yearCache: {},
    yearPending: {},
    yearListOpen: true,
    focusText: false
  };

  // ---------- 文本与工具 ----------

  var MONTHS_ZH = ['1 月', '2 月', '3 月', '4 月', '5 月', '6 月', '7 月', '8 月', '9 月', '10 月', '11 月', '12 月'];
  var MONTHS_EN = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  var MONTHS_EN_FULL = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
  var WD_ZH = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'];
  var WD_EN = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
  var WD_EN_FULL = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];

  var ERRORS = {
    bad_params: ['参数无效', 'Invalid parameters'],
    date_invalid: ['日期格式无效（应为 YYYY-MM-DD）', 'Invalid date (expected YYYY-MM-DD)'],
    text_empty: ['请输入日程内容', 'Please enter the event text'],
    text_too_long: ['日程内容过长（最多 200 字）', 'Event text is too long (max 200 characters)'],
    time_invalid: ['时间格式无效（应为 HH:mm）', 'Invalid time (expected HH:mm)'],
    event_not_found: ['日程不存在或已被删除', 'Event not found or already deleted'],
    events_corrupt: ['日程数据文件 events.json 无法解析；已保留原文件，请检查或备份后修复', 'The events data file could not be parsed; the original file was kept for recovery'],
    events_io: ['日程数据读写失败', 'Failed to read or write event data'],
    settings_invalid: ['周起始日设置无效', 'Invalid week start setting'],
    settings_io: ['设置保存失败', 'Failed to save the setting']
  };

  function langNow() {
    var l = state.lang || (state.api && state.api.lang) || 'zh';
    return l === 'en' ? 'en' : 'zh';
  }
  function L(zh, en) { return langNow() === 'en' ? en : zh; }
  function pad2(n) { return (n < 10 ? '0' : '') + n; }
  function ymd(y, m, d) { return y + '-' + pad2(m) + '-' + pad2(d); }
  function localToday() {
    var d = new Date();
    return ymd(d.getFullYear(), d.getMonth() + 1, d.getDate());
  }
  function daysInMonth(y, m) { return new Date(y, m, 0).getDate(); }
  function monthTitle(y, m) {
    return langNow() === 'en' ? MONTHS_EN_FULL[m - 1] + ' ' + y : y + ' 年 ' + m + ' 月';
  }
  function errText(r) {
    if (!r) return L('未知错误', 'Unknown error');
    var base = null;
    if (r.code && ERRORS[r.code]) base = ERRORS[r.code];
    if (base) {
      if (r.code === 'events_corrupt') return L(base[0], base[1]);
      if (r.msg) return L(base[0], base[1]) + L('：', ': ') + r.msg;
      return L(base[0], base[1]);
    }
    return r.msg || r.code || L('未知错误', 'Unknown error');
  }
  function toast(msg, isErr) {
    try {
      if (state.api && typeof state.api.toast === 'function') state.api.toast(msg, !!isErr);
    } catch (e) { /* 宿主 toast 异常不影响主流程 */ }
  }
  // 危险确认（P0-5）：自绘弹窗（工具页与快捷面板共用同一套 DOM/CSS，观感与焦点一致）。
  // 默认焦点在「取消」；Enter 只触发聚焦按钮；Esc 取消；Tab 只在「取消/删除」间循环；
  // 关闭后焦点回到触发处。标题+正文含对象（日程文本/日期/时间）。
  function confirmDialog(msg, okText, cancelText, opts) {
    opts = opts || {};
    return new Promise(function (resolve) {
      var title = opts.title || L('请确认', 'Please confirm');
      var danger = !!opts.danger;
      var okT = okText || L('确定', 'OK');
      var cancelT = cancelText || L('取消', 'Cancel');
      var prevFocus = document.activeElement;
      var mask = document.createElement('div');
      mask.className = 'cal-confirm-mask';
      var card = document.createElement('div');
      card.className = 'cal-confirm-card';
      card.setAttribute('role', 'dialog');
      card.setAttribute('aria-modal', 'true');
      card.setAttribute('aria-labelledby', 'calConfirmTitle');
      card.setAttribute('aria-describedby', 'calConfirmMsg');
      var ttl = document.createElement('div');
      ttl.className = 'cal-confirm-title';
      ttl.id = 'calConfirmTitle';
      ttl.textContent = title;
      var body = document.createElement('div');
      body.className = 'cal-confirm-msg';
      body.id = 'calConfirmMsg';
      body.textContent = String(msg == null ? '' : msg);
      var actions = document.createElement('div');
      actions.className = 'cal-confirm-actions';
      var no = document.createElement('button');
      no.type = 'button';
      no.className = 'cal-btn cal-btn-ghost';
      no.setAttribute('data-cf', 'cancel');
      no.textContent = cancelT;
      var yes = document.createElement('button');
      yes.type = 'button';
      yes.className = 'cal-btn ' + (danger ? 'cal-btn-danger' : 'cal-btn-primary');
      yes.setAttribute('data-cf', 'ok');
      yes.textContent = okT;
      actions.appendChild(no);
      actions.appendChild(yes);
      card.appendChild(ttl);
      card.appendChild(body);
      card.appendChild(actions);
      mask.appendChild(card);
      document.body.appendChild(mask);
      var done = false;
      function finish(v) {
        if (done) return;
        done = true;
        document.removeEventListener('keydown', onKey, true);
        if (mask.parentNode) mask.parentNode.removeChild(mask);
        try { if (prevFocus && document.contains(prevFocus) && prevFocus.focus) prevFocus.focus({ preventScroll: true }); } catch (e) { try { prevFocus.focus(); } catch (e2) {} }
        resolve(!!v);
      }
      function onKey(e) {
        if (e.key === 'Escape' || e.key === 'Esc') {
          e.preventDefault(); e.stopPropagation(); finish(false); return;
        }
        if (e.key === 'Tab') {
          e.preventDefault(); e.stopPropagation();
          var order = [no, yes];
          var i = order.indexOf(document.activeElement);
          var n = i < 0 ? 0 : (i + (e.shiftKey ? -1 : 1) + order.length) % order.length;
          try { order[n].focus(); } catch (err) {}
          return;
        }
        if (e.key === 'Enter' || e.key === ' ') {
          // 只触发当前聚焦按钮；默认焦点是「取消」，直接回车不会删除。
          if (document.activeElement === no) { e.preventDefault(); e.stopPropagation(); finish(false); return; }
          if (document.activeElement === yes) { e.preventDefault(); e.stopPropagation(); finish(true); return; }
        }
      }
      no.addEventListener('click', function () { finish(false); });
      yes.addEventListener('click', function () { finish(true); });
      mask.addEventListener('mousedown', function (e) { if (e.target === mask) finish(false); });
      document.addEventListener('keydown', onKey, true);
      setTimeout(function () { try { no.focus(); } catch (e) {} }, 0);
    });
  }
  function call(action, params) {
    return Promise.resolve().then(function () {
      return state.api.call(action, params || {});
    });
  }

  // ---------- DOM 构造（全部转义，不用 innerHTML 拼接数据） ----------

  function h(tag, attrs, kids) {
    var node = document.createElement(tag);
    var deferredValue;
    var hasValue = false;
    if (attrs) {
      Object.keys(attrs).forEach(function (k) {
        var v = attrs[k];
        if (v == null || v === false) return;
        if (k === 'text') { node.textContent = String(v); return; }
        if (k === 'class') { node.className = v; return; }
        if (k === 'value') { deferredValue = v; hasValue = true; return; }
        if (k === 'disabled') { node.disabled = !!v; if (v) node.setAttribute('disabled', ''); return; }
        if (k === 'checked' || k === 'selected') { node[k] = !!v; return; }
        if (k.slice(0, 2) === 'on' && typeof v === 'function') { node.addEventListener(k.slice(2), v); return; }
        node.setAttribute(k, v === true ? '' : String(v));
      });
    }
    if (hasValue) { try { node.value = deferredValue; } catch (e) {} }
    appendKids(node, kids);
    return node;
  }
  function appendKids(node, kids) {
    if (kids == null) return;
    if (!Array.isArray(kids)) kids = [kids];
    kids.forEach(function (k) {
      if (k == null || k === false) return;
      if (Array.isArray(k)) { appendKids(node, k); return; }
      node.appendChild(typeof k === 'object' && k.nodeType ? k : document.createTextNode(String(k)));
    });
  }

  function detectDark() {
    try {
      var b = document.body, hd = document.documentElement;
      if (!b || !hd) return false;
      if (b.classList.contains('dark') || b.classList.contains('dark-mode') || hd.classList.contains('dark')) return true;
      if (b.getAttribute('data-theme') === 'dark' || hd.getAttribute('data-theme') === 'dark') return true;
      if (b.classList.contains('light') || hd.classList.contains('light')) return false;
      if (b.getAttribute('data-theme') === 'light' || hd.getAttribute('data-theme') === 'light') return false;
      var bg = '';
      try { bg = getComputedStyle(b).backgroundColor || ''; } catch (e) {}
      if (!bg || bg === 'transparent' || bg === 'rgba(0, 0, 0, 0)') {
        try { bg = getComputedStyle(hd).backgroundColor || ''; } catch (e) {}
      }
      var m = bg.match(/rgba?\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)(?:\s*,\s*([\d.]+))?\s*\)/);
      if (m && (m[4] === undefined || parseFloat(m[4]) > 0.1)) {
        var lum = 0.299 * Number(m[1]) + 0.587 * Number(m[2]) + 0.114 * Number(m[3]);
        return lum < 100;
      }
    } catch (e) {}
    return false;
  }

  // ---------- 数据加载 ----------

  function loadSettings() {
    return call('calendar.settings.get', {}).then(function (r) {
      if (r && r.ok && r.settings && r.settings.weekStart === 'monday') state.weekStart = 'monday';
    }, function () { /* 默认周日起始 */ });
  }

  function loadYear(y) {
    var cached = state.yearCache[y];
    if (cached && !cached.error && cached.data) return Promise.resolve(cached);
    if (state.yearPending[y]) return state.yearPending[y];
    var p = call('calendar.yearHolidays', {year: y}).then(function (r) {
      var entry;
      if (r && r.ok === true) entry = { data: r, error: null };
      else entry = { data: null, error: errText(r) };
      state.yearCache[y] = entry;
      state.yearPending[y] = null;
      return entry;
    }, function (e) {
      var entry = { data: null, error: (e && e.message) || L('节假日数据加载失败', 'Failed to load holiday data') };
      state.yearCache[y] = entry;
      state.yearPending[y] = null;
      return entry;
    });
    state.yearPending[y] = p;
    return p;
  }

  function applyEvents(events) {
    var map = {};
    (events || []).forEach(function (ev) {
      if (!ev || !ev.date) return;
      (map[ev.date] = map[ev.date] || []).push(ev);
    });
    state.eventsByDate = map;
    state.monthEventsError = null;
    state.dayEventsError = null;
    if (state.selected) state.dayEvents = map[state.selected] || [];
  }

  function loadDayEvents(date) {
    var seq = ++state.daySeq;
    return call('calendar.events.get', {date: date}).then(function (r) {
      if (seq !== state.daySeq || state.selected !== date) return;
      if (r && r.ok === true && Array.isArray(r.events)) {
        state.dayEvents = r.events;
        state.dayEventsError = null;
      } else {
        state.dayEvents = [];
        state.dayEventsError = errText(r);
      }
      render();
    }, function (e) {
      if (seq !== state.daySeq || state.selected !== date) return;
      state.dayEvents = [];
      state.dayEventsError = (e && e.message) || L('日程加载失败', 'Failed to load events');
      render();
    });
  }

  function loadMonth(y, m) {
    state.year = y;
    state.month = m;
    var seq = ++state.seq;
    state.daySeq = ++state.daySeq; // 作废进行中的当日日程请求
    state.loading = true;
    state.monthError = null;
    state.payload = null;
    state.eventsByDate = {};
    state.monthEventsError = null;
    state.dayEvents = [];
    state.dayEventsError = null;
    render();

    var last = daysInMonth(y, m);
    var pMonth = call('calendar.month', {year: y, month: m}).then(function (r) { return { r: r }; }, function (e) { return { err: e }; });
    var pEvents = call('calendar.events.get', {from: ymd(y, m, 1), to: ymd(y, m, last)}).then(function (r) { return { r: r }; }, function (e) { return { err: e }; });
    var pYear = loadYear(y);

    return Promise.all([pMonth, pEvents, pYear]).then(function (res) {
      if (seq !== state.seq) return;
      var mr = res[0].r;
      if (mr && mr.ok === true && Array.isArray(mr.days)) {
        state.payload = mr;
        if (mr.today) state.today = mr.today;
        state.monthError = null;
      } else {
        state.monthError = mr ? errText(mr) : ((res[0].err && res[0].err.message) || L('原生接口未返回有效数据', 'The native API returned no valid data'));
      }

      var er = res[1].r;
      if (er && er.ok === true && Array.isArray(er.events)) {
        applyEvents(er.events);
      } else {
        var emsg = er ? errText(er) : ((res[1].err && res[1].err.message) || L('日程加载失败', 'Failed to load events'));
        state.monthEventsError = emsg;
        state.dayEvents = [];
        state.dayEventsError = emsg;
      }

      var prefix = y + '-' + pad2(m) + '-';
      if (state.selected && state.selected.indexOf(prefix) !== 0) state.selected = null;
      if (!state.selected && state.payload && state.payload.today && state.payload.today.indexOf(prefix) === 0) {
        state.selected = state.payload.today;
      }
      if (state.selected && !state.monthEventsError) state.dayEvents = state.eventsByDate[state.selected] || [];
      state.loading = false;
      render();

      if (state.selected && state.monthEventsError) loadDayEvents(state.selected);
    });
  }

  // ---------- 交互 ----------

  function goTo(y, m) {
    if (!(y >= 1900 && y <= 2100) || !(m >= 1 && m <= 12)) return;
    state.selected = null;
    state.draftText = '';
    state.draftTime = '';
    loadMonth(y, m);
  }
  function stepMonth(delta) {
    if (!state.year || state.loading) return;
    var m = state.month + delta, y = state.year;
    while (m < 1) { m += 12; y -= 1; }
    while (m > 12) { m -= 12; y += 1; }
    if (y < 1900 || y > 2100) return;
    goTo(y, m);
  }
  function gotoToday() {
    var t = localToday().split('-');
    goTo(Number(t[0]), Number(t[1]));
  }
  function retryMonth() {
    state.yearCache = {};
    state.yearPending = {};
    if (state.year) loadMonth(state.year, state.month);
  }
  function retryYear() {
    var y = state.year;
    delete state.yearCache[y];
    state.yearPending[y] = null;
    render();
    loadYear(y).then(function () { render(); });
  }
  function setSelected(date) {
    if (state.selected === date) return;
    state.selected = date;
    state.draftText = '';
    state.draftTime = '';
    if (!state.monthEventsError) {
      state.dayEvents = state.eventsByDate[date] || [];
      state.dayEventsError = null;
      render();
    } else {
      state.dayEvents = [];
      state.dayEventsError = null;
      render();
      loadDayEvents(date);
    }
  }
  function focusTextInput() {
    try {
      var inp = state.wrapper && state.wrapper.querySelector('.cal-input-text');
      if (inp) inp.focus();
    } catch (e) {}
  }

  // CAL-03：表单内联错误（aria-invalid + 说明）+ 保留 toast；修正后清除
  function setFormError(msg) {
    try {
      var err = state.wrapper && state.wrapper.querySelector('.cal-form-err');
      var inp = state.wrapper && state.wrapper.querySelector('.cal-input-text');
      if (err) { err.textContent = msg || ''; err.hidden = !msg; }
      if (inp) {
        if (msg) { inp.setAttribute('aria-invalid', 'true'); inp.setAttribute('aria-describedby', 'calFormErr'); }
        else { inp.removeAttribute('aria-invalid'); inp.removeAttribute('aria-describedby'); }
      }
    } catch (e) {}
  }

  function addEvent() {
    if (state.saving || !state.selected) return;
    var text = String(state.draftText || '').trim();
    if (!text) { setFormError(L('请输入日程内容', 'Please enter the event text')); toast(L('请输入日程内容', 'Please enter the event text'), true); focusTextInput(); return; }
    if (text.length > 200) { setFormError(L('日程内容过长（最多 200 字）', 'Event text is too long (max 200 characters)')); toast(L('日程内容过长（最多 200 字）', 'Event text is too long (max 200 characters)'), true); return; }
    setFormError('');
    state.saving = true;
    render();
    call('calendar.events.save', { date: state.selected, time: state.draftTime || '', text: text }).then(function (r) {
      state.saving = false;
      if (r && r.ok === true) {
        applyEvents(r.events);
        if (r.event && state.selected) state.dayEvents = (r.events || []).filter(function (e) { return e.date === state.selected; });
        state.draftText = '';
        state.draftTime = '';
        state.focusText = true;
        setFormError('');
        toast(L('已添加日程', 'Event added'), false);
      } else {
        toast(errText(r), true);
      }
      render();
    }, function (e) {
      state.saving = false;
      toast(L('添加失败', 'Failed to add') + L('：', ': ') + ((e && e.message) || ''), true);
      render();
    });
  }

  function removeEvent(ev) {
    if (!ev || state.deleting) return;
    var when = String(ev.date || '');
    when += ev.time ? (' ' + ev.time) : L(' 全天', ' All day');
    var body = L('将删除以下日程：', 'Delete this event?') + '\n' + String(ev.text || '') + '\n' + when;
    confirmDialog(body, L('删除', 'Delete'), L('取消', 'Cancel'),
      { title: L('删除日程', 'Delete event'), danger: true, focusCancel: true }).then(function (yes) {
      if (!yes) return;
      state.deleting = true;
      call('calendar.events.delete', { id: ev.id }).then(function (r) {
        state.deleting = false;
        if (r && r.ok === true) {
          applyEvents(r.events);
          toast(L('已删除日程', 'Event deleted'), false);
        } else {
          toast(errText(r), true);
        }
        render();
      }, function (e) {
        state.deleting = false;
        toast(L('删除失败', 'Failed to delete') + L('：', ': ') + ((e && e.message) || ''), true);
        render();
      });
    });
  }

  // ---------- 渲染 ----------

  function render() {
    var root = state.wrapper;
    if (!root) return;
    var prevMin = root.style.minHeight;
    try { if (root.offsetHeight > 0) root.style.minHeight = root.offsetHeight + 'px'; } catch (e) {}
    root.className = 'cal-root' + (detectDark() ? ' cal-dark' : '');
    while (root.firstChild) root.removeChild(root.firstChild);

    if (!state.year) {
      root.appendChild(h('div', { class: 'cal-loading' }, L('正在加载日历…', 'Loading calendar...')));
      root.style.minHeight = prevMin;
      return;
    }

    root.appendChild(buildHeader());
    var alerts = buildAlerts();
    if (alerts) root.appendChild(alerts);

    if (state.monthError) {
      root.appendChild(buildFatalError(state.monthError));
    } else if (state.loading && !state.payload) {
      root.appendChild(h('div', { class: 'cal-card cal-loading' }, [
        h('div', { class: 'cal-spin', 'aria-hidden': 'true' }),
        h('div', { text: L('正在加载日历数据…', 'Loading calendar data...') })
      ]));
    } else if (state.payload) {
      root.appendChild(buildStats());
      root.appendChild(h('div', { class: 'cal-main' }, [buildGridCard(), buildSide()]));
    }

    root.style.minHeight = prevMin;
    if (state.focusText) {
      state.focusText = false;
      focusTextInput();
    }
  }

  function buildHeader() {
    var y = state.year;
    var m = state.month;
    var yearSel = h('select', { class: 'cal-select', 'aria-label': L('选择年份', 'Select year'), onchange: function (e) { goTo(Number(e.target.value), state.month); } }, []);
    for (var yy = 1950; yy <= 2100; yy++) {
      yearSel.appendChild(h('option', { value: String(yy), text: String(yy) }));
    }
    yearSel.value = String(y);

    var monthSel = h('select', { class: 'cal-select', 'aria-label': L('选择月份', 'Select month'), onchange: function (e) { goTo(state.year, Number(e.target.value)); } }, []);
    for (var mm = 1; mm <= 12; mm++) {
      monthSel.appendChild(h('option', { value: String(mm), text: langNow() === 'en' ? MONTHS_EN[mm - 1] : MONTHS_ZH[mm - 1] }));
    }
    monthSel.value = String(m);

    return h('header', { class: 'cal-head' }, [
      h('div', { class: 'cal-head-main' }, [
        h('h2', { class: 'cal-title' }, L('日历与节假日', 'Calendar & Holidays')),
        h('div', { class: 'cal-sub' }, L('公历 · 农历 · 二十四节气 · 法定节假日与调休', 'Gregorian · Lunar · Solar terms · Public holidays & make-up workdays'))
      ]),
      h('div', { class: 'cal-nav' }, [
        h('button', { class: 'cal-btn cal-btn-ghost', type: 'button', title: L('上一月', 'Previous month'), 'aria-label': L('上一月', 'Previous month'), onclick: function () { stepMonth(-1); } }, ['‹ ', L('上一月', 'Prev')]),
        h('div', { class: 'cal-pickers' }, [yearSel, h('span', { class: 'cal-picker-sep', 'aria-hidden': 'true' }, L('年', '')), monthSel]),
        h('button', { class: 'cal-btn cal-btn-ghost', type: 'button', title: L('下一月', 'Next month'), 'aria-label': L('下一月', 'Next month'), onclick: function () { stepMonth(1); } }, [L('下一月', 'Next'), ' ›']),
        h('button', { class: 'cal-btn cal-btn-ghost', type: 'button', title: L('回到今天', 'Go to today'), onclick: gotoToday }, L('今天', 'Today'))
      ])
    ]);
  }

  function buildAlerts() {
    if (!state.payload) return null;
    var data = state.payload.data || {};
    if (!data.available) {
      return h('div', { class: 'cal-banner cal-banner-warn', role: 'status' }, [
        h('span', { class: 'cal-banner-text' }, L('节假日数据不可用：当前仅显示公历、农历与节气，休/班标记暂缺。', 'Holiday data is unavailable: showing Gregorian, lunar and solar-term info only; day-off / make-up badges are missing.')),
        data.error ? h('span', { class: 'cal-banner-detail', text: data.error }) : null,
        h('button', { class: 'cal-linkbtn', type: 'button', onclick: retryMonth }, L('重试', 'Retry'))
      ]);
    }
    if (!data.covered) {
      var range = dataRange(data);
      return h('div', { class: 'cal-banner cal-banner-info', role: 'status' }, [
        h('span', { class: 'cal-banner-text' }, L(
          state.year + ' 年不在节假日数据覆盖范围（' + range + '）内：本页仅显示公历、农历与节气，不含休/班标记。',
          state.year + ' is outside the holiday data coverage (' + range + '): only Gregorian, lunar and solar-term info is shown, without day-off / make-up badges.'
        ))
      ]);
    }
    return null;
  }

  function dataRange(data) {
    var ys = (data && data.years) || [];
    if (ys.length) return ys[0] + '–' + ys[ys.length - 1];
    var mn = (data && data.minDate) || '';
    var mx = (data && data.maxDate) || '';
    return (mn.slice(0, 4) || '?') + '–' + (mx.slice(0, 4) || '?');
  }

  function buildFatalError(msg) {
    return h('div', { class: 'cal-card cal-error-card', role: 'alert' }, [
      h('div', { class: 'cal-error-title' }, L('日历加载失败', 'Failed to load calendar')),
      h('div', { class: 'cal-error-msg', text: msg }),
      h('div', { class: 'cal-error-hint', text: L('请确认原生接口 calendar.month 已接入并可用，然后重试。', 'Make sure the native action calendar.month is wired up, then retry.') }),
      h('button', { class: 'cal-btn cal-btn-primary', type: 'button', onclick: retryMonth }, L('重新加载', 'Reload'))
    ]);
  }

  function statChip(label, value, unit, title, extraClass) {
    return h('div', { class: 'cal-stat' + (extraClass ? ' ' + extraClass : ''), title: title || null }, [
      h('div', { class: 'cal-stat-label', text: label }),
      h('div', { class: 'cal-stat-value' }, [String(value), h('span', { class: 'cal-stat-unit', text: unit })])
    ]);
  }

  function buildStats() {
    var s = state.payload.stats || {};
    var data = state.payload.data || {};
    var covered = !!data.covered;
    var unit = L(' 天', ' d');
    var hintUncovered = L('按周末推算，未含法定节假日调整', 'Weekend-only estimate, holiday adjustments not included');
    var hintNone = L('该年份/该月无节假日数据', 'No holiday data for this year/month');
    return h('div', { class: 'cal-stats' }, [
      statChip(L('本月上班', 'Workdays'), s.workdays == null ? '—' : s.workdays, s.workdays == null ? '' : unit, covered ? null : hintUncovered, covered ? '' : 'is-dim'),
      statChip(L('本月休息', 'Rest days'), s.restDays == null ? '—' : s.restDays, s.restDays == null ? '' : unit, covered ? null : hintUncovered, covered ? '' : 'is-dim'),
      statChip(L('法定休假', 'Statutory days off'), covered ? s.holidayOffDays : '—', covered ? unit : '', covered ? null : (data.available ? hintNone : hintUncovered), covered ? '' : 'is-dim'),
      statChip(L('调休上班', 'Make-up workdays'), covered ? s.makeupDays : '—', covered ? unit : '', covered ? null : (data.available ? hintNone : hintUncovered), covered ? '' : 'is-dim'),
      buildNextCard(covered)
    ]);
  }

  function buildNextCard(covered) {
    var card = h('div', { class: 'cal-next' }, []);
    var entry = state.yearCache[state.year];
    var data = state.payload.data || {};
    if (!entry) {
      card.appendChild(h('div', { class: 'cal-next-label' }, L('下一个节假日', 'Next public holiday')));
      card.appendChild(h('div', { class: 'cal-next-empty', text: L('加载中…', 'Loading...') }));
      return card;
    }
    if (entry.error) {
      card.appendChild(h('div', { class: 'cal-next-label' }, L('下一个节假日', 'Next public holiday')));
      card.appendChild(h('div', { class: 'cal-next-empty' }, [
        h('span', { text: L('全年节假日数据加载失败 ', 'Failed to load yearly holiday data ') }),
        h('button', { class: 'cal-linkbtn', type: 'button', onclick: retryYear }, L('重试', 'Retry'))
      ]));
      return card;
    }
    var yd = entry.data || {};
    var next = yd.upcoming && yd.upcoming[0];
    card.appendChild(h('div', { class: 'cal-next-label' }, L('下一个节假日', 'Next public holiday')));
    if (yd.data && yd.data.available === false) {
      card.appendChild(h('div', { class: 'cal-next-empty', text: L('节假日数据不可用，无法计算倒计时', 'Holiday data unavailable; countdown not available') }));
      return card;
    }
    if (!next) {
      var emptyText;
      if (yd.beyondData) emptyText = L('节假日数据已过期（数据截至 ' + ((yd.data && yd.data.maxDate) || '') + '）', 'Holiday data is stale (last covered day: ' + ((yd.data && yd.data.maxDate) || '') + ')');
      else emptyText = L('暂无即将到来的节假日', 'No upcoming public holidays');
      card.appendChild(h('div', { class: 'cal-next-empty', text: emptyText }));
      return card;
    }
    var name = langNow() === 'en' ? (next.nameEn || next.name) : next.name;
    var daysText = next.isToday ? L('就是今天', 'Today') : L('还有 ', 'in ') + next.daysUntil + L(' 天', ' days');
    card.appendChild(h('div', { class: 'cal-next-main' }, [
      h('span', { class: 'cal-next-name', text: name }),
      h('span', { class: 'cal-next-days' + (next.isToday ? ' is-today' : ''), text: daysText })
    ]));
    var span = next.startDate === next.endDate ? next.startDate : next.startDate + L(' 至 ', ' – ') + next.endDate;
    card.appendChild(h('div', { class: 'cal-next-sub', text: span + ' · ' + L('休 ', 'off ') + next.remainingOffDays + L(' 天', ' d') }));
    if (next.makeupDays && next.makeupDays.length) {
      card.appendChild(h('div', { class: 'cal-next-sub', text: L('调休上班：', 'Make-up workdays: ') + next.makeupDays.join(L('、', ', ')) }));
    }
    return card;
  }

  function cellLabel(d) {
    var lunar = d.lunar || {};
    var lunarLabel;
    if (langNow() === 'en') {
      lunarLabel = (lunar.isLeap ? 'Leap ' : '') + 'Lunar ' + (lunar.month || '') + '/' + (lunar.day || '');
    } else {
      lunarLabel = lunar.day === 1 ? (lunar.monthName || '') : (lunar.dayName || '');
    }
    var kind = '';
    var festZh = '';
    var festEn = '';
    if (d.lunarFestival) { kind = 'festival'; festZh = d.lunarFestival; festEn = d.lunarFestivalEn || d.lunarFestival; }
    else if (d.festival) { kind = 'festival'; festZh = d.festival; festEn = d.festivalEn || d.festival; }
    else if (d.holiday && d.holiday.isOffDay) { kind = 'holiday'; festZh = d.holiday.name; festEn = d.holiday.nameEn || d.holiday.name; }
    else if (d.solarTerm) { kind = 'term'; festZh = d.solarTerm; festEn = d.solarTermEn || d.solarTerm; }
    var fest = langNow() === 'en' ? festEn : festZh;
    return { text: fest || lunarLabel, kind: kind };
  }

  function buildGridCard() {
    var p = state.payload;
    var first = p.days[0];
    var y = p.year, m = p.month;
    var weekOrder = state.weekStart === 'monday' ? [1, 2, 3, 4, 5, 6, 0] : [0, 1, 2, 3, 4, 5, 6];
    var startIdx = state.weekStart === 'monday' ? 1 : 0;
    var leading = ((first ? first.weekday : 0) - startIdx + 7) % 7;
    var total = leading + p.days.length;
    var trailing = (7 - (total % 7)) % 7;

    var weekRow = h('div', { class: 'cal-weekdays', role: 'row' }, weekOrder.map(function (wd) {
      return h('div', { class: 'cal-weekday' + (wd === 0 || wd === 6 ? ' is-weekend' : ''), role: 'columnheader', text: langNow() === 'en' ? WD_EN[wd] : WD_ZH[wd] });
    }));

    var grid = h('div', { class: 'cal-grid', role: 'grid', 'aria-label': monthTitle(y, m) }, []);
    for (var i = 0; i < leading; i++) grid.appendChild(h('div', { class: 'cal-cell cal-blank', 'aria-hidden': 'true' }));
    p.days.forEach(function (d) {
      var isToday = d.date === p.today;
      var isSel = d.date === state.selected;
      var isOff = !!(d.holiday && d.holiday.isOffDay);
      var isMakeup = !!(d.holiday && !d.holiday.isOffDay);
      var evs = state.eventsByDate[d.date] || [];
      var label = cellLabel(d);
      var badge = null;
      if (d.holiday) {
        badge = h('span', {
          class: 'cal-badge ' + (isOff ? 'cal-badge-off' : 'cal-badge-work'),
          title: isOff ? L('法定放假（休）', 'Day off') : L('调休上班（班）', 'Make-up workday')
        }, isOff ? L('休', 'Off') : L('班', 'Work'));
      }
      var classes = ['cal-cell', 'cal-day'];
      if (d.weekday === 0 || d.weekday === 6) classes.push('is-weekend');
      if (isToday) classes.push('is-today');
      if (isSel) classes.push('is-selected');
      if (isOff) classes.push('is-off');
      if (isMakeup) classes.push('is-makeup');
      if (evs.length) classes.push('has-events');
      // 英文界面下 aria-label / title 也必须全英文：周几、农历、节日、休/班都不能残留中文。
      var enNow = langNow() === 'en';
      var wdAria = enNow ? WD_EN[d.weekday] : WD_ZH[d.weekday];
      var lunarAria = '';
      if (d.lunar) {
        lunarAria = enNow
          ? ((d.lunar.isLeap ? 'Leap ' : '') + 'Lunar ' + (d.lunar.month || '') + '/' + (d.lunar.day || '') + ' ')
          : (d.lunar.monthName + d.lunar.dayName);
      }
      var holAria = '';
      if (d.holiday) {
        holAria = enNow
          ? ' ' + (d.holiday.nameEn || d.holiday.name) + (isOff ? ' (Day off)' : ' (Make-up workday)')
          : ' ' + d.holiday.name + (isOff ? ' 休' : ' 班');
      }
      var aria = d.date + ' ' + wdAria + ' ' + lunarAria + holAria + (evs.length ? ' ' + L(evs.length + ' 条日程', evs.length + ' events') : '');
      grid.appendChild(h('button', {
        class: classes.join(' '),
        type: 'button',
        role: 'gridcell',
        'aria-label': aria,
        'aria-pressed': isSel ? 'true' : 'false',
        'aria-current': isToday ? 'date' : null,
        title: aria,
        onclick: (function (date) { return function () { setSelected(date); }; })(d.date)
      }, [
        h('span', { class: 'cal-cell-top' }, [
          h('span', { class: 'cal-solar', text: String(d.day) }),
          h('span', { class: 'cal-marks' }, [
            evs.length ? h('span', { class: 'cal-dot', title: L(evs.length + ' 条日程', evs.length + ' events') }) : null,
            badge
          ])
        ]),
        h('span', { class: 'cal-lunar' + (label.kind ? ' is-' + label.kind : ''), text: label.text })
      ]));
    });
    for (var j = 0; j < trailing; j++) grid.appendChild(h('div', { class: 'cal-cell cal-blank', 'aria-hidden': 'true' }));

    var legend = h('div', { class: 'cal-legend' }, [
      h('span', { class: 'cal-legend-item' }, [h('span', { class: 'cal-badge cal-badge-off' }, L('休', 'Off')), L(' 法定放假', ' Day off')]),
      h('span', { class: 'cal-legend-item' }, [h('span', { class: 'cal-badge cal-badge-work' }, L('班', 'Work')), L(' 调休上班', ' Make-up workday')]),
      h('span', { class: 'cal-legend-item' }, [h('span', { class: 'cal-dot cal-dot-static' }), L(' 有日程', ' Has events')]),
      h('span', { class: 'cal-legend-item' }, [h('span', { class: 'cal-legend-today' }), L(' 今天', ' Today')])
    ]);

    return h('section', { class: 'cal-card cal-grid-card' }, [
      h('div', { class: 'cal-grid-head' }, [
        h('div', { class: 'cal-grid-title', text: monthTitle(y, m) }),
        state.monthEventsError ? h('div', { class: 'cal-grid-warn', text: L('日程标记加载失败，日期与节假日信息不受影响', 'Event markers failed to load; calendar and holiday info are unaffected') }) : null
      ]),
      weekRow,
      grid,
      legend
    ]);
  }

  function buildSide() {
    return h('aside', { class: 'cal-side' }, [buildDetailCard(), buildYearCard()]);
  }

  function statusInfo(d) {
    var lunar = d.lunar || {};
    if (d.holiday) {
      if (d.holiday.isOffDay) return { key: 'off', zh: '法定放假（休）', en: 'Public holiday (day off)' };
      return { key: 'makeup', zh: '调休上班（班）', en: 'Make-up workday' };
    }
    if (d.weekday === 0 || d.weekday === 6) return { key: 'weekend', zh: '周末休息', en: 'Weekend' };
    return { key: 'work', zh: '工作日', en: 'Workday' };
  }

  function buildDetailCard() {
    var p = state.payload;
    var card = h('section', { class: 'cal-card cal-detail' }, []);
    var day = null;
    if (p && state.selected) {
      for (var i = 0; i < p.days.length; i++) {
        if (p.days[i].date === state.selected) { day = p.days[i]; break; }
      }
    }
    if (!day) {
      card.appendChild(h('div', { class: 'cal-detail-empty' }, [
        h('div', { class: 'cal-detail-empty-title', text: L('点击日期查看详情', 'Click a date to see details') }),
        h('div', { class: 'cal-detail-empty-sub', text: L('可查看农历、节日、节气、休假与调休，并添加当天备注或日程。', 'See the lunar date, festivals, solar terms, day-off status, and add notes or events for the day.') })
      ]));
      return card;
    }

    var lunar = day.lunar || {};
    var en = langNow() === 'en';
    var dObj = new Date(p.year, p.month - 1, day.day);
    var wd = dObj.getDay();
    var st = statusInfo(day);
    var dateTitle = en ? MONTHS_EN[p.month - 1] + ' ' + day.day : p.month + ' 月 ' + day.day + ' 日';

    card.appendChild(h('div', { class: 'cal-detail-head' }, [
      h('div', { class: 'cal-detail-date' }, [
        h('span', { class: 'cal-detail-solar', text: dateTitle }),
        h('span', { class: 'cal-detail-wd', text: en ? WD_EN_FULL[wd] : WD_ZH[wd] }),
        h('span', { class: 'cal-pill is-' + st.key, text: en ? st.en : st.zh })
      ]),
      h('div', { class: 'cal-detail-full', text: day.date + ' · ' + (en ? WD_EN[wd] : WD_ZH[wd]) + (day.date === p.today ? (en ? ' · Today' : ' · 今天') : '') })
    ]));

    // 农历
    var lunarPrimary = en
      ? 'Lunar ' + (lunar.isLeap ? 'leap ' : '') + 'month ' + lunar.month + ', day ' + lunar.day
      : (lunar.monthName || '') + (lunar.dayName || '');
    var lunarSecondary = en
      ? 'Lunar year ' + lunar.year + ' · ' + (lunar.ganZhiPinyin || '') + ' · Year of the ' + (lunar.zodiacEn || '')
      : '农历 ' + lunar.year + ' 年 · ' + (lunar.ganZhi || '') + '年 · 生肖' + (lunar.zodiac || '');
    card.appendChild(h('div', { class: 'cal-lunar-box' }, [
      h('div', { class: 'cal-lunar-main' }, [
        h('span', { class: 'cal-lunar-k', text: L('农历', 'Lunar') }),
        h('span', { class: 'cal-lunar-v', text: lunarPrimary })
      ]),
      h('div', { class: 'cal-lunar-sub', text: lunarSecondary })
    ]));

    // 节日 / 节气 / 假期信息
    var rows = h('div', { class: 'cal-rows' }, []);
    if (day.lunarFestival) {
      rows.appendChild(infoRow(L('农历节日', 'Lunar festival'), en ? (day.lunarFestivalEn || day.lunarFestival) : day.lunarFestival, 'fest'));
    }
    if (day.festival) {
      rows.appendChild(infoRow(L('节日', 'Festival'), en ? (day.festivalEn || day.festival) : day.festival, 'fest'));
    }
    if (day.solarTerm) {
      rows.appendChild(infoRow(L('节气', 'Solar term'), en ? (day.solarTermEn || day.solarTerm) : day.solarTerm, 'term'));
    }
    if (day.holiday) {
      var hname = en ? (day.holiday.nameEn || day.holiday.name) : day.holiday.name;
      if (day.holiday.isOffDay) {
        rows.appendChild(infoRow(L('法定节假日', 'Public holiday'), hname + L('（休）', ' (day off)'), 'off'));
      } else {
        rows.appendChild(infoRow(L('调休上班', 'Make-up workday'), hname + L('（班）', ' (workday)'), 'makeup'));
      }
    }
    if (!rows.firstChild) {
      rows.appendChild(infoRow(L('类型', 'Type'), en ? st.en : st.zh, st.key));
    }
    card.appendChild(rows);

    // 当日日程
    var evWrap = h('div', { class: 'cal-events' }, []);
    evWrap.appendChild(h('div', { class: 'cal-events-head' }, [
      h('span', { class: 'cal-events-title', text: L('当日日程', 'Events on this day') }),
      h('span', { class: 'cal-events-count', text: L(state.dayEvents.length + ' 条', state.dayEvents.length + (state.dayEvents.length === 1 ? ' item' : ' items')) })
    ]));

    if (state.dayEventsError) {
      evWrap.appendChild(h('div', { class: 'cal-events-error', role: 'alert' }, [
        h('span', { text: L('日程加载失败：', 'Failed to load events: ') + state.dayEventsError }),
        h('button', { class: 'cal-linkbtn', type: 'button', onclick: function () { if (state.selected) loadDayEvents(state.selected); } }, L('重试', 'Retry'))
      ]));
    }

    if (!state.dayEvents.length) {
      evWrap.appendChild(h('div', { class: 'cal-events-empty', text: L('还没有日程，添加一条备注或待办吧。', 'No events yet. Add a note or to-do for this day.') }));
    } else {
      var list = h('div', { class: 'cal-event-list' }, []);
      state.dayEvents.forEach(function (ev) {
        list.appendChild(h('div', { class: 'cal-event' }, [
          h('span', { class: 'cal-event-time' + (ev.time ? '' : ' is-allday'), text: ev.time || L('全天', 'All day') }),
          h('span', { class: 'cal-event-text', text: ev.text }),
          h('button', {
            class: 'cal-event-del', type: 'button',
            title: L('删除日程', 'Delete event'),
            'aria-label': L('删除日程：', 'Delete event: ') + ev.text,
            disabled: state.deleting,
            onclick: (function (item) { return function () { removeEvent(item); }; })(ev)
          }, L('删除', 'Delete'))
        ]));
      });
      evWrap.appendChild(list);
    }

    var form = h('form', {
      class: 'cal-event-form',
      onsubmit: function (e) { e.preventDefault(); addEvent(); }
    }, [
      h('div', { class: 'cal-event-form-row' }, [
        h('input', {
          class: 'cal-input cal-input-time',
          type: 'time',
          value: state.draftTime || '',
          'aria-label': L('时间（可选）', 'Time (optional)'),
          title: L('时间（可选，留空表示全天）', 'Time (optional; leave empty for all day)'),
          disabled: state.saving,
          oninput: function (e) { state.draftTime = e.target.value || ''; }
        }),
        h('input', {
          class: 'cal-input cal-input-text',
          type: 'text',
          maxlength: '200',
          value: state.draftText || '',
          placeholder: L('添加备注或日程', 'Add a note or event'),
          'aria-label': L('日程内容', 'Event text'),
          disabled: state.saving,
          oninput: function (e) { state.draftText = e.target.value || ''; setFormError(''); }
        }),
        h('button', { class: 'cal-btn cal-btn-primary cal-event-add', type: 'submit', disabled: state.saving }, state.saving ? L('保存中…', 'Saving...') : L('添加', 'Add'))
      ]),
      h('div', { class: 'cal-event-form-hint', text: L('最多 200 字 · 日程保存在本机（feature_data/calendar/events.json），时间可留空。', 'Max 200 characters · Events are stored locally (feature_data/calendar/events.json). Time is optional.') }),
      h('div', { class: 'cal-form-err', id: 'calFormErr', role: 'alert', hidden: 'hidden', text: '' })
    ]);
    evWrap.appendChild(form);
    card.appendChild(evWrap);
    return card;
  }

  function infoRow(label, value, kind) {
    return h('div', { class: 'cal-row' }, [
      h('span', { class: 'cal-row-k', text: label }),
      h('span', { class: 'cal-row-v is-' + kind, text: value })
    ]);
  }

  function buildYearCard() {
    var y = state.year;
    var entry = state.yearCache[y];
    var card = h('section', { class: 'cal-card cal-year' }, []);

    var toggleBtn = h('button', {
      class: 'cal-linkbtn', type: 'button', 'aria-expanded': state.yearListOpen ? 'true' : 'false',
      onclick: function () { state.yearListOpen = !state.yearListOpen; render(); }
    }, state.yearListOpen ? L('收起', 'Collapse') : L('展开', 'Expand'));

    card.appendChild(h('div', { class: 'cal-year-head' }, [
      h('div', { class: 'cal-year-title', text: L(y + ' 年节假日与调休', 'Holidays & make-up days in ' + y) }),
      toggleBtn
    ]));

    if (!state.yearListOpen) {
      if (entry && entry.data && entry.data.data) card.appendChild(h('div', { class: 'cal-source', text: sourceLine(entry.data.data) }));
      return card;
    }

    if (!entry) {
      card.appendChild(h('div', { class: 'cal-year-empty', text: L('正在加载全年节假日…', 'Loading yearly holidays...') }));
      return card;
    }
    if (entry.error) {
      card.appendChild(h('div', { class: 'cal-events-error', role: 'alert' }, [
        h('span', { text: L('全年节假日加载失败：', 'Failed to load yearly holidays: ') + entry.error }),
        h('button', { class: 'cal-linkbtn', type: 'button', onclick: retryYear }, L('重试', 'Retry'))
      ]));
      return card;
    }

    var yd = entry.data || {};
    var data = yd.data || {};
    var groups = yd.holidays || [];
    if (!data.available) {
      card.appendChild(h('div', { class: 'cal-year-empty', text: L('节假日数据不可用，无法列出全年假期。', 'Holiday data is unavailable, so the yearly list cannot be shown.') }));
      return card;
    }
    if (!groups.length) {
      var msg = data.covered
        ? L('该年份暂无节假日与调休记录。', 'No holidays or make-up days recorded for this year.')
        : L('该年份不在节假日数据覆盖范围（' + dataRange(data) + '）内。', 'This year is outside the holiday data coverage (' + dataRange(data) + ').');
      card.appendChild(h('div', { class: 'cal-year-empty', text: msg }));
      card.appendChild(h('div', { class: 'cal-source', text: sourceLine(data) }));
      return card;
    }

    var next = yd.next;
    var list = h('div', { class: 'cal-year-list' }, []);
    groups.forEach(function (g) {
      var en = langNow() === 'en';
      var name = en ? (g.nameEn || g.name) : g.name;
      var range;
      if (g.firstOffDay && g.lastOffDay) {
        range = g.firstOffDay === g.lastOffDay ? g.firstOffDay : g.firstOffDay + L(' 至 ', ' – ') + g.lastOffDay;
      } else {
        range = g.start + L(' 至 ', ' – ') + g.end;
      }
      var isNext = !!(next && next.name === g.name && g.firstOffDay && next.startDate >= g.firstOffDay && next.startDate <= (g.lastOffDay || g.firstOffDay));
      var makes = g.makeupDays || [];
      var chips = h('div', { class: 'cal-year-chips' }, [
        h('span', { class: 'cal-chip cal-chip-off', text: L('休 ', 'Off ') + (g.offCount || 0) + L(' 天', ' d') }),
        g.makeupCount ? h('span', { class: 'cal-chip cal-chip-work', text: L('班 ', 'Work ') + g.makeupCount + L(' 天', ' d') }) : null,
        isNext ? h('span', { class: 'cal-chip cal-chip-next', text: L('下一个', 'Next') }) : null
      ]);
      list.appendChild(h('div', { class: 'cal-year-item' + (isNext ? ' is-next' : '') }, [
        h('div', { class: 'cal-year-item-top' }, [
          h('span', { class: 'cal-year-name', text: name }),
          h('span', { class: 'cal-year-range', text: range })
        ]),
        chips,
        makes.length ? h('div', { class: 'cal-year-makeup', text: L('调休上班：', 'Make-up workdays: ') + makes.join(L('、', ', ')) }) : null
      ]));
    });
    card.appendChild(list);
    card.appendChild(h('div', { class: 'cal-source', text: sourceLine(data) }));
    return card;
  }

  function sourceLine(data) {
    var parts = [];
    if (data.version) parts.push(L('节假日数据版本 ', 'Holiday data ') + data.version);
    if (data.updatedAt) parts.push(L('更新于 ', 'updated ') + data.updatedAt);
    if (data.source) parts.push(L('来源：', 'source: ') + data.source);
    return parts.join(L(' · ', ' · '));
  }

  // ---------- 对外注册 ----------

  var registered = false;
  function register() {
    if (registered || !window.TBFeatures || typeof window.TBFeatures.register !== 'function') return;
    registered = true;
    window.TBFeatures.register({
      id: 'calendar',
      async mount(root, api) {
        state.api = api;
        state.lang = (api && api.lang) || 'zh';
        state.root = root;
        state.wrapper = document.createElement('div');
        state.wrapper.className = 'cal-root';
        root.appendChild(state.wrapper);
        state.year = 0;
        state.month = 0;
        state.selected = null;
        state.draftText = '';
        state.draftTime = '';
        state.yearCache = {};
        state.yearPending = {};
        state.payload = null;
        state.monthError = null;
        render();
        try { await loadSettings(); } catch (e) {}
        var t = localToday().split('-');
        await loadMonth(Number(t[0]), Number(t[1]));
      },
      async onShow() {
        if (!state.api || !state.year) return;
        var y = state.year, m = state.month;
        delete state.yearCache[y];
        await loadMonth(y, m);
      },
      onHide() { /* 无轮询/动画，无需暂停 */ },
      onLanguage(lang) {
        state.lang = lang || (state.api && state.api.lang) || 'zh';
        render();
      },
      settings: [
        {
          id: 'weekStart',
          label: { zh: '每周起始日', en: 'Week starts on' },
          desc: { zh: '月历第一列从周日或周一开始，修改后立即生效', en: 'First column of the month grid; applies immediately' },
          type: 'select',
          default: 'sunday',
          options: [
            { value: 'sunday', label: { zh: '周日', en: 'Sunday' } },
            { value: 'monday', label: { zh: '周一', en: 'Monday' } }
          ],
          async get(api) {
            try {
              var r = await api.call('calendar.settings.get', {});
              if (r && r.ok && r.settings) state.weekStart = r.settings.weekStart === 'monday' ? 'monday' : 'sunday';
            } catch (e) {}
            return state.weekStart;
          },
          async set(value, api) {
            var ws = value === 'monday' ? 'monday' : 'sunday';
            state.weekStart = ws;
            try {
              var r = await api.call('calendar.settings.save', { weekStart: ws });
              if (r && r.ok && r.settings) state.weekStart = r.settings.weekStart === 'monday' ? 'monday' : 'sunday';
              else if (r && r.ok === false) toast(errText(r), true);
            } catch (e) {
              toast(L('周起始日保存失败', 'Failed to save the week start setting'), true);
            }
            render();
            return state.weekStart;
          }
        }
      ]
    });
  }

  // 宿主脚本可能稍后才定义 window.TBFeatures：最多等待 10 秒，每秒重试 10 次
  var registerTries = 0;
  function attemptRegister() {
    register();
    if (!registered && registerTries < 100) {
      registerTries += 1;
      setTimeout(attemptRegister, 100);
    }
  }
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', attemptRegister);
  }
  attemptRegister();
})();
