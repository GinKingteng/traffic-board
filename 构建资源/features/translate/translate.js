(function () {
  'use strict';

  if (!window.TBFeatures || typeof window.TBFeatures.register !== 'function') return;

  /* ------------------------------------------------------------------ *
   * 常量与词条
   * ------------------------------------------------------------------ */

  const LIMIT = 5000;

  const LANGS = [
    { code: 'zh-CN', zh: '中文（简体）', en: 'Chinese (Simplified)' },
    { code: 'zh-TW', zh: '中文（繁体）', en: 'Chinese (Traditional)' },
    { code: 'en', zh: '英语', en: 'English' },
    { code: 'ja', zh: '日语', en: 'Japanese' },
    { code: 'ko', zh: '韩语', en: 'Korean' },
    { code: 'fr', zh: '法语', en: 'French' },
    { code: 'de', zh: '德语', en: 'German' },
    { code: 'es', zh: '西班牙语', en: 'Spanish' },
    { code: 'ru', zh: '俄语', en: 'Russian' },
    { code: 'pt', zh: '葡萄牙语', en: 'Portuguese' },
    { code: 'it', zh: '意大利语', en: 'Italian' },
    { code: 'ar', zh: '阿拉伯语', en: 'Arabic' },
    { code: 'th', zh: '泰语', en: 'Thai' },
    { code: 'vi', zh: '越南语', en: 'Vietnamese' }
  ];
  const SOURCE_LANGS = [{ code: 'auto', zh: '自动检测', en: 'Detect language' }].concat(LANGS);
  const TARGET_CODES = LANGS.map(function (l) { return l.code; });
  const SOURCE_CODES = ['auto'].concat(TARGET_CODES);
  const LANG_BY_CODE = {};
  LANGS.forEach(function (l) { LANG_BY_CODE[l.code] = l; });

  const TEXT = {
    zh: {
      title: '翻译',
      subtitle: '中英日韩法德西俄等多语种互译；支持粘贴文本、快捷翻译与复制结果。',
      privacyTag: '本机与联网说明',
      privacyText: '本机翻译可用时，你输入的文本只在本机处理，不会离开你的 Mac。系统不支持、未安装对应语言包或本机翻译失败时，会自动改用在线服务（首选 Google 翻译，不可用时回退 MyMemory），此时文本会发送到公开翻译服务。请勿输入密码、密钥或其他敏感信息；本应用不会保存你的翻译内容。',
      sourceLabel: '源语言',
      targetLabel: '目标语言',
      swap: '交换',
      swapAria: '交换源语言与目标语言',
      inputTitle: '原文',
      outputTitle: '译文',
      autoLang: '自动检测',
      placeholder: '在此输入或粘贴要翻译的文本，按 Ctrl / Cmd + Enter 快速翻译…',
      clear: '清空',
      paste: '粘贴剪贴板',
      copyOut: '复制译文',
      copySrc: '复制原文',
      translate: '翻译',
      translating: '翻译中…',
      statusIdle: '',
      statusLoading: '正在翻译…',
      statusOk: '翻译完成。',
      outputEmpty: '译文会显示在这里。',
      loadingLine: '正在翻译，请稍候…',
      failedTitle: '翻译失败',
      retry: '重试',
      providerLabel: '来源',
      detectedLabel: '检测语言',
      detectedEstLabel: '检测语言（估算）',
      fallbackNote: 'Google 接口不可用，已回退到备用服务',
      overLimit: function (n) { return '已超出上限 ' + n + ' 字符，请删减或分段翻译。'; },
      errEmpty: '请先输入要翻译的文本。',
      errTooLong: '文本超过 5000 字符上限，请分段后重试。',
      errSameLang: '源语言与目标语言相同，请更换语言后再翻译。',
      errInvalidLang: '不支持的语言选项，请重新选择。',
      errTimeout: '翻译请求超时，请检查网络后重试。',
      errNetwork: '无法连接翻译服务，请检查网络后重试。',
      errTooLongFallback: '主翻译服务暂不可用，备用服务 MyMemory 仅支持约 500 字节以内的短文本，请缩短后重试。',
      errQuota: '翻译服务可能已达今日免费额度，请稍后重试。',
      errProvider: '翻译服务暂时不可用，请稍后重试。',
      errEmptyResult: '翻译服务返回了空内容，请重试。',
      errBridge: '无法调用翻译服务：当前页面没有连接到桌面应用。',
      errPrefs: '偏好设置保存失败，请检查磁盘权限。',
      errClipboard: '剪贴板操作失败，请重试。',
      errUnknown: '翻译失败，请稍后重试。',
      toastCopyOut: '已复制译文',
      toastCopySrc: '已复制原文',
      toastCopyFail: '复制失败，请手动选择文本复制',
      toastPasteFail: '无法读取剪贴板，请手动粘贴',
      toastPasteEmpty: '剪贴板里没有文本',
      toastPasteTooLong: '剪贴板内容超过 5000 字符上限，未粘贴',
      infoSwapped: '已交换语言。',
      infoSwappedWithText: '已交换语言，译文已移入原文区，可继续翻译。',
      infoSwapTooLong: '已交换语言；译文超过 5000 字符，未移入原文区。',
      providerGoogle: 'Google 翻译',
      providerMyMemory: 'MyMemory',
      providerApple: '本机翻译（Apple）',
      localFallbackNote: '本机翻译不可用，已使用在线服务',
      providerUnknown: '公开翻译服务'
    },
    en: {
      title: 'Translate',
      subtitle: 'Translate between Chinese, English, Japanese, Korean, French, German, Spanish, Russian and more. Paste, use the shortcut, and copy the result.',
      privacyTag: 'On-device & network notice',
      privacyText: 'When on-device translation is available, the text you enter is processed only on this Mac and does not leave it. If the system is unsupported, a language pack is missing, or on-device translation fails, an online service is used automatically (Google Translate first; MyMemory as fallback), and the text is sent to those public services. Do not enter passwords, keys, or other sensitive information. This app does not save your translation content.',
      sourceLabel: 'From',
      targetLabel: 'To',
      swap: 'Swap',
      swapAria: 'Swap source and target languages',
      inputTitle: 'Source text',
      outputTitle: 'Translation',
      autoLang: 'Detect language',
      placeholder: 'Type or paste text to translate; press Ctrl / Cmd + Enter to translate quickly…',
      clear: 'Clear',
      paste: 'Paste clipboard',
      copyOut: 'Copy translation',
      copySrc: 'Copy source',
      translate: 'Translate',
      translating: 'Translating…',
      statusIdle: '',
      statusLoading: 'Translating…',
      statusOk: 'Translation complete.',
      outputEmpty: 'The translation will appear here.',
      loadingLine: 'Translating, please wait…',
      failedTitle: 'Translation failed',
      retry: 'Retry',
      providerLabel: 'Source',
      detectedLabel: 'Detected language',
      detectedEstLabel: 'Detected language (estimated)',
      fallbackNote: 'Google endpoint unavailable; used the fallback service',
      overLimit: function (n) { return n + ' characters over the limit. Shorten the text or translate it in parts.'; },
      errEmpty: 'Enter some text to translate first.',
      errTooLong: 'The text exceeds the 5000-character limit. Split it and try again.',
      errSameLang: 'Source and target languages are the same. Choose a different language.',
      errInvalidLang: 'Unsupported language option. Please choose again.',
      errTimeout: 'The translation request timed out. Check your network and try again.',
      errNetwork: 'Cannot reach the translation service. Check your network and try again.',
      errTooLongFallback: 'The primary service is unavailable and the MyMemory fallback only accepts short text (about 500 bytes). Shorten the text and retry.',
      errQuota: 'The translation service may have reached its free daily quota. Try again later.',
      errProvider: 'The translation service is temporarily unavailable. Try again later.',
      errEmptyResult: 'The translation service returned an empty result. Please retry.',
      errBridge: 'Cannot call the translation service: this page is not connected to the desktop app.',
      errPrefs: 'Failed to save preferences. Check disk permissions.',
      errClipboard: 'Clipboard operation failed. Please retry.',
      errUnknown: 'Translation failed. Please retry later.',
      toastCopyOut: 'Translation copied',
      toastCopySrc: 'Source text copied',
      toastCopyFail: 'Copy failed. Select the text and copy manually.',
      toastPasteFail: 'Cannot read the clipboard. Paste manually.',
      toastPasteEmpty: 'The clipboard has no text.',
      toastPasteTooLong: 'Clipboard text exceeds the 5000-character limit and was not pasted.',
      infoSwapped: 'Languages swapped.',
      infoSwappedWithText: 'Languages swapped. The translation moved into the source box and can be translated back.',
      infoSwapTooLong: 'Languages swapped, but the translation exceeds 5000 characters and was not moved into the source box.',
      providerGoogle: 'Google Translate',
      providerMyMemory: 'MyMemory',
      providerApple: 'On-device (Apple)',
      localFallbackNote: 'On-device translation unavailable; used an online service',
      providerUnknown: 'public translation service'
    }
  };

  const ERR_KEYS = {
    empty: 'errEmpty',
    too_long: 'errTooLong',
    same_lang: 'errSameLang',
    invalid_lang: 'errInvalidLang',
    invalid_target: 'errInvalidLang',
    timeout: 'errTimeout',
    network: 'errNetwork',
    too_long_fallback: 'errTooLongFallback',
    quota: 'errQuota',
    provider_failed: 'errProvider',
    bad_response: 'errEmptyResult',
    prefs_write: 'errPrefs',
    clipboard: 'errClipboard',
    bridge: 'errBridge'
  };

  const SWAP_SVG = '<svg viewBox="0 0 20 20" width="15" height="15" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3.5 7.2h12.3M12.6 4l3.5 3.2-3.5 3.2M16.5 12.8H4.2M7.4 9.6L3.9 12.8l3.5 3.2"/></svg>';

  /* ------------------------------------------------------------------ *
   * 状态
   * ------------------------------------------------------------------ */

  const state = {
    api: null,
    root: null,
    els: {},
    lang: 'zh',
    from: 'auto',
    to: 'zh-CN',
    prefs: { defaultTarget: 'zh-CN', showHint: true, preferLocal: true },
    appliedDefault: null,
    busy: false,
    seq: 0,
    result: null,
    status: { kind: 'idle' },
    mounted: false
  };

  /* ------------------------------------------------------------------ *
   * 小工具
   * ------------------------------------------------------------------ */

  function text(key) {
    const pack = TEXT[state.lang] || TEXT.zh;
    const v = pack[key];
    if (v === undefined || v === null) {
      const zhPack = TEXT.zh;
      return zhPack[key] !== undefined ? zhPack[key] : key;
    }
    return v;
  }

  function colon() { return state.lang === 'en' ? ': ' : '：'; }

  function charCount(s) {
    // 按 Unicode 码点计数（emoji 等代理对算 1 个），与后端按 Character 计数基本一致
    return Array.from(String(s || '')).length;
  }

  function normLang(raw) {
    const s = String(raw == null ? '' : raw).trim();
    const low = s.toLowerCase();
    if (!low) return '';
    if (low === 'auto' || low === 'autodetect' || low === 'detect') return 'auto';
    if (low === 'zh' || low === 'zh-cn' || low === 'zh-hans' || low === 'zh-hans-cn') return 'zh-CN';
    if (low === 'zh-tw' || low === 'zh-hant' || low === 'zh-hant-tw' || low === 'zh-hk') return 'zh-TW';
    if (low === 'en-us' || low === 'en-gb') return 'en';
    if (low === 'ja-jp') return 'ja';
    if (low === 'ko-kr') return 'ko';
    if (low === 'fr-fr') return 'fr';
    if (low === 'de-de') return 'de';
    if (low === 'es-es') return 'es';
    if (low === 'ru-ru') return 'ru';
    if (low === 'pt-br' || low === 'pt-pt') return 'pt';
    if (low === 'it-it') return 'it';
    if (low === 'ar-sa') return 'ar';
    if (low === 'th-th') return 'th';
    if (low === 'vi-vn') return 'vi';
    return s;
  }

  function langName(code) {
    const c = normLang(code);
    if (c === 'auto') return text('autoLang');
    const l = LANG_BY_CODE[c];
    if (l) return state.lang === 'en' ? l.en : l.zh;
    return c;
  }

  function providerName(p) {
    if (p === 'google') return text('providerGoogle');
    if (p === 'mymemory') return text('providerMyMemory');
    if (p === 'apple') return text('providerApple');
    return text('providerUnknown');
  }

  function errText(code, fallbackMsg) {
    const key = ERR_KEYS[code];
    if (key) return text(key);
    if (fallbackMsg && typeof fallbackMsg === 'string') return fallbackMsg;
    return text('errUnknown');
  }

  function h(tag, opts, children) {
    const node = document.createElement(tag);
    opts = opts || {};
    Object.keys(opts).forEach(function (k) {
      const v = opts[k];
      if (v === undefined || v === null || v === false) return;
      if (k === 'class') node.className = v;
      else if (k === 'text') node.textContent = v;
      else if (k === 'on') {
        Object.keys(v).forEach(function (ev) { node.addEventListener(ev, v[ev]); });
      } else if (k === 'attrs') {
        Object.keys(v).forEach(function (a) {
          if (v[a] === undefined || v[a] === null || v[a] === false) return;
          node.setAttribute(a, String(v[a]));
        });
      } else if (k === 'props') {
        Object.keys(v).forEach(function (p) { node[p] = v[p]; });
      } else if (k === 'html') {
        // 仅用于本文件内写死的静态 SVG
        node.innerHTML = v;
      } else {
        node.setAttribute(k, String(v));
      }
    });
    if (children !== undefined && children !== null) {
      const list = Array.isArray(children) ? children : [children];
      list.forEach(function (c) {
        if (c === undefined || c === null || c === false) return;
        if (typeof c === 'string' || typeof c === 'number') node.appendChild(document.createTextNode(String(c)));
        else node.appendChild(c);
      });
    }
    return node;
  }

  function toast(msg, isError) {
    if (state.api && typeof state.api.toast === 'function') {
      try { state.api.toast(msg, !!isError); return; } catch (e) { /* 继续用页面状态兜底 */ }
    }
    state.status = { kind: isError ? 'error' : 'info', raw: msg };
    if (state.mounted) syncControls();
  }

  /* ------------------------------------------------------------------ *
   * 主题：根据页面实际底色判断深浅，给 root 加 tbt-dark
   * ------------------------------------------------------------------ */

  function readIsDark(node) {
    try {
      const c = window.getComputedStyle(node).backgroundColor || '';
      const m = c.match(/rgba?\(([^)]+)\)/);
      if (!m) return null;
      const p = m[1].split(',').map(function (x) { return parseFloat(x); });
      const r = p[0], g = p[1], b = p[2];
      const a = p.length > 3 ? p[3] : 1;
      if (isNaN(r) || isNaN(g) || isNaN(b) || a === 0) return null;
      return (0.2126 * r + 0.7152 * g + 0.0722 * b) < 128;
    } catch (e) {
      return null;
    }
  }

  function isDarkPage() {
    let v = readIsDark(document.body);
    if (v === null) v = readIsDark(document.documentElement);
    if (v !== null) return v;
    try {
      return !!(window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches);
    } catch (e) {
      return false;
    }
  }

  function detectTheme() {
    if (!state.root) return;
    state.root.classList.toggle('tbt-dark', isDarkPage());
  }

  /* ------------------------------------------------------------------ *
   * DOM 构建
   * ------------------------------------------------------------------ */

  function buildDom(root) {
    const el = {};

    el.mark = h('span', { class: 'tbt-mark', attrs: { 'aria-hidden': 'true' }, text: '译' });
    el.title = h('h2', { class: 'tbt-title' });
    el.sub = h('p', { class: 'tbt-sub' });
    const head = h('div', { class: 'tbt-head' }, [
      el.mark,
      h('div', { class: 'tbt-headtext' }, [el.title, el.sub])
    ]);

    el.privacyTag = h('span', { class: 'tbt-tag' });
    el.privacyText = h('span', { class: 'tbt-privacy-text' });
    const privacy = h('div', { class: 'tbt-privacy', attrs: { role: 'note' } }, [el.privacyTag, el.privacyText]);

    el.srcLabel = h('label', { class: 'tbt-langlabel', attrs: { for: 'tbt-src-select' } });
    el.srcSel = h('select', { class: 'tbt-select', attrs: { id: 'tbt-src-select' } });
    el.dstLabel = h('label', { class: 'tbt-langlabel', attrs: { for: 'tbt-dst-select' } });
    el.dstSel = h('select', { class: 'tbt-select', attrs: { id: 'tbt-dst-select' } });
    el.swapLabel = h('span', { class: 'tbt-swaptext' });
    el.swapBtn = h('button', { class: 'tbt-swap', attrs: { type: 'button' } }, [
      h('span', { class: 'tbt-swaplicon', html: SWAP_SVG }),
      el.swapLabel
    ]);
    const langbar = h('div', { class: 'tbt-langbar' }, [
      h('div', { class: 'tbt-langfield' }, [el.srcLabel, el.srcSel]),
      el.swapBtn,
      h('div', { class: 'tbt-langfield' }, [el.dstLabel, el.dstSel])
    ]);

    el.inputTitle = h('span', { class: 'tbt-panetitle' });
    el.counter = h('span', { class: 'tbt-counter' });
    el.input = h('textarea', {
      class: 'tbt-input',
      attrs: {
        id: 'tbt-input',
        rows: '8',
        spellcheck: 'false',
        autocomplete: 'off',
        autocapitalize: 'off',
        wrap: 'soft'
      }
    });
    el.overHint = h('div', { class: 'tbt-over', attrs: { hidden: 'hidden' } });
    el.clearBtn = h('button', { class: 'tbt-btn', attrs: { type: 'button' } });
    el.pasteBtn = h('button', { class: 'tbt-btn', attrs: { type: 'button' } });
    const srcPane = h('section', { class: 'tbt-pane tbt-src' }, [
      h('div', { class: 'tbt-panehead' }, [el.inputTitle, el.counter]),
      el.input,
      el.overHint,
      h('div', { class: 'tbt-panefoot' }, [el.clearBtn, el.pasteBtn])
    ]);

    el.outputTitle = h('span', { class: 'tbt-panetitle' });
    el.outputWrap = h('div', { class: 'tbt-outwrap', attrs: { 'aria-live': 'polite' } });
    el.meta = h('div', { class: 'tbt-meta' });
    el.copyOutBtn = h('button', { class: 'tbt-btn', attrs: { type: 'button' } });
    el.copySrcBtn = h('button', { class: 'tbt-btn', attrs: { type: 'button' } });
    const dstPane = h('section', { class: 'tbt-pane tbt-dst' }, [
      h('div', { class: 'tbt-panehead' }, [el.outputTitle]),
      el.outputWrap,
      el.meta,
      h('div', { class: 'tbt-panefoot' }, [el.copyOutBtn, el.copySrcBtn])
    ]);

    el.status = h('div', { class: 'tbt-status', attrs: { role: 'status', 'aria-live': 'polite' } });
    el.translateSpinner = h('span', { class: 'tbt-spinner', attrs: { hidden: 'hidden', 'aria-hidden': 'true' } });
    el.translateLabel = h('span', { class: 'tbt-translabel' });
    el.translateBtn = h('button', { class: 'tbt-btn tbt-primary', attrs: { type: 'button' } }, [
      el.translateSpinner,
      el.translateLabel
    ]);
    const actionbar = h('div', { class: 'tbt-actionbar' }, [el.status, el.translateBtn]);

    const card = h('div', { class: 'tbt-card' }, [
      langbar,
      h('div', { class: 'tbt-panes' }, [srcPane, dstPane]),
      actionbar
    ]);

    root.textContent = '';
    root.appendChild(head);
    root.appendChild(privacy);
    root.appendChild(card);

    state.els = el;
    bindEvents();
  }

  /* ------------------------------------------------------------------ *
   * 事件
   * ------------------------------------------------------------------ */

  function bindEvents() {
    const e = state.els;

    e.input.addEventListener('input', function () {
      const st = state.status;
      if (st && st.kind === 'error' && (st.code === 'empty' || st.code === 'too_long')) {
        state.status = { kind: 'idle' };
      }
      syncControls();
    });

    e.input.addEventListener('keydown', function (ev) {
      if ((ev.metaKey || ev.ctrlKey) && ev.key === 'Enter') {
        ev.preventDefault();
        if (!state.busy) doTranslate();
      }
    });

    e.srcSel.addEventListener('change', function () {
      if (state.busy) return;
      const v = normLang(e.srcSel.value);
      if (SOURCE_CODES.indexOf(v) < 0) return;
      state.from = v;
      clearResultAndStatus();
      syncControls();
    });

    e.dstSel.addEventListener('change', function () {
      if (state.busy) return;
      const v = normLang(e.dstSel.value);
      if (TARGET_CODES.indexOf(v) < 0) return;
      state.to = v;
      clearResultAndStatus();
      syncControls();
    });

    e.swapBtn.addEventListener('click', onSwap);
    e.clearBtn.addEventListener('click', onClear);
    e.pasteBtn.addEventListener('click', onPaste);
    e.copyOutBtn.addEventListener('click', function () { onCopyOutput(); });
    e.copySrcBtn.addEventListener('click', function () { onCopySource(); });
    e.translateBtn.addEventListener('click', function () { doTranslate(); });
  }

  function clearResultAndStatus() {
    state.result = null;
    state.status = { kind: 'idle' };
  }

  function onClear() {
    if (state.busy) return;
    state.els.input.value = '';
    clearResultAndStatus();
    syncControls();
    try { state.els.input.focus(); } catch (e) { /* ignore */ }
  }

  function onSwap() {
    if (state.busy) return;
    const oldFrom = state.from;
    const oldTo = state.to;
    const prevResult = state.result && typeof state.result.text === 'string' ? state.result.text : '';

    let newFrom = oldTo;
    let newTo;
    if (oldFrom === 'auto') {
      const det = state.result && state.result.detected ? normLang(state.result.detected) : '';
      newTo = (TARGET_CODES.indexOf(det) >= 0 && det !== newFrom)
        ? det
        : (newFrom === 'zh-CN' ? 'en' : 'zh-CN');
    } else {
      newTo = oldFrom;
    }
    if (newTo === newFrom) newTo = newFrom === 'zh-CN' ? 'en' : 'zh-CN';
    if (SOURCE_CODES.indexOf(newFrom) < 0) newFrom = 'auto';
    if (TARGET_CODES.indexOf(newTo) < 0) newTo = 'zh-CN';

    state.from = newFrom;
    state.to = newTo;
    state.result = null;

    if (prevResult && charCount(prevResult) <= LIMIT) {
      state.els.input.value = prevResult;
      state.status = { kind: 'info', key: 'infoSwappedWithText' };
    } else if (prevResult) {
      state.status = { kind: 'info', key: 'infoSwapTooLong' };
    } else {
      state.status = { kind: 'info', key: 'infoSwapped' };
    }
    syncControls();
  }

  async function onPaste() {
    if (state.busy) return;
    let clip = null;

    // 1) 原生剪贴板（WKWebView 里最可靠）
    try {
      if (state.api && typeof state.api.call === 'function') {
        const res = await state.api.call('translate.readClipboard');
        if (res && res.ok && typeof res.text === 'string') clip = res.text;
      }
    } catch (e) { /* 尝试 Web API */ }

    // 2) Web Clipboard API
    if (clip === null) {
      try {
        if (navigator.clipboard && typeof navigator.clipboard.readText === 'function') {
          clip = await navigator.clipboard.readText();
        }
      } catch (e) { clip = null; }
    }

    if (clip === null) { toast(text('toastPasteFail'), true); return; }
    if (!clip) { toast(text('toastPasteEmpty'), true); return; }

    const input = state.els.input;
    const start = typeof input.selectionStart === 'number' ? input.selectionStart : input.value.length;
    const end = typeof input.selectionEnd === 'number' ? input.selectionEnd : input.value.length;
    const before = input.value.slice(0, start);
    const after = input.value.slice(end);
    const next = before + clip + after;
    if (charCount(next) > LIMIT) { toast(text('toastPasteTooLong'), true); return; }

    input.value = next;
    const caret = before.length + clip.length;
    try { input.focus(); } catch (e) { /* ignore */ }
    try { input.setSelectionRange(caret, caret); } catch (e) { /* ignore */ }
    try { input.dispatchEvent(new Event('input', { bubbles: true })); } catch (e) {
      syncControls();
    }
  }

  async function onCopyOutput() {
    const r = state.result;
    if (!r || typeof r.text !== 'string' || !r.text) return;
    await copyViaClipboard(r.text, 'toastCopyOut', 'toastCopyFail');
  }

  async function onCopySource() {
    const v = state.els.input.value;
    if (!v) return;
    await copyViaClipboard(v, 'toastCopySrc', 'toastCopyFail');
  }

  async function copyViaClipboard(value, okKey, failKey) {
    if (!value) return;

    // 1) 原生剪贴板
    try {
      if (state.api && typeof state.api.call === 'function') {
        const res = await state.api.call('translate.copy', { text: value });
        if (res && res.ok) { toast(text(okKey), false); return; }
      }
    } catch (e) { /* 继续尝试 Web API */ }

    // 2) Web Clipboard API
    try {
      if (navigator.clipboard && typeof navigator.clipboard.writeText === 'function') {
        await navigator.clipboard.writeText(value);
        toast(text(okKey), false);
        return;
      }
    } catch (e) { /* 继续尝试 execCommand */ }

    // 3) execCommand 兜底
    let ok = false;
    try {
      const ta = document.createElement('textarea');
      ta.value = value;
      ta.setAttribute('readonly', 'readonly');
      ta.style.position = 'fixed';
      ta.style.top = '-1000px';
      ta.style.opacity = '0';
      document.body.appendChild(ta);
      ta.select();
      ok = document.execCommand('copy');
      document.body.removeChild(ta);
    } catch (e) { ok = false; }

    if (ok) toast(text(okKey), false);
    else toast(text(failKey), true);
  }

  /* ------------------------------------------------------------------ *
   * 翻译请求
   * ------------------------------------------------------------------ */

  async function doTranslate() {
    if (state.busy) return;
    const e = state.els;
    const value = e.input.value;
    const count = charCount(value);

    if (!value.trim()) {
      state.result = null;
      state.status = { kind: 'error', code: 'empty' };
      syncControls();
      try { e.input.focus(); } catch (err) { /* ignore */ }
      return;
    }
    if (count > LIMIT) {
      state.result = null;
      state.status = { kind: 'error', code: 'too_long' };
      syncControls();
      return;
    }
    if (state.from !== 'auto' && state.from === state.to) {
      state.result = null;
      state.status = { kind: 'error', code: 'same_lang' };
      syncControls();
      return;
    }
    if (!state.api || typeof state.api.call !== 'function') {
      state.result = null;
      state.status = { kind: 'error', code: 'bridge' };
      syncControls();
      return;
    }

    state.busy = true;
    state.result = null;
    state.status = { kind: 'loading' };
    const seq = ++state.seq;
    const from = state.from;
    const to = state.to;
    syncControls();

    let res = null;
    let failure = null;
    try {
      res = await state.api.call('translate.text', { text: value, from: from, to: to });
    } catch (err) {
      failure = err || {};
    }
    if (seq !== state.seq) return;

    if (!failure && res && res.ok && typeof res.text === 'string') {
      state.result = {
        text: res.text,
        provider: typeof res.provider === 'string' ? res.provider : 'google',
        fallback: !!res.fallback,
        local: res.local === true,
        localFallback: !!res.localFallback,
        detected: typeof res.detected === 'string' ? res.detected : '',
        detectedEstimated: !!res.detectedEstimated,
        from: typeof res.from === 'string' ? res.from : from,
        to: typeof res.to === 'string' ? res.to : to
      };
      state.status = { kind: 'ok' };
    } else {
      const src = failure || res || {};
      state.result = null;
      state.status = {
        kind: 'error',
        code: typeof src.code === 'string' ? src.code : '',
        fallbackMsg: typeof src.msg === 'string' ? src.msg : ''
      };
    }
    state.busy = false;
    syncControls();
  }

  /* ------------------------------------------------------------------ *
   * 渲染
   * ------------------------------------------------------------------ */

  function fillLanguageOptions() {
    const e = state.els;
    const build = function (sel, list) {
      sel.textContent = '';
      list.forEach(function (l) {
        const opt = document.createElement('option');
        opt.value = l.code;
        opt.textContent = state.lang === 'en' ? l.en : l.zh;
        sel.appendChild(opt);
      });
    };
    build(e.srcSel, SOURCE_LANGS);
    build(e.dstSel, LANGS);
    e.srcSel.value = state.from;
    e.dstSel.value = state.to;
  }

  function applyTexts() {
    const e = state.els;
    if (!e || !e.title) return;
    e.mark.textContent = state.lang === 'en' ? 'T' : '译';
    e.title.textContent = text('title');
    e.sub.textContent = text('subtitle');
    e.privacyTag.textContent = text('privacyTag');
    e.privacyText.textContent = text('privacyText');
    e.srcLabel.textContent = text('sourceLabel');
    e.dstLabel.textContent = text('targetLabel');
    e.inputTitle.textContent = text('inputTitle');
    e.outputTitle.textContent = text('outputTitle');
    e.swapLabel.textContent = text('swap');
    e.swapBtn.setAttribute('title', text('swapAria'));
    e.swapBtn.setAttribute('aria-label', text('swapAria'));
    e.clearBtn.textContent = text('clear');
    e.pasteBtn.textContent = text('paste');
    e.copyOutBtn.textContent = text('copyOut');
    e.copySrcBtn.textContent = text('copySrc');
    e.input.setAttribute('aria-label', text('inputTitle'));
    e.outputWrap.setAttribute('aria-label', text('outputTitle'));
    fillLanguageOptions();
  }

  function currentStatus() {
    const st = state.status || { kind: 'idle' };
    if (st.raw) return { kind: st.kind || 'info', text: st.raw };
    if (st.kind === 'loading') return { kind: 'loading', text: text('statusLoading') };
    if (st.kind === 'ok') return { kind: 'ok', text: text('statusOk') };
    if (st.kind === 'error') return { kind: 'error', text: errText(st.code, st.fallbackMsg) };
    if (st.kind === 'info' && st.key) return { kind: 'info', text: text(st.key) };
    return { kind: 'idle', text: text('statusIdle') };
  }

  function renderOutput(st) {
    const e = state.els;
    const wrap = e.outputWrap;
    wrap.textContent = '';
    e.meta.textContent = '';
    wrap.classList.remove('is-error', 'is-busy');

    if (state.busy) {
      wrap.classList.add('is-busy');
      wrap.appendChild(h('div', { class: 'tbt-loading' }, [
        h('span', { class: 'tbt-spinner', attrs: { 'aria-hidden': 'true' } }),
        h('span', { text: text('loadingLine') })
      ]));
      return;
    }

    if (state.status && state.status.kind === 'error') {
      wrap.classList.add('is-error');
      const retryBtn = h('button', { class: 'tbt-btn tbt-small tbt-retry', text: text('retry'), attrs: { type: 'button' } });
      retryBtn.addEventListener('click', function () { doTranslate(); });
      wrap.appendChild(h('div', { class: 'tbt-errbox' }, [
        h('span', { class: 'tbt-erricon', attrs: { 'aria-hidden': 'true' }, text: '!' }),
        h('div', { class: 'tbt-errbody' }, [
          h('div', { class: 'tbt-errtitle', text: text('failedTitle') }),
          h('div', { class: 'tbt-errmsg', text: st.text }),
          retryBtn
        ])
      ]));
      return;
    }

    const r = state.result;
    if (r && typeof r.text === 'string' && r.text.length > 0) {
      wrap.appendChild(h('div', { class: 'tbt-outputtext', text: r.text }));
      const parts = [];
      if (r.detected) {
        const label = r.detectedEstimated ? text('detectedEstLabel') : text('detectedLabel');
        parts.push(label + colon() + langName(r.detected));
      }
      parts.push(text('providerLabel') + colon() + providerName(r.provider));
      if (r.fallback) parts.push(text('fallbackNote'));
      if (r.localFallback) parts.push(text('localFallbackNote'));
      e.meta.textContent = parts.join(' · ');
      return;
    }

    wrap.appendChild(h('div', { class: 'tbt-empty', text: text('outputEmpty') }));
  }

  function syncControls() {
    const e = state.els;
    if (!e || !e.input) return;

    const busy = !!state.busy;

    // 语言下拉
    if (e.srcSel.value !== state.from) e.srcSel.value = state.from;
    if (e.dstSel.value !== state.to) e.dstSel.value = state.to;
    e.srcSel.disabled = busy;
    e.dstSel.disabled = busy;
    e.swapBtn.disabled = busy;

    // 字数统计与上限提示
    const value = e.input.value || '';
    const n = charCount(value);
    e.counter.textContent = n + ' / ' + LIMIT;
    const over = n > LIMIT;
    e.counter.classList.toggle('tbt-counter-over', over);
    e.overHint.hidden = !over;
    e.overHint.textContent = over ? text('overLimit')(n - LIMIT) : '';

    const hasText = value.trim().length > 0;

    // 按钮状态
    e.translateBtn.disabled = busy || over;
    e.translateBtn.classList.toggle('tbt-loading', busy);
    e.translateBtn.setAttribute('aria-busy', busy ? 'true' : 'false');
    e.translateLabel.textContent = busy ? text('translating') : text('translate');
    e.translateSpinner.hidden = !busy;
    e.clearBtn.disabled = busy || value.length === 0;
    e.pasteBtn.disabled = busy;
    const resultText = state.result && typeof state.result.text === 'string' ? state.result.text : '';
    e.copyOutBtn.disabled = !resultText;
    e.copySrcBtn.disabled = !hasText;

    // 状态文字
    const st = currentStatus();
    e.status.textContent = st.text;
    e.status.className = 'tbt-status' + (st.kind === 'error' ? ' is-error' : '') + (st.kind === 'ok' ? ' is-ok' : '');

    // 译文区
    renderOutput(st);

    // 占位提示（prefs.showHint；联网与隐私说明不受此开关影响，始终显示）
    e.input.placeholder = state.prefs.showHint !== false ? text('placeholder') : '';
  }

  /* ------------------------------------------------------------------ *
   * 偏好
   * ------------------------------------------------------------------ */

  async function refreshPrefs(force) {
    let res = null;
    try {
      if (state.api && typeof state.api.call === 'function') {
        res = await state.api.call('translate.getPrefs', {});
      }
    } catch (err) { res = null; }

    let def = state.prefs.defaultTarget || 'zh-CN';
    let hint = state.prefs.showHint !== false;
    let preferLocal = state.prefs.preferLocal !== false;
    if (res && res.ok) {
      const d = normLang(res.defaultTarget || '');
      if (TARGET_CODES.indexOf(d) >= 0) def = d;
      if (typeof res.showHint === 'boolean') hint = res.showHint;
      if (typeof res.preferLocal === 'boolean') preferLocal = res.preferLocal;
    }
    const prevApplied = state.appliedDefault;
    state.prefs.defaultTarget = def;
    state.prefs.showHint = hint;
    state.prefs.preferLocal = preferLocal;

    if (force || prevApplied === null) {
      state.appliedDefault = def;
      state.to = def;
      if (state.from !== 'auto' && state.from === state.to) state.from = 'auto';
      state.result = null;
      state.status = { kind: 'idle' };
    } else if (prevApplied !== def && !state.busy) {
      state.appliedDefault = def;
      state.to = def;
      if (state.from !== 'auto' && state.from === state.to) state.from = 'auto';
      state.result = null;
      state.status = { kind: 'idle' };
    }
  }

  /* ------------------------------------------------------------------ *
   * 注册
   * ------------------------------------------------------------------ */

  window.TBFeatures.register({
    id: 'translate',

    async mount(root, api) {
      state.api = api || {};
      state.root = root;
      state.lang = (api && api.lang === 'en') ? 'en' : 'zh';
      state.busy = false;
      state.seq += 1;
      state.from = 'auto';
      state.to = 'zh-CN';
      state.result = null;
      state.status = { kind: 'idle' };
      state.prefs = { defaultTarget: 'zh-CN', showHint: true, preferLocal: true };
      state.appliedDefault = null;

      root.classList.add('tb-translate');
      root.classList.remove('tbt-dark');

      buildDom(root);
      detectTheme();
      applyTexts();
      syncControls();
      state.mounted = true;

      await refreshPrefs(true);
      applyTexts();
      syncControls();
    },

    async onShow() {
      if (!state.mounted) return;
      detectTheme();
      await refreshPrefs(false);
      applyTexts();
      syncControls();
    },

    onHide() {
      // 请求不中断；回到页面时状态仍在。不做轮询，也不销毁 DOM。
    },

    onLanguage(lang) {
      state.lang = (lang === 'en') ? 'en' : 'zh';
      if (!state.mounted) return;
      detectTheme();
      applyTexts();
      syncControls();
    },

    settings: [
      {
        id: 'translate.defaultTarget',
        label: { zh: '默认目标语言', en: 'Default target language' },
        desc: { zh: '打开翻译页时默认选中的目标语言；修改后会同步到翻译页。', en: 'Target language preselected when the Translate page opens; changes are applied to the page.' },
        type: 'select',
        options: LANGS.map(function (l) { return { value: l.code, label: { zh: l.zh, en: l.en } }; }),
        default: 'zh-CN',
        async get(api) {
          try {
            const r = await api.call('translate.getPrefs', {});
            const d = r && r.ok ? normLang(r.defaultTarget || '') : '';
            return TARGET_CODES.indexOf(d) >= 0 ? d : 'zh-CN';
          } catch (e) {
            return 'zh-CN';
          }
        },
        async set(value, api) {
          const r = await api.call('translate.setPrefs', { defaultTarget: String(value) });
          if (!r || !r.ok) throw new Error((r && r.msg) || '保存失败');
          if (state.mounted && state.api) {
            await refreshPrefs(false);
            applyTexts();
            syncControls();
          }
          return true;
        }
      },
      {
        id: 'translate.showHint',
        label: { zh: '输入占位说明', en: 'Input placeholder hint' },
        desc: { zh: '在原文输入框内显示占位提示；联网与隐私说明始终显示。', en: 'Show placeholder guidance in the source box; the network and privacy note is always shown.' },
        type: 'toggle',
        default: true,
        async get(api) {
          try {
            const r = await api.call('translate.getPrefs', {});
            return !r || r.showHint !== false;
          } catch (e) {
            return true;
          }
        },
        async set(value, api) {
          const r = await api.call('translate.setPrefs', { showHint: !!value });
          if (!r || !r.ok) throw new Error((r && r.msg) || '保存失败');
          if (state.mounted && state.api) {
            await refreshPrefs(false);
            applyTexts();
            syncControls();
          }
          return true;
        }
      },
      {
        id: 'translate.preferLocal',
        label: {
          zh: '优先使用本机离线翻译（Apple，macOS 15 及以上；不可用时自动走在线）',
          en: 'Prefer on-device translation (Apple, macOS 15+; falls back to online automatically)'
        },
        desc: {
          zh: '开启后优先用 Apple Translation 在本机翻译，文本不出本机；系统不支持、未安装对应语言包或本机翻译失败时自动改用在线服务。需在「系统设置 → 通用 → 语言与地区」的翻译语言里下载对应语言。',
          en: 'Uses Apple Translation on this Mac first so the text stays on-device; if the system is unsupported, a language pack is missing, or on-device translation fails, the online service is used automatically. Download languages in System Settings → General → Language & Region → Translation.'
        },
        type: 'toggle',
        default: true,
        // 可选钩子（host.js）：不支持 Apple Translation 的系统不显示这一项。
        async available(api) {
          try {
            const r = await api.call('translate.localStatus', {});
            return !!(r && r.available);
          } catch (e) {
            return false;
          }
        },
        async get(api) {
          try {
            const r = await api.call('translate.getPrefs', {});
            return !r || r.preferLocal !== false;
          } catch (e) {
            return true;
          }
        },
        async set(value, api) {
          const r = await api.call('translate.setPrefs', { preferLocal: !!value });
          if (!r || !r.ok) throw new Error((r && r.msg) || '保存失败');
          if (state.mounted && state.api) {
            await refreshPrefs(false);
            applyTexts();
            syncControls();
          }
          return true;
        }
      }
    ]
  });
})();
