/* 流光拾账 · 扩展外壳：独立页签、工具箱与模块设置项。模块只通过 TBFeatures.register 接入。 */
(function(){
  "use strict";
  const modules = {};       // id -> definition
  const order = [];         // registration order
  const mounted = {};       // id -> true
  const paneEls = {};       // tool id -> pane
  const navEls = {};        // tool id -> nav button
  const settingsItems = [];
  let activeCustom = "";    // 当前显示的自定义顶栏页签 id
  let activeTool = "";      // 工具箱当前工具 id
  let hotkeysNavEl = null, tbShowHotkeys = false;  // 左侧导航置顶的「快捷键设置」项与当前是否显示它
  let currentLangCode = "zh";
  let toolboxPage = null, toolboxNav = null, toolboxContent = null, toolboxBtn = null;
  const settingGroups = {};  // module id -> { labelEl, labelObj, card }  设置页按模块分组的卡片
  let booted = false;
  let currentMeta = null;   // manifest 中当前正在加载的模块
  let readyResolve = null;
  const readyPromise = new Promise(function(resolve){ readyResolve = resolve; });
  function resolveReady(){ if(readyResolve){ var r = readyResolve; readyResolve = null; r(); } }

  function getLang(){
    try{ if(typeof LANG !== "undefined" && LANG) return String(LANG).toLowerCase().indexOf("en") === 0 ? "en" : "zh"; }catch(e){}
    return "zh";
  }
  function labelOf(lbl){
    if(typeof lbl === "function"){
      try{ lbl = lbl(api); }catch(e){ lbl = null; }
    }
    if(!lbl) return "";
    if(typeof lbl === "string") return lbl;
    return lbl[currentLangCode] || lbl.zh || lbl.en || "";
  }
  function escapeHtml(s){
    return String(s == null ? "" : s).replace(/[&<>"]/g, c => ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;"}[c]));
  }
  function el(tag, cls, text){
    const n = document.createElement(tag);
    if(cls) n.className = cls;
    if(text != null) n.textContent = text;
    return n;
  }
  function wrapEl(){
    const w = document.querySelector(".wrap");
    if(!w) throw new Error("找不到页面主容器");
    return w;
  }
  function insertBeforeToast(node){
    const w = wrapEl();
    const toast = document.getElementById("toast");
    if(toast && toast.parentNode === w) w.insertBefore(node, toast);
    else w.appendChild(node);
  }

  const api = {
    call: function(action, params){
      if(typeof tbCall !== "function") return Promise.reject({ok:false, msg:"客户端桥接未就绪"});
      return tbCall(action, params || {});
    },
    toast: function(msg, bad){
      if(typeof toast === "function") toast(msg, !!bad);
    },
    confirm: function(msg, opts, cancelText){
      if(typeof opts === "string") opts = { okText: opts, cancelText: cancelText };
      else if(opts && cancelText && !opts.cancelText){
        opts = Object.assign({}, opts, { cancelText: cancelText });
      }
      if(typeof askConfirm === "function") return askConfirm(msg, opts);
      return Promise.resolve(window.confirm(msg));
    },
    lang: "zh",
    t: function(zh, en){ return currentLangCode === "en" ? (en == null ? zh : en) : zh; },
    escape: escapeHtml,
    escapeHtml: escapeHtml
  };

  function ensureHostCss(){
    if(document.querySelector('link[data-feature-host-css]')) return;
    const l = document.createElement("link");
    l.rel = "stylesheet";
    l.href = "features/host.css";
    l.setAttribute("data-feature-host-css", "1");
    (document.head || document.documentElement).appendChild(l);
  }

  function ensureToolbox(){
    if(toolboxPage) return;
    toolboxPage = el("div", "settings-page feature-tab-page");
    toolboxPage.id = "tab-toolbox";
    toolboxPage.style.display = "none";
    // 不再用页头大字和整行说明：「工具箱」页签本身已是名字，左侧选中态说明当前在哪、右侧内容说明能做什么。
    // 快捷键设置不再是每个工具页上方的大卡片，而是左侧导航置顶的一项，点开后在右侧编辑键帽。
    toolboxPage.innerHTML =
      '<div class="tb-layout"><nav class="tb-nav" id="tbToolboxNav"></nav>' +
      '<section class="tb-content" id="tbToolboxContent">' +
      '<div class="tb-pane tb-hotkeys" id="tbHotkeysPane">' +
      '<div class="tb-hotkeys-head"><span class="tb-hotkeys-title" id="tbHotkeysTitle">快捷键设置</span>' +
      '<span class="tb-hotkeys-note" id="tbHotkeysNote">点键帽修改 · 只改键，不触发功能</span>' +
      '<span class="tb-hotkeys-gap"></span>' +
      '<button type="button" class="tb-hotkeys-reset" id="tbHotkeysReset">恢复默认</button></div>' +
      '<div class="tb-hotkeys-list" id="tbHotkeysList"></div>' +
      '<div class="tb-hk-conflict" id="tbHotkeysConflict" role="status" hidden></div>' +
      '<details class="tb-hk-conflict-kept" id="tbHotkeysConflictKept" hidden>' +
      '<summary id="tbHotkeysConflictKeptSummary"></summary>' +
      '<div class="tb-hk-conflict-kept-text" id="tbHotkeysConflictKeptText"></div>' +
      '</details>' +
      '</div>' +
      '</section></div>';
    insertBeforeToast(toolboxPage);
    toolboxNav = toolboxPage.querySelector("#tbToolboxNav");
    toolboxContent = toolboxPage.querySelector("#tbToolboxContent");
    // 左侧导航第一项（置顶）：快捷键设置
    const hkNav = el("button", "tb-nav-entry");
    hkNav.type = "button";
    hkNav.id = "tbHotkeysNav";
    hkNav.setAttribute("aria-controls", "tbHotkeysPane");
    hkNav.innerHTML = '<span class="tb-nav-ico" aria-hidden="true"></span><span class="tb-nav-text"></span>';
    hkNav.querySelector(".tb-nav-ico").innerHTML = '<svg viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="2.5" y="6" width="19" height="12" rx="2.5"/><path d="M6 10h.5M9.5 10h.5M13 10h.5M16.5 10h.5M7 13.5h10"/></svg>';
    hkNav.querySelector(".tb-nav-text").textContent = currentLangCode === "en" ? "Shortcuts" : "快捷键设置";
    hkNav.setAttribute("aria-label", currentLangCode === "en" ? "Shortcuts" : "快捷键设置");
    hkNav.onclick = function(){ showHotkeys(); };
    toolboxNav.appendChild(hkNav);
    hotkeysNavEl = hkNav;
    const hkr = document.getElementById("tbHotkeysReset");
    if(hkr) hkr.onclick = function(){ resetHotkeys(); };
    refreshHotkeys();
    if(!hkState.timer){
      // 被其他应用占用的快捷键会每 2.5 秒重试，面板每 3 秒刷新一次状态（只有工具箱可见时）。
      hkState.timer = setInterval(function(){
        if(!toolboxPage || toolboxPage.style.display === "none" || hkState.editing || hkState.busy) return;
        refreshHotkeys();
      }, 3000);
    }

    const tabs = document.querySelector(".tabs");
    if(tabs && !toolboxBtn){
      toolboxBtn = el("button", "tab", currentLangCode === "en" ? "Toolbox" : "工具箱");
      toolboxBtn.dataset.tab = "toolbox";
      toolboxBtn.type = "button";
      toolboxBtn.setAttribute("role", "tab");
      toolboxBtn.setAttribute("aria-selected", "false");
      toolboxBtn.setAttribute("aria-controls", "tab-toolbox");
      toolboxBtn.tabIndex = -1;
      toolboxBtn.onclick = function(){ if(typeof setTab === "function") setTab("toolbox"); };
      tabs.appendChild(toolboxBtn);
    }
  }

  function addTopTab(def){
    if(document.getElementById("tab-" + def.id)) return;
    const page = el("div", "settings-page feature-tab-page");
    page.id = "tab-" + def.id;
    page.style.display = "none";
    insertBeforeToast(page);
    const tabs = document.querySelector(".tabs");
    if(tabs){
      const btn = el("button", "tab", labelOf(def.label) || def.id);
      btn.dataset.tab = def.id;
      btn.type = "button";
      btn.setAttribute("data-feature-tab", def.id);
      btn.setAttribute("role", "tab");
      btn.setAttribute("aria-selected", "false");
      btn.setAttribute("aria-controls", "tab-" + def.id);
      btn.tabIndex = -1;
      btn.onclick = function(){ if(typeof setTab === "function") setTab(def.id); };
      tabs.appendChild(btn);
    }
    def.__page = page;
    def.__tabBtn = tabs ? tabs.querySelector('[data-feature-tab="' + def.id + '"]') : null;
  }

  const TOOL_GROUPS = {
    capture: '捕获', recorder: '捕获',
    clipboard: '随手查', calendar: '随手查', translate: '随手查',
    netspeed: '系统维护', cleaner: '系统维护'
  };
  const TOOL_GROUPS_EN = { '捕获': 'Capture', '随手查': 'Lookup', '系统维护': 'Maintenance' };
  const toolGroupSeen = {};
  const TOOL_ICONS = {
    capture: '<path d="M4 8V5a1 1 0 0 1 1-1h3"/><path d="M16 4h3a1 1 0 0 1 1 1v3"/><path d="M20 16v3a1 1 0 0 1-1 1h-3"/><path d="M8 20H5a1 1 0 0 1-1-1v-3"/><rect x="8" y="8" width="8" height="8" rx="1"/>',
    recorder: '<circle cx="12" cy="12" r="8.5"/><circle cx="12" cy="12" r="3" fill="currentColor" stroke="none"/>',
    clipboard: '<rect x="6" y="5" width="12" height="15" rx="2"/><path d="M9 5V4a1 1 0 0 1 1-1h4a1 1 0 0 1 1 1v1"/><path d="M9 10h6"/><path d="M9 14h6"/>',
    calendar: '<rect x="4" y="5" width="16" height="15" rx="2"/><path d="M8 3v4"/><path d="M16 3v4"/><path d="M4 10h16"/><path d="M8 14h2"/><path d="M14 14h2"/>',
    translate: '<path d="M4 6h9"/><path d="M9 4v2"/><path d="M4 6c0 4 2.6 7 7 8"/><path d="M12 6c-.6 4-3.4 7.4-8 9"/><path d="M14 20l4-10 4 10"/><path d="M15.6 16h4.8"/>',
    netspeed: '<path d="M4 16a8 8 0 1 1 16 0"/><path d="M12 16l4-5"/><circle cx="12" cy="16" r="1.4" fill="currentColor" stroke="none"/>',
    cleaner: '<path d="M12 3l1.5 4.5L18 9l-4.5 1.5L12 15l-1.5-4.5L6 9l4.5-1.5z"/><path d="M19 15l.8 2.2L22 18l-2.2.8L19 21l-.8-2.2L16 18l2.2-.8z"/><path d="M5 15l.7 1.8L8 17.5l-1.8.7L5 20l-.7-1.8L2.5 17.5l1.8-.7z"/>',
    __default: '<rect x="5" y="5" width="14" height="14" rx="3"/>'
  };
  function toolIcon(id){
    return '<svg viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' + (TOOL_ICONS[id] || TOOL_ICONS.__default) + '</svg>';
  }

  function addTool(def){
    ensureToolbox();
    if(paneEls[def.id]) return;
    const pane = el("div", "tb-pane");
    pane.id = "pane-" + def.id;
    toolboxContent.appendChild(pane);
    paneEls[def.id] = pane;
    const btn = el("button", "tb-nav-item");
    btn.type = "button";
    btn.setAttribute("data-tool", def.id);
    btn.setAttribute("aria-label", labelOf(def.label) || def.id);
    btn.innerHTML = '<span class="tb-nav-ico" aria-hidden="true"></span><span class="tb-nav-text"></span>';
    btn.querySelector(".tb-nav-ico").innerHTML = toolIcon(def.id);
    btn.querySelector(".tb-nav-text").textContent = labelOf(def.label) || def.id;
    btn.onclick = function(){ showTool(def.id); };
    var group = TOOL_GROUPS[def.id];
    if (group && !toolGroupSeen[group]) {
      toolGroupSeen[group] = true;
      var groupLabel = el("div", "tb-nav-group", currentLangCode === "en" ? (TOOL_GROUPS_EN[group] || group) : group);
      groupLabel.setAttribute("aria-hidden", "true");
      toolboxNav.appendChild(groupLabel);
    }
    toolboxNav.appendChild(btn);
    navEls[def.id] = btn;
    def.__pane = pane;
    def.__nav = btn;
  }

  function mountModule(def, root){
    if(mounted[def.id]) return true;
    mounted[def.id] = true;
    try{
      if(typeof def.mount === "function"){
        const ret = def.mount(root, api);
        const quiet = function(){ try{ if(window.TBQuiet) TBQuiet.apply(def.id, root); }catch(e){} };
        if(ret && typeof ret.then === "function"){ ret.then(quiet); }
        else { quiet(); }
        if(ret && typeof ret.catch === "function"){
          ret.catch(function(err){
            console.error("[feature] mount failed", def.id, err);
            root.innerHTML = '<div class="tb-empty">模块加载失败：' + escapeHtml(err && err.message ? err.message : err) + '</div>';
          });
        }
      }
      return true;
    }catch(err){
      console.error("[feature] mount threw", def.id, err);
      root.innerHTML = '<div class="tb-empty">模块加载失败：' + escapeHtml(err && err.message ? err.message : err) + '</div>';
      return false;
    }
  }

  function hideCustomTabs(){
    Object.keys(modules).forEach(function(id){
      const d = modules[id];
      if(d.kind === "tab" && d.__page) d.__page.style.display = "none";
      if(mounted[id] && activeCustom === id && typeof d.onHide === "function"){
        try{ d.onHide(); }catch(e){}
      }
    });
    if(activeTool && modules[activeTool] && typeof modules[activeTool].onHide === "function"){
      try{ modules[activeTool].onHide(); }catch(e){}
    }
    activeCustom = "";
  }

  function showTool(id){
    const d = modules[id];
    if(!d || d.kind !== "tool") return;
    // 先记下当前滚动位置再动 DOM：一旦旧面板隐藏、新面板还没挂载，页面会先塌回顶部
    tbShowHotkeys = false;
    const hkPane = document.getElementById("tbHotkeysPane");
    if(hkPane) hkPane.classList.remove("on");
    if(hotkeysNavEl) hotkeysNavEl.classList.remove("on");
    const wasTool = activeTool;
    const beforeY = window.pageYOffset || 0;
    const contentTopBefore = toolboxContent ? (toolboxContent.getBoundingClientRect().top + beforeY) : 0;
    if(activeTool && activeTool !== id && modules[activeTool] && typeof modules[activeTool].onHide === "function"){
      try{ modules[activeTool].onHide(); }catch(e){}
    }
    Object.keys(paneEls).forEach(function(k){ paneEls[k].classList.toggle("on", k === id); });
    Object.keys(navEls).forEach(function(k){ navEls[k].classList.toggle("on", k === id); });
    activeTool = id;
    if(mounted[id]){
      if(typeof d.onShow === "function"){ try{ d.onShow(); }catch(e){ console.error(e); } }
    } else if(mountModule(d, paneEls[id])) {
      if(typeof d.onShow === "function"){ try{ d.onShow(); }catch(e){ console.error(e); } }
    }
    // 切换工具时让新工具从自己的开头显示，停在吸顶页签下方，不跳回整页最上方。
    // 必须在内容挂载之后再做：未挂载的空 pane 会让页面高度瞬间塌掉，滚动被浏览器夹回顶部。
    if(wasTool && wasTool !== id && beforeY > contentTopBefore - 76){
      const target = Math.max(0, contentTopBefore - 76);
      try{ window.scrollTo(0, target); }catch(e){}
      setTimeout(function(){
        const y = window.pageYOffset || 0;
        if(y < 4 || Math.abs(y - target) <= 2){
          try{ window.scrollTo(0, target); }catch(e2){}
        }
      }, 140);
    }
  }

  function showHotkeys(){
    const hp = document.getElementById("tbHotkeysPane");
    if(!hp) return;
    if(activeTool && modules[activeTool] && typeof modules[activeTool].onHide === "function"){
      try{ modules[activeTool].onHide(); }catch(e){}
    }
    tbShowHotkeys = true;
    Object.keys(paneEls).forEach(function(k){ paneEls[k].classList.remove("on"); });
    Object.keys(navEls).forEach(function(k){ navEls[k].classList.remove("on"); });
    hp.classList.add("on");
    if(hotkeysNavEl) hotkeysNavEl.classList.add("on");
    refreshHotkeys();
  }

  function showCustomTab(id){
    if(activeCustom === id){
      const cur = modules[id];
      if(cur && typeof cur.onShow === "function"){ try{ cur.onShow(); }catch(e){ console.error(e); } }
      return;
    }
    hideCustomTabs();
    const d = modules[id];
    if(!d) return;
    activeCustom = id;
    if(d.kind === "tab" && d.__page){
      d.__page.style.display = "";
      if(!mounted[id]) mountModule(d, d.__page);
      if(typeof d.onShow === "function"){ try{ d.onShow(); }catch(e){ console.error(e); } }
    } else if(d.kind === "tool"){
      // 工具箱页已被模板显示；这里只负责让默认/当前工具显示出来
      showTool(id);
    }
  }

  function validTabIds(){
    const arr = [];
    order.forEach(function(id){
      const d = modules[id];
      if(d.kind === "tab") arr.push(id);
    });
    const hasTool = order.some(function(id){ return modules[id].kind === "tool"; });
    if(hasTool) arr.push("toolbox");
    return arr;
  }

  function makeSettingRow(item){
    if(item.type === "note"){
      // 静态说明行（无控件）：如启动台收录范围；标题与正文常驻显示，不折叠进「?」
      const row = el("div", "set-row tb-setting-note");
      const main = el("div", "set-row-main");
      const title = el("div", "set-row-title");
      const desc = el("div", "set-row-desc");
      title.textContent = labelOf(item.title || item.label);
      desc.textContent = labelOf(item.desc || item.description) || "";
      desc.style.whiteSpace = "pre-line";
      desc.classList.remove("tb-quiet-hidden");
      main.appendChild(title); main.appendChild(desc); row.appendChild(main);
      return row;
    }
    const row = el("div", "set-row");
    const main = el("div", "set-row-main");
    const title = el("div", "set-row-title");
    const desc = el("div", "set-row-desc");
    // 说明收进标题后的「?」，不再占一整行；隐私等必须常驻的说明不在模块设置里。
    desc.classList.add("tb-quiet-hidden");
    const help = el("button", "tb-quiet-help", "?");
    help.type = "button";
    title.appendChild(help);
    main.appendChild(title); main.appendChild(desc);
    row.appendChild(main);
    let ctl;
    if(item.type === "toggle"){
      ctl = el("button", "toggle");
      ctl.type = "button";
      ctl.setAttribute("role", "switch");
      ctl.innerHTML = '<span class="toggle-knob"></span>';
    } else if(item.type === "number"){
      const wrap = el("div", "tb-setting-control");
      ctl = el("input", "tb-input tb-setting-number");
      ctl.type = "number";
      if(item.min != null) ctl.min = item.min;
      if(item.max != null) ctl.max = item.max;
      if(item.step != null) ctl.step = item.step;
      wrap.appendChild(ctl);
      if(item.unit){ wrap.appendChild(el("span", "tb-setting-unit", labelOf(item.unit))); }
      row.appendChild(wrap);
    } else if(item.type === "select"){
      ctl = el("select", "set-select");
      (item.options || []).forEach(function(o){
        const op = el("option");
        op.value = String(o.value);
        op.textContent = labelOf(o.label);
        ctl.appendChild(op);
      });
      row.appendChild(ctl);
    } else if(item.type === "text"){
      ctl = el("input", "tb-input");
      ctl.type = "text";
      ctl.style.maxWidth = "220px";
      row.appendChild(ctl);
    } else {
      return null;
    }
    if(item.type === "toggle") row.appendChild(ctl);

    function paintLabels(){
      const name = item.title || item.label;
      const note = item.desc || item.description;
      const nm = labelOf(name);
      const nt = labelOf(note) || "";
      title.textContent = nm;
      title.appendChild(help);
      desc.textContent = nt;
      help.title = nt || nm;
      help.setAttribute("aria-label", nt || nm);
      // 数字 / 下拉 / 文本控件也要可读名称，读屏才知道这个输入是什么。
      if(ctl && (item.type === "toggle" || item.type === "number" || item.type === "select" || item.type === "text")) ctl.setAttribute("aria-label", nm);
    }
    function applyValue(v){
      if(item.type === "toggle"){
        const on = !!v;
        ctl.classList.toggle("on", on);
        ctl.setAttribute("aria-checked", on ? "true" : "false");
      } else {
        ctl.value = v == null ? "" : String(v);
      }
    }
    async function refresh(){
      try{
        // 可选可见性钩子：item.available(api) 返回 false 时隐藏该设置行。
        // 不定义 available 的设置项行为不变。
        if(typeof item.available === "function"){
          let shown = false;
          try{ shown = !!(await item.available(api)); }catch(e){ shown = false; }
          row.hidden = !shown;
          row.style.display = shown ? "" : "none";
          if(!shown) return;
        }
        const r = await item.get(api);
        const v = (r && typeof r === "object" && "value" in r) ? r.value : r;
        applyValue(v);
      }catch(e){ console.warn("[feature] setting get failed", item.id, e); }
    }
    let inflight = false;
    async function commit(v){
      if(inflight) return;
      inflight = true;
      try{
        const r = await item.set(v, api);
        if(r === false || (r && r.ok === false)) throw r;
        applyValue(r && typeof r === "object" && "value" in r ? r.value : v);
        if(typeof toast === "function") toast((currentLangCode === "en" ? "Saved" : "已保存"), false);
      }catch(e){
        if(typeof toast === "function") toast((e && (e.msg || e.message)) || (currentLangCode === "en" ? "Save failed" : "保存失败"), true);
        await refresh();
      }finally{ inflight = false; }
    }
    if(item.type === "toggle"){
      ctl.onclick = function(){ commit(!ctl.classList.contains("on")); };
    } else {
      ctl.onchange = function(){ commit(ctl.value); };
    }
    settingsItems.push({ item: item, row: row, paintLabels: paintLabels, refresh: refresh });
    paintLabels();
    refresh();
    return row;
  }

  // 设置页分区：启动台相关放在「通用」后面，其余工具按模块（剪贴板 / 日历 / 翻译 / 网速）各自成组。
  function settingsTargetFor(def){
    const id = def.id === "launcher" ? "setColLauncher" : "setColTools";
    let col = document.getElementById(id);
    if(col) return col;
    // 兼容预览页没有这些占位容器的情况：退回一个普通设置列
    const grid = document.querySelector("#settingsPage .settings-grid");
    if(!grid) return null;
    col = el("div", "settings-col tb-feature-settings");
    col.id = "featureSettingsCol";
    grid.appendChild(col);
    return col;
  }

  function ensureSettingGroup(def){
    if(settingGroups[def.id]) return settingGroups[def.id];
    const col = settingsTargetFor(def);
    if(!col) return null;
    const lbl = el("div", "set-group-label", labelOf(def.label) || def.id);
    const card = el("section", "set-card");
    col.appendChild(lbl);
    col.appendChild(card);
    settingGroups[def.id] = { labelEl: lbl, labelObj: def.label || def.id, card: card };
    return settingGroups[def.id];
  }

  function renderSettingsLanguage(){
    Object.keys(settingGroups).forEach(function(id){
      const g = settingGroups[id];
      g.labelEl.textContent = labelOf(g.labelObj) || id;
    });
  }

  function registerSetting(item, def){
    const g = ensureSettingGroup(def);
    if(!g || !item) return;
    if(settingsItems.some(function(x){ return x.item.id === item.id; })) return;
    const row = makeSettingRow(item);
    if(row) g.card.appendChild(row);
  }

  function refreshSettings(){
    settingsItems.forEach(function(x){ x.paintLabels(); x.refresh(); });
    renderSettingsLanguage();
  }

  function onSettingsOpen(){ refreshSettings(); }

  function register(def){
    if(!def || !def.id || modules[def.id]) return;
    if(currentMeta && currentMeta.id === def.id){
      if(!def.kind) def.kind = currentMeta.kind || "tool";
      if(!def.label) def.label = currentMeta.label;
    }
    if(!def.kind) def.kind = "tool";
    modules[def.id] = def;
    order.push(def.id);
    if(def.kind === "tab") addTopTab(def);
    else addTool(def);
    (def.settings || []).forEach(function(it){ registerSetting(it, def); });
    if(typeof def.onLanguage === "function"){ try{ def.onLanguage(currentLangCode); }catch(e){} }
  }

  function onLanguage(){
    const next = getLang();
    if(next === currentLangCode) return;
    currentLangCode = next;
    api.lang = currentLangCode;
    order.forEach(function(id){
      const d = modules[id];
      if(d.kind === "tab" && d.__tabBtn) d.__tabBtn.textContent = labelOf(d.label) || d.id;
      if(d.kind === "tool" && d.__nav){
        d.__nav.querySelector(".tb-nav-text").textContent = labelOf(d.label) || d.id;
        d.__nav.setAttribute("aria-label", labelOf(d.label) || d.id);
      }
      if(typeof d.onLanguage === "function"){ try{ d.onLanguage(currentLangCode); }catch(e){ console.error(e); } }
      try{
        const r = d.kind === "tab" ? d.__page : (paneEls[d.id] || d.__pane);
        if(r && window.TBQuiet) TBQuiet.apply(d.id, r);
      }catch(e){}
    });
    if(toolboxBtn) toolboxBtn.textContent = currentLangCode === "en" ? "Toolbox" : "工具箱";
    if(hotkeysNavEl){
      const hkName = currentLangCode === "en" ? "Shortcuts" : "快捷键设置";
      hotkeysNavEl.querySelector(".tb-nav-text").textContent = hkName;
      hotkeysNavEl.setAttribute("aria-label", hkName);
    }
    const hkTitle = document.getElementById("tbHotkeysTitle");
    if(hkTitle) hkTitle.textContent = currentLangCode === "en" ? "Keyboard shortcuts" : "快捷键设置";
    const hkNote = document.getElementById("tbHotkeysNote");
    if(hkNote) hkNote.textContent = currentLangCode === "en" ? "Click a key to change it · only changes the key" : "点键帽修改 · 只改键，不触发功能";
    const hkReset = document.getElementById("tbHotkeysReset");
    if(hkReset) hkReset.textContent = currentLangCode === "en" ? "Restore defaults" : "恢复默认";
    refreshHotkeys();
    settingsItems.forEach(function(x){ x.paintLabels(); });
    renderSettingsLanguage();
  }

  function onTabShown(which){
    if(currentLangCode !== getLang()) currentLangCode = getLang();
    const custom = modules[which] && modules[which].kind === "tab";
    const isToolbox = which === "toolbox";
    if(!custom && !isToolbox){
      hideCustomTabs();
      return;
    }
    if(custom){
      const d = modules[which];
      if(activeCustom !== which){
        hideCustomTabs();
        activeCustom = which;
      }
      // 模板 setTab() 先把目标页显示出来，这里 hideCustomTabs() 会再把所有自定义页藏一次；
      // 所以切到自定义页后必须重新把它显示出来，否则内容挂载了却整页不可见。
      if(d.__page) d.__page.style.display = "";
      if(!mounted[which]) mountModule(d, d.__page);
      if(typeof d.onShow === "function"){ try{ d.onShow(); }catch(e){ console.error(e); } }
      return;
    }
    // 工具箱
    if(activeCustom){ hideCustomTabs(); }
    refreshHotkeys();
    if(tbShowHotkeys){ showHotkeys(); return; }
    const tools = order.filter(function(id){ return modules[id].kind === "tool"; });
    if(!tools.length){
      toolboxContent.innerHTML = '<div class="tb-empty">暂无可用工具</div>';
      return;
    }
    const first = activeTool && modules[activeTool] ? activeTool : tools[0];
    showTool(first);
  }

  // ---------- 工具箱：快捷键（显示 / 点击录制 / 保存 / 恢复默认） ----------
  const hkState = { items: [], editing: "", loaded: false, busy: false, timer: 0, outside: null, launchOSConflict: false, launchOSChoice: "" };

  function hotkeyCall(action, params){
    return api.call(action, params || {}).catch(function(e){
      return (e && typeof e === "object") ? e : { ok: false, msg: String(e || "") };
    });
  }

  // 启动台 ⌥Space 与 LaunchOS 冲突的黄色提示：只有「启动台绑定 ⌥Space」且「LaunchOS 在运行」才显示。
  // 原生只报 launchOSConflict（runningApps 检测 + 当前绑定）；本函数再校一次绑定，便于离屏断言两种分支。
  function hotkeyConflictHint(items, conflict, en){
    if(!conflict) return "";
    const it = (items || []).filter(function(x){ return x.id === "launcher"; })[0];
    if(!it) return "";
    if(!(it.keyCode === 49 && it.modifiers === 2048)) return "";
    return en
      ? "⌥Space may be taken by LaunchOS. If the Launcher won't open, quit LaunchOS or change the shortcut here."
      : "⌥Space 可能被 LaunchOS 占用；若打不开启动台，请退出 LaunchOS 或在此改键";
  }
  try { window.__tbHotkeyConflictHint = hotkeyConflictHint; } catch(e) {}

  function paintHotkeyBar(){
    const list = document.getElementById("tbHotkeysList");
    if(!list) return;
    const en = currentLangCode === "en";
    const titleEl = document.getElementById("tbHotkeysTitle");
    const noteEl = document.getElementById("tbHotkeysNote");
    const reset = document.getElementById("tbHotkeysReset");
    const conflictEl = document.getElementById("tbHotkeysConflict");
    if(titleEl) titleEl.textContent = en ? "Shortcut settings" : "快捷键设置";
    if(noteEl) noteEl.textContent = en ? "Click a keycap to change it · edits keys only, never runs the tool" : "点键帽修改 · 只改键，不触发功能";
    // 单键字符热键靠「不拦截」的系统按键监听实现：未授予辅助功能时只在本应用内生效，且不会吞字。
    if(noteEl && hkState.items.some(function(it){ return it.needsAccessibility; }) && hkState.axTrusted === false){
      noteEl.textContent = en
        ? "Single-key shortcuts (other than F1–F20) need Accessibility to work in other apps; without it typing and editing keys are never swallowed (they still work in this app)."
        : "单键热键（F1–F20 除外）需要开启「辅助功能」才能在其他应用触发；未开启时不会吞字或吞编辑键，在本应用内仍可触发。";
    }
    if(reset) reset.textContent = en ? "Restore defaults" : "恢复默认";
    if(!hkState.items.length){
      list.innerHTML = '<span class="tb-hotkeys-note">' + (en ? "Loading shortcuts…" : "正在读取快捷键…") + '</span>';
      if(reset) reset.disabled = true;
      if(conflictEl) conflictEl.hidden = true;
      const foldEl0 = document.getElementById("tbHotkeysConflictKept");
      if(foldEl0) foldEl0.hidden = true;
      return;
    }
    list.innerHTML = "";
    hkState.items.forEach(function(it){
      const b = document.createElement("button");
      b.type = "button";
      b.className = "tb-hk" + (hkState.editing === it.id ? " editing" : "") + (it.active ? "" : " inactive");
      b.setAttribute("data-hkid", it.id);
      const nm = document.createElement("span");
      nm.className = "tb-hk-name";
      nm.textContent = it.name;
      const ky = document.createElement("span");
      ky.className = "tb-hk-keys";
      ky.textContent = hkState.editing === it.id
        ? (en ? "Press keys… Esc cancels" : "按下新快捷键… Esc 取消")
        : it.label;
      b.appendChild(nm); b.appendChild(ky);
      if(!it.active){
        const warn = document.createElement("span");
        warn.className = "tb-hk-warn";
        warn.textContent = en ? "not active" : "未生效";
        b.appendChild(warn);
        b.title = en ? "Taken by another app or the system. Retrying automatically; you can pick another combination." : "被其他应用或系统占用，正在自动重试；可以换一个组合键。";
      } else {
        b.title = en ? "Click to change this shortcut (does not run the tool)" : "点击修改快捷键（只会改键，不会触发功能）";
      }
      b.onclick = function(){ onHotkeyChipClick(it.id); };
      list.appendChild(b);
    });
    if(reset) reset.disabled = hkState.items.every(function(it){ return it.isDefault; });
    if(conflictEl){
      const hint = hotkeyConflictHint(hkState.items, hkState.launchOSConflict, en);
      // L-09 方案 A：点「保留」后不再显示一次性卡片（只在设置页保留折叠的静态提示）；绑定改回 ⌥Space 时原生清 choice，卡片再次出现。
      const kept = !!hint && hkState.launchOSChoice === "kept";
      renderHotkeyConflictCard(conflictEl, kept ? "" : hint, en);
      const foldEl = document.getElementById("tbHotkeysConflictKept");
      if(foldEl){
        foldEl.hidden = !kept;
        if(kept){
          const sumEl = document.getElementById("tbHotkeysConflictKeptSummary");
          const txtEl = document.getElementById("tbHotkeysConflictKeptText");
          if(sumEl) sumEl.textContent = en ? "LaunchOS shortcut conflict details" : "查看 ⌥Space 冲突说明";
          if(txtEl) txtEl.textContent = hint;
        }
      }
    }
  }

  // L-09 方案 A：冲突卡片正文沿用 hotkeyConflictHint 的「可能被 LaunchOS 占用」；两按钮：改用 ⌥⇧Space / 保留 ⌥Space。
  function renderHotkeyConflictCard(el, hint, en){
    if(!el) return;
    el.textContent = "";
    if(!hint){ el.hidden = true; return; }
    const body = document.createElement("div");
    body.className = "tb-hk-conflict-body";
    body.textContent = hint;
    const actions = document.createElement("div");
    actions.className = "tb-hk-conflict-actions";
    const useBtn = document.createElement("button");
    useBtn.type = "button";
    useBtn.id = "tbHotkeysUseAlt";
    useBtn.className = "tb-hk-conflict-btn primary";
    useBtn.textContent = en ? "Use ⌥⇧Space instead" : "改用 ⌥⇧Space";
    useBtn.onclick = function(){ useAlternativeHotkey(); };
    const keepBtn = document.createElement("button");
    keepBtn.type = "button";
    keepBtn.id = "tbHotkeysKeep";
    keepBtn.className = "tb-hk-conflict-btn";
    keepBtn.textContent = en ? "Keep ⌥Space" : "保留 ⌥Space";
    keepBtn.onclick = function(){ keepHotkeyConflict(); };
    actions.appendChild(useBtn); actions.appendChild(keepBtn);
    el.appendChild(body); el.appendChild(actions);
    el.hidden = false;
  }

  // 一次性选择：点「保留」写 kept（不再主动提示），不改任何绑定。
  async function keepHotkeyConflict(){
    if(hkState.busy) return;
    const en = currentLangCode === "en";
    hkState.busy = true;
    try{
      const r = await hotkeyCall("hotkeys.setLaunchOSChoice", { choice: "kept" });
      if(r && r.ok === true){
        hkState.launchOSChoice = "kept";
        paintHotkeyBar();
      } else if(typeof toast === "function"){
        toast((r && r.msg) || (en ? "Could not save your choice" : "选择未保存"), true);
      }
    } finally { hkState.busy = false; }
  }

  // 用户明确点「改用」才改键：走现有 hotkeys.set（原生内部注册 / 失败回滚旧绑定 / 成功才 save）。
  // 只有 ok==true 才写 choice=switched 并 toast 成功；失败提示原文、保留旧键、不写 choice。
  async function useAlternativeHotkey(){
    if(hkState.busy) return;
    const en = currentLangCode === "en";
    hkState.busy = true;
    try{
      const r = await hotkeyCall("hotkeys.set", { id: "launcher", keyCode: 49, modifiers: 2560 });
      if(!(r && r.ok === true)){
        await refreshHotkeys();
        if(typeof toast === "function") toast((r && r.msg) || (en ? "Could not set shortcut" : "快捷键未生效"), true);
        return;
      }
      const saved = await hotkeyCall("hotkeys.setLaunchOSChoice", { choice: "switched" });
      await refreshHotkeys();
      if(typeof toast === "function"){
        if(saved && saved.ok === true) toast(en ? "Now using ⌥⇧Space" : "已改用 ⌥⇧Space", false);
        else toast((saved && saved.msg) || (en ? "Shortcut changed, but the choice was not saved" : "快捷键已改，但选择未保存"), true);
      }
    } finally { hkState.busy = false; }
  }

  async function refreshHotkeys(){
    const list = document.getElementById("tbHotkeysList");
    if(!list) return;
    const r = await hotkeyCall("hotkeys.get");
    if(r && r.ok && Array.isArray(r.items)){
      hkState.items = r.items;
      hkState.axTrusted = r.axTrusted !== false;
      hkState.launchOSConflict = r.launchOSConflict === true;
      hkState.launchOSChoice = (r.launchOSChoice === "kept" || r.launchOSChoice === "switched") ? r.launchOSChoice : "";
      hkState.loaded = true;
      paintHotkeyBar();
    }
  }

  async function endHotkeyEdit(){
    if(!hkState.editing) return;
    hkState.editing = "";
    if(hkState.outside){ document.removeEventListener("pointerdown", hkState.outside, true); hkState.outside = null; }
    try { await hotkeyCall("hotkeys.resume"); await refreshHotkeys(); } catch(e) { paintHotkeyBar(); }
  }

  // 浏览器 KeyboardEvent.keyCode 与 macOS 虚拟键码不是一套编号（F2 在浏览器是 113，
  // 在 macOS 113 恰好是 F15；字母 J 是 74 而 macOS 是 38）。录制时按物理键位 e.code
  // 映射到 macOS 虚拟键码再交给原生注册与显示；e.code 缺失（合成事件）时按浏览器键码兜底。
  var MAC_KEYCODE = {
    KeyA:0, KeyS:1, KeyD:2, KeyF:3, KeyH:4, KeyG:5, KeyZ:6, KeyX:7, KeyC:8, KeyV:9,
    KeyB:11, KeyQ:12, KeyW:13, KeyE:14, KeyR:15, KeyY:16, KeyT:17,
    Digit1:18, Digit2:19, Digit3:20, Digit4:21, Digit6:22, Digit5:23, Equal:24,
    Digit9:25, Digit7:26, Minus:27, Digit8:28, Digit0:29, BracketRight:30,
    KeyO:31, KeyU:32, BracketLeft:33, KeyI:34, KeyP:35, Enter:36, KeyL:37, KeyJ:38,
    Quote:39, KeyK:40, Semicolon:41, Backslash:42, Comma:43, Slash:44, KeyN:45,
    KeyM:46, Period:47, Tab:48, Space:49, Backquote:50, Backspace:51, Escape:53,
    F1:122, F2:120, F3:99, F4:118, F5:96, F6:97, F7:98, F8:100, F9:101, F10:109,
    F11:103, F12:111, F13:105, F14:107, F15:113, F16:106, F17:64, F18:79, F19:80, F20:90,
    ArrowLeft:123, ArrowRight:124, ArrowDown:125, ArrowUp:126,
    Home:115, End:119, PageUp:116, PageDown:121, Delete:117,
    IntlBackslash:10
  };
  var WEB_KEYCODE_FALLBACK = {
    8:51, 9:48, 13:36, 27:53, 32:49, 37:123, 38:126, 39:124, 40:125,
    45:114, 46:117, 33:116, 34:121, 35:119, 36:115,
    186:41, 187:24, 188:43, 189:27, 190:47, 191:44, 192:50,
    219:33, 220:42, 221:30, 222:39
  };
  var MODIFIER_KEYS = { Shift:1, Control:1, Alt:1, Meta:1, OS:1, AltGraph:1, CapsLock:1, Fn:1 };
  function macKeyCodeOf(e){
    if(e.code && Object.prototype.hasOwnProperty.call(MAC_KEYCODE, e.code)) return MAC_KEYCODE[e.code];
    var kc = e.keyCode || 0;
    if(kc >= 65 && kc <= 90) return MAC_KEYCODE['Key' + String.fromCharCode(kc)];
    if(kc >= 48 && kc <= 57) return MAC_KEYCODE['Digit' + (kc - 48)];
    if(kc >= 112 && kc <= 123) return MAC_KEYCODE['F' + (kc - 111)];
    if(Object.prototype.hasOwnProperty.call(WEB_KEYCODE_FALLBACK, kc)) return WEB_KEYCODE_FALLBACK[kc];
    return -1;
  }

  function onHotkeyChipClick(id){
    if(hkState.busy) return;
    if(hkState.editing === id) return;
    if(hkState.editing) endHotkeyEdit();
    hkState.editing = id;
    paintHotkeyBar();
    try { api.call("hotkeys.pause"); } catch(e) {}
    hkState.outside = function(e){
      const t = e.target;
      if(t && t.closest && t.closest('.tb-hk[data-hkid="' + id + '"]')) return;
      endHotkeyEdit();
    };
    document.addEventListener("pointerdown", hkState.outside, true);
  }

  var hkResumeTimer = null;
  async function resumeHotkeysAfterRelease(){
    if(hkResumeTimer){ clearTimeout(hkResumeTimer); hkResumeTimer = null; }
    window.removeEventListener("keyup", resumeHotkeysAfterRelease, true);
    try { await hotkeyCall("hotkeys.resume"); await refreshHotkeys(); } catch(e) {}
  }
  // 录制期间全局热键是暂停的（编辑开始时 hotkeys.pause）。提交后等这次按键真正松开
  // 再恢复，否则刚保存的键（或旧键）会在同一次按键里立刻触发一次功能。
  function scheduleResumeHotkeys(){
    window.removeEventListener("keyup", resumeHotkeysAfterRelease, true);
    window.addEventListener("keyup", resumeHotkeysAfterRelease, true);
    if(hkResumeTimer) clearTimeout(hkResumeTimer);
    hkResumeTimer = setTimeout(resumeHotkeysAfterRelease, 450);
  }

  async function commitHotkey(id, keyCode, modifiers){
    if(hkState.busy) return;
    hkState.busy = true;
    try{
      // 编辑期间保持暂停：原生 setBinding 内部会临时注册新组合并校验，冲突/被占用则回滚旧绑定。
      const r = await hotkeyCall("hotkeys.set", { id: id, keyCode: keyCode, modifiers: modifiers });
      hkState.editing = "";
      if(hkState.outside){ document.removeEventListener("pointerdown", hkState.outside, true); hkState.outside = null; }
      await refreshHotkeys();
      scheduleResumeHotkeys();
      if(typeof toast === "function"){
        if(r && r.ok) toast((r && r.notice) || (currentLangCode === "en" ? "Shortcut saved" : "快捷键已保存"), false);
        else toast((r && r.msg) || (currentLangCode === "en" ? "Could not set shortcut" : "快捷键未生效"), true);
      }
    } finally { hkState.busy = false; }
  }

  async function resetHotkeys(){
    if(hkState.busy) return;
    hkState.busy = true;
    try{
      if(hkState.editing) endHotkeyEdit();
      await hotkeyCall("hotkeys.resume");
      const r = await hotkeyCall("hotkeys.reset");
      await refreshHotkeys();
      if(typeof toast === "function"){
        let m = currentLangCode === "en" ? "Default shortcuts restored" : "已恢复默认快捷键";
        if(r && r.failed && r.failed.length) m += (currentLangCode === "en" ? " · not active: " : " · 未生效：") + r.failed.join("、");
        toast(m, !!(r && r.failed && r.failed.length));
      }
    } finally { hkState.busy = false; }
  }

  document.addEventListener("keydown", function(e){
    if(!hkState.editing) return;
    e.preventDefault();
    e.stopPropagation();
    if(e.repeat) return;
    if(e.key === "Escape" || e.keyCode === 53){ endHotkeyEdit(); return; }
    // 只按下了修饰键：继续等主键（浏览器里修饰键的 keyCode 是 16/17/18/91，不是 macOS 的 54–63）
    if(MODIFIER_KEYS[e.key] || e.code === "ShiftLeft" || e.code === "ShiftRight" || e.code === "ControlLeft" || e.code === "ControlRight" || e.code === "AltLeft" || e.code === "AltRight" || e.code === "MetaLeft" || e.code === "MetaRight") return;
    const code = macKeyCodeOf(e);
    if(code < 0){
      if(typeof toast === "function") toast(currentLangCode === "en" ? "This key is not supported — press another key" : "这个按键暂不支持，请换一个键", true);
      return;
    }
    let mods = 0;
    if(e.ctrlKey) mods |= 4096;
    if(e.altKey) mods |= 2048;
    if(e.shiftKey) mods |= 512;
    if(e.metaKey) mods |= 256;
    // 用户可以只用一个键（如 F9、甚至单个字母）；不做修饰键强制——这是用户的选择。
    commitHotkey(hkState.editing, code, mods);
  }, true);

  window.addEventListener("blur", function(){ if(hkState.editing) endHotkeyEdit(); });
  document.addEventListener("visibilitychange", function(){ if(document.hidden && hkState.editing) endHotkeyEdit(); });
  window.addEventListener("pagehide", function(){ if(hkState.editing) endHotkeyEdit(); });

  window.TBFeatures = {
    register: register,
    api: api,
    modules: modules,
    order: order
  };
  window.TBHost = {
    tabIds: validTabIds,
    onTabShown: onTabShown,
    onLanguage: onLanguage,
    onSettingsOpen: onSettingsOpen,
    refreshSettings: refreshSettings,
    ready: function(){ return readyPromise; }
  };

  function injectCss(css, id){
    if(!css) return;
    const style = document.createElement("style");
    style.setAttribute("data-feature-style", id || "feature");
    style.textContent = css;
    (document.head || document.documentElement).appendChild(style);
  }

  async function boot(){
    if(booted) return;
    booted = true;
    currentLangCode = getLang();
    api.lang = currentLangCode;
    ensureHostCss();
    let cfg;
    try{
      cfg = await api.call("featureConfig", {});
    }catch(e){
      console.warn("[feature] featureConfig failed", e);
      resolveReady();
      return;
    }
    const list = (cfg && cfg.modules) || [];
    if(!Array.isArray(list) || !list.length){ resolveReady(); return; }
    list.forEach(function(m){
      if(m.css) injectCss(m.css, m.id);
    });
    list.forEach(function(m){
      if(!m.js) return;
      try{
        // 每个模块脚本独立执行；模块通过 TBFeatures.register 注册自身
        currentMeta = { id: m.id, kind: m.kind || "tool", label: m.label || m.id };
        (new Function(m.js))();
        currentMeta = null;
      }catch(err){
        console.error("[feature] script failed", m.id, err);
        try{ toast((currentLangCode === "en" ? "Module script failed to load: " : "模块脚本加载失败：") + m.id, true); }catch(e){}
      }
    });
    // 自定义页签的恢复交给模板：模板等 TBHost.ready() 后再按完整页签表恢复，
    // 避免它先按内置页签把自定义页打回「看板」。
    if(typeof settingsOpen === "function" && settingsOpen()) refreshSettings();
    resolveReady();
  }

  if(document.readyState === "loading"){
    document.addEventListener("DOMContentLoaded", boot);
  } else {
    setTimeout(boot, 0);
  }
})();
