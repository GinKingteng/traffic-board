/* 截图标注编辑器逻辑（无依赖，自包含，通过 captureBridge 与 Swift 通信） */
(function () {
  'use strict';

  var I18N = {
    appTitle: ['截图标注', 'Annotate Screenshot'],
    ocr: ['提取文字', 'Extract Text'],
    pin: ['钉在桌面', 'Pin to Desktop'],
    done: ['完成', 'Done'],
    save: ['保存', 'Save'],
    close: ['关闭', 'Close'],
    crop: ['裁剪', 'Crop'],
    long: ['长截图', 'Long capture'],
    rec: ['录屏', 'Record'],
    cropTip: ['裁剪：在画面上拖出要保留的区域', 'Crop: drag over the area to keep'],
    longTip: ['长截图：就地滚动当前页面，自动拼接成长图', 'Long capture: scroll the current page in place, then stitch it into a long image'],
    recTip: ['录屏：按当前选区开始录制（沿用录屏设置）', 'Record the selected area (uses your recorder settings)'],
    tool_select: ['选择', 'Select'],
    tool_pen: ['画笔', 'Pen'],
    tool_arrow: ['箭头', 'Arrow'],
    tool_rect: ['矩形', 'Rectangle'],
    tool_round: ['圆角矩形', 'Rounded Rect'],
    tool_ellipse: ['椭圆', 'Ellipse'],
    tool_number: ['序号', 'Number'],
    tool_text: ['文字', 'Text'],
    tool_highlight: ['高亮', 'Highlight'],
    tool_mosaic: ['马赛克', 'Mosaic'],
    tool_crop: ['裁剪', 'Crop'],
    undo: ['撤销', 'Undo'],
    redo: ['重做', 'Redo'],
    clear: ['清除', 'Clear'],
    colorLabel: ['颜色', 'Color'],
    widthLabel: ['线宽', 'Width'],
    hintDefault: ['拖动绘制；快捷键：⌘/Ctrl+Z 撤销 · ⇧⌘Z 重做 · Esc 取消当前操作', 'Drag to draw; shortcuts: Cmd/Ctrl+Z undo · Shift+Cmd+Z redo · Esc cancels'],
    ocrTitle: ['识别结果', 'Recognized Text'],
    ocrCopy: ['复制文字', 'Copy Text'],
    closePanel: ['关闭', 'Close'],
    ocrTip: ['识别当前画面的文字（本地 OCR）', 'Extract text from the current canvas (local OCR)'],
    trans: ['翻译', 'Translate'],
    transTitle: ['翻译结果', 'Translation'],
    transCopy: ['复制译文', 'Copy Translation'],
    transTarget: ['目标语言', 'Target language'],
    transShowSource: ['查看原文', 'Show original'],
    transShowResult: ['查看译文', 'Show translation'],
    ocrFailTitle: ['文字识别失败', 'Text recognition failed'],
    transFailTitle: ['翻译失败', 'Translation failed'],
    transTip: ['识别当前画面的文字并翻译（目标语言在工具箱 › 翻译里设置）', 'Extract text from the current canvas and translate it (set the target language in Toolbox › Translate)'],
    busyTrans: ['正在翻译…', 'Translating…'],
    copyTransDone: ['已复制译文', 'Translation copied'],
    pinTip: ['钉在桌面：钉在截图原来的位置，一直置顶，可拖动', 'Pin in place on top of the desktop; drag to move'],
    doneTip: ['完成：复制到剪贴板并关闭（回车；⌘/Ctrl+C 仅复制不关闭）', 'Done: copy to the clipboard and close (Return; Cmd/Ctrl+C copies without closing)'],
    saveTip: ['保存到保存目录（可在截图工具页设置；⌘/Ctrl+S）', 'Save to the save folder (configurable in Toolbox › Screenshot; Cmd/Ctrl+S)'],
    closeTip: ['关闭（取消，不保存）', 'Close (cancel, nothing saved)'],
    keepEditing: ['继续编辑', 'Keep Editing'],
    replaceTitle: ['还有标注没有保存', 'Unsaved annotations'],
    replaceText: ['打开新截图前，这些标注会丢失。要先保存吗？', 'These annotations will be lost if you open another screenshot. Save first?'],
    replaceSave: ['保存并替换', 'Save & Replace'],
    replaceDiscard: ['不保存并替换', 'Discard & Replace'],
    undoTip: ['撤销（⌘/Ctrl+Z）', 'Undo (Cmd/Ctrl+Z)'],
    redoTip: ['重做（⇧⌘/Ctrl+Shift+Z）', 'Redo (Shift+Cmd/Ctrl+Z)'],
    customColor: ['自定义颜色', 'Custom color'],
    busySave: ['保存中…', 'Saving…'],
    busyCopy: ['复制中…', 'Copying…'],
    busyPin: ['生成贴图中…', 'Creating pin…'],
    busyOcr: ['正在识别文字…', 'Recognizing text…'],
    busyExport: ['处理中…', 'Processing…'],
    toastFail: ['操作失败', 'Operation failed'],
    colorRed: ['红', 'Red'],
    colorOrange: ['橙', 'Orange'],
    colorYellow: ['黄', 'Yellow'],
    colorGreen: ['绿', 'Green'],
    colorBlue: ['蓝', 'Blue'],
    colorPurple: ['紫', 'Purple'],
    colorWhite: ['白', 'White'],
    colorBlack: ['黑', 'Black']
  };

  var COLORS = [
    { hex: '#ff3b30', key: 'colorRed' },
    { hex: '#ff9500', key: 'colorOrange' },
    { hex: '#ffcc00', key: 'colorYellow' },
    { hex: '#34c759', key: 'colorGreen' },
    { hex: '#2f6bff', key: 'colorBlue' },
    { hex: '#af52de', key: 'colorPurple' },
    { hex: '#ffffff', key: 'colorWhite' },
    { hex: '#111111', key: 'colorBlack' }
  ];
  var SVGNS = 'http://www.w3.org/2000/svg';
  var MAX_HISTORY = 80;
  // 上次用的颜色/线宽由原生记住（编辑器是 file:// 页面，localStorage 不持久）。
  function loadStylePrefs() {
    bridgeCall('capture.styleGet', {}).then(function (r) {
      if (!r || !r.ok) return;
      if (typeof r.color === 'string' && /^#[0-9a-f]{6}$/i.test(r.color)) { state.color = r.color; setColor(r.color); }
      var w = parseInt(r.width, 10);
      if (w >= 1 && w <= 16) { state.width = w; if (els.width) els.width.value = String(w); if (els.widthVal) els.widthVal.textContent = w + ' px'; updateInfo(); }
    }).catch(function () {});
  }
  function saveStylePrefs() {
    bridgeCall('capture.styleSet', { color: state.color, width: state.width }).catch(function () {});
  }

  var lang = 'zh';
  var els = {};
  var toastTimer = null;

  var state = {
    img: null,
    imgW: 0,
    imgH: 0,
    crop: { x: 0, y: 0, w: 0, h: 0 },
    shapes: [],
    tool: 'pen',
    color: '#ff3b30',
    width: 4,
    undo: [],
    redo: [],
    draft: null,
    cropDraft: null,
    selected: -1,
    move: null,
    dragging: false,
    pointerId: null,
    textEdit: null,
    id: '',
    path: '',
    name: '',
    displayScale: 1,
    ocrText: '',
    ocrLineCount: 0,
    ocrConfidence: 0,
    pending: new Map(),
    seq: 0,
    busyCount: 0,
    textBusy: false,
    showSource: false,
    inPlaceRect: null,
    replaceChoice: null,
    lastEditMetrics: null,
    lastCommitMetrics: null
  };

  function L(zh, en) { return lang === 'en' ? en : zh; }
  function T(key) {
    var v = I18N[key];
    if (!v) return key;
    return lang === 'en' ? (v[1] || v[0]) : v[0];
  }

  function $(id) { return document.getElementById(id); }

  function cacheEls() {
    els.app = $('edApp');
    els.meta = $('edMeta');
    els.stageWrap = $('edStageWrap');
    els.stage = $('edStage');
    els.canvas = $('edCanvas');
    els.svg = $('edSvg');
    els.textInput = $('edTextInput');
    els.tools = $('edTools');
    els.colors = $('edColors');
    els.colorPick = $('edColorPick');
    els.width = $('edWidth');
    els.widthVal = $('edWidthVal');
    els.info = $('edInfo');
    els.hint = $('edHint');
    els.ocrPanel = $('edOcrPanel');
    els.ocrText = $('edOcrText');
    els.ocrMeta = $('edOcrMeta');
    els.ocrError = $('edOcrError');
    els.ocrTitle = $('edOcrTitle');
    els.ocrCopyBtn = $('edOcrCopyBtn');
    els.ocrCloseBtn = $('edOcrCloseBtn');
    els.transBtn = $('edTransBtn');
    els.transBar = $('edTransBar');
    els.transLang = $('edTransLang');
    els.transToggle = $('edTransToggle');
    els.confirm = $('edConfirm');
    els.confirmSave = $('edConfirmSave');
    els.confirmDiscard = $('edConfirmDiscard');
    els.confirmCancel = $('edConfirmCancel');
    els.toolbar = document.querySelector('.ed-toolbar');
    els.actions = document.querySelector('.ed-actions');
    els.toast = $('edToast');
    els.busy = $('edBusy');
    els.busyText = $('edBusyText');
    els.undoBtn = $('edUndoBtn');
    els.redoBtn = $('edRedoBtn');
    els.clearBtn = $('edClearBtn');
    els.saveBtn = $('edSaveBtn');
    els.copyBtn = $('edCopyBtn');
    els.pinBtn = $('edPinBtn');
    els.ocrBtn = $('edOcrBtn');
    els.closeBtn = $('edCloseBtn');
    els.cropBtn = $('edCropBtn');
    els.longBtn = $('edLongBtn');
    els.recBtn = $('edRecBtn');
  }

  /* ---------- 原生桥接 ---------- */

  function bridgeCall(action, params) {
    return new Promise(function (resolve) {
      var handlers = window.webkit && window.webkit.messageHandlers;
      if (!handlers || !handlers.captureBridge) {
        resolve({ ok: false, msg: 'native bridge unavailable' });
        return;
      }
      var id = ++state.seq;
      state.pending.set(id, resolve);
      try {
        handlers.captureBridge.postMessage({ id: id, action: action, params: params || {} });
      } catch (e) {
        state.pending.delete(id);
        resolve({ ok: false, msg: String((e && e.message) || e) });
      }
    });
  }

  window.__captureReply = function (id, b64) {
    var resolve = state.pending.get(id);
    if (!resolve) return;
    state.pending.delete(id);
    var data = { ok: false, msg: 'bad reply' };
    try {
      var bin = atob(b64 || '');
      var bytes = new Uint8Array(bin.length);
      for (var i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
      data = JSON.parse(new TextDecoder('utf-8').decode(bytes));
    } catch (e) {
      data = { ok: false, msg: 'bad reply' };
    }
    resolve(data || { ok: false, msg: 'bad reply' });
  };

  /* ---------- 通用工具 ---------- */

  function normRect(x1, y1, x2, y2) {
    return {
      x: Math.min(x1, x2),
      y: Math.min(y1, y2),
      w: Math.abs(x2 - x1),
      h: Math.abs(y2 - y1)
    };
  }

  function hexToRgba(hex, a) {
    var h = String(hex || '#ff3b30').replace('#', '');
    if (h.length === 3) h = h[0] + h[0] + h[1] + h[1] + h[2] + h[2];
    var n = parseInt(h, 16);
    if (isNaN(n)) return 'rgba(255,59,48,' + a + ')';
    return 'rgba(' + ((n >> 16) & 255) + ',' + ((n >> 8) & 255) + ',' + (n & 255) + ',' + a + ')';
  }

  function makeCanvas(w, h) {
    var c = document.createElement('canvas');
    c.width = Math.max(1, w);
    c.height = Math.max(1, h);
    return c;
  }

  function roundRectPath(ctx, x, y, w, h, r) {
    var rr = Math.max(0, Math.min(r, Math.abs(w) / 2, Math.abs(h) / 2));
    ctx.beginPath();
    ctx.moveTo(x + rr, y);
    ctx.lineTo(x + w - rr, y);
    ctx.quadraticCurveTo(x + w, y, x + w, y + rr);
    ctx.lineTo(x + w, y + h - rr);
    ctx.quadraticCurveTo(x + w, y + h, x + w - rr, y + h);
    ctx.lineTo(x + rr, y + h);
    ctx.quadraticCurveTo(x, y + h, x, y + h - rr);
    ctx.lineTo(x, y + rr);
    ctx.quadraticCurveTo(x, y, x + rr, y);
    ctx.closePath();
  }

  function arrowGeometry(s) {
    var dx = s.x2 - s.x1, dy = s.y2 - s.y1;
    var len = Math.sqrt(dx * dx + dy * dy);
    var head = Math.max(12 * annK(), s.width * annK() * 4.2);
    var ang = Math.atan2(dy, dx);
    var a1 = ang + Math.PI - 0.42;
    var a2 = ang + Math.PI + 0.42;
    return {
      len: len,
      head: head,
      ang: ang,
      lineX: s.x2 - Math.cos(ang) * head * 0.55,
      lineY: s.y2 - Math.sin(ang) * head * 0.55,
      h1x: s.x2 + Math.cos(a1) * head,
      h1y: s.y2 + Math.sin(a1) * head,
      h2x: s.x2 + Math.cos(a2) * head,
      h2y: s.y2 + Math.sin(a2) * head
    };
  }

  /* ---------- 绘制 ---------- */

  // 标注尺寸按屏幕逻辑像素算：编辑区把大图缩小显示时，4px 线宽要乘回去，
  // 否则 4K 截图上会缩成 1px 发丝（参考截图工具的线宽是屏幕 pt）。displayScale 变化（窗口缩放、in-place）自动跟随。
  function annK() {
    var d = state.displayScale || 1;
    return Math.max(1, Math.min(6, 1 / d));
  }

  // 文字标注的字体：编辑框（textarea）与画布（canvas）必须使用同一字体/字重。
  function textFont(px) {
    return '600 ' + px + 'px -apple-system, "PingFang SC", "Helvetica Neue", Arial, sans-serif';
  }

  // 与 CSS line-height 行盒一致的首行基线偏移：半行距 + 字体 ascent。
  // fontBoundingBox* 与 CSS 使用的字体度量一致（WebKit 支持；拿不到时退回经验值）。
  function textBaselineOffset(ctx, px, lh) {
    var asc = (typeof ctx.fontBoundingBoxAscent === 'number' && isFinite(ctx.fontBoundingBoxAscent)) ? ctx.fontBoundingBoxAscent : px * 0.8;
    var desc = (typeof ctx.fontBoundingBoxDescent === 'number' && isFinite(ctx.fontBoundingBoxDescent)) ? ctx.fontBoundingBoxDescent : px * 0.2;
    return (lh - (asc + desc)) / 2 + asc;
  }

  // 「提交后写进图像的字号/行高」与「提交后在屏幕上显示的字号/行高」。
  // 编辑框 textarea 的 CSS font-size/line-height 必须用这里的 screen 值（而不是旧代码的 size*displayScale）：
  // 大图被缩小显示（displayScale<1，含 Retina 就地编辑 0.5）时，画布文字按 annK() 放大后再被舞台缩放，
  // 屏幕上的字号始终是逻辑 size；旧代码把编辑框也乘了 displayScale，打的字看起来小一半/更多。
  function textScreenMetrics(size) {
    var k = annK();
    var d = state.displayScale || 1;
    var imageFontPx = (size || 28) * k;
    var imageLh = Math.round(imageFontPx * 1.32);
    return { imageFontPx: imageFontPx, imageLineHeightPx: imageLh,
             screenFontPx: imageFontPx * d, screenLineHeightPx: imageLh * d };
  }

  // 软换行：按 wrapWidth（图像像素）在当前字体下贪心折行；硬换行 \n 保留。
  // 编辑框（textarea）的宽度按显示缩放换算成图像像素后就是 wrapWidth；textarea 用
  // word-break:break-all / line-break:anywhere（见 editor.css），与这里的逐字符折行一致。
  function softWrapText(ctx, text, fontPx, wrapWidth) {
    ctx.save();
    ctx.font = textFont(fontPx);
    var hard = String(text == null ? '' : text).split('\n');
    var out = [];
    var W = Number(wrapWidth) || 0;
    for (var h = 0; h < hard.length; h++) {
      var line = hard[h];
      if (!W || ctx.measureText(line).width <= W) { out.push(line); continue; }
      var chars = Array.from(line);
      var cur = '';
      for (var i = 0; i < chars.length; i++) {
        var next = cur + chars[i];
        if (cur && ctx.measureText(next).width > W) { out.push(cur); cur = chars[i]; }
        else cur = next;
      }
      out.push(cur);
    }
    ctx.restore();
    return out;
  }

  function drawShape(ctx, s) {
    var W = ctx.canvas.width, H = ctx.canvas.height;
    ctx.save();
    ctx.lineJoin = 'round';
    ctx.lineCap = 'round';
    try {
      switch (s.type) {
        case 'pen': {
          if (!s.pts || s.pts.length < 2) break;
          ctx.strokeStyle = s.color;
          ctx.lineWidth = s.width * annK();
          ctx.beginPath();
          ctx.moveTo(s.pts[0].x, s.pts[0].y);
          for (var i = 1; i < s.pts.length - 1; i++) {
            var mx = (s.pts[i].x + s.pts[i + 1].x) / 2;
            var my = (s.pts[i].y + s.pts[i + 1].y) / 2;
            ctx.quadraticCurveTo(s.pts[i].x, s.pts[i].y, mx, my);
          }
          var last = s.pts[s.pts.length - 1];
          ctx.lineTo(last.x, last.y);
          ctx.stroke();
          break;
        }
        case 'arrow': {
          var g = arrowGeometry(s);
          if (g.len < 1) break;
          ctx.strokeStyle = s.color;
          ctx.fillStyle = s.color;
          ctx.lineWidth = s.width * annK();
          ctx.beginPath();
          ctx.moveTo(s.x1, s.y1);
          ctx.lineTo(g.lineX, g.lineY);
          ctx.stroke();
          ctx.beginPath();
          ctx.moveTo(s.x2, s.y2);
          ctx.lineTo(g.h1x, g.h1y);
          ctx.lineTo(g.h2x, g.h2y);
          ctx.closePath();
          ctx.fill();
          break;
        }
        case 'rect': {
          var r = normRect(s.x1, s.y1, s.x2, s.y2);
          ctx.strokeStyle = s.color;
          ctx.lineWidth = s.width * annK();
          ctx.strokeRect(r.x, r.y, r.w, r.h);
          break;
        }
        case 'roundRect': {
          var r2 = normRect(s.x1, s.y1, s.x2, s.y2);
          if (r2.w < 0.5 || r2.h < 0.5) break;
          ctx.strokeStyle = s.color;
          ctx.lineWidth = s.width * annK();
          roundRectPath(ctx, r2.x, r2.y, r2.w, r2.h, Math.min(r2.w, r2.h) * 0.18);
          ctx.stroke();
          break;
        }
        case 'ellipse': {
          var r3 = normRect(s.x1, s.y1, s.x2, s.y2);
          ctx.strokeStyle = s.color;
          ctx.lineWidth = s.width * annK();
          ctx.beginPath();
          ctx.ellipse(r3.x + r3.w / 2, r3.y + r3.h / 2, Math.max(0.5, r3.w / 2), Math.max(0.5, r3.h / 2), 0, 0, Math.PI * 2);
          ctx.stroke();
          break;
        }
        case 'number': {
          var radius = (s.radius || 18) * annK();
          ctx.fillStyle = s.color;
          ctx.beginPath();
          ctx.arc(s.x, s.y, radius, 0, Math.PI * 2);
          ctx.fill();
          ctx.strokeStyle = 'rgba(255,255,255,0.92)';
          ctx.lineWidth = Math.max(1.5, radius * 0.12);
          ctx.stroke();
          ctx.fillStyle = '#ffffff';
          ctx.font = '700 ' + Math.round(radius * 1.2) + 'px -apple-system, "PingFang SC", "Helvetica Neue", Arial, sans-serif';
          ctx.textAlign = 'center';
          ctx.textBaseline = 'middle';
          ctx.fillText(String(s.n), s.x, s.y + radius * 0.06);
          break;
        }
        case 'text': {
          var size = (s.size || 28) * annK();
          var lh = Math.round(size * 1.32);
          ctx.fillStyle = s.color;
          ctx.font = textFont(size);
          ctx.textAlign = 'left';
          ctx.textBaseline = 'alphabetic';
          ctx.shadowColor = L('rgba(0,0,0,0.42)', 'rgba(0,0,0,0.42)');
          ctx.shadowBlur = Math.max(2, size * 0.12);
          ctx.shadowOffsetY = 1;
          var baseOff = textBaselineOffset(ctx, size, lh);
          // 提交时记录的 wrap（图像像素）= 编辑框当前屏幕宽度按显示缩放换算；超出就软换行，
          // 与 textarea 里的折行一致；没有 wrap（旧形状/程序构造）按硬换行画。
          var lines = softWrapText(ctx, s.text, size, s.wrap || 0);
          for (var k = 0; k < lines.length; k++) ctx.fillText(lines[k], s.x, s.y + k * lh + baseOff);
          break;
        }
        case 'highlight': {
          var r4 = normRect(s.x1, s.y1, s.x2, s.y2);
          ctx.fillStyle = hexToRgba(s.color, 0.32);
          ctx.fillRect(r4.x, r4.y, r4.w, r4.h);
          break;
        }
        case 'mosaic': {
          var r5 = normRect(s.x1, s.y1, s.x2, s.y2);
          var x0 = Math.max(0, Math.floor(r5.x)), y0 = Math.max(0, Math.floor(r5.y));
          var x1 = Math.min(W, Math.ceil(r5.x + r5.w)), y1 = Math.min(H, Math.ceil(r5.y + r5.h));
          var rw = x1 - x0, rh = y1 - y0;
          if (rw < 2 || rh < 2) break;
          var block = Math.max(8, Math.round(10 * annK()));
          var tw = Math.max(1, Math.round(rw / block));
          var th = Math.max(1, Math.round(rh / block));
          var tmp = makeCanvas(tw, th);
          var tctx = tmp.getContext('2d');
          tctx.imageSmoothingEnabled = true;
          tctx.imageSmoothingQuality = 'high';
          tctx.drawImage(ctx.canvas, x0, y0, rw, rh, 0, 0, tw, th);
          ctx.imageSmoothingEnabled = false;
          ctx.drawImage(tmp, 0, 0, tw, th, x0, y0, rw, rh);
          ctx.imageSmoothingEnabled = true;
          break;
        }
        default:
          break;
      }
    } catch (e) { /* 绘制失败不应中断整体流程 */ }
    ctx.restore();
  }

  function canvasSize() {
    return { w: Math.max(1, Math.round(state.crop.w)), h: Math.max(1, Math.round(state.crop.h)) };
  }

  function render() {
    if (!state.img) return;
    var size = canvasSize();
    var W = size.w, H = size.h;
    var c = els.canvas;
    if (c.width !== W) c.width = W;
    if (c.height !== H) c.height = H;
    var ctx = c.getContext('2d');
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    ctx.clearRect(0, 0, W, H);
    ctx.imageSmoothingEnabled = true;
    ctx.imageSmoothingQuality = 'high';
    ctx.drawImage(state.img, state.crop.x, state.crop.y, state.crop.w, state.crop.h, 0, 0, W, H);
    for (var i = 0; i < state.shapes.length; i++) drawShape(ctx, state.shapes[i]);
    els.svg.setAttribute('viewBox', '0 0 ' + W + ' ' + H);
    drawOverlay();
    updateInfo();
  }

  function composePNG() {
    var size = canvasSize();
    var W = size.w, H = size.h;
    var out = makeCanvas(W, H);
    var ctx = out.getContext('2d');
    ctx.imageSmoothingEnabled = true;
    ctx.imageSmoothingQuality = 'high';
    ctx.drawImage(state.img, state.crop.x, state.crop.y, state.crop.w, state.crop.h, 0, 0, W, H);
    for (var i = 0; i < state.shapes.length; i++) drawShape(ctx, state.shapes[i]);
    return out.toDataURL('image/png');
  }

  /* ---------- SVG 预览层 ---------- */

  function svgEl(tag, attrs) {
    var el = document.createElementNS(SVGNS, tag);
    if (attrs) {
      for (var k in attrs) {
        if (Object.prototype.hasOwnProperty.call(attrs, k)) el.setAttribute(k, String(attrs[k]));
      }
    }
    return el;
  }

  function buildDraftPreview(s) {
    var out = [];
    var color = s.color || '#ff3b30';
    var sw = Math.max(1, (s.width || 4) * annK());
    if (s.type === 'pen') {
      var pts = (s.pts || []).map(function (p) { return p.x.toFixed(1) + ',' + p.y.toFixed(1); }).join(' ');
      out.push(svgEl('polyline', { points: pts, fill: 'none', stroke: color, 'stroke-width': sw, 'stroke-linecap': 'round', 'stroke-linejoin': 'round' }));
    } else if (s.type === 'arrow') {
      var g = arrowGeometry(s);
      if (g.len >= 1) {
        out.push(svgEl('line', { x1: s.x1, y1: s.y1, x2: g.lineX, y2: g.lineY, stroke: color, 'stroke-width': sw, 'stroke-linecap': 'round' }));
        out.push(svgEl('polygon', { points: s.x2 + ',' + s.y2 + ' ' + g.h1x + ',' + g.h1y + ' ' + g.h2x + ',' + g.h2y, fill: color }));
      }
    } else if (s.type === 'rect') {
      var r = normRect(s.x1, s.y1, s.x2, s.y2);
      out.push(svgEl('rect', { x: r.x, y: r.y, width: r.w, height: r.h, fill: 'none', stroke: color, 'stroke-width': sw }));
    } else if (s.type === 'roundRect') {
      var r2 = normRect(s.x1, s.y1, s.x2, s.y2);
      var rr = Math.min(r2.w, r2.h) * 0.18;
      out.push(svgEl('rect', { x: r2.x, y: r2.y, width: r2.w, height: r2.h, rx: rr, ry: rr, fill: 'none', stroke: color, 'stroke-width': sw }));
    } else if (s.type === 'ellipse') {
      var r3 = normRect(s.x1, s.y1, s.x2, s.y2);
      out.push(svgEl('ellipse', { cx: r3.x + r3.w / 2, cy: r3.y + r3.h / 2, rx: Math.max(0.5, r3.w / 2), ry: Math.max(0.5, r3.h / 2), fill: 'none', stroke: color, 'stroke-width': sw }));
    } else if (s.type === 'highlight') {
      var r4 = normRect(s.x1, s.y1, s.x2, s.y2);
      out.push(svgEl('rect', { x: r4.x, y: r4.y, width: r4.w, height: r4.h, fill: color, 'fill-opacity': 0.32 }));
    } else if (s.type === 'mosaic') {
      var r5 = normRect(s.x1, s.y1, s.x2, s.y2);
      out.push(svgEl('rect', { x: r5.x, y: r5.y, width: r5.w, height: r5.h, fill: 'rgba(20,28,48,0.25)', stroke: color, 'stroke-width': 2, 'stroke-dasharray': '8 6' }));
    } else if (s.type === 'number') {
      out.push(svgEl('circle', { cx: s.x, cy: s.y, r: s.radius * annK(), fill: color, stroke: 'rgba(255,255,255,0.92)', 'stroke-width': Math.max(1.5, s.radius * annK() * 0.12) }));
      var t = svgEl('text', { x: s.x, y: s.y + s.radius * annK() * 0.06, fill: '#fff', 'font-size': Math.round(s.radius * annK() * 1.2), 'font-weight': 700, 'text-anchor': 'middle', 'dominant-baseline': 'central' });
      t.textContent = String(s.n);
      out.push(t);
    }
    return out;
  }

  // 选中的标注：按形状算一个包围框，用来命中与画选择框
  function shapeBBox(s) {
    var k = annK();
    var pad = ((s.width || 4) * k / 2) + 2 * k;
    if (s.type === 'pen') {
      var pts = s.pts || []; if (!pts.length) return { x: 0, y: 0, w: 0, h: 0 };
      var minx = 1e9, miny = 1e9, maxx = -1e9, maxy = -1e9;
      for (var i = 0; i < pts.length; i++) { minx = Math.min(minx, pts[i].x); maxx = Math.max(maxx, pts[i].x); miny = Math.min(miny, pts[i].y); maxy = Math.max(maxy, pts[i].y); }
      return { x: minx - pad, y: miny - pad, w: maxx - minx + pad * 2, h: maxy - miny + pad * 2 };
    }
    if (s.type === 'arrow') {
      var ax = Math.min(s.x1, s.x2) - pad, ay = Math.min(s.y1, s.y2) - pad;
      return { x: ax, y: ay, w: Math.abs(s.x2 - s.x1) + pad * 2, h: Math.abs(s.y2 - s.y1) + pad * 2 };
    }
    if (s.type === 'number') {
      var rr = (s.radius || 18) * k + pad;
      return { x: s.x - rr, y: s.y - rr, w: rr * 2, h: rr * 2 };
    }
    if (s.type === 'text') {
      var size = (s.size || 28) * k;
      var ctx = els.canvas ? els.canvas.getContext('2d') : null;
      var lines = ctx ? softWrapText(ctx, s.text, size, s.wrap || 0) : String(s.text || '').split('\n');
      var wmax = 0;
      if (ctx) {
        ctx.save(); ctx.font = textFont(size);
        for (var k = 0; k < lines.length; k++) wmax = Math.max(wmax, ctx.measureText(lines[k]).width);
        ctx.restore();
      } else wmax = size * (lines[0] || '').length;
      var lhT = Math.round(size * 1.32);
      return { x: s.x - 3, y: s.y - 4, w: wmax + 6, h: lines.length * lhT + 8 };
    }
    var r = normRect(s.x1, s.y1, s.x2, s.y2);
    return { x: r.x - pad, y: r.y - pad, w: r.w + pad * 2, h: r.h + pad * 2 };
  }

  function drawOverlay() {
    var svg = els.svg;
    while (svg.firstChild) svg.removeChild(svg.firstChild);
    if (state.cropDraft) {
      var cd = state.cropDraft;
      var r = normRect(cd.x1, cd.y1, cd.x2, cd.y2);
      svg.appendChild(svgEl('rect', { x: r.x, y: r.y, width: r.w, height: r.h, fill: 'rgba(79,110,247,0.10)', stroke: '#4f6ef7', 'stroke-width': 1.5, 'stroke-dasharray': '6 4', 'vector-effect': 'non-scaling-stroke' }));
      var label = svgEl('text', { x: r.x + 8, y: Math.max(16, r.y + 18), fill: '#fff', 'font-size': 13, 'font-weight': 600, 'paint-order': 'stroke', stroke: 'rgba(20,28,48,0.75)', 'stroke-width': 3 });
      label.textContent = Math.round(r.w) + ' × ' + Math.round(r.h);
      svg.appendChild(label);
    }
    if (state.draft) {
      var nodes = buildDraftPreview(state.draft);
      for (var i = 0; i < nodes.length; i++) svg.appendChild(nodes[i]);
    }
    if (state.selected >= 0 && state.selected < state.shapes.length) {
      var sb = shapeBBox(state.shapes[state.selected]);
      svg.appendChild(svgEl('rect', { x: sb.x, y: sb.y, width: sb.w, height: sb.h, fill: 'none', stroke: '#4f6ef7', 'stroke-width': 1.5, 'stroke-dasharray': '6 4', 'pointer-events': 'none' }));
    }
  }

  /* ---------- 舞台尺寸与信息 ---------- */

  function fitStage() {
    if (!state.img) return;
    var W = state.crop.w, H = state.crop.h;
    if (state.inPlace && state.inPlaceScale > 0) {
      state.displayScale = state.inPlaceScale;
      els.stage.style.width = Math.max(1, Math.round(W * state.displayScale)) + 'px';
      els.stage.style.height = Math.max(1, Math.round(H * state.displayScale)) + 'px';
      updateInfo();
      return;
    }
    var availW = Math.max(200, els.stageWrap.clientWidth - 48);
    var availH = Math.max(150, els.stageWrap.clientHeight - 48);
    var scale = Math.min(availW / W, availH / H, 2.5);
    if (!isFinite(scale) || scale <= 0) scale = 1;
    state.displayScale = scale;
    els.stage.style.width = Math.max(1, Math.round(W * scale)) + 'px';
    els.stage.style.height = Math.max(1, Math.round(H * scale)) + 'px';
    updateInfo();
  }

  function updateInfo() {
    if (!state.img) { els.info.textContent = ''; return; }
    if (state.cropDraft) {
      var r = normRect(state.cropDraft.x1, state.cropDraft.y1, state.cropDraft.x2, state.cropDraft.y2);
      els.info.textContent = L('裁剪区域：', 'Crop area: ') + Math.round(r.w) + ' × ' + Math.round(r.h) + ' px';
      return;
    }
    var W = canvasSize().w, H = canvasSize().h;
    els.info.textContent = W + ' × ' + H + ' px  ·  ' + T('tool_' + state.tool) + '  ·  ' + String(state.color).toUpperCase() + '  ·  ' + L('线宽 ', 'Width ') + state.width + ' px';
  }

  /* ---------- 撤销 / 重做 ---------- */

  function snapshot() {
    return {
      shapes: JSON.parse(JSON.stringify(state.shapes)),
      crop: { x: state.crop.x, y: state.crop.y, w: state.crop.w, h: state.crop.h }
    };
  }

  function updateHistoryButtons() {
    els.undoBtn.disabled = state.undo.length === 0;
    els.redoBtn.disabled = state.redo.length === 0;
    els.clearBtn.disabled = state.shapes.length === 0;
  }

  function pushUndo() {
    state.undo.push(snapshot());
    state.modified = true;
    if (state.undo.length > MAX_HISTORY) state.undo.shift();
    state.redo = [];
    updateHistoryButtons();
  }

  function applySnapshot(s) {
    state.shapes = JSON.parse(JSON.stringify(s.shapes));
    state.crop = { x: s.crop.x, y: s.crop.y, w: s.crop.w, h: s.crop.h };
    state.selected = -1; state.move = null;
    abortTextEdit();
    state.draft = null;
    state.cropDraft = null;
    fitStage();
    render();
    updateHistoryButtons();
  }

  function doUndo() {
    if (!state.undo.length) return;
    state.redo.push(snapshot());
    applySnapshot(state.undo.pop());
    state.modified = true;
    updateHistoryButtons();
  }

  function doRedo() {
    if (!state.redo.length) return;
    state.undo.push(snapshot());
    state.modified = true;
    applySnapshot(state.redo.pop());
    updateHistoryButtons();
  }

  function clearAll() {
    if (!state.shapes.length) return;
    pushUndo();
    state.shapes = [];
    render();
    updateHistoryButtons();
  }

  function nextNumber() {
    var max = 0;
    for (var i = 0; i < state.shapes.length; i++) {
      var s = state.shapes[i];
      if (s.type === 'number' && typeof s.n === 'number' && s.n > max) max = s.n;
    }
    return max + 1;
  }

  /* ---------- 指针交互 ---------- */

  function stagePoint(ev) {
    var r = els.stage.getBoundingClientRect();
    var W = state.crop.w, H = state.crop.h;
    var x = (ev.clientX - r.left) / Math.max(1, r.width) * W;
    var y = (ev.clientY - r.top) / Math.max(1, r.height) * H;
    return { x: Math.max(0, Math.min(W, x)), y: Math.max(0, Math.min(H, y)) };
  }

  function onPointerDown(ev) {
    if (ev.button !== 0 || !state.img || state.dragging) return;
    if (state.textEdit) {
      /* 点画布时先提交正在输入的文字 */
      commitTextEdit();
    }
    if (state.tool === 'select') {
      ev.preventDefault();
      var sp = stagePoint(ev), hit = -1;
      for (var si = state.shapes.length - 1; si >= 0; si--) {
        var bb = shapeBBox(state.shapes[si]);
        if (sp.x >= bb.x && sp.x <= bb.x + bb.w && sp.y >= bb.y && sp.y <= bb.y + bb.h) { hit = si; break; }
      }
      state.selected = hit;
      if (hit >= 0) {
        state.dragging = true; state.pointerId = ev.pointerId;
        try { els.svg.setPointerCapture(ev.pointerId); } catch (e) { /* ignore */ }
        state.move = { idx: hit, start: sp, orig: JSON.parse(JSON.stringify(state.shapes[hit])), pushed: false };
      }
      updateInfo(); drawOverlay();
      return;
    }
    if (state.tool === 'text') {
      ev.preventDefault();
      beginTextEdit(stagePoint(ev));
      return;
    }
    ev.preventDefault();
    var p = stagePoint(ev);
    state.dragging = true;
    state.pointerId = ev.pointerId;
    try { els.svg.setPointerCapture(ev.pointerId); } catch (e) { /* ignore */ }
    var base = { color: state.color, width: state.width };
    var W = state.crop.w;
    switch (state.tool) {
      case 'pen':
        state.draft = { type: 'pen', pts: [p], color: base.color, width: base.width };
        break;
      case 'number':
        state.draft = {
          type: 'number', x: p.x, y: p.y, n: nextNumber(), color: state.color,
          radius: Math.max(14, Math.round(Math.max(16, Math.min(40, W / 46)) + state.width * 1.4))
        };
        break;
      case 'crop':
        state.cropDraft = { x1: p.x, y1: p.y, x2: p.x, y2: p.y };
        break;
      case 'arrow':
      case 'rect':
      case 'roundRect':
      case 'ellipse':
      case 'highlight':
      case 'mosaic':
        state.draft = { type: state.tool, x1: p.x, y1: p.y, x2: p.x, y2: p.y, color: base.color, width: base.width };
        break;
      default:
        state.dragging = false;
        state.pointerId = null;
        try { els.svg.releasePointerCapture(ev.pointerId); } catch (e) { /* ignore */ }
        break;
    }
    updateInfo();
    drawOverlay();
  }

  function onPointerMove(ev) {
    if (!state.dragging) return;
    if (state.pointerId !== null && ev.pointerId !== state.pointerId) return;
    var p = stagePoint(ev);
    if (state.tool === 'select' && state.move) {
      var mv = state.move, dx = p.x - mv.start.x, dy = p.y - mv.start.y;
      if (!mv.pushed) { if (Math.abs(dx) < 2 && Math.abs(dy) < 2) return; pushUndo(); mv.pushed = true; }
      var sh = state.shapes[mv.idx]; if (!sh) return;
      var o = mv.orig;
      if (o.pts) { sh.pts = o.pts.map(function (q) { return { x: q.x + dx, y: q.y + dy }; }); }
      if (o.x1 !== undefined && o.x2 !== undefined) { sh.x1 = o.x1 + dx; sh.y1 = o.y1 + dy; sh.x2 = o.x2 + dx; sh.y2 = o.y2 + dy; }
      if (o.x !== undefined) { sh.x = o.x + dx; if (o.y !== undefined) sh.y = o.y + dy; }
      render();
      return;
    }
    if (state.tool === 'crop' && state.cropDraft) {
      state.cropDraft.x2 = p.x;
      state.cropDraft.y2 = p.y;
    } else if (state.draft) {
      if (state.draft.type === 'pen') {
        var pts = state.draft.pts;
        var last = pts[pts.length - 1];
        if (!last || Math.hypot(p.x - last.x, p.y - last.y) >= 1.2) pts.push(p);
      } else if (state.draft.type === 'number') {
        /* 序号位置固定 */
      } else {
        state.draft.x2 = p.x;
        state.draft.y2 = p.y;
      }
    }
    updateInfo();
    drawOverlay();
  }

  function onPointerUp(ev) {
    if (!state.dragging) return;
    if (state.pointerId !== null && ev.pointerId !== state.pointerId) return;
    state.dragging = false;
    state.pointerId = null;
    try { els.svg.releasePointerCapture(ev.pointerId); } catch (e) { /* ignore */ }
    if (state.tool === 'select' && state.move) { state.move = null; render(); return; }
    if (state.tool === 'crop' && state.cropDraft) {
      var r = normRect(state.cropDraft.x1, state.cropDraft.y1, state.cropDraft.x2, state.cropDraft.y2);
      state.cropDraft = null;
      if (r.w >= 24 && r.h >= 24) applyCrop(r);
      else drawOverlay();
      updateInfo();
      return;
    }
    var d = state.draft;
    state.draft = null;
    if (d) commitDraft(d);
    drawOverlay();
  }

  function cancelDraft() {
    if (!state.dragging && !state.draft && !state.cropDraft) return;
    state.dragging = false;
    if (state.pointerId !== null) {
      try { els.svg.releasePointerCapture(state.pointerId); } catch (e) { /* ignore */ }
      state.pointerId = null;
    }
    state.draft = null;
    state.cropDraft = null;
    updateInfo();
    drawOverlay();
  }

  function commitDraft(d) {
    if (d.type === 'pen') {
      if (!d.pts || d.pts.length < 2) return;
      pushUndo();
      state.shapes.push(d);
      render();
    } else if (d.type === 'number') {
      pushUndo();
      state.shapes.push(d);
      render();
    } else if (d.type === 'arrow') {
      if (Math.hypot(d.x2 - d.x1, d.y2 - d.y1) < 6) return;
      pushUndo();
      state.shapes.push(d);
      render();
    } else {
      var r = normRect(d.x1, d.y1, d.x2, d.y2);
      if (r.w < 4 || r.h < 4) return;
      pushUndo();
      state.shapes.push(d);
      render();
    }
  }

  function applyCrop(r) {
    var c = state.crop;
    var x = Math.max(0, Math.min(c.w, r.x));
    var y = Math.max(0, Math.min(c.h, r.y));
    var x2 = Math.max(0, Math.min(c.w, r.x + r.w));
    var y2 = Math.max(0, Math.min(c.h, r.y + r.h));
    var w = Math.round(x2 - x), h = Math.round(y2 - y);
    if (w < 16 || h < 16) return;
    pushUndo();
    state.shapes.forEach(function (s) {
      if (s.type === 'pen') {
        (s.pts || []).forEach(function (p) { p.x -= x; p.y -= y; });
      } else if (s.type === 'number' || s.type === 'text') {
        s.x -= x; s.y -= y;
      } else {
        s.x1 -= x; s.y1 -= y; s.x2 -= x; s.y2 -= y;
      }
    });
    state.crop = { x: c.x + x, y: c.y + y, w: w, h: h };
    fitStage();
    render();
    updateHistoryButtons();
  }

  /* ---------- 文字输入 ---------- */

  function beginTextEdit(p) {
    abortTextEdit();
    var W = state.crop.w;
    var size = Math.max(18, Math.round(Math.max(18, Math.min(48, W / 40))) + (state.width - 4) * 2);
    var ta = els.textInput;
    ta.value = '';
    ta.style.color = state.color;
    var dispScale = state.displayScale || 1;
    var stageW = els.stage.clientWidth || 1;
    var stageH = els.stage.clientHeight || 1;
    var left = p.x / W * stageW;
    var top = p.y / state.crop.h * stageH;
    // WYSIWYG：编辑框字号/行高 = 提交后画布文字在屏幕上实际渲染的像素（见 textScreenMetrics）。
    var sm = textScreenMetrics(size);
    ta.style.fontSize = sm.screenFontPx + 'px';
    ta.style.lineHeight = sm.screenLineHeightPx + 'px';
    ta.style.left = Math.max(0, Math.min(stageW - 60, left)) + 'px';
    ta.style.top = Math.max(0, Math.min(stageH - 20, top)) + 'px';
    ta.style.width = Math.max(140, Math.min(420, stageW - left - 8)) + 'px';
    ta.style.height = sm.screenLineHeightPx + 'px';
    ta.hidden = false;
    // 编辑框当前内容宽度（屏幕 px）换算成图像像素：与绘制时同一坐标系（crop 坐标）。
    var wrapImg = stageW > 0 ? ta.clientWidth * W / stageW : 0;
    state.textEdit = { x: p.x, y: p.y, size: size, color: state.color, wrap: wrapImg };
    autoGrowTextarea();
    state.lastEditMetrics = readTextareaMetrics();
    setTimeout(function () { try { ta.focus(); } catch (e) { /* ignore */ } }, 0);
  }

  function abortTextEdit() {
    var ta = els.textInput;
    state.textEdit = null;
    if (!ta.hidden) { ta.hidden = true; ta.value = ''; }
  }

  function commitTextEdit() {
    var te = state.textEdit;
    if (!te) return;
    var ta = els.textInput;
    var text = String(ta.value || '').replace(/\s+$/, '');
    state.textEdit = null;
    ta.hidden = true;
    ta.value = '';
    if (text) {
      pushUndo();
      var shape = { type: 'text', x: te.x, y: te.y, text: text, color: te.color, size: te.size, wrap: te.wrap || 0 };
      state.shapes.push(shape);
      var sm = textScreenMetrics(te.size);
      var cctx = els.canvas.getContext('2d');
      var wrapped = softWrapText(cctx, text, sm.imageFontPx, shape.wrap);
      // F6：softWrapText 内部 save()/restore() 会把 ctx.font 恢复成默认（10px）；量宽度前必须重设字体
      cctx.font = textFont(sm.imageFontPx);
      var maxW = 0;
      for (var wi = 0; wi < wrapped.length; wi++) maxW = Math.max(maxW, cctx.measureText(wrapped[wi]).width);
      state.lastCommitMetrics = { logicalSize: te.size, displayScale: (state.displayScale || 1), annK: annK(),
        imageFontPx: sm.imageFontPx, imageLineHeightPx: sm.imageLineHeightPx,
        screenFontPx: sm.screenFontPx, screenLineHeightPx: sm.screenLineHeightPx,
        lines: wrapped.length, wrap: shape.wrap,
        maxLineWidthImagePx: maxW, maxLineWidthScreenPx: maxW * (state.displayScale || 1),
        heightScreenPx: wrapped.length * sm.screenLineHeightPx };
      render();
    }
  }

  function autoGrowTextarea() {
    var ta = els.textInput;
    var lh = parseFloat(ta.style.lineHeight || '18') || 18;
    ta.style.height = 'auto';
    ta.style.height = Math.max(lh, Math.min(12 * lh, ta.scrollHeight || lh)) + 'px';
  }

  // 自检/离屏断言用：编辑框计算样式 vs 提交后画布文字在屏幕上应渲染的字号/行高/位置。
  function readTextareaMetrics() {
    var ta = els.textInput;
    var cs = window.getComputedStyle(ta);
    var num = function (v) { var n = parseFloat(v); return isFinite(n) ? n : 0; };
    var te = state.textEdit;
    var sm = te ? textScreenMetrics(te.size) : null;
    var out = {
      editing: !!te,
      displayScale: state.displayScale || 1,
      annK: annK(),
      logicalSize: te ? te.size : 0,
      renderFontImagePx: sm ? sm.imageFontPx : 0,
      renderFontScreenPx: sm ? sm.screenFontPx : 0,
      renderLineHeightScreenPx: sm ? sm.screenLineHeightPx : 0,
      textareaFontPx: num(cs.fontSize),
      textareaLineHeightPx: num(cs.lineHeight),
      textareaPaddingLeft: num(cs.paddingLeft),
      textareaPaddingTop: num(cs.paddingTop),
      textareaBorderLeft: num(cs.borderLeftWidth),
      textareaBorderTop: num(cs.borderTopWidth),
      textareaLeft: num(cs.left),
      textareaTop: num(cs.top),
      expectedLeft: te ? te.x / state.crop.w * (els.stage.clientWidth || 1) : 0,
      expectedTop: te ? te.y / state.crop.h * (els.stage.clientHeight || 1) : 0,
      textareaWidthScreen: te ? ta.clientWidth : 0,
      wrapImagePx: te ? (te.wrap || 0) : 0,
      softLines: 0,
      visualLines: 0,
      maxSoftLineWidthImagePx: 0,
      maxSoftLineWidthScreen: 0,
      contentHeightPx: te ? (ta.scrollHeight || 0) : 0
    };
    if (te) {
      var mc = els.canvas.getContext('2d');
      var wr = softWrapText(mc, ta.value, te.size * annK(), te.wrap || 0);
      mc.font = textFont(te.size * annK());
      var mw = 0;
      for (var mi = 0; mi < wr.length; mi++) mw = Math.max(mw, mc.measureText(wr[mi]).width);
      out.softLines = wr.length;
      out.maxSoftLineWidthImagePx = mw;
      out.maxSoftLineWidthScreen = mw * (state.displayScale || 1);
      out.visualLines = Math.round((ta.scrollHeight || 0) / Math.max(1, num(cs.lineHeight)));
    }
    return out;
  }

  // 自检/离屏：最近一条文字形状的 size / wrap / 折行行数与屏幕外接尺寸（提交、重绘后都能读）。
  function lastTextShapeSummary() {
    for (var i = state.shapes.length - 1; i >= 0; i--) {
      var sh = state.shapes[i];
      if (sh.type !== 'text') continue;
      var c = els.canvas.getContext('2d');
      var px = (sh.size || 28) * annK();
      var d = state.displayScale || 1;
      var wrapped = softWrapText(c, sh.text, px, sh.wrap || 0);
      c.font = textFont(px);
      var mw = 0;
      for (var j = 0; j < wrapped.length; j++) mw = Math.max(mw, c.measureText(wrapped[j]).width);
      return { size: sh.size, wrap: sh.wrap || 0, lines: wrapped.length,
               maxLineWidthImagePx: mw, maxLineWidthScreenPx: mw * d,
               displayScale: d, screenFontPx: px * d,
               screenLineHeightPx: Math.round(px * 1.32) * d,
               heightScreenPx: wrapped.length * Math.round(px * 1.32) * d };
    }
    return null;
  }

  window.__captureTextWysiwyg = function () {
    return JSON.stringify({
      edit: state.lastEditMetrics || null,
      commit: state.lastCommitMetrics || null,
      editingNow: state.textEdit ? readTextareaMetrics() : null,
      displayScale: state.displayScale || 1,
      annK: annK(),
      shape: lastTextShapeSummary()
    });
  };

  /* ---------- 忙 / 提示 ---------- */

  function showBusy(text) {
    state.busyCount += 1;
    els.busyText.textContent = text || T('busyExport');
    els.busy.hidden = false;
  }

  function hideBusy() {
    state.busyCount = Math.max(0, state.busyCount - 1);
    if (state.busyCount === 0) els.busy.hidden = true;
  }

  // OCR / 翻译是只读操作，不该拿全屏遮罩把结果面板和标注一起盖住：
  // 只在按钮上转圈 + 禁用这两个按钮；面板开着时在面板标题行显示进度。
  function setTextBusy(busy, text) {
    state.textBusy = !!busy;
    [els.ocrBtn, els.transBtn].forEach(function (b) {
      if (!b) return;
      b.disabled = !!busy;
      b.classList.toggle('is-busy', !!busy);
    });
    if (els.transLang) els.transLang.disabled = !!busy;
    if (!els.ocrPanel.hidden) {
      if (busy) els.ocrMeta.textContent = text || T('busyOcr');
      else applyPanelModeLabels();
    }
  }

  function toast(msg, bad) {
    var t = els.toast;
    window.__lastToast = { text: String(msg || ''), bad: !!bad };
    t.textContent = msg || '';
    t.className = 'ed-toast' + (bad ? ' bad' : '');
    t.hidden = false;
    if (toastTimer) clearTimeout(toastTimer);
    toastTimer = setTimeout(function () { t.hidden = true; }, bad ? 4000 : 2600);
  }

  /* ---------- 语言 ---------- */

  function applyLang() {
    try { document.documentElement.lang = lang === 'en' ? 'en' : 'zh-CN'; } catch (e) { /* ignore */ }
    var all = els.app.querySelectorAll('[data-t]');
    for (var i = 0; i < all.length; i++) all[i].textContent = T(all[i].getAttribute('data-t'));
    // 确认框若正开着（替换新图的三选一），按当前模式重刷文案，避免被通用 data-t 覆盖回关闭模式。
    if (els.confirm && els.confirm.hidden === false) applyReplaceLabels();
    var titled = els.app.querySelectorAll('[data-t-title]');
    for (var j = 0; j < titled.length; j++) titled[j].title = T(titled[j].getAttribute('data-t-title'));
    var sw = els.colors.querySelectorAll('.ed-swatch');
    for (var k = 0; k < sw.length; k++) {
      var key = sw[k].getAttribute('data-key');
      if (key) { sw[k].title = T(key); sw[k].setAttribute('aria-label', T(key)); }
    }
    document.title = T('appTitle');
    // 两个文本域没有可见 label：行内文字标注输入、识别结果文本，随界面语言设可读名称。
    if (els.textInput) els.textInput.setAttribute('aria-label', T('tool_text'));
    if (els.ocrText) els.ocrText.setAttribute('aria-label', T('ocrTitle'));
    updateInfo();
    if (!els.ocrPanel.hidden) applyPanelModeLabels();
  }

  /* ---------- 图片载入 ---------- */

  function loadImage(obj) {
    if (!obj || !obj.dataURL) { toast(L('缺少图片数据', 'Missing image data'), true); return; }
    showBusy(L('正在载入图片…', 'Loading image…'));
    abortTextEdit();
    var im = new Image();
    im.onload = function () {
      state.img = im;
      state.imgW = im.naturalWidth || im.width || 1;
      state.imgH = im.naturalHeight || im.height || 1;
      state.crop = { x: 0, y: 0, w: state.imgW, h: state.imgH };
      state.shapes = [];
      state.undo = [];
      state.redo = [];
      state.draft = null;
      state.cropDraft = null;
      state.dragging = false;
      state.pointerId = null;
      state.textEdit = null;
      state.id = obj.id || '';
      state.path = obj.path || '';
      state.name = obj.name || '';
      state.ocrText = '';
      state.ocrLineCount = 0;
      state.ocrConfidence = 0;
      state.translatedText = '';
      state.transMeta = '';
      state.transLang = '';
      state.panelMode = 'ocr';
      state.modified = false;
      state.tool = 'pen';
      hideOcrPanel();
      els.meta.textContent = L('原图：', 'Source: ') + (state.name || L('截图', 'Screenshot'));
      updateActiveTool();
      fitStage();
      render();
      updateHistoryButtons();
      hideBusy();
    };
    im.onerror = function () {
      hideBusy();
      toast(L('图片载入失败', 'Failed to load image'), true);
    };
    im.src = obj.dataURL;
  }

  window.__captureSetImage = function (obj) {
    if (!obj || !obj.dataURL) return;
    if (obj.lang === 'en' || obj.lang === 'zh') {
      lang = obj.lang;
      applyLang();
    }
    loadImage(obj);
  };

  /* ---------- 调色板与工具 ---------- */

  function buildColors() {
    COLORS.forEach(function (c) {
      var b = document.createElement('button');
      b.type = 'button';
      b.className = 'ed-swatch';
      b.setAttribute('data-color', c.hex);
      b.setAttribute('data-key', c.key);
      b.style.background = c.hex;
      b.addEventListener('click', function () { setColor(c.hex); saveStylePrefs(); });
      els.colors.appendChild(b);
    });
    setColor(state.color);
  }

  function setColor(hex) {
    state.color = hex;
    els.colorPick.value = /^#[0-9a-f]{6}$/i.test(hex) ? hex : '#ff3b30';
    var sw = els.colors.querySelectorAll('.ed-swatch');
    for (var i = 0; i < sw.length; i++) {
      sw[i].classList.toggle('active', sw[i].getAttribute('data-color').toLowerCase() === String(hex).toLowerCase());
    }
    updateInfo();
  }

  function updateActiveTool() {
    var btns = els.tools.querySelectorAll('[data-tool]');
    for (var i = 0; i < btns.length; i++) {
      btns[i].classList.toggle('active', btns[i].getAttribute('data-tool') === state.tool);
    }
    els.svg.style.cursor = state.tool === 'text' ? 'text' : 'crosshair';
    els.textInput.style.cursor = 'text';
  }

  function setTool(tool) {
    if (!I18N['tool_' + tool]) return;
    if (state.textEdit) commitTextEdit();
    cancelDraft();
    state.tool = tool;
    state.selected = -1; state.move = null;
    updateActiveTool();
    updateInfo();
  }

  /* ---------- 动作 ---------- */

  function composeOrWarn() {
    if (state.textEdit) commitTextEdit();
    try {
      return composePNG();
    } catch (e) {
      toast(L('导出失败：图片过大', 'Export failed: image is too large'), true);
      return null;
    }
  }

  function doSave() {
    if (!state.img || state.busyCount > 0) return Promise.resolve({ ok: false, cancel: true });
    var dataURL = composeOrWarn();
    if (!dataURL) return Promise.resolve({ ok: false, cancel: true });
    var params = { dataURL: dataURL, name: state.name || '', source: 'edit' };
    if (state.id) params.id = state.id;
    showBusy(T('busySave'));
    return bridgeCall('capture.saveImage', params).then(function (res) {
      hideBusy();
      if (res && res.ok) {
        if (res.id) state.id = res.id;
        if (res.historyPath) state.path = res.historyPath;
        state.modified = false;
        toast(L('已保存：', 'Saved: ') + (res.path || ''));
      } else if (res && res.cancelled) {
        toast(L('已取消保存', 'Save cancelled'));
      } else {
        toast((res && res.msg) || T('toastFail'), true);
      }
      return res || { ok: false };
    }, function () {
      hideBusy();
      toast(T('toastFail'), true);
      return { ok: false };
    });
  }

  function doCopy() {
    if (!state.img || state.busyCount > 0) return;
    var dataURL = composeOrWarn();
    if (!dataURL) return;
    showBusy(T('busyCopy'));
    bridgeCall('capture.copyImage', { dataURL: dataURL }).then(function (res) {
      hideBusy();
      if (res && res.ok) toast(L('已复制到剪贴板', 'Copied to clipboard'));
      else toast((res && res.msg) || T('toastFail'), true);
    });
  }

  // 完成（主操作）：合成 → 写剪贴板 PNG → 关闭编辑器。不弹确认、不弹 NSSavePanel。
  // 设置「完成时同时保存一份文件」开启时，原生同时自动保存到保存目录（自动命名、不弹面板）。
  function doDone() {
    if (!state.img || state.busyCount > 0) return;
    var dataURL = composeOrWarn();
    if (!dataURL) return;
    var params = { dataURL: dataURL, name: state.name || '', source: 'edit' };
    if (state.id) params.id = state.id;
    showBusy(T('busyCopy'));
    bridgeCall('capture.doneImage', params).then(function (res) {
      hideBusy();
      if (res && res.ok) {
        var msg;
        if (res.saveError) {
          // 「完成时同时保存」失败：剪贴板已复制，但文件没存成 → 不关闭编辑器，显示可见的错误提示，
          // 让用户重试「完成/保存」或主动关闭（以前 320ms 后就关窗，错误 toast 看不到）。
          state.modified = true;
          msg = L('已复制到剪贴板，但保存文件失败：', 'Copied to clipboard, but saving the file failed: ') + res.saveError + L('。可重试或直接关闭。', '. Retry or close.');
          window.__lastDoneToast = msg;
          toast(msg, true);
          return;
        }
        state.modified = false;
        if (res.savedPath) msg = L('已复制（已保存到 ', 'Copied (saved to ') + res.savedPath + L('）', ')');
        else msg = L('已复制到剪贴板', 'Copied to clipboard');
        window.__lastDoneToast = msg;
        toast(msg);
        setTimeout(function () { doClose(); }, 320);
      } else {
        toast((res && res.msg) || T('toastFail'), true);
      }
    }, function () { hideBusy(); toast(T('toastFail'), true); });
  }

  // 当前保留的屏幕区域（Cocoa 坐标，左下原点）：就地选区 + 可能做过的裁剪。
  function currentScreenRect() {
    if (!state.inPlace || !state.inPlaceRect) return null;
    var r = state.inPlaceRect, s = state.inPlaceScale || 1;
    var w = state.crop.w * s, h = state.crop.h * s;
    var x = r[0] + state.crop.x * s;
    var y = r[1] + r[3] - state.crop.y * s - h;
    return [x, y, w, h];
  }

  function doLongFromEditor() {
    if (!state.inPlace || !state.inPlaceRect || state.busyCount > 0) return;
    if (state.textEdit) commitTextEdit();
    bridgeCall('capture.longFromEditor', { rect: currentScreenRect() || state.inPlaceRect }).then(function (res) {
      if (res && res.ok === false) toast((res.msg) || T('toastFail'), true);
    }).catch(function () {});
  }

  function doRecordFromEditor() {
    if (!state.inPlace || !state.inPlaceRect || state.busyCount > 0) return;
    if (state.textEdit) commitTextEdit();
    showBusy(L('正在开始录屏…', 'Starting recording…'));
    bridgeCall('capture.recordFromEditor', { rect: currentScreenRect() || state.inPlaceRect }).then(function (res) {
      hideBusy();
      if (res && res.ok === false) toast((res.msg) || T('toastFail'), true);
    }).catch(function () { hideBusy(); });
  }

  function doPin() {
    if (!state.img || state.busyCount > 0) return;
    var dataURL = composeOrWarn();
    if (!dataURL) return;
    var params = { dataURL: dataURL, name: state.name || '' };
    if (state.id) params.id = state.id;
    if (state.inPlace && state.inPlaceRect) params.rect = currentScreenRect() || state.inPlaceRect;
    showBusy(T('busyPin'));
    bridgeCall('capture.pin', params).then(function (res) {
      hideBusy();
      if (res && res.ok) {
        // 就地编辑：点一下「钉在桌面」= 钉在截图原位并置顶，编辑界面随即收起。
        if (state.inPlace) { state.modified = false; doClose(); return; }
        toast(L('已钉在桌面（拖动移动，右键更多操作）', 'Pinned on top (drag to move; right-click for more)'));
      } else {
        toast((res && res.msg) || T('toastFail'), true);
      }
    });
  }

  function requestOcr() {
    if (!state.img || state.busyCount > 0 || state.textBusy) return Promise.resolve({ ok: false, cancel: true });
    var dataURL = composeOrWarn();
    if (!dataURL) return Promise.resolve({ ok: false, cancel: true });
    clearOcrError();
    setTextBusy(true, T('busyOcr'));
    return bridgeCall('capture.ocr', { dataURL: dataURL }).then(function (res) {
      setTextBusy(false);
      if (res && res.ok) { clearOcrError(); showOcr(res); }
      else showOcrError('ocr', (res && res.msg) || T('toastFail'));
      return res || { ok: false, msg: T('toastFail') };
    }, function () {
      setTextBusy(false);
      showOcrError('ocr', T('toastFail'));
      return { ok: false, msg: T('toastFail') };
    });
  }

  function doOcr() {
    requestOcr().then(function (res) {
      if (res && res.cancel) return;
      if (res && res.ok) {
        if (!res.text) toast(L('未识别到文字', 'No text recognized'), true);
        else toast(L('识别完成：共 ', 'Recognized ') + (res.lineCount || 0) + L(' 行', ' lines'));
      } else {
        toast((res && res.msg) || L('OCR 失败', 'OCR failed'), true);
      }
    });
  }

  // 一键翻译：先识别当前画面文字，再交给翻译模块（目标语言取翻译设置里的默认目标）。
  function doTranslate() {
    if (!state.img || state.busyCount > 0 || state.textBusy) return;
    requestOcr().then(function (res) {
      if (!res || res.cancel) return;
      if (!res.ok) { toast((res.msg) || L('OCR 失败', 'OCR failed'), true); return; }
      if (!state.ocrText) { toast(L('未识别到文字，无法翻译', 'No text recognized; nothing to translate'), true); return; }
      clearOcrError();
      setTextBusy(true, T('busyTrans'));
      var req = { text: state.ocrText, from: 'auto' }; if (state.transLang) req.to = state.transLang;
      bridgeCall('capture.translate', req).then(function (tr) {
        setTextBusy(false);
        if (tr && tr.ok) { clearOcrError(); showTranslation(tr); }
        else {
          var tm = (tr && tr.msg) || L('翻译失败，请检查网络后重试', 'Translation failed; check your network and retry');
          showOcrError('translate', tm);
          toast(tm, true);
        }
      }, function () {
        setTextBusy(false);
        var tm = L('翻译失败，请检查网络后重试', 'Translation failed; check your network and retry');
        showOcrError('translate', tm);
        toast(tm, true);
      });
    });
  }

  function applyPanelModeLabels() {
    if (state.textBusy) return;
    if (state.panelMode === 'translate') {
      if (els.ocrTitle) els.ocrTitle.textContent = T('transTitle');
      els.ocrCopyBtn.textContent = T('transCopy');
      els.ocrMeta.textContent = state.transMeta || '';
      els.ocrCopyBtn.disabled = !state.translatedText;
    } else {
      if (els.ocrTitle) els.ocrTitle.textContent = T('ocrTitle');
      els.ocrCopyBtn.textContent = T('ocrCopy');
      els.ocrMeta.textContent = state.ocrLineCount + L(' 行 · 平均置信度 ', ' lines · avg confidence ') + Math.round(state.ocrConfidence * 100) + '%';
      els.ocrCopyBtn.disabled = !state.ocrText;
    }
    applyTransToggle();
  }

  function showOcr(res) {
    clearOcrError();
    state.panelMode = 'ocr';
    state.ocrText = res.text || '';
    state.ocrLineCount = res.lineCount || 0;
    state.ocrConfidence = typeof res.confidence === 'number' ? res.confidence : 0;
    state.translatedText = '';
    state.transMeta = '';
    state.showSource = false;
    els.ocrText.value = state.ocrText;
    if (els.transBar) els.transBar.hidden = true;
    els.ocrPanel.hidden = false;
    applyPanelModeLabels();
  }

  var TRANS_LANGS = [
    ['zh-CN', '简体中文', 'Simplified Chinese'],
    ['zh-TW', '繁體中文', 'Traditional Chinese'],
    ['en', '英语', 'English'],
    ['ja', '日语', 'Japanese'],
    ['ko', '韩语', 'Korean'],
    ['fr', '法语', 'French'],
    ['de', '德语', 'German'],
    ['es', '西班牙语', 'Spanish'],
    ['ru', '俄语', 'Russian'],
    ['pt', '葡萄牙语', 'Portuguese'],
    ['it', '意大利语', 'Italian'],
    ['ar', '阿拉伯语', 'Arabic'],
    ['th', '泰语', 'Thai'],
    ['vi', '越南语', 'Vietnamese']
  ];
  function ensureTransLangOptions() {
    if (!els.transLang || els.transLang.options.length) return;
    TRANS_LANGS.forEach(function (x) {
      var o = document.createElement('option');
      o.value = x[0]; o.textContent = L(x[1], x[2]);
      els.transLang.appendChild(o);
    });
  }

  function showTranslation(res) {
    clearOcrError();
    state.panelMode = 'translate';
    state.translatedText = (res && res.text) || '';
    var from = (res && (res.detected || res.from)) || '';
    var to = (res && res.to) || '';
    state.transMeta = (from && to) ? (from + ' → ' + to) : (to || from);
    state.showSource = false;
    els.ocrText.value = state.translatedText;
    if (res && res.to) state.transLang = res.to;
    ensureTransLangOptions();
    if (els.transLang && state.transLang) els.transLang.value = state.transLang;
    if (els.transBar) els.transBar.hidden = false;
    els.ocrPanel.hidden = false;
    applyTransToggle();
    applyPanelModeLabels();
  }

  // 翻译完成后再切回看 OCR 原文（只读文本，不重新识别/翻译）。
  function applyTransToggle() {
    if (!els.transToggle) return;
    var showingSource = state.panelMode === 'translate' && state.showSource;
    els.transToggle.textContent = showingSource ? T('transShowResult') : T('transShowSource');
    els.transToggle.setAttribute('aria-pressed', showingSource ? 'true' : 'false');
    els.transToggle.hidden = state.panelMode !== 'translate' || !state.translatedText;
  }
  function toggleTransSource() {
    if (state.panelMode !== 'translate' || !state.translatedText) return;
    state.showSource = !state.showSource;
    els.ocrText.value = state.showSource ? state.ocrText : state.translatedText;
    els.ocrText.scrollTop = 0;
    applyTransToggle();
  }

  // 失败信息常驻显示在结果面板里（role=alert），不再只靠 4 秒 toast；重试/新结果时清除。
  function clearOcrError() {
    if (els.ocrError) els.ocrError.hidden = true;
  }
  function showOcrError(kind, msg) {
    if (!els.ocrError) return;
    var title = kind === 'translate' ? T('transFailTitle') : T('ocrFailTitle');
    els.ocrError.textContent = title + '：' + (msg || T('toastFail'));
    els.ocrError.hidden = false;
    if (els.ocrPanel.hidden) {
      // 首次 OCR 就失败时也要让用户看到原因：打开结果面板，显示空文本 + 错误条，可直接重试。
      state.panelMode = 'ocr';
      state.showSource = false;
      els.ocrText.value = state.ocrText || '';
      if (els.transBar) els.transBar.hidden = true;
      if (els.ocrTitle) els.ocrTitle.textContent = T('ocrTitle');
      els.ocrCopyBtn.textContent = T('ocrCopy');
      els.ocrMeta.textContent = '';
      els.ocrCopyBtn.disabled = !state.ocrText;
      if (els.transToggle) els.transToggle.hidden = true;
      els.ocrPanel.hidden = false;
    }
  }

  function hideOcrPanel() {
    els.ocrPanel.hidden = true;
    clearOcrError();
  }

  function copyOcrText() {
    var translated = state.panelMode === 'translate';
    var text = translated ? state.translatedText : state.ocrText;
    if (!text) return;
    bridgeCall('capture.copyText', { text: text }).then(function (res) {
      if (res && res.ok) toast(translated ? T('copyTransDone') : L('已复制文字', 'Text copied'));
      else toast((res && res.msg) || T('toastFail'), true);
    });
  }

  function closeEditorNow() {
    bridgeCall('capture.closeEditor', {}).then(function (res) {
      if (!res || !res.ok) {
        try { window.close(); } catch (e) { /* ignore */ }
      }
    });
  }

  function hideCloseConfirm() {
    if (state.replaceChoice) {
      // 直接收起确认框（Esc / 点空白）等同「继续编辑」：替换请求得到取消结果。
      var r = state.replaceChoice;
      state.replaceChoice = null;
      r('cancel');
    }
    if (els.confirm) els.confirm.hidden = true;
  }

  // 替换确认文案（只有这一种确认；关闭/红叉/⌘W/Esc/点选区外都直接丢弃关闭）。
  function applyReplaceLabels() {
    var title = $('edConfirmTitle');
    var text = els.confirm ? els.confirm.querySelector('.ed-confirm-text') : null;
    if (title) title.textContent = T('replaceTitle');
    if (text) text.textContent = T('replaceText');
    if (els.confirmSave) els.confirmSave.textContent = T('replaceSave');
    if (els.confirmDiscard) els.confirmDiscard.textContent = T('replaceDiscard');
    if (els.confirmCancel) els.confirmCancel.textContent = T('keepEditing');
  }

  function showReplaceConfirm() {
    if (!els.confirm) return;
    applyReplaceLabels();
    els.confirm.hidden = false;
    if (els.confirmCancel) { try { els.confirmCancel.focus(); } catch (e) { /* ignore */ } }
  }

  function resolveReplace(choice) {
    var r = state.replaceChoice;
    if (!r) return false;
    state.replaceChoice = null;
    r(choice);
    return true;
  }

  // 原生在「再次截图 / 历史打开」前查询这两个入口。
  function isDirty() {
    return !!(state.modified || state.textEdit);
  }
  window.__captureIsDirty = isDirty;
  // 替换确认（三选一），Promise 返回 save / discard / cancel。
  window.__captureConfirmReplace = function () {
    return new Promise(function (resolve) {
      if (state.textEdit) commitTextEdit();
      if (!els.confirm) { resolve('cancel'); return; }
      state.replaceChoice = resolve;
      showReplaceConfirm();
    });
  };

  // 关闭 = 取消/丢弃：直接关闭，不弹确认、不保存、不写文件（未保存标注丢弃）。
  function doClose() {
    if (state.textEdit) abortTextEdit();
    hideCloseConfirm();
    closeEditorNow();
  }

  /* ---------- 事件绑定 ---------- */

  function bindEvents() {
    els.svg.addEventListener('pointerdown', onPointerDown);
    els.svg.addEventListener('pointermove', onPointerMove);
    els.svg.addEventListener('pointerup', onPointerUp);
    els.svg.addEventListener('pointercancel', function (e) {
      if (state.dragging && (state.pointerId === null || e.pointerId === state.pointerId)) cancelDraft();
    });
    els.svg.addEventListener('contextmenu', function (e) { e.preventDefault(); });
    els.stage.addEventListener('contextmenu', function (e) { e.preventDefault(); });

    els.tools.querySelectorAll('[data-tool]').forEach(function (b) {
      b.addEventListener('click', function () { setTool(b.getAttribute('data-tool')); });
    });
    els.undoBtn.addEventListener('click', doUndo);
    els.redoBtn.addEventListener('click', doRedo);
    els.clearBtn.addEventListener('click', clearAll);
    els.colorPick.addEventListener('input', function () { setColor(els.colorPick.value); saveStylePrefs(); });
    els.width.addEventListener('input', function () {
      state.width = Math.max(1, Math.min(16, parseInt(els.width.value, 10) || 4));
      els.widthVal.textContent = state.width + ' px';
      saveStylePrefs();
      updateInfo();
    });
    els.saveBtn.addEventListener('click', doSave);
    els.copyBtn.addEventListener('click', doDone);
    els.pinBtn.addEventListener('click', doPin);
    els.ocrBtn.addEventListener('click', doOcr);
    if (els.transBtn) els.transBtn.addEventListener('click', doTranslate);
    els.closeBtn.addEventListener('click', function () { doClose(); });
    if (els.cropBtn) els.cropBtn.addEventListener('click', function () {
      if (state.busyCount > 0) return;
      setTool('crop');
      toast(L('在画面上拖出要保留的区域', 'Drag over the area to keep'));
    });
    if (els.longBtn) els.longBtn.addEventListener('click', doLongFromEditor);
    if (els.recBtn) els.recBtn.addEventListener('click', doRecordFromEditor);
    // 就地编辑：点选区图像、动作条、工具条、OCR 面板以外的地方（压暗区域）即关闭。
    document.addEventListener('pointerdown', function (e) {
      if (!state.inPlace) return;
      var t = e.target;
      if (t && t.closest && t.closest('.ed-stage, .ed-top, .ed-toolbar, .ed-ocrpanel, .tb-help-pop, .ed-busy, .ed-confirm')) return;
      doClose();
    }, true);
    if (els.confirmCancel) els.confirmCancel.addEventListener('click', hideCloseConfirm);
    if (els.confirmDiscard) els.confirmDiscard.addEventListener('click', function () {
      // 不保存并替换（原生收到 discard 后自己替换/开新窗）。
      if (state.replaceChoice) { resolveReplace('discard'); hideCloseConfirm(); state.modified = false; return; }
      hideCloseConfirm();
    });
    if (els.confirmSave) els.confirmSave.addEventListener('click', function () {
      // 保存并替换：先保存到保存目录（设置「每次保存都询问位置」开时才弹面板），成功后原生继续替换。
      els.confirm.hidden = true;
      doSave().then(function (res) {
        if (res && res.ok) resolveReplace('save');
        else resolveReplace('cancel');
      });
    });
    if (els.transLang) els.transLang.addEventListener('change', function () {
      var to = els.transLang.value;
      if (!state.ocrText || state.busyCount > 0 || state.textBusy) return;
      state.transLang = to;
      clearOcrError();
      setTextBusy(true, T('busyTrans'));
      bridgeCall('capture.translate', { text: state.ocrText, from: 'auto', to: to }).then(function (tr) {
        setTextBusy(false);
        if (tr && tr.ok) { clearOcrError(); showTranslation(tr); }
        else {
          var tm2 = (tr && tr.msg) || L('翻译失败，请检查网络后重试', 'Translation failed; check your network and retry');
          showOcrError('translate', tm2);
          toast(tm2, true);
          if (els.transLang) els.transLang.value = state.transMeta ? (state.transMeta.split(' → ')[1] || '') : to;
        }
      }, function () {
        setTextBusy(false);
        var tm2 = L('翻译失败，请检查网络后重试', 'Translation failed; check your network and retry');
        showOcrError('translate', tm2);
        toast(tm2, true);
      });
    });
    els.ocrCopyBtn.addEventListener('click', copyOcrText);
    els.ocrCloseBtn.addEventListener('click', hideOcrPanel);
    if (els.transToggle) els.transToggle.addEventListener('click', toggleTransSource);

    els.textInput.addEventListener('blur', function () {
      if (state.textEdit) commitTextEdit();
    });
    els.textInput.addEventListener('input', autoGrowTextarea);
    els.textInput.addEventListener('pointerdown', function (e) { e.stopPropagation(); });
    els.textInput.addEventListener('keydown', function (e) {
      if (e.key === 'Escape') {
        e.preventDefault();
        e.stopPropagation();
        abortTextEdit();
        return;
      }
      if ((e.metaKey || e.ctrlKey) && e.key === 'Enter') {
        e.preventDefault();
        e.stopPropagation();
        commitTextEdit();
        return;
      }
    });

    document.addEventListener('keydown', function (e) {
      var ae = document.activeElement;
      var aetag = (ae && ae.tagName ? ae.tagName.toLowerCase() : '');
      // 焦点在任何可交互控件（按钮/链接/下拉/输入框/可编辑区）上时，回车必须留给控件自己的动作：
      // 保存、钉图、翻译、关闭等；不能在这里吞掉回车去做「完成」。
      var inControl = !!ae && ae !== document.body && (
        aetag === 'button' || aetag === 'a' || aetag === 'input' || aetag === 'select' || aetag === 'textarea' ||
        ae.isContentEditable === true ||
        (ae.closest && !!ae.closest('[role="button"],[role="tab"],[role="link"],button,a[href],[contenteditable="true"]'))
      );
      var typing = ae === els.textInput || ae === els.ocrText || ae === els.colorPick || ae === els.width || (ae && ae.tagName === 'INPUT') || inControl;
      if (e.key === 'Escape') {
        if (els.confirm && !els.confirm.hidden) { e.preventDefault(); hideCloseConfirm(); return; }
        if (state.textEdit) return;
        if (state.dragging || state.draft || state.cropDraft) { cancelDraft(); return; }
        if (state.selected >= 0) { state.selected = -1; state.move = null; drawOverlay(); return; }
        if (!els.ocrPanel.hidden) { hideOcrPanel(); return; }
        // 普通编辑器与就地编辑器一样：Esc 在最后一层取消并直接关闭（不确认、不保存）。
        e.preventDefault();
        doClose();
        return;
      }
      if ((e.key === 'Delete' || e.key === 'Backspace') && !typing && !state.textEdit && state.selected >= 0 && state.selected < state.shapes.length) {
        e.preventDefault();
        pushUndo();
        state.shapes.splice(state.selected, 1);
        state.selected = -1; state.move = null;
        render();
        return;
      }
      if (e.key === 'Enter' && !e.metaKey && !e.ctrlKey && !e.altKey && !e.shiftKey) {
        if (typing || inControl || state.textEdit || state.dragging || state.draft || state.cropDraft) return;
        if (els.confirm && !els.confirm.hidden) return;
        if (els.ocrPanel && !els.ocrPanel.hidden) return;  // OCR 结果面板开着时，回车留给面板里的控件/多行文本框
        e.preventDefault();
        doDone();
        return;
      }
      if ((e.metaKey || e.ctrlKey) && !e.altKey) {
        var k = String(e.key || '').toLowerCase();
        if (k === 'z') {
          if (typing) return;
          e.preventDefault();
          if (e.shiftKey) doRedo(); else doUndo();
          return;
        }
        if (k === 'y') {
          if (typing) return;
          e.preventDefault();
          doRedo();
          return;
        }
        if (k === 's') {
          e.preventDefault();
          doSave();
          return;
        }
        if (k === 'c') {
          if (typing) return;
          e.preventDefault();
          doCopy();
          return;
        }
      }
    });

    window.addEventListener('resize', function () {
      if (state.img && !state.textEdit) fitStage();
    });
  }

  /* ---------- 启动 ---------- */

  function init() {
    cacheEls();
    buildColors();
    bindEvents();
    var boot = window.__CAPTURE_INIT__ || null;
    if (boot && (boot.lang === 'en' || boot.lang === 'zh')) lang = boot.lang;
    if (boot && boot.inPlace) {
      // 就地模式：窗口铺满所需屏幕，选区图按原位置贴回，压暗由样式负责。
      // 动作按钮并入标注工具栏，合成一排，不再上下一排右对齐、一排孤立。
      if (els.actions && els.toolbar) els.toolbar.appendChild(els.actions);
      state.inPlace = true;
      state.inPlaceScale = Number(boot.inPlaceScale) || 1;
      state.inPlaceRect = boot.inPlaceRect || null;
      document.body.classList.add('in-place');
      var rootStyle = document.documentElement.style;
      rootStyle.setProperty('--ip-h', String(Number(boot.inPlaceHeight) || 0) + 'px');
      rootStyle.setProperty('--ip-w', String(Number(boot.inPlaceWidth) || 0) + 'px');
      rootStyle.setProperty('--ip-x', String(Number(boot.inPlaceOffsetX) || 0) + 'px');
      rootStyle.setProperty('--ip-top', String(Number(boot.inPlaceTop) || 0) + 'px');
      rootStyle.setProperty('--ip-bar-left', String(Number(boot.inPlaceBarLeft) || 0) + 'px');
      rootStyle.setProperty('--ip-bar-width', String(Number(boot.inPlaceBarWidth) || 1000) + 'px');
      rootStyle.setProperty('--ip-bar-top', String(Number(boot.inPlaceBarTop) || 0) + 'px');
    }
    applyLang();
    updateHistoryButtons();
    loadStylePrefs();
    if (boot && boot.dataURL) {
      loadImage(boot);
    } else {
      els.meta.textContent = L('等待图片…', 'Waiting for image…');
      showBusy(L('等待图片…', 'Waiting for image…'));
    }
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', init);
  } else {
    init();
  }

  // 输入焦点上报：在文字标注/OCR 文本框里打字时，原生不再触发全局热键（编辑器是独立 WKWebView）。
  (function () {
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
      try { bridgeCall('capture.setTextInputFocus', { focused: on }).catch(function () {}); } catch (e) { /* ignore */ }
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
