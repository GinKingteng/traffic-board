/* 快捷面板宿主：复用 calendar / clipboard / translate 三个模块的页面实现，通过 hubBridge 调原生。 */
(function () {
  'use strict';
  const params = new URLSearchParams(location.search || '');
  const initial = params.get('tab') || 'calendar';
  const lang = params.get('lang') === 'en' ? 'en' : 'zh';
  const L = function (zh, en) { return lang === 'en' ? en : zh; };
  let seq = 0, current = '', toastTimer = 0;
  const pending = {};
  const mounted = {};

  function decode(b64) {
    try {
      const bin = atob(b64 || '');
      const bytes = Uint8Array.from(bin, c => c.charCodeAt(0));
      return JSON.parse(new TextDecoder().decode(bytes));
    } catch (e) { return { ok: false, msg: 'bad reply' }; }
  }
  window.__hubReply = function (id, ok, b64) {
    const p = pending[id]; if (!p) return;
    delete pending[id];
    const data = decode(b64);
    (ok ? p.resolve : p.reject)(data);
  };
  function call(action, p) {
    return new Promise(function (resolve, reject) {
      if (!(window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.hubBridge)) {
        reject({ ok: false, msg: 'native bridge unavailable' }); return;
      }
      const id = ++seq;
      pending[id] = { resolve: resolve, reject: reject };
      window.webkit.messageHandlers.hubBridge.postMessage(Object.assign({ __rid: id, action: action }, p || {}));
    });
  }
  function toast(msg, bad) {
    const el = document.getElementById('hubToast'); if (!el) return;
    el.textContent = String(msg || ''); el.hidden = false;
    el.style.background = bad ? '#8f2d2d' : '#1b2333';
    clearTimeout(toastTimer);
    toastTimer = setTimeout(function () { el.hidden = true; }, bad ? 4000 : 2600);
  }
  const api = {
    call: call,
    lang: lang,
    t: function (zh, en) { return lang === 'en' ? en : zh; },
    toast: toast,
    confirm: function (msg) { return Promise.resolve(window.confirm(String(msg || ''))); }
  };

  const brand = document.getElementById('hubBrand');
  if (brand) brand.textContent = L('流光快捷面板', 'Liuguang Quick Panel');
  // 英文界面下页面语言与标题同步，读屏才会用英语朗读；此前 html lang 一直是 zh-CN、标题一直是中文。
  document.documentElement.lang = lang === 'en' ? 'en' : 'zh-CN';
  document.title = L('流光快捷面板', 'Liuguang Quick Panel');
  const tabListEl = document.getElementById('hubTabs');
  if (tabListEl) tabListEl.setAttribute('aria-label', L('面板分类', 'Panels'));
  const titles = { calendar: L('日历', 'Calendar'), clipboard: L('剪贴板', 'Clipboard'), translate: L('翻译', 'Translate') };
  const hubTabs = Array.from(document.querySelectorAll('#hubTabs button'));
  hubTabs.forEach(function (b) {
    const id = b.dataset.tab; b.textContent = titles[id] || id;
    b.onclick = function () { activate(id); };
  });
  // 页签键盘：←/→ 循环切换（自动激活）、Home/End 到首尾；只有当前页签可 Tab 进入。
  const tabList = document.getElementById('hubTabs');
  if (tabList) tabList.addEventListener('keydown', function (e) {
    const i = hubTabs.indexOf(document.activeElement);
    if (i < 0) return;
    let j = -1;
    if (e.key === 'ArrowRight') j = (i + 1) % hubTabs.length;
    else if (e.key === 'ArrowLeft') j = (i - 1 + hubTabs.length) % hubTabs.length;
    else if (e.key === 'Home') j = 0;
    else if (e.key === 'End') j = hubTabs.length - 1;
    if (j < 0) return;
    e.preventDefault();
    hubTabs[j].focus();
    activate(hubTabs[j].dataset.tab);
  });
  const closeBtn = document.getElementById('hubClose');
  if (closeBtn) {
    closeBtn.title = L('关闭', 'Close');
    // aria-label 原来写死在 HTML 里是「关闭」，英文界面下读屏仍读中文；这里随语言设置。
    closeBtn.setAttribute('aria-label', L('关闭', 'Close'));
    closeBtn.onclick = function () { call('hub.close', {}).catch(function () {}); };
  }

  function defOf(id) { return (window.__hubDefs || {})[id]; }
  function waitForDef(id) {
    return new Promise(function (resolve) {
      let n = 0;
      (function tryOnce() {
        if (defOf(id)) { resolve(defOf(id)); return; }
        if (n++ > 30) { resolve(null); return; }
        setTimeout(tryOnce, 50);
      })();
    });
  }

  async function activate(id) {
    if (!id) return;
    const old = current;
    if (old && old !== id) {
      const od = defOf(old);
      if (od && mounted[old] && typeof od.onHide === 'function') { try { od.onHide(); } catch (e) {} }
    }
    hubTabs.forEach(function (b) {
      const on = b.dataset.tab === id;
      b.classList.toggle('on', on);
      b.setAttribute('aria-selected', on ? 'true' : 'false');
      b.setAttribute('tabindex', on ? '0' : '-1');
    });
    Array.from(document.querySelectorAll('.hub-pane')).forEach(function (p) {
      const on = p.dataset.pane === id;
      p.classList.toggle('on', on);
      if (on) p.removeAttribute('hidden'); else p.setAttribute('hidden', '');
    });
    const pane = document.querySelector('.hub-pane[data-pane="' + id + '"]');
    if (!pane) return;
    // 切页 / 重新打开时回到顶部：否则上一次的滚动位置会保留，
    // 剪贴板页的标题和筛选卡会被吸顶栏顶掉一半。
    pane.scrollTop = 0;
    pane.scrollLeft = 0;
    const def = await waitForDef(id);
    if (!def) { pane.innerHTML = '<div style="padding:40px;color:#8792a6;font-size:14px">' + L('模块没有加载成功，请关闭后重试。', 'The module did not load. Close and try again.') + '</div>'; return; }
    current = id;
    if (old && old !== id) { try { call('hub.tab', { tab: id }).catch(function () {}); } catch (e) {} }
    if (!mounted[id]) {
      try { await def.mount(pane, api); mounted[id] = true; } catch (e) {
        pane.innerHTML = '<div style="padding:40px;color:#b03a3a;font-size:14px">' + L('模块加载失败：', 'Failed to load: ') + String(e && e.message || e) + '</div>';
        return;
      }
    }
    if (window.TBQuiet) { try { window.TBQuiet.apply(id, pane); } catch (e) {} }
    pane.scrollTop = 0;
    if (typeof def.onShow === 'function') {
      try {
        const shown = def.onShow();
        if (shown && typeof shown.then === 'function') {
          shown.catch(function () {}).then(function () { if (current === id) pane.scrollTop = 0; });
        }
      } catch (e) {}
    }
    // 模块异步渲染（列表加载）可能把滚动锚点带偏，下一帧再归零一次。
    requestAnimationFrame(function () { if (current === id) pane.scrollTop = 0; });
  }

  window.__hubActivate = activate;
  window.__hubHide = function () {
    const d = defOf(current);
    if (d && mounted[current] && typeof d.onHide === 'function') { try { d.onHide(); } catch (e) {} }
  };
  window.addEventListener('keydown', function (e) {
    if (e.key === 'Escape' || e.key === 'Esc') {
      e.preventDefault();
      call('hub.close', {}).catch(function () {});
    }
  });

  window.addEventListener('load', function () { activate(initial); });

  // 输入焦点上报：面板里的搜索/翻译/日程输入框聚焦时，原生热键不触发（独立 WKWebView，需自己上报）。
  (function () {
    function isTextControl(t) {
      if (!t || !t.tagName) return false;
      const tag = t.tagName.toLowerCase();
      if (tag === 'textarea') return true;
      if (tag === 'input') {
        const ty = (t.getAttribute('type') || 'text').toLowerCase();
        return ['text', 'search', 'email', 'number', 'password', 'url', 'tel'].indexOf(ty) >= 0;
      }
      return !!t.isContentEditable;
    }
    let last = null;
    function report(on) {
      if (on === last) return;
      last = on;
      try {
        const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.hubBridge;
        if (h) h.postMessage({ action: 'setTextInputFocus', focused: on });
      } catch (e) { /* ignore */ }
    }
    document.addEventListener('focusin', function (e) { report(isTextControl(e.target)); }, true);
    document.addEventListener('focusout', function () {
      setTimeout(function () { report(isTextControl(document.activeElement)); }, 0);
    }, true);
    window.addEventListener('focus', function () { report(isTextControl(document.activeElement)); });
    window.addEventListener('blur', function () { report(false); });
    window.addEventListener('pagehide', function () { report(false); });
  })();
})();
