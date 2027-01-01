/* 截图标注编辑器逻辑（无依赖，自包含，通过 captureBridge 与 Swift 通信） */
(function () {
  'use strict';

  var I18N = {
    appTitle: ['截图标注', 'Annotate Screenshot'],
    // A4：长截图 partial 质量标记提示条（根据 partialReason 选文案；无 partial 不显示）
    partialGap: ['结果可能不完整：有未补齐的拒收帧，建议回滑后重截', 'Result may be incomplete: some rejected frames were not filled in — scroll back and capture again'],
    partialLimit: ['结果可能不完整：已达长度上限', 'Result may be incomplete: length limit reached'],
    partialSingle: ['仅捕获 1 帧（未检测到滚动）', 'Only 1 frame captured (no scrolling detected)'],
    partialGeneric: ['结果可能不完整', 'Result may be incomplete'],
    ocr: ['提取文字', 'Extract Text'],
    pin: ['钉在桌面', 'Pin to Desktop'],
    done: ['完成', 'Done'],
    save: ['保存', 'Save'],
    close: ['关闭', 'Close'],
    crop: ['裁剪', 'Crop'],
    long: ['长截图', 'Long capture'],
    modeVertical: ['竖向', 'Vertical'],
    modeHorizontal: ['横向', 'Horizontal'],
    rec: ['录屏', 'Record'],
    cropTip: ['裁剪：在画面上拖出要保留的区域，回车或点 ✓ 确认 (C)', 'Crop: drag over the area to keep, then press Return or click ✓ to confirm (C)'],
    longTip: ['长截图：就地滚动当前页面，自动拼接成长图 (L)', 'Long capture: scroll the current page in place, then stitch it into a long image (L)'],
    recTip: ['录屏：按当前选区开始录制（沿用录屏设置）', 'Record the selected area (uses your recorder settings)'],
    share: ['分享', 'Share'],
    shareTip: ['分享当前标注图（打开系统分享面板）', 'Share the annotated image (opens the system share sheet)'],
    busyShare: ['正在准备分享…', 'Preparing to share…'],
    tool_select: ['选择', 'Select'],
    tool_pen: ['画笔', 'Pen'],
    tool_arrow: ['箭头', 'Arrow'],
    tool_rect: ['矩形', 'Rectangle'],
    tool_round: ['圆角矩形', 'Rounded Rect'],
    tool_ellipse: ['椭圆', 'Ellipse'],
    tool_number: ['步骤', 'Step'],
    tool_text: ['文字', 'Text'],
    tool_highlight: ['高亮', 'Highlight'],
    tool_mosaic: ['马赛克', 'Mosaic'],
    tool_crop: ['裁剪', 'Crop'],
    tool_line: ['直线', 'Line'],
    tool_sticker: ['贴纸', 'Sticker'],
    // 2026-12-31 改造（31 号方案）：更多工具 + 形状补齐 + 参数栏分工具
    tool_magnifier: ['放大镜', 'Magnifier'],
    tool_watermark: ['水印', 'Watermark'],
    tool_ocrSelect: ['识字窗口', 'Text window'],
    // E-20：工具按钮 tooltip（data-t-title）专用，名称后带快捷键；可见文字仍用不带键的 tool_*。
    tool_select_tip: ['选择 (V)', 'Select (V)'],
    tool_pen_tip: ['画笔 (B)', 'Pen (B)'],
    tool_arrow_tip: ['箭头 (A)', 'Arrow (A)'],
    tool_round_tip: ['圆角矩形 (U)', 'Rounded Rect (U)'],
    tool_ellipse_tip: ['椭圆 (O)', 'Ellipse (O)'],
    tool_number_tip: ['步骤 (N)', 'Step (N)'],
    tool_text_tip: ['文字 (T)', 'Text (T)'],
    tool_highlight_tip: ['高亮 (H)', 'Highlight (H)'],
    tool_mosaic_tip: ['马赛克 (M)', 'Mosaic (M)'],
    tool_crop_tip: ['裁剪 (C)', 'Crop (C)'],
    tool_line_tip: ['直线 (I)', 'Line (I)'],
    tool_sticker_tip: ['贴纸 (K)', 'Sticker (K)'],
    tool_magnifier_tip: ['放大镜 (Z)', 'Magnifier (Z)'],
    tool_watermark_tip: ['水印 (W)', 'Watermark (W)'],
    tool_ocrSelect_tip: ['识字窗口 (⇧R)', 'Text window (Shift+R)'],
    tool_rect_tip: ['矩形 (R)', 'Rectangle (R)'],
    tool_bubble: ['气泡', 'Speech Bubble'],
    tool_star: ['星标', 'Star'],
    more: ['更多', 'More'],
    moreTip: ['更多工具', 'More tools'],
    ocrWinTip: ['识字窗口：在画面上拖出要识别的区域 (⇧R)', 'Text window: drag over the area to recognize (Shift+R)'],
    qr: ['识别二维码', 'Scan QR Code'],
    qrTip: ['识别二维码：识别当前画面里的二维码 (Q)', 'Scan QR Code: read QR codes in the current image (Q)'],
    mosaicStylesLabel: ['马赛克样式', 'Mosaic style'],
    mFine: ['细格', 'Fine'],
    mBlock: ['标准', 'Standard'],
    mCoarse: ['粗格', 'Coarse'],
    mDots: ['圆点', 'Dots'],
    mBlur: ['模糊', 'Blur'],
    mSolid: ['纯色', 'Solid'],
    mosaicBrush: ['笔粗', 'Brush size'],
    brushS: ['小', 'Small'],
    brushM: ['中', 'Medium'],
    brushL: ['大', 'Large'],
    mosaicStrength: ['强度', 'Strength'],
    fillStroke: ['描边', 'Outline'],
    fillSolid: ['实心', 'Filled'],
    lineSolid: ['实线', 'Solid line'],
    lineDashed: ['虚线', 'Dashed line'],
    arrowSolid: ['实心箭头', 'Solid head'],
    arrowThin: ['细线箭头', 'Thin head'],
    arrowBoth: ['双向箭头', 'Both ends'],
    textBgTitle: ['文字底色', 'Text background'],
    textBgNone: ['无底色', 'No background'],
    magZoom: ['倍率', 'Zoom'],
    magHint: ['拖出要放大的区域（默认 2x，可在参数栏切换 1.5x / 2x / 3x）', 'Drag over the area to magnify (2x by default; switch 1.5x/2x/3x in the options bar)'],
    wmTextTitle: ['水印文字', 'Watermark text'],
    wmDefault: ['仅供内部使用', 'CONFIDENTIAL'],
    wmOpacity: ['透明度', 'Opacity'],
    wmTile: ['平铺', 'Tile'],
    wmSingle: ['单处', 'Single'],
    wmPos: ['水印位置', 'Watermark position'],
    posTopLeft: ['左上', 'Top left'],
    posTop: ['上', 'Top'],
    posTopRight: ['右上', 'Top right'],
    posLeft: ['左', 'Left'],
    posCenter: ['居中', 'Center'],
    posRight: ['右', 'Right'],
    posBottomLeft: ['左下', 'Bottom left'],
    posBottom: ['下', 'Bottom'],
    posBottomRight: ['右下', 'Bottom right'],
    wmHint: ['点击画面生成水印；可在此调整文字、透明度与方式', 'Click the image to add a watermark; adjust text, opacity and layout here'],
    busyQr: ['正在识别二维码…', 'Scanning QR code…'],
    qrTitle: ['二维码内容', 'QR Code Content'],
    qrCopy: ['复制内容', 'Copy content'],
    qrEmpty: ['未识别到二维码', 'No QR code found'],
    qrMany: ['识别到多个二维码，已逐行列出', 'Multiple QR codes found; listed one per line'],
    qrOpen: ['打开链接', 'Open link'],
    qrBadUrl: ['只支持打开 http(s) 或 mailto 链接', 'Only http(s) or mailto links can be opened'],
    qrCopyDone: ['已复制二维码内容', 'QR content copied'],
    panelTrans: ['翻译', 'Translate'],
    ocrRegionBusy: ['正在识别所选区域…', 'Recognizing the selected area…'],
    ocrRegionTooSmall: ['区域太小，请重新拖出要识别的范围', 'Area is too small; drag over the text again'],
    delay: ['延迟截图', 'Delayed capture'],
    delayTip: ['延迟截图：3 秒或 5 秒后截屏 (D)', 'Delayed capture: take a screenshot after 3 or 5 seconds (D)'],
    delay3: ['3 秒后截图', 'Capture in 3 seconds'],
    delay5: ['5 秒后截图', 'Capture in 5 seconds'],
    delayBusy: ['倒计时中，按 Esc 取消…', 'Counting down — press Esc to cancel…'],
    delayCancelled: ['已取消延迟截图', 'Delayed capture cancelled'],
    delayFail: ['延迟截图失败', 'Delayed capture failed'],
    delayCancel: ['取消', 'Cancel'],
    transExtract: ['提取文字并翻译', 'Extract text & translate'],
    undo: ['撤销', 'Undo'],
    redo: ['重做', 'Redo'],
    clear: ['清除', 'Clear'],
    colorLabel: ['颜色', 'Color'],
    widthLabel: ['线宽', 'Width'],
    sizeLabel: ['字号', 'Size'],
    cropConfirm: ['确认裁剪', 'Apply crop'],
    cropConfirmTip: ['确认裁剪（回车）', 'Apply crop (Return)'],
    hintDefault: ['拖动绘制；回车确认裁剪 · ⌘/Ctrl+Z 撤销 · ⇧⌘Z 重做 · Esc 取消当前操作', 'Drag to draw; Return applies a crop · Cmd/Ctrl+Z undo · Shift+Cmd+Z redo · Esc cancels'],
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
    retry: ['重试', 'Retry'],
    ocrEmpty: ['未识别到文字', 'No text recognized'],
    ocrFailTitle: ['文字识别失败', 'Text recognition failed'],
    transFailTitle: ['翻译失败', 'Translation failed'],
    transTip: ['识别当前画面的文字并翻译 (Y)（目标语言在工具箱 › 翻译里设置）', 'Extract text from the current canvas and translate it (Y; set the target language in Toolbox › Translate)'],
    busyTrans: ['正在翻译…', 'Translating…'],
    copyTransDone: ['已复制译文', 'Translation copied'],
    pinTip: ['钉在桌面：钉在截图原来的位置，一直置顶，可拖动 (P)', 'Pin in place on top of the desktop; drag to move (P)'],
    doneTip: ['完成：复制到剪贴板并关闭（回车；⌘/Ctrl+C 仅复制不关闭）', 'Done: copy to the clipboard and close (Return; Cmd/Ctrl+C copies without closing)'],
    saveTip: ['保存到保存目录（可在设置或截图工具页更改保存位置；⌘/Ctrl+S）', 'Save to the save folder (change the location in Settings or Toolbox › Screenshot; Cmd/Ctrl+S)'],
    closeTip: ['关闭（取消，不保存）(Esc)', 'Close (cancel, nothing saved) (Esc)'],
    keepEditing: ['继续编辑', 'Keep Editing'],
    replaceTitle: ['还有标注没有保存', 'Unsaved annotations'],
    replaceText: ['打开新截图前，这些标注会丢失。要先保存吗？', 'These annotations will be lost if you open another screenshot. Save first?'],
    replaceSave: ['保存并替换', 'Save & Replace'],
    replaceDiscard: ['不保存并替换', 'Discard & Replace'],
    // P1-01（2027-01-01）：从编辑器进入长截图/录屏前的三选一（无改动时不弹）。
    dirtyLongText: ['进入长截图前，这些标注会丢失。要先保存吗？', 'These annotations will be lost if you start a long capture. Save first?'],
    dirtyRecordText: ['开始录屏前，这些标注会丢失。要先保存吗？', 'These annotations will be lost if you start recording. Save first?'],
    continueSave: ['保存并继续', 'Save & Continue'],
    continueDiscard: ['不保存并继续', 'Discard & Continue'],
    continueCancel: ['取消', 'Cancel'],
    // P1-02（2027-01-01）：关闭编辑器（Esc / 关闭按钮 / 窗口红叉 / ⌘W / 就地模式点选区外）前的三选一（无改动不弹）。
    dirtyCloseText: ['关闭前，这些标注还没有保存。要先保存吗？', 'These annotations are not saved yet. Save before closing?'],
    closeSave: ['保存并关闭', 'Save & Close'],
    closeDiscard: ['不保存并关闭', 'Discard & Close'],
    closeCancel: ['取消', 'Cancel'],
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
    colorBlack: ['黑', 'Black'],
    // B3：形状子菜单（三角形/菱形/五边形/六边形）
    tool_shapes: ['形状', 'Shapes'],
    tool_triangle: ['三角形', 'Triangle'],
    tool_diamond: ['菱形', 'Diamond'],
    tool_pentagon: ['五边形', 'Pentagon'],
    tool_hexagon: ['六边形', 'Hexagon'],
    // B8：删除按钮与右键菜单
    delete: ['删除', 'Delete'],
    deleteTip: ['删除选中的标注（Delete / Backspace）', 'Delete the selected annotation (Delete / Backspace)'],
    deleteSel: ['删除选中', 'Delete Selected'],
    clearAll: ['清除全部', 'Clear All'],
    ctxDeleteTip: ['删除当前选中的标注', 'Delete the selected annotation'],
    ctxClearTip: ['清除画布上的全部标注', 'Clear all annotations on the canvas'],
    // E-30（2027-01-01）：顶部 HUD 四项（选区 / 主题 / 设置 / 帮助）
    hudGroup: ['编辑器选项', 'Editor options'],
    hudSel: ['选区', 'Selection'],
    hudSelTip: ['选区：查看或调整选区尺寸与比例', 'Selection: view or adjust the selection size and ratio'],
    hudSelTitle: ['选区', 'Selection'],
    hudSelCurrent: ['当前选区', 'Current selection'],
    hudSelImage: ['原图', 'Image'],
    hudSelRatio: ['选区比例', 'Selection ratio'],
    hudRatioOrig: ['原图', 'Original'],
    hudSelSwap: ['宽高互换', 'Swap width/height'],
    hudSelReset: ['重置为整图', 'Reset to full image'],
    hudSelHint: ['调整选区会同步裁剪画面，可撤销', 'Changing the selection crops the image; undo is available'],
    hudTheme: ['主题', 'Theme'],
    hudThemeTip: ['主题：切换编辑器界面配色', 'Theme: switch the editor interface colors'],
    hudThemeTitle: ['主题', 'Theme'],
    themeLight: ['浅色', 'Light'],
    themeDark: ['深色', 'Dark'],
    themeSystem: ['跟随系统', 'Follow system'],
    hudThemeHint: ['只改变编辑器界面配色，不影响导出图片', 'Changes the editor interface only; exported pixels are unchanged'],
    hudSet: ['设置', 'Settings'],
    hudSetTip: ['设置：保存位置与保存方式', 'Settings: save folder and save behavior'],
    hudSetTitle: ['编辑器设置', 'Editor settings'],
    hudSetAsk: ['每次保存都询问保存位置', 'Ask where to save each time'],
    hudSetSaveOnDone: ['完成时同时保存一份文件', 'Also save a file when done'],
    hudSetDirLabel: ['保存位置', 'Save folder'],
    hudSetChooseDir: ['选择文件夹…', 'Choose folder…'],
    hudSetLoading: ['正在读取设置…', 'Loading settings…'],
    hudSetUnavailable: ['设置只在流光拾账 App 内可用', 'Settings are available in the Liuguang app only'],
    hudSetFail: ['保存设置失败', 'Could not save setting'],
    hudHelp: ['帮助', 'Help'],
    hudHelpTip: ['帮助：快捷键一览', 'Help: keyboard shortcuts'],
    hudHelpTitle: ['快捷键', 'Keyboard shortcuts'],
    hudHelpTools: ['标注工具', 'Annotation tools'],
    hudHelpActions: ['操作', 'Actions'],
    hudCopyOnly: ['仅复制（不关闭）', 'Copy only (no close)'],
    hudDoneEnter: ['完成并关闭', 'Done and close'],
    hudEsc: ['关闭 / 取消', 'Close / cancel'],
    hudCloseW: ['关闭窗口（有改动先确认）', 'Close window (confirm if unsaved)'],
    hudZoom: ['查看缩放（普通窗口）', 'View zoom (window)'],
    hudTextEntry: ['文字输入：提交 / 取消', 'Text entry: commit / cancel']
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
  // 用户要求：各工具默认粗细不统一——矩形/圆角矩形/椭圆更细，箭头略粗，画笔适中；文字字号独立计算（见 beginTextEdit）。
  var TOOL_WIDTH_DEFAULTS = { pen: 4, arrow: 5, line: 5, rect: 3, roundRect: 3, ellipse: 3, triangle: 3, diamond: 3, pentagon: 3, hexagon: 3, bubble: 3, star: 3, number: 4, text: 4, highlight: 4, mosaic: 6, crop: 4, select: 4, sticker: 4 };
  // 上次用的颜色/各工具线宽由原生记住（编辑器是 file:// 页面，localStorage 不持久）。
  function loadStylePrefs() {
    bridgeCall('capture.styleGet', {}).then(function (r) {
      if (!r || !r.ok) return;
      if (typeof r.color === 'string' && /^#[0-9a-f]{6}$/i.test(r.color)) { state.color = r.color; setColor(r.color); }
      var w = parseInt(r.width, 10);
      if (w >= 1 && w <= 16) state.widths.pen = w;   // 兼容旧版只存一个宽度：归给画笔
      if (r.widths && typeof r.widths === 'object') {
        for (var k in TOOL_WIDTH_DEFAULTS) {
          if (!Object.prototype.hasOwnProperty.call(r.widths, k)) continue;
          var v = parseInt(r.widths[k], 10);
          if (v >= 1 && v <= 16) state.widths[k] = v;
        }
      }
      applyToolWidth(state.tool);
      updateInfo();
    }).catch(function () {});
  }
  function saveStylePrefs() {
    bridgeCall('capture.styleSet', { color: state.color, width: state.width, widths: state.widths }).catch(function () {});
  }
  function applyToolWidth(tool) {
    var w = state.widths && state.widths[tool];
    if (!(w >= 1 && w <= 16)) w = (TOOL_WIDTH_DEFAULTS[tool] || 4);
    state.width = w;
    if (els.width) els.width.value = String(w);
    if (els.widthVal) els.widthVal.textContent = w + ' px';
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
    mosaicStyle: 'block',   // 马赛克图案：block 标准 / fine 细格 / coarse 粗格 / dots 圆点 / blur 模糊 / solid 纯色
    mosaicStrength: 2,      // 马赛克强度 1..3（与笔粗分离；创建时固化进 shape）
    fillMode: 'stroke',     // 形状：stroke 描边 / fill 实心
    dashMode: 'solid',      // 形状/直线：solid 实线 / dashed 虚线
    arrowHead: 'solid',     // 箭头端样式：solid 实心 / thin 细线 / both 双向
    textSize: 28,           // 文字字号数值（文字工具的数值下拉）
    textBg: '',             // 文字底色（空=无底色）
    magnifierZoom: 2,
    watermarkText: '',
    watermarkOpacity: 0.25,
    watermarkMode: 'tile',  // tile 平铺 / single 单处
    watermarkPos: 'center',
    ocrDraft: null,         // 识字窗口拖选（图像像素；不进快照）
    liveMosaic: null,       // 实时马赛克脏区渲染状态（不进快照）
    delayedBusy: false,     // 延迟截图等待中
    lastQrTexts: [],        // 最近一次二维码识别结果（面板复制用）
    widths: { pen: 4, arrow: 5, line: 5, rect: 3, roundRect: 3, ellipse: 3, triangle: 3, diamond: 3, pentagon: 3, hexagon: 3, bubble: 3, star: 3, number: 4, text: 4, highlight: 4, mosaic: 6, crop: 4, select: 4, sticker: 4 },
    undo: [],
    redo: [],
    draft: null,
    cropDraft: null,
    cropDrag: null,
    cropConfirmShown: false,
    selected: -1,
    move: null,
    dragging: false,
    pointerId: null,
    textEdit: null,
    id: '',
    path: '',
    name: '',
    displayScale: 1,
    viewZoomed: false,   // 用户手动缩放查看中（否则跟随 fitStage 适应窗口）
    ocrText: '',
    ocrLineCount: 0,
    ocrConfidence: 0,
    pending: new Map(),
    seq: 0,
    busyCount: 0,
    recordPending: false,   // 已发起 recordFromEditor，等待用户框选/取消（不显示居中占位提示）
    textBusy: false,
    showSource: false,
    ocrNoticeKind: '',
    inPlaceRect: null,
    inPlaceDim: true,
    pinEdit: false,
    longMode: 'vertical',     // P2-07：长截图当前方向（来自原生记忆 liuguang.capture.longMode）
    themePref: 'light',       // E-30：编辑器界面主题（light / dark / system；仅本次编辑器会话，不写原生设置）
    replaceChoice: null,
    replaceScene: 'replace',  // 确认框场景：replace（替换新图）/ long（进入长截图）/ record（进入录屏）
    lastEditMetrics: null,
    lastCommitMetrics: null,
    // A4：长截图 partial 质量标记（来自原生 boot / __captureSetImage；每次载入新图按新值重置）
    partial: false,
    partialReason: ''
  };

  // P2-07：长截图按钮的 tooltip / aria-label 带上当前方向（来自原生记忆 liuguang.capture.longMode，
  // 原生打开编辑器时注入 boot.longMode；旧调用没带时退回问 capture.longStatus）。
  function normalizeLongMode(v) {
    return (v === 'horizontal' || v === 'vertical') ? v : '';
  }
  function applyLongTip() {
    if (!els.longBtn) return;
    var dir = state.longMode === 'horizontal' ? T('modeHorizontal') : T('modeVertical');
    var tip = T('longTip') + L('（当前方向：', ' (Current direction: ') + dir + L('）', ')');
    els.longBtn.title = tip;
    els.longBtn.setAttribute('aria-label', tip);
  }
  // A4：长截图 partial 提示条显隐与文案（zh/en 由 T() 按 lang 取）。
  function renderPartialBanner() {
    if (!els.partialBanner) return;
    if (!state.partial) {
      els.partialBanner.hidden = true;
      els.partialBanner.textContent = '';
      return;
    }
    var key = 'partialGeneric';
    if (state.partialReason === 'gap') key = 'partialGap';
    else if (state.partialReason === 'limit') key = 'partialLimit';
    else if (state.partialReason === 'singleFrame') key = 'partialSingle';
    els.partialBanner.textContent = T(key);
    els.partialBanner.hidden = false;
  }

  function loadLongDirection() {
    var boot = window.__CAPTURE_INIT__ || null;
    var m = normalizeLongMode(boot && boot.longMode);
    if (m) { state.longMode = m; applyLongTip(); return; }
    bridgeCall('capture.longStatus', {}).then(function (r) {
      var lm = normalizeLongMode(r && (r.mode || r.direction));
      if (lm) { state.longMode = lm; applyLongTip(); }
    }).catch(function () {});
  }

  function L(zh, en) { return lang === 'en' ? en : zh; }
  function T(key) {
    var v = I18N[key];
    if (!v) return key;
    return lang === 'en' ? (v[1] || v[0]) : v[0];
  }

  function $(id) { return document.getElementById(id); }

  // P1-11：短成功提示只取文件名（保存返回可能带完整路径）。
  function baseName(p) {
    var s = String(p || '').replace(/[\\/]+$/, '');
    var i = Math.max(s.lastIndexOf('/'), s.lastIndexOf('\\'));
    return i >= 0 ? s.slice(i + 1) : s;
  }

  function cacheEls() {
    els.app = $('edApp');
    els.meta = $('edMeta');
    els.hudSize = $('edHudSize');
    // E-30：顶部 HUD 四项（选区 / 主题 / 设置 / 帮助）
    els.selWrap = $('edSelWrap'); els.selBtn = $('edSelBtn'); els.selPanel = $('edSelPanel');
    els.selSize = $('edSelSize'); els.selImgSize = $('edSelImgSize'); els.selSwap = $('edSelSwap'); els.selReset = $('edSelReset');
    els.themeWrap = $('edThemeWrap'); els.themeBtn = $('edThemeBtn'); els.themePanel = $('edThemePanel');
    els.setWrap = $('edSetWrap'); els.setBtn = $('edSetBtn'); els.setPanel = $('edSetPanel');
    els.setAskSave = $('edSetAskSave'); els.setSaveOnDone = $('edSetSaveOnDone');
    els.setDirPath = $('edSetDirPath'); els.setChooseDir = $('edSetChooseDir'); els.setStatus = $('edSetStatus');
    els.helpWrap = $('edHelpWrap'); els.helpBtn = $('edHelpBtn'); els.helpPanel = $('edHelpPanel');
    els.partialBanner = $('edPartialBanner');
    els.shapeBtn = $('edShapeBtn');
    els.shapeMenu = $('edShapeMenu');
    els.moreBtn = $('edMoreBtn');
    els.moreMenu = $('edMoreMenu');
    els.moreQr = $('edMoreQr');
    els.moreDelay = $('edMoreDelay');
    els.delayChoice = $('edDelayChoice');
    els.delayCancel = $('edDelayCancel');
    els.ctxMenu = $('edCtxMenu');
    els.ctxDelete = $('edCtxDelete');
    els.ctxClear = $('edCtxClear');
    els.stageWrap = $('edStageWrap');
    els.stage = $('edStage');
    els.canvas = $('edCanvas');
    els.svg = $('edSvg');
    els.brushCursor = $('edBrushCursor');
    els.textInput = $('edTextInput');
    els.tools = $('edTools');
    els.colors = $('edColors');
    els.colorPick = $('edColorPick');
    els.width = $('edWidth');
    els.widthVal = $('edWidthVal');
    els.mosaicStyle = $('edMosaicStyle');
    els.mosaicTools = $('edMosaicTools');
    els.mosaicStyles = $('edMosaicStyles');
    els.mosaicBrush = $('edMosaicBrush');
    els.mosaicStrength = $('edMosaicStrength');
    els.shapeStyle = $('edShapeStyle');
    els.fillStroke = $('edFillStroke');
    els.fillSolid = $('edFillSolid');
    els.lineSolid = $('edLineSolid');
    els.lineDashed = $('edLineDashed');
    els.arrowStyle = $('edArrowStyle');
    els.arrowSolid = $('edArrowSolid');
    els.arrowThin = $('edArrowThin');
    els.arrowBoth = $('edArrowBoth');
    els.textOpts = $('edTextOpts');
    els.textSize = $('edTextSize');
    els.textBgWrap = $('edTextBgWrap');
    els.textBgBtn = $('edTextBgBtn');
    els.textBgMenu = $('edTextBgMenu');
    els.magOpts = $('edMagOpts');
    els.magZoom = $('edMagZoom');
    els.wmOpts = $('edWmOpts');
    els.wmText = $('edWmText');
    els.wmOpacity = $('edWmOpacity');
    els.wmOpacityVal = $('edWmOpacityVal');
    els.wmTile = $('edWmTile');
    els.wmSingle = $('edWmSingle');
    els.wmPosGrid = $('edWmPosGrid');
    els.wmRemove = $('edWmRemove');
    els.widthLabel = document.querySelector('.ed-widthlabel');
    els.cropConfirmBtn = $('edCropConfirmBtn');
    els.info = $('edInfo');
    els.hint = $('edHint');
    els.zoomOut = $('edZoomOut');
    els.zoomIn = $('edZoomIn');
    els.zoomPct = $('edZoomPct');
    els.zoomFit = $('edZoomFit');
    els.ocrPanel = $('edOcrPanel');
    els.ocrText = $('edOcrText');
    els.ocrMeta = $('edOcrMeta');
    els.ocrError = $('edOcrError');
    els.ocrErrorText = $('edOcrErrorText');
    els.ocrRetry = $('edOcrRetry');
    els.ocrTitle = $('edOcrTitle');
    els.ocrCopyBtn = $('edOcrCopyBtn');
    els.ocrCloseBtn = $('edOcrCloseBtn');
    els.ocrTransBtn = $('edOcrTransBtn');
    els.qrPanel = $('edQrPanel');
    els.qrList = $('edQrList');
    els.qrMeta = $('edQrMeta');
    els.qrCopyBtn = $('edQrCopyBtn');
    els.qrCloseBtn = $('edQrCloseBtn');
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
    els.deleteBtn = $('edDeleteBtn');
    els.saveBtn = $('edSaveBtn');
    els.copyBtn = $('edCopyBtn');
    els.pinBtn = $('edPinBtn');
    els.ocrBtn = $('edOcrBtn');
    els.closeBtn = $('edCloseBtn');
    els.shareBtn = $('edShareBtn');
    els.cropBtn = $('edCropBtn');
    els.longBtn = $('edLongBtn');
    els.recBtn = $('edRecBtn');
  }

  /* ---------- 原生桥接 ---------- */

  // P1-15（2027-01-01）：原生桥安全超时，避免原生不回复时全屏 busy 遮罩永久盖住编辑器。
  // 默认 15s；保存/复制/钉图/分享/OCR/翻译/二维码/录屏框选这类可能处理大图、走网络或等用户操作的
  // 慢动作 30s。超时后清掉 pending 并 reject（迟到的回复被忽略），调用方的失败分支负责 hideBusy + 错误 toast。
  var BRIDGE_TIMEOUT = { defaultMs: 15000, slowMs: 30000 };
  var BRIDGE_SLOW_ACTIONS = {
    'capture.saveImage': 1, 'capture.doneImage': 1, 'capture.copyImage': 1, 'capture.pin': 1,
    'capture.shareImage': 1, 'capture.ocr': 1, 'capture.translate': 1,
    'capture.detectBarcodes': 1, 'capture.recordFromEditor': 1
  };
  function bridgeTimeoutFor(action) {
    return BRIDGE_SLOW_ACTIONS[action] ? BRIDGE_TIMEOUT.slowMs : BRIDGE_TIMEOUT.defaultMs;
  }
  function bridgeCall(action, params, timeoutMs) {
    return new Promise(function (resolve, reject) {
      var handlers = window.webkit && window.webkit.messageHandlers;
      if (!handlers || !handlers.captureBridge) {
        resolve({ ok: false, msg: 'native bridge unavailable' });
        return;
      }
      var id = ++state.seq;
      var done = false;
      var timer = null;
      function settle(fn, value) {
        if (done) return;
        done = true;
        if (timer) { clearTimeout(timer); timer = null; }
        state.pending.delete(id);
        fn(value);
      }
      state.pending.set(id, function (data) { settle(resolve, data); });
      var wait = (typeof timeoutMs === 'number' && timeoutMs > 0) ? timeoutMs : bridgeTimeoutFor(action);
      timer = setTimeout(function () {
        var err = new Error('native bridge timeout: ' + action);
        err.timeout = true;
        err.action = action;
        settle(reject, err);
      }, wait);
      try {
        handlers.captureBridge.postMessage({ id: id, action: action, params: params || {} });
      } catch (e) {
        settle(resolve, { ok: false, msg: String((e && e.message) || e) });
      }
    });
  }
  // 仅离屏自动化测试用：直接调桥/调整超时阈值（产品正常路径不读这里）。
  window.__captureBridgeCall = bridgeCall;
  window.__captureBridgeTimeouts = BRIDGE_TIMEOUT;
  window.__captureBridgeTimeoutFor = bridgeTimeoutFor;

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
      h2y: s.y2 + Math.sin(a2) * head,
      // 2026-12-31：双向箭头（both）的起点侧箭头坐标
      b1x: s.x1 + Math.cos(a1) * head,
      b1y: s.y1 + Math.sin(a1) * head,
      b2x: s.x1 + Math.cos(a2) * head,
      b2y: s.y1 + Math.sin(a2) * head
    };
  }

  // P0-1 / P1-1：自由笔刷类形状（画笔/高亮/马赛克）的描边宽度（图像像素）。
  // 马赛克/高亮沿滑杆换算成粗笔刷：width=4 时马赛克直径至少 18px、高亮至少 12px。
  function toolStrokeWidth(s) {
    var k = annK();
    // 马赛克笔宽在创建时固化为 widthPx（图像像素），不随窗口缩放变化。
    if (s.type === 'mosaic') return (s.widthPx > 0) ? s.widthPx : Math.max(18, (s.width || 4) * k * 4);
    if (s.type === 'highlight') return Math.max(12, (s.width || 4) * k * 3);
    return (s.width || 4) * k;
  }

  // 笔刷类形状（有 pts 的 pen / highlight / mosaic）；旧矩形 highlight/mosaic 数据没有 pts，走矩形兼容分支。
  function isBrushType(t) { return t === 'pen' || t === 'highlight' || t === 'mosaic'; }

  // P0-3：步骤气泡尾巴。tail.dx / tail.dy 以「半径倍数」存储：
  // tip = (x + dx*radius*k, y + dy*radius*k)，默认左下（dx=-0.95, dy=+1.45，y 向下为正）。
  // 这样 4 角手柄改 radius 时尾巴同步缩放；拖尾尖手柄直接改 dx/dy。
  function stepTail(s) {
    var t = s && s.tail;
    if (t && isFinite(t.dx) && isFinite(t.dy)) return { dx: Number(t.dx), dy: Number(t.dy) };
    return { dx: -0.95, dy: 1.45 };
  }

  // 步骤气泡的圆心+尾巴整体包围盒（不含 pad）。
  function stepCoreBBox(s) {
    var k = annK();
    var r0 = (s.radius || 18) * k;
    var tl = stepTail(s);
    var tx = s.x + tl.dx * r0, ty = s.y + tl.dy * r0;
    var x1 = Math.min(s.x - r0, tx), x2 = Math.max(s.x + r0, tx);
    var y1 = Math.min(s.y - r0, ty), y2 = Math.max(s.y + r0, ty);
    return { x: x1, y: y1, w: x2 - x1, h: y2 - y1 };
  }

  // P1-6：支持旋转的形状（矩形/圆角矩形/椭圆/步骤气泡/贴纸；文字本轮不做）。
  // rot 为弧度，默认 0，随形状对象一起保存（撤销快照是整对象深拷贝，导出走 drawShape 同一路径）。
  function rotatableType(t) { return t === 'rect' || t === 'roundRect' || t === 'ellipse' || t === 'triangle' || t === 'diamond' || t === 'pentagon' || t === 'hexagon' || t === 'star' || t === 'bubble' || t === 'magnifier' || t === 'number' || t === 'sticker'; }

  // B3：形状子菜单的多边形类型（三角形/菱形/五边形/六边形/星形）。
  var POLY_SIDES = { triangle: 3, diamond: 4, pentagon: 5, hexagon: 6 };
  function isPolyType(t) { return t === 'triangle' || t === 'diamond' || t === 'pentagon' || t === 'hexagon' || t === 'star'; }
  // 形状/直线（描边/填充、实线/虚线）参数组适用的工具
  function isOutlineShapeType(t) { return t === 'rect' || t === 'roundRect' || t === 'ellipse' || t === 'triangle' || t === 'diamond' || t === 'pentagon' || t === 'hexagon' || t === 'star' || t === 'bubble' || t === 'line'; }
  function isFillShapeType(t) { return isOutlineShapeType(t) && t !== 'line'; }
  // 虚线 pattern（图像像素；按线宽缩放；旧数据无 dash = 实线）
  function dashPattern(s) { return (s && s.dash === 'dashed') ? [(s.width || 4) * annK() * 2.6, (s.width || 4) * annK() * 1.9] : []; }
  // 气泡：圆角矩形主体 + 左下方尾巴的单一路径（fill/stroke/预览/导出共用）
  function bubblePath(ctx, r) {
    var rad = Math.min(r.w, r.h) * 0.24;
    var bodyH = r.h * 0.76;
    var x = r.x, y = r.y, w = r.w;
    ctx.beginPath();
    ctx.moveTo(x + rad, y);
    ctx.lineTo(x + w - rad, y);
    ctx.quadraticCurveTo(x + w, y, x + w, y + rad);
    ctx.lineTo(x + w, y + bodyH - rad);
    ctx.quadraticCurveTo(x + w, y + bodyH, x + w - rad, y + bodyH);
    ctx.lineTo(x + w * 0.42, y + bodyH);
    ctx.lineTo(x + w * 0.12, y + r.h);
    ctx.lineTo(x + w * 0.2, y + bodyH);
    ctx.lineTo(x + rad, y + bodyH);
    ctx.quadraticCurveTo(x, y + bodyH, x, y + bodyH - rad);
    ctx.lineTo(x, y + rad);
    ctx.quadraticCurveTo(x, y, x + rad, y);
    ctx.closePath();
  }
  function bubblePathD(r) {
    var rad = Math.min(r.w, r.h) * 0.24, bodyH = r.h * 0.76, x = r.x, y = r.y, w = r.w;
    return 'M' + (x + rad) + ' ' + y +
      ' H' + (x + w - rad) + ' Q' + (x + w) + ' ' + y + ' ' + (x + w) + ' ' + (y + rad) +
      ' V' + (y + bodyH - rad) + ' Q' + (x + w) + ' ' + (y + bodyH) + ' ' + (x + w - rad) + ' ' + (y + bodyH) +
      ' H' + (x + w * 0.42) + ' L' + (x + w * 0.12) + ' ' + (y + r.h) + ' L' + (x + w * 0.2) + ' ' + (y + bodyH) +
      ' H' + (x + rad) + ' Q' + x + ' ' + (y + bodyH) + ' ' + x + ' ' + (y + bodyH - rad) +
      ' V' + (y + rad) + ' Q' + x + ' ' + y + ' ' + (x + rad) + ' ' + y + ' Z';
  }
  // 顶点：n 边正多边形（顶点朝上），按自身 min/max 归一化后映射到形状 bbox，
  // 顶点贴合 bbox（命中框/8 手柄/导出共用同一套几何）；菱形是 4 边的特例（上/右/下/左）。
  function shapePolygonPts(s) {
    var n = POLY_SIDES[s.type] || 3;
    var r = normRect(s.x1, s.y1, s.x2, s.y2);
    var unit = [];
    var minx = 1e9, miny = 1e9, maxx = -1e9, maxy = -1e9;
    var isStar = s.type === 'star';
    var count = isStar ? 10 : n;
    for (var i = 0; i < count; i++) {
      var a = -Math.PI / 2 + i * 2 * Math.PI / count;
      var rr = isStar ? ((i % 2 === 0) ? 1 : 0.42) : 1;
      var ux = Math.cos(a) * rr, uy = Math.sin(a) * rr;
      unit.push({ x: ux, y: uy });
      if (ux < minx) minx = ux; if (ux > maxx) maxx = ux;
      if (uy < miny) miny = uy; if (uy > maxy) maxy = uy;
    }
    var out = [];
    for (var j = 0; j < unit.length; j++) {
      out.push({
        x: r.x + (unit[j].x - minx) / Math.max(1e-6, maxx - minx) * r.w,
        y: r.y + (unit[j].y - miny) / Math.max(1e-6, maxy - miny) * r.h
      });
    }
    return out;
  }
  function tracePolygonPath(ctx, pts) {
    if (!pts || !pts.length) return;
    ctx.beginPath();
    ctx.moveTo(pts[0].x, pts[0].y);
    for (var i = 1; i < pts.length; i++) ctx.lineTo(pts[i].x, pts[i].y);
    ctx.closePath();
  }
  function shapeRot(s) { var r = Number(s && s.rot); return isFinite(r) ? r : 0; }
  function rotatePoint(p, c, a) {
    var cs = Math.cos(a), sn = Math.sin(a), dx = p.x - c.x, dy = p.y - c.y;
    return { x: c.x + dx * cs - dy * sn, y: c.y + dx * sn + dy * cs };
  }
  // 旋转中心 = 形状核心包围框中心（与 drawShape / modelHandles / applyHandleDrag 共用同一口径）。
  function shapePivot(s) {
    var b = coreBBox(s);
    return { x: b.x + b.w / 2, y: b.y + b.h / 2 };
  }

  // 沿 pts 的平滑路径（与画笔同一套二次贝塞尔）；单点只 moveTo，由调用方画圆点。
  function strokePtsPath(ctx, pts) {
    if (!pts || !pts.length) return false;
    ctx.beginPath();
    ctx.moveTo(pts[0].x, pts[0].y);
    for (var i = 1; i < pts.length - 1; i++) {
      var mx = (pts[i].x + pts[i + 1].x) / 2;
      var my = (pts[i].y + pts[i + 1].y) / 2;
      ctx.quadraticCurveTo(pts[i].x, pts[i].y, mx, my);
    }
    var last = pts[pts.length - 1];
    if (pts.length > 1) ctx.lineTo(last.x, last.y);
    return true;
  }

  // 用实心刷子把轨迹画到离屏 canvas 上（马赛克的 mask / 预览圆点都用它）。
  function paintBrushMask(ctx, pts, width) {
    ctx.fillStyle = '#ffffff';
    ctx.strokeStyle = '#ffffff';
    ctx.lineWidth = width;
    ctx.lineCap = 'round';
    ctx.lineJoin = 'round';
    if (!pts || !pts.length) return;
    if (pts.length === 1) {
      ctx.beginPath();
      ctx.arc(pts[0].x, pts[0].y, width / 2, 0, Math.PI * 2);
      ctx.fill();
      return;
    }
    strokePtsPath(ctx, pts);
    ctx.stroke();
  }

  // ===== 2026-12-31 改造（31 号方案 §1）：马赛克 v2 =====
  // 创建/渲染口径：
  //  - widthPx / blockPx / strength 在创建时按原图像素固化，渲染与导出不再乘 annK()；窗口缩放 50%/100%/200% 导出一致。
  //  - gridX0/gridY0 是该笔的块网格原点（图像像素）；绘制/导出/增量实时共用同一网格，保证松手前后逐像素一致。
  //  - 源永远是「裁剪后的原图」（state.baseCanvas / baseCanvas），不读 ctx.canvas → 只作用于原图，不把已有标注打码。
  //  - 旧数据（无 widthPx/blockPx，或没有 pts 的矩形选区）首次渲染时按旧公式现算一次并固化进 shape（向后兼容）。
  function mosaicStrengthFactor(st) { return st === 1 ? 0.75 : (st === 3 ? 1.5 : 1); }
  function mosaicBaseBlock(style) { return style === 'fine' ? 6 : (style === 'coarse' ? 18 : 10); }
  function mosaicMetrics(s) {
    if (!(s.widthPx > 0) || !(s.blockPx > 0)) {
      var k = annK();
      var st = s.style || 'block';
      var factor = mosaicStrengthFactor(s.strength || 2);
      if (s.type === 'mosaic' && s.pts && s.pts.length) {
        s.widthPx = Math.max(18, Math.round((s.width || 4) * k * 4));
      } else {
        s.widthPx = Math.max(18, Math.round((s.width || 4) * k * 4));
      }
      if (st === 'blur') s.blockPx = Math.max(3, Math.round(6 * k * factor));
      else if (st === 'solid') s.blockPx = 8;
      else {
        var b = mosaicBaseBlock(st);
        s.blockPx = Math.max(st === 'fine' ? 5 : (st === 'coarse' ? 14 : 8), Math.round(b * k * factor));
      }
      if (typeof s.strength !== 'number') s.strength = 2;
    }
    if (!isFinite(s.gridX0) || !isFinite(s.gridY0)) {
      var r = mosaicStrokeBounds(s);
      var block = Math.max(1, s.blockPx);
      // 网格相位取笔触起点包围盒左上（整数像素），之后只按整块平移，保证同笔各帧块相位一致
      s.gridX0 = Math.floor(r.minx);
      s.gridY0 = Math.floor(r.miny);
    }
    return s;
  }
  // 笔触（pts）或旧矩形选区的未对齐包围盒（含笔刷半径）。
  function mosaicStrokeBounds(s) {
    var half = (s.widthPx || 18) / 2 + 1;
    var minx = 1e9, miny = 1e9, maxx = -1e9, maxy = -1e9;
    if (s.pts && s.pts.length) {
      for (var i = 0; i < s.pts.length; i++) {
        var q = s.pts[i];
        if (q.x < minx) minx = q.x; if (q.x > maxx) maxx = q.x;
        if (q.y < miny) miny = q.y; if (q.y > maxy) maxy = q.y;
      }
      minx -= half; maxx += half; miny -= half; maxy += half;
    } else if (s.x1 !== undefined) {
      var r = normRect(s.x1, s.y1, s.x2, s.y2);
      minx = r.x; miny = r.y; maxx = r.x + r.w; maxy = r.y + r.h;
      half = 0;
    } else {
      return { minx: 0, miny: 0, maxx: 0, maxy: 0, half: half };
    }
    return { minx: minx, miny: miny, maxx: maxx, maxy: maxy, half: half };
  }
  // 新建马赛克 shape（pointerdown 时调用）：固化 widthPx / blockPx / strength / gridX0 / gridY0 / color。
  function newMosaicShape(p) {
    var st = state.mosaicStyle || 'block';
    var k = annK();
    var strength = Math.max(1, Math.min(3, Number(state.mosaicStrength) || 2));
    var factor = mosaicStrengthFactor(strength);
    var widthPx = Math.max(18, Math.round((state.width || 4) * k * 4));
    var blockPx;
    if (st === 'blur') blockPx = Math.max(3, Math.round(6 * k * factor));
    else if (st === 'solid') blockPx = 8;
    else {
      blockPx = Math.max(st === 'fine' ? 5 : (st === 'coarse' ? 14 : 8), Math.round(mosaicBaseBlock(st) * k * factor));
    }
    var half = widthPx / 2 + 1;
    // 网格原点 = 起笔包围盒左上（整数像素）；以后扩展只按整块对齐，相位稳定 → 拖动中与松手/导出逐像素一致
    var gridX0 = Math.floor(p.x - half);
    var gridY0 = Math.floor(p.y - half);
    return {
      type: 'mosaic', pts: [p], style: st, width: state.width, widthPx: widthPx, blockPx: blockPx,
      strength: strength, color: state.color, gridX0: gridX0, gridY0: gridY0,
      brushSlider: state.width    // 记录创建时滑杆值：选中后改笔粗档位按比例换算 widthPx（保持固化语义）
    };
  }
  // 写死块网格后的对齐范围：返回 grid 对齐的矩形（可能超出画布，绘制时由 canvas 自然裁剪）。
  function mosaicAlignedRect(s, fromIndex) {
    mosaicMetrics(s);
    var block = Math.max(1, s.blockPx);
    var half = s.widthPx / 2 + 1;
    var pts = s.pts || [];
    var minx = 1e9, miny = 1e9, maxx = -1e9, maxy = -1e9;
    var start = Math.max(0, fromIndex || 0);
    if (pts.length) {
      for (var i = start; i < pts.length; i++) {
        var q = pts[i];
        if (q.x < minx) minx = q.x; if (q.x > maxx) maxx = q.x;
        if (q.y < miny) miny = q.y; if (q.y > maxy) maxy = q.y;
      }
    } else if (s.x1 !== undefined) {
      var r = normRect(s.x1, s.y1, s.x2, s.y2);
      minx = r.x; miny = r.y; maxx = r.x + r.w; maxy = r.y + r.h; half = 0;
    }
    if (minx === 1e9) return null;
    var x0 = s.gridX0 + Math.floor((minx - half - s.gridX0) / block) * block;
    var y0 = s.gridY0 + Math.floor((miny - half - s.gridY0) / block) * block;
    var x1 = s.gridX0 + Math.ceil((maxx + half - s.gridX0) / block) * block;
    var y1 = s.gridY0 + Math.ceil((maxy + half - s.gridY0) / block) * block;
    return { x0: x0, y0: y0, x1: x1, y1: y1 };
  }
  // 把 src 的 bbox 区域做成「脱敏结果层」（像素化/圆点/模糊/纯色），再用笔刷 mask 只留下轨迹覆盖区。
  // ctx: 目标 2D context；s: mosaic shape；src: 裁剪后的原图 canvas（与 ctx 同坐标空间）；region: 可选（增量脏区，已对齐网格）。
  function drawMosaicStroke(ctx, s, src, region) {
    mosaicMetrics(s);
    var W = ctx.canvas.width, H = ctx.canvas.height;
    var bw = s.widthPx, half = bw / 2 + 1;
    var block = Math.max(1, s.blockPx);
    var mstyle = s.style || 'block';
    var pts = s.pts || [];
    var minx = 1e9, miny = 1e9, maxx = -1e9, maxy = -1e9;
    if (pts.length) {
      for (var i = 0; i < pts.length; i++) {
        var q = pts[i];
        if (q.x < minx) minx = q.x; if (q.x > maxx) maxx = q.x;
        if (q.y < miny) miny = q.y; if (q.y > maxy) maxy = q.y;
      }
      minx -= half; maxx += half; miny -= half; maxy += half;
    } else if (s.x1 !== undefined) {
      var rr0 = normRect(s.x1, s.y1, s.x2, s.y2);
      minx = rr0.x; miny = rr0.y; maxx = rr0.x + rr0.w; maxy = rr0.y + rr0.h; half = 0;
    } else return;
    var gx0 = s.gridX0 + Math.floor((minx - s.gridX0) / block) * block;
    var gy0 = s.gridY0 + Math.floor((miny - s.gridY0) / block) * block;
    var gx1 = s.gridX0 + Math.ceil((maxx - s.gridX0) / block) * block;
    var gy1 = s.gridY0 + Math.ceil((maxy - s.gridY0) / block) * block;
    if (region) {
      gx0 = Math.max(gx0, region.x0); gy0 = Math.max(gy0, region.y0);
      gx1 = Math.min(gx1, region.x1); gy1 = Math.min(gy1, region.y1);
    }
    // 只在画布内需要画的区块（网格仍以 gridX0/Y0 对齐，不因裁剪改动块相位）
    var visx0 = Math.max(0, gx0), visy0 = Math.max(0, gy0);
    var visx1 = Math.min(W, gx1), visy1 = Math.min(H, gy1);
    if (visx1 <= visx0 || visy1 <= visy0) return;
    // 采样时也把网格原点放在 gx0（与 region 网格对齐）；裁到画布视觉区时补齐相位
    var x0 = gx0, y0 = gy0;
    var rw = gx1 - gx0, rh = gy1 - gy0;
    if (rw < 1 || rh < 1) return;
    var tw = Math.max(1, Math.round(rw / block)), th = Math.max(1, Math.round(rh / block));
    var layer = makeCanvas(rw, rh);
    var lctx = layer.getContext('2d');
    if (mstyle === 'solid') {
      var aS = s.strength === 1 ? 0.8 : (s.strength === 3 ? 1 : 0.92);
      lctx.fillStyle = hexToRgba(s.color || '#ff3b30', aS);
      lctx.fillRect(0, 0, rw, rh);
    } else if (mstyle === 'blur' && typeof lctx.filter === 'string') {
      // 模糊：按 blockPx（创建时 = 模糊半径像素）从原图做高斯模糊；源区域外扩避免边缘透明渗入
      var pad = Math.ceil(block * 2);
      var ex0 = x0 - pad, ey0 = y0 - pad, exw = rw + pad * 2, exh = rh + pad * 2;
      var bc = makeCanvas(exw, exh);
      var bx = bc.getContext('2d');
      bx.filter = 'blur(' + block + 'px)';
      bx.imageSmoothingEnabled = true;
      if (src) bx.drawImage(src, ex0, ey0, exw, exh, 0, 0, exw, exh);
      lctx.imageSmoothingEnabled = true;
      lctx.drawImage(bc, pad, pad, rw, rh, 0, 0, rw, rh);
    } else {
      // 像素化/圆点：先从原图 bbox 缩到块均色，再 nearest 放大回原尺寸（块大小=blockPx）
      var small = makeCanvas(tw, th);
      var sctx = small.getContext('2d');
      sctx.imageSmoothingEnabled = true;
      sctx.imageSmoothingQuality = 'high';
      if (src) sctx.drawImage(src, x0, y0, rw, rh, 0, 0, tw, th);
      if (mstyle === 'dots') {
        var sdat = sctx.getImageData(0, 0, tw, th).data;
        for (var yy = 0; yy < th; yy++) {
          for (var xx = 0; xx < tw; xx++) {
            var oo = (yy * tw + xx) * 4;
            lctx.fillStyle = 'rgb(' + sdat[oo] + ',' + sdat[oo + 1] + ',' + sdat[oo + 2] + ')';
            lctx.beginPath();
            lctx.arc((xx + 0.5) * block, (yy + 0.5) * block, block * 0.56, 0, Math.PI * 2);
            lctx.fill();
          }
        }
      } else {
        lctx.imageSmoothingEnabled = false;
        lctx.drawImage(small, 0, 0, tw, th, 0, 0, rw, rh);
      }
    }
    // 用整条 j 轨迹的笔刷 mask 只留下覆盖区（增量重算同一 mask 在脏区里的部分，结果与全量一致）
    lctx.setTransform(1, 0, 0, 1, 0, 0);
    lctx.globalCompositeOperation = 'destination-in';
    lctx.save();
    lctx.translate(-x0, -y0);
    if (pts.length) paintBrushMask(lctx, pts, bw);
    else if (s.x1 !== undefined) { var rm = normRect(s.x1, s.y1, s.x2, s.y2); lctx.fillStyle = '#ffffff'; lctx.fillRect(rm.x, rm.y, rm.w, rm.h); }
    lctx.restore();
    ctx.save();
    ctx.imageSmoothingEnabled = false;
    ctx.drawImage(layer, x0, y0);
    ctx.restore();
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

  // 2026-12-31：env 可选 { base: 裁剪后原图 canvas, region: 增量脏区 }；马赛克只读 env.base（脱敏层源=原图）。
  function drawShape(ctx, s, env) {
    var W = ctx.canvas.width, H = ctx.canvas.height;
    ctx.save();
    ctx.lineJoin = 'round';
    ctx.lineCap = 'round';
    // P1-6：以形状核心 bbox 中心旋转绘制；导出 composePNG 走同一 drawShape，自动一致。
    if (rotatableType(s.type)) {
      var rot0 = shapeRot(s);
      if (rot0) {
        var pv0 = shapePivot(s);
        ctx.translate(pv0.x, pv0.y);
        ctx.rotate(rot0);
        ctx.translate(-pv0.x, -pv0.y);
      }
    }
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
          var headStyle = s.head || 'solid';
          ctx.strokeStyle = s.color;
          ctx.fillStyle = s.color;
          ctx.lineWidth = s.width * annK();
          ctx.setLineDash(dashPattern(s));
          ctx.beginPath();
          if (headStyle === 'both') {
            ctx.moveTo(s.x1 + Math.cos(g.ang) * g.head * 0.55, s.y1 + Math.sin(g.ang) * g.head * 0.55);
          } else {
            ctx.moveTo(s.x1, s.y1);
          }
          ctx.lineTo(g.lineX, g.lineY);
          ctx.stroke();
          ctx.setLineDash([]);
          if (headStyle === 'thin') {
            // 细线（开放）箭头：两翼用细线画，不填充
            ctx.lineWidth = Math.max(1, s.width * annK() * 0.55);
            ctx.beginPath();
            ctx.moveTo(g.h1x, g.h1y); ctx.lineTo(s.x2, s.y2); ctx.lineTo(g.h2x, g.h2y);
            ctx.stroke();
          } else {
            ctx.beginPath();
            ctx.moveTo(s.x2, s.y2);
            ctx.lineTo(g.h1x, g.h1y);
            ctx.lineTo(g.h2x, g.h2y);
            ctx.closePath();
            ctx.fill();
            if (headStyle === 'both') {
              ctx.beginPath();
              ctx.moveTo(s.x1, s.y1);
              ctx.lineTo(g.b1x, g.b1y);
              ctx.lineTo(g.b2x, g.b2y);
              ctx.closePath();
              ctx.fill();
            }
          }
          break;
        }
        case 'line': {
          if (Math.hypot(s.x2 - s.x1, s.y2 - s.y1) < 1) break;
          ctx.strokeStyle = s.color;
          ctx.lineWidth = s.width * annK();
          ctx.beginPath();
          ctx.moveTo(s.x1, s.y1);
          ctx.lineTo(s.x2, s.y2);
          ctx.setLineDash(dashPattern(s));
          ctx.stroke();
          ctx.setLineDash([]);
          break;
        }
        case 'rect': {
          var r = normRect(s.x1, s.y1, s.x2, s.y2);
          ctx.strokeStyle = s.color;
          ctx.lineWidth = s.width * annK();
          ctx.beginPath();
          ctx.rect(r.x, r.y, r.w, r.h);
          if (s.fill === 'fill') { ctx.fillStyle = s.color; ctx.fill(); }
          ctx.setLineDash(dashPattern(s));
          ctx.stroke();
          ctx.setLineDash([]);
          break;
        }
        case 'roundRect': {
          var r2 = normRect(s.x1, s.y1, s.x2, s.y2);
          if (r2.w < 0.5 || r2.h < 0.5) break;
          ctx.strokeStyle = s.color;
          ctx.fillStyle = s.color;
          ctx.lineWidth = s.width * annK();
          roundRectPath(ctx, r2.x, r2.y, r2.w, r2.h, Math.min(r2.w, r2.h) * 0.18);
          if (s.fill === 'fill') ctx.fill();
          ctx.setLineDash(dashPattern(s));
          ctx.stroke();
          ctx.setLineDash([]);
          break;
        }
        case 'ellipse': {
          var r3 = normRect(s.x1, s.y1, s.x2, s.y2);
          ctx.strokeStyle = s.color;
          ctx.fillStyle = s.color;
          ctx.lineWidth = s.width * annK();
          ctx.beginPath();
          ctx.ellipse(r3.x + r3.w / 2, r3.y + r3.h / 2, Math.max(0.5, r3.w / 2), Math.max(0.5, r3.h / 2), 0, 0, Math.PI * 2);
          if (s.fill === 'fill') ctx.fill();
          ctx.setLineDash(dashPattern(s));
          ctx.stroke();
          ctx.setLineDash([]);
          break;
        }
        // B3：三角形/菱形/五边形/六边形/星形（实心/描边、实线/虚线、bbox、手柄、旋转、导出同一套）
        case 'triangle':
        case 'diamond':
        case 'pentagon':
        case 'hexagon':
        case 'star': {
          var rp = normRect(s.x1, s.y1, s.x2, s.y2);
          if (rp.w < 0.5 || rp.h < 0.5) break;
          ctx.strokeStyle = s.color;
          ctx.fillStyle = s.color;
          ctx.lineWidth = s.width * annK();
          tracePolygonPath(ctx, shapePolygonPts(s));
          if (s.fill === 'fill') ctx.fill();
          ctx.setLineDash(dashPattern(s));
          ctx.stroke();
          ctx.setLineDash([]);
          break;
        }
        // 2026-12-31：气泡（圆角主体 + 左下尾巴；描边/实心、虚线、导出共用）
        case 'bubble': {
          var rb = normRect(s.x1, s.y1, s.x2, s.y2);
          if (rb.w < 0.5 || rb.h < 0.5) break;
          ctx.strokeStyle = s.color;
          ctx.fillStyle = s.color;
          ctx.lineWidth = s.width * annK();
          bubblePath(ctx, rb);
          if (s.fill === 'fill') ctx.fill();
          ctx.setLineDash(dashPattern(s));
          ctx.stroke();
          ctx.setLineDash([]);
          break;
        }
        case 'number': {
          // P0-3：步骤气泡（浮引帧：白底、彩色环、彩色数字、彩色实心尖尾、轻阴影）。
          // 旧 number 数据没有 tail 字段，这里按默认左下尾渲染成步骤气泡（兼容旧数据）。
          var radius = (s.radius || 18) * annK();
          var tail = stepTail(s);
          var tipx = s.x + tail.dx * radius, tipy = s.y + tail.dy * radius;
          var vx = tipx - s.x, vy = tipy - s.y, vlen = Math.hypot(vx, vy);
          ctx.save();
          ctx.shadowColor = 'rgba(15,23,42,0.22)';
          ctx.shadowBlur = Math.max(2, radius * 0.24);
          ctx.shadowOffsetY = Math.max(1, radius * 0.10);
          if (vlen > radius * 0.3) {
            var ux = vx / vlen, uy = vy / vlen, nx = -uy, ny = ux;
            var spread = 0.62, cs = Math.cos(spread), sn = Math.sin(spread);
            var p1x = s.x + radius * (ux * cs + nx * sn), p1y = s.y + radius * (uy * cs + ny * sn);
            var p2x = s.x + radius * (ux * cs - nx * sn), p2y = s.y + radius * (uy * cs - ny * sn);
            ctx.fillStyle = s.color;
            ctx.beginPath();
            ctx.moveTo(p1x, p1y);
            ctx.lineTo(tipx, tipy);
            ctx.lineTo(p2x, p2y);
            ctx.closePath();
            ctx.fill();
          }
          ctx.fillStyle = '#ffffff';
          ctx.beginPath();
          ctx.arc(s.x, s.y, radius, 0, Math.PI * 2);
          ctx.fill();
          ctx.restore();
          ctx.strokeStyle = s.color;
          ctx.lineWidth = Math.max(1.5, radius * 0.15);
          ctx.beginPath();
          ctx.arc(s.x, s.y, radius, 0, Math.PI * 2);
          ctx.stroke();
          ctx.fillStyle = s.color;
          ctx.font = '700 ' + Math.round(radius * 1.08) + 'px -apple-system, "PingFang SC", "Helvetica Neue", Arial, sans-serif';
          ctx.textAlign = 'center';
          ctx.textBaseline = 'middle';
          ctx.fillText(String(s.n), s.x, s.y + radius * 0.04);
          break;
        }
        case 'sticker': {
          // P1-9/K：向量笑脸贴纸（圆脸用形状颜色，眼睛/嘴深色），可选中/拖动/缩放/旋转。
          var sr = (s.r || 20) * annK();
          var skullDark = '#3a2b00';
          ctx.fillStyle = s.color || '#FFD60A';
          ctx.beginPath();
          ctx.arc(s.x, s.y, sr, 0, Math.PI * 2);
          ctx.fill();
          ctx.strokeStyle = 'rgba(58,43,0,0.35)';
          ctx.lineWidth = Math.max(1, sr * 0.06);
          ctx.beginPath();
          ctx.arc(s.x, s.y, sr, 0, Math.PI * 2);
          ctx.stroke();
          ctx.fillStyle = skullDark;
          ctx.beginPath();
          ctx.arc(s.x - sr * 0.32, s.y - sr * 0.18, sr * 0.11, 0, Math.PI * 2);
          ctx.fill();
          ctx.beginPath();
          ctx.arc(s.x + sr * 0.32, s.y - sr * 0.18, sr * 0.11, 0, Math.PI * 2);
          ctx.fill();
          ctx.strokeStyle = skullDark;
          ctx.lineWidth = Math.max(1.5, sr * 0.12);
          ctx.beginPath();
          ctx.arc(s.x, s.y + sr * 0.02, sr * 0.42, Math.PI * 0.18, Math.PI * 0.82);
          ctx.stroke();
          break;
        }
        case 'text': {
          var size = (s.size || 28) * annK();
          var lh = Math.round(size * 1.32);
          var baseOff = textBaselineOffset(ctx, size, lh);
          // 提交时记录的 wrap（图像像素）= 编辑框当前屏幕宽度按显示缩放换算；超出就软换行，
          // 与 textarea 里的折行一致；没有 wrap（旧形状/程序构造）按硬换行画。
          var lines = softWrapText(ctx, s.text, size, s.wrap || 0);
          // 2026-12-31：Aa = 文字底色（不是字体选择器）：有底色时先画底色圆角块，文字不再加投影。
          if (s.bg) {
            ctx.save();
            ctx.font = textFont(size);
            var maxw = 0;
            for (var bwi = 0; bwi < lines.length; bwi++) maxw = Math.max(maxw, ctx.measureText(lines[bwi]).width);
            var bpad = Math.max(3, size * 0.22);
            var bgW = maxw + bpad * 2, bgH = lines.length * lh + bpad * 0.8;
            roundRectPath(ctx, s.x - bpad, s.y - bpad * 0.4, bgW, bgH, Math.min(size * 0.28, 10 * annK()));
            ctx.fillStyle = s.bg;
            ctx.fill();
            ctx.restore();
          }
          ctx.fillStyle = s.color;
          ctx.font = textFont(size);
          ctx.textAlign = 'left';
          ctx.textBaseline = 'alphabetic';
          if (!s.bg) {
            ctx.shadowColor = 'rgba(0,0,0,0.42)';
            ctx.shadowBlur = Math.max(2, size * 0.12);
            ctx.shadowOffsetY = 1;
          }
          for (var k = 0; k < lines.length; k++) ctx.fillText(lines[k], s.x, s.y + k * lh + baseOff);
          break;
        }
        case 'highlight': {
          if (s.pts && s.pts.length) {
            // P1-1：荧光笔涂抹（pts 轨迹 + 半透明粗笔刷）
            if (s.pts.length === 1) {
              ctx.fillStyle = hexToRgba(s.color, 0.32);
              ctx.beginPath();
              ctx.arc(s.pts[0].x, s.pts[0].y, toolStrokeWidth(s) / 2, 0, Math.PI * 2);
              ctx.fill();
              break;
            }
            ctx.strokeStyle = hexToRgba(s.color, 0.32);
            ctx.lineWidth = toolStrokeWidth(s);
            ctx.lineCap = 'round';
            ctx.lineJoin = 'round';
            strokePtsPath(ctx, s.pts);
            ctx.stroke();
            break;
          }
          // 旧数据兼容：矩形半透明填充
          var r4 = normRect(s.x1, s.y1, s.x2, s.y2);
          ctx.fillStyle = hexToRgba(s.color, 0.32);
          ctx.fillRect(r4.x, r4.y, r4.w, r4.h);
          break;
        }
        case 'mosaic': {
          if (s.pts && s.pts.length) {
            drawMosaicStroke(ctx, s, env && env.base, env && env.region);
            break;
          }
          // 旧数据兼容：矩形选区（无 pts）：仍从状态脱敏（源=原图），不读 ctx.canvas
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
        // 2026-12-31：放大镜——框选区域显示原图对应区域的 zoom 倍放大内容（渲染与导出同一 drawShape）。
        case 'magnifier': {
          var rm = normRect(s.x1, s.y1, s.x2, s.y2);
          if (rm.w < 6 || rm.h < 6) break;
          var mz = Math.max(1.2, Math.min(4, Number(s.zoom) || 2));
          var cw = state.crop.w, ch = state.crop.h;
          var sw = Math.min(cw, rm.w / mz), sh = Math.min(ch, rm.h / mz);
          var scx = state.crop.x + rm.x + rm.w / 2, scy = state.crop.y + rm.y + rm.h / 2;
          var sx = Math.max(state.crop.x, Math.min(state.crop.x + cw - sw, scx - sw / 2));
          var sy = Math.max(state.crop.y, Math.min(state.crop.y + ch - sh, scy - sh / 2));
          var mrad = Math.min(rm.w, rm.h) * 0.14;
          ctx.save();
          roundRectPath(ctx, rm.x, rm.y, rm.w, rm.h, mrad);
          ctx.clip();
          ctx.fillStyle = '#ffffff';
          ctx.fillRect(rm.x, rm.y, rm.w, rm.h);
          if (state.img && sw > 0 && sh > 0) {
            ctx.imageSmoothingEnabled = true;
            ctx.imageSmoothingQuality = 'high';
            ctx.drawImage(state.img, sx, sy, sw, sh, rm.x, rm.y, rm.w, rm.h);
          }
          ctx.restore();
          ctx.strokeStyle = s.color || '#2f6bff';
          ctx.lineWidth = Math.max(1.5, (s.width || 3) * annK() * 0.6);
          roundRectPath(ctx, rm.x, rm.y, rm.w, rm.h, mrad);
          ctx.stroke();
          break;
        }
        // 2026-12-31：水印——文字 + 透明度；平铺（整幅斜向）或单处（九宫格位置）；渲染与导出同一 drawShape。
        case 'watermark': {
          var wtext = String(s.text || '').trim();
          if (!wtext) break;
          var wAlpha = Math.max(0.03, Math.min(0.95, typeof s.opacity === 'number' ? s.opacity : 0.25));
          ctx.font = '700 ' + Math.max(10, Number(s.size) || Math.max(22, Math.round(Math.min(W, H) / 16))) + 'px -apple-system, "PingFang SC", "Helvetica Neue", Arial, sans-serif';
          ctx.fillStyle = hexToRgba(s.color || '#ffffff', wAlpha);
          ctx.textAlign = 'left';
          ctx.textBaseline = 'middle';
          var wang = (typeof s.angle === 'number' ? s.angle : -30) * Math.PI / 180;
          if (s.mode === 'single') {
            var pos = s.pos || 'center';
            var col = (pos.indexOf('Left') >= 0 || pos === 'left') ? 0 : ((pos.indexOf('Right') >= 0 || pos === 'right') ? 2 : 1);
            var row = (pos.indexOf('Top') >= 0 || pos === 'top') ? 0 : ((pos.indexOf('Bottom') >= 0 || pos === 'bottom') ? 2 : 1);
            ctx.save();
            ctx.translate(W * (col === 0 ? 0.12 : (col === 2 ? 0.88 : 0.5)), H * (row === 0 ? 0.12 : (row === 2 ? 0.88 : 0.5)));
            ctx.rotate(wang);
            ctx.textAlign = 'center';
            ctx.fillText(wtext, 0, 0);
            ctx.restore();
            break;
          }
          // 平铺：整幅斜向错行铺满（以画布中心为原点、clip 到画布）
          var twm = Math.max(1, ctx.measureText(wtext).width);
          var fsW = (typeof s.size === 'number' && s.size > 0) ? s.size : Math.max(22, Math.round(Math.min(W, H) / 16));
          var stepX = twm + Math.max(36, Math.round(twm * 0.85));
          var stepY = Math.max(fsW * 2.6, 36);
          var diag = Math.hypot(W, H) / 2 + stepX + stepY;
          ctx.save();
          ctx.beginPath();
          ctx.rect(0, 0, W, H);
          ctx.clip();
          ctx.translate(W / 2, H / 2);
          ctx.rotate(wang);
          var wrow = 0;
          for (var wy = -diag; wy <= diag; wy += stepY) {
            var woff = (wrow % 2) ? stepX / 2 : 0;
            for (var wx = -diag - stepX + woff; wx <= diag; wx += stepX) ctx.fillText(wtext, wx, wy);
            wrow++;
          }
          ctx.restore();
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

  // B9 回修：正在重编辑（state.textEdit.editIdx>=0）的那个 text 对象不参与 canvas/导出绘制，
  // 否则旧文字会以完整不透明度画在 textarea 底下，与新输入的文字叠印；提交/取消后恢复绘制。
  function editingShapeIdx() {
    var te = state.textEdit;
    if (!te || typeof te.editIdx !== 'number' || te.editIdx < 0) return -1;
    return te.editIdx;
  }

  // 2026-12-31：裁剪后的原图缓存（马赛克脱敏层 / 识字的唯一源）。缩放显示不改它；crop 或图变了才重建。
  function ensureBaseCanvas() {
    var W = Math.max(1, Math.round(state.crop.w)), H = Math.max(1, Math.round(state.crop.h));
    var bc = state.baseCanvas;
    if (!bc || bc.width !== W || bc.height !== H || state.baseCropX !== state.crop.x || state.baseCropY !== state.crop.y ||
        state.baseCropW !== state.crop.w || state.baseCropH !== state.crop.h || state.baseImg !== state.img) {
      bc = makeCanvas(W, H);
      var bx = bc.getContext('2d');
      bx.imageSmoothingEnabled = true;
      bx.imageSmoothingQuality = 'high';
      if (state.img) bx.drawImage(state.img, state.crop.x, state.crop.y, state.crop.w, state.crop.h, 0, 0, W, H);
      state.baseCanvas = bc;
      state.baseCropX = state.crop.x; state.baseCropY = state.crop.y;
      state.baseCropW = state.crop.w; state.baseCropH = state.crop.h; state.baseImg = state.img;
    }
    return bc;
  }

  // 合成管线（单一事实源）：底图 → 脱敏层（马赛克/模糊/纯色，只读原图）→ 其他标注（按数组顺序）。
  // render() 与 composePNG() 都调用它；includeDraft 时把正在拖的马赛克草稿并入脱敏层（实时拖动的结果）。
  function paintShapes(ctx, base, skipIdx, includeDraft) {
    var W = ctx.canvas.width, H = ctx.canvas.height;
    ctx.imageSmoothingEnabled = true;
    ctx.imageSmoothingQuality = 'high';
    ctx.drawImage(base, 0, 0, W, H);
    var i;
    for (i = 0; i < state.shapes.length; i++) {
      if (state.shapes[i].type === 'mosaic') drawShape(ctx, state.shapes[i], { base: base });
    }
    if (includeDraft && state.draft && state.draft.type === 'mosaic') drawShape(ctx, state.draft, { base: base });
    for (i = 0; i < state.shapes.length; i++) {
      if (i === skipIdx || state.shapes[i].type === 'mosaic') continue;
      drawShape(ctx, state.shapes[i], { base: base });
    }
  }

  // 增量实时马赛克（rAF 节流，dirty bbox）：在统一离屏合成画布上只重画脏区（底图 → 脱敏层(已提交+草稿) → 其他标注），
  // 再把脏区 1:1 blit 到显示画布。离屏画布与 render()/composePNG() 同一张、同一绘制函数 → 拖动中/松手后/导出逐像素一致。
  function paintLiveMosaic(region) {
    if (!state.img || !region) return;
    var size = canvasSize();
    var W = size.w, H = size.h;
    var comp = state._compCanvas;
    if (!comp || comp.width !== W || comp.height !== H) { render(); comp = state._compCanvas; }
    if (!comp) return;
    var rx0 = Math.max(0, region.x0), ry0 = Math.max(0, region.y0);
    var rx1 = Math.min(W, region.x1), ry1 = Math.min(H, region.y1);
    if (rx1 <= rx0 || ry1 <= ry0) return;
    var base = ensureBaseCanvas();
    var ctx = comp.getContext('2d');
    ctx.save();
    ctx.beginPath();
    ctx.rect(rx0, ry0, rx1 - rx0, ry1 - ry0);
    ctx.clip();
    ctx.imageSmoothingEnabled = true;
    ctx.imageSmoothingQuality = 'high';
    ctx.drawImage(base, 0, 0, W, H);
    for (var i = 0; i < state.shapes.length; i++) {
      if (state.shapes[i].type === 'mosaic') drawShape(ctx, state.shapes[i], { base: base, region: region });
    }
    if (state.draft && state.draft.type === 'mosaic') drawShape(ctx, state.draft, { base: base, region: region });
    ctx.restore();
    var skip = editingShapeIdx();
    for (var j = 0; j < state.shapes.length; j++) {
      var s2 = state.shapes[j];
      if (j === skip || s2.type === 'mosaic') continue;
      var bb = shapeBBox(s2);
      var margin = 48;   // 投影/描边余量
      if (bb.x - margin > rx1 || bb.x + bb.w + margin < rx0 || bb.y - margin > ry1 || bb.y + bb.h + margin < ry0) continue;
      drawShape(ctx, s2, { base: base });
    }
    // 只把脏区 1:1 贴到显示画布（不缩放、不重采样）
    var dctx = els.canvas.getContext('2d');
    dctx.save();
    dctx.imageSmoothingEnabled = false;
    dctx.drawImage(comp, rx0, ry0, rx1 - rx0, ry1 - ry0, rx0, ry0, rx1 - rx0, ry1 - ry0);
    dctx.restore();
  }

  // 2026-12-31：离屏合成画布缓存。render()（显示画布）与 composePNG()（导出）都从这一张离屏画布的像素来：
  // WKWebView 显示画布（GPU 2D）与离屏画布的文字抗锯齿会有细微差异，统一到同一离屏画布后
  // 「所见即所得 / 导出与屏幕逐像素一致」成立；显示画布只做 1:1 blit。
  function compositeCanvas(includeDraft) {
    var size = canvasSize();
    var W = size.w, H = size.h;
    var cc = state._compCanvas;
    if (!cc) { cc = document.createElement('canvas'); state._compCanvas = cc; }
    if (cc.width !== W) cc.width = W;
    if (cc.height !== H) cc.height = H;
    var ctx = cc.getContext('2d');
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    ctx.clearRect(0, 0, W, H);
    var base = ensureBaseCanvas();
    paintShapes(ctx, base, editingShapeIdx(), !!includeDraft);
    // 放大镜拖框时实时显示放大内容（进 canvas；不走 SVG 虚框草稿）
    if (includeDraft && state.draft && state.draft.type === 'magnifier') drawShape(ctx, state.draft, { base: base });
    return cc;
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
    var comp = compositeCanvas(true);
    ctx.imageSmoothingEnabled = false;
    ctx.drawImage(comp, 0, 0);
    ctx.imageSmoothingEnabled = true;
    els.svg.setAttribute('viewBox', '0 0 ' + W + ' ' + H);
    drawOverlay();
    updateInfo();
  }

  function composePNG() {
    var comp = compositeCanvas(false);
    return comp.toDataURL('image/png');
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

  function draftFillOf(s) { return (s.fill === 'fill') ? (s.color || '#ff3b30') : 'none'; }
  function draftDashOf(s, sw) { return (s.dash === 'dashed') ? ((sw * 2.6).toFixed(1) + ' ' + (sw * 1.9).toFixed(1)) : ''; }
  function setSv(el, attrs) {
    for (var k in attrs) if (Object.prototype.hasOwnProperty.call(attrs, k) && attrs[k] !== undefined && attrs[k] !== null) el.setAttribute(k, String(attrs[k]));
    return el;
  }
  // 2026-12-31：马赛克/放大镜不再走 SVG 草稿（它们的最终效果直接在 canvas 上实时绘制）。
  // 这里只保留其它工具的「拖动中草图」：形状按 fill/dash/箭头端样式画；高亮本身半透明（最终效果）。
  function buildDraftPreview(s) {
    var out = [];
    var color = s.color || '#ff3b30';
    var sw = Math.max(1, (s.width || 4) * annK());
    var fill = draftFillOf(s);
    var dash = draftDashOf(s, sw);
    if (s.type === 'mosaic' || s.type === 'magnifier' || s.type === 'watermark') {
      return out;
    } else if (s.type === 'pen') {
      var pts = (s.pts || []).map(function (p) { return p.x.toFixed(1) + ',' + p.y.toFixed(1); }).join(' ');
      out.push(svgEl('polyline', { points: pts, fill: 'none', stroke: color, 'stroke-width': sw, 'stroke-linecap': 'round', 'stroke-linejoin': 'round' }));
    } else if (s.type === 'arrow') {
      var g = arrowGeometry(s);
      var headStyle = s.head || 'solid';
      if (g.len >= 1) {
        var x1a = headStyle === 'both' ? s.x1 + Math.cos(g.ang) * g.head * 0.55 : s.x1;
        var y1a = headStyle === 'both' ? s.y1 + Math.sin(g.ang) * g.head * 0.55 : s.y1;
        out.push(svgEl('line', setSv(svgEl('line'), { x1: x1a, y1: y1a, x2: g.lineX, y2: g.lineY, stroke: color, 'stroke-width': sw, 'stroke-linecap': 'round', 'stroke-dasharray': dash || undefined })));
        if (headStyle === 'thin') {
          out.push(svgEl('polyline', { points: g.h1x + ',' + g.h1y + ' ' + s.x2 + ',' + s.y2 + ' ' + g.h2x + ',' + g.h2y, fill: 'none', stroke: color, 'stroke-width': Math.max(1, sw * 0.55), 'stroke-linecap': 'round', 'stroke-linejoin': 'round' }));
        } else {
          out.push(svgEl('polygon', { points: s.x2 + ',' + s.y2 + ' ' + g.h1x + ',' + g.h1y + ' ' + g.h2x + ',' + g.h2y, fill: color }));
          if (headStyle === 'both') out.push(svgEl('polygon', { points: s.x1 + ',' + s.y1 + ' ' + g.b1x + ',' + g.b1y + ' ' + g.b2x + ',' + g.b2y, fill: color }));
        }
      }
    } else if (s.type === 'line') {
      out.push(svgEl('line', { x1: s.x1, y1: s.y1, x2: s.x2, y2: s.y2, stroke: color, 'stroke-width': sw, 'stroke-linecap': 'round', 'stroke-dasharray': dash || undefined }));
    } else if (s.type === 'rect') {
      var r = normRect(s.x1, s.y1, s.x2, s.y2);
      out.push(svgEl('rect', { x: r.x, y: r.y, width: r.w, height: r.h, fill: fill, stroke: color, 'stroke-width': sw, 'stroke-dasharray': dash || undefined }));
    } else if (s.type === 'roundRect') {
      var r2 = normRect(s.x1, s.y1, s.x2, s.y2);
      var rr = Math.min(r2.w, r2.h) * 0.18;
      out.push(svgEl('rect', { x: r2.x, y: r2.y, width: r2.w, height: r2.h, rx: rr, ry: rr, fill: fill, stroke: color, 'stroke-width': sw, 'stroke-dasharray': dash || undefined }));
    } else if (s.type === 'ellipse') {
      var r3 = normRect(s.x1, s.y1, s.x2, s.y2);
      out.push(svgEl('ellipse', { cx: r3.x + r3.w / 2, cy: r3.y + r3.h / 2, rx: Math.max(0.5, r3.w / 2), ry: Math.max(0.5, r3.h / 2), fill: fill, stroke: color, 'stroke-width': sw, 'stroke-dasharray': dash || undefined }));
    } else if (isPolyType(s.type)) {
      var rp2 = normRect(s.x1, s.y1, s.x2, s.y2);
      if (rp2.w >= 0.5 && rp2.h >= 0.5) {
        var polyPts = shapePolygonPts(s).map(function (q) { return q.x.toFixed(1) + ',' + q.y.toFixed(1); }).join(' ');
        out.push(svgEl('polygon', { points: polyPts, fill: fill, stroke: color, 'stroke-width': sw, 'stroke-linejoin': 'round', 'stroke-dasharray': dash || undefined }));
      }
    } else if (s.type === 'bubble') {
      var rbp = normRect(s.x1, s.y1, s.x2, s.y2);
      if (rbp.w >= 0.5 && rbp.h >= 0.5) {
        out.push(svgEl('path', { d: bubblePathD(rbp), fill: fill, stroke: color, 'stroke-width': sw, 'stroke-linejoin': 'round', 'stroke-dasharray': dash || undefined }));
      }
    } else if (s.type === 'sticker') {
      var sr = (s.r || 20) * annK();
      out.push(svgEl('circle', { cx: s.x, cy: s.y, r: sr, fill: color, stroke: 'rgba(58,43,0,0.35)', 'stroke-width': Math.max(1, sr * 0.06) }));
      out.push(svgEl('circle', { cx: s.x - sr * 0.32, cy: s.y - sr * 0.18, r: sr * 0.11, fill: '#3a2b00' }));
      out.push(svgEl('circle', { cx: s.x + sr * 0.32, cy: s.y - sr * 0.18, r: sr * 0.11, fill: '#3a2b00' }));
      out.push(svgEl('path', { d: 'M' + (s.x - sr * 0.42) + ' ' + (s.y + sr * 0.12) + ' Q' + s.x + ' ' + (s.y + sr * 0.62) + ' ' + (s.x + sr * 0.42) + ' ' + (s.y + sr * 0.12), fill: 'none', stroke: '#3a2b00', 'stroke-width': Math.max(1.5, sr * 0.12), 'stroke-linecap': 'round' }));
    } else if (s.type === 'highlight' && !(s.pts && s.pts.length)) {
      // 旧数据兼容：矩形半透明填充
      var r4 = normRect(s.x1, s.y1, s.x2, s.y2);
      out.push(svgEl('rect', { x: r4.x, y: r4.y, width: r4.w, height: r4.h, fill: color, 'fill-opacity': 0.32 }));
    } else if (s.type === 'highlight' || s.type === 'pen') {
      // 高亮/画笔自由笔刷草稿（高亮最终效果本身就是半透明涂抹）
      var ptsB = s.pts || [];
      if (ptsB.length) {
        var bw = toolStrokeWidth(s);
        var strokeC = hexToRgba(color, 0.32);
        if (ptsB.length === 1) {
          out.push(svgEl('circle', { cx: ptsB[0].x, cy: ptsB[0].y, r: bw / 2, fill: strokeC }));
        } else if (s.type !== 'pen') {
          var pointsB = ptsB.map(function (p) { return p.x.toFixed(1) + ',' + p.y.toFixed(1); }).join(' ');
          out.push(svgEl('polyline', { points: pointsB, fill: 'none', stroke: strokeC, 'stroke-width': bw, 'stroke-linecap': 'round', 'stroke-linejoin': 'round' }));
        }
      }
    } else if (s.type === 'number') {
      // P0-3：步骤气泡预览（与 drawShape 的 canvas 版本一致：白底 + 彩色环 + 彩色数字 + 实心尖尾）
      var nr = (s.radius || 18) * annK();
      var ntl = stepTail(s);
      var ntipx = s.x + ntl.dx * nr, ntipy = s.y + ntl.dy * nr;
      var nvx = ntipx - s.x, nvy = ntipy - s.y, nvlen = Math.hypot(nvx, nvy);
      if (nvlen > nr * 0.3) {
        var nux = nvx / nvlen, nuy = nvy / nvlen, nnx = -nuy, nny = nux;
        var ns = 0.62, ncs = Math.cos(ns), nsn = Math.sin(ns);
        var np1x = s.x + nr * (nux * ncs + nnx * nsn), np1y = s.y + nr * (nuy * ncs + nny * nsn);
        var np2x = s.x + nr * (nux * ncs - nnx * nsn), np2y = s.y + nr * (nuy * ncs - nny * nsn);
        out.push(svgEl('polygon', { points: np1x + ',' + np1y + ' ' + ntipx + ',' + ntipy + ' ' + np2x + ',' + np2y, fill: color }));
      }
      out.push(svgEl('circle', { cx: s.x, cy: s.y, r: nr, fill: '#ffffff', stroke: color, 'stroke-width': Math.max(1.5, nr * 0.15) }));
      var t = svgEl('text', { x: s.x, y: s.y, fill: color, 'font-size': Math.round(nr * 1.08), 'font-weight': 700, 'text-anchor': 'middle', 'dominant-baseline': 'central' });
      t.textContent = String(s.n);
      out.push(t);
    }
    // P1-6：旋转形状的 SVG 预览按同一中心/角度旋转（与 drawShape 一致）
    if (rotatableType(s.type)) {
      var rotP = shapeRot(s);
      if (rotP) {
        var pvP = shapePivot(s);
        var gWrap = svgEl('g', { transform: 'rotate(' + (rotP * 180 / Math.PI) + ' ' + pvP.x + ' ' + pvP.y + ')' });
        for (var gi = 0; gi < out.length; gi++) gWrap.appendChild(out[gi]);
        return [gWrap];
      }
    }
    return out;
  }

  // 选中的标注：按形状算一个包围框（未旋转的局部轴对齐框，含笔宽 pad），用来命中与画选择框
  function shapeBBoxLocal(s) {
    var k = annK();
    var pad = ((s.width || 4) * k / 2) + 2 * k;
    if (isBrushType(s.type) && s.pts) {
      pad = toolStrokeWidth(s) / 2 + 2 * k;
      var pts = s.pts || []; if (!pts.length) return { x: 0, y: 0, w: 0, h: 0 };
      var minx = 1e9, miny = 1e9, maxx = -1e9, maxy = -1e9;
      for (var i = 0; i < pts.length; i++) { minx = Math.min(minx, pts[i].x); maxx = Math.max(maxx, pts[i].x); miny = Math.min(miny, pts[i].y); maxy = Math.max(maxy, pts[i].y); }
      return { x: minx - pad, y: miny - pad, w: maxx - minx + pad * 2, h: maxy - miny + pad * 2 };
    }
    if (s.type === 'arrow' || s.type === 'line') {
      var ax = Math.min(s.x1, s.x2) - pad, ay = Math.min(s.y1, s.y2) - pad;
      return { x: ax, y: ay, w: Math.abs(s.x2 - s.x1) + pad * 2, h: Math.abs(s.y2 - s.y1) + pad * 2 };
    }
    if (s.type === 'number') {
      var sb = stepCoreBBox(s);
      return { x: sb.x - pad, y: sb.y - pad, w: sb.w + pad * 2, h: sb.h + pad * 2 };
    }
    if (s.type === 'sticker') {
      var skr = (s.r || 20) * k;
      return { x: s.x - skr - pad, y: s.y - skr - pad, w: skr * 2 + pad * 2, h: skr * 2 + pad * 2 };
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
      // 2026-12-31：文字底色（Aa）参与选中框/命中区
      if (s.bg) {
        var bpad = Math.max(3, size * 0.22);
        return { x: s.x - bpad, y: s.y - bpad * 0.4, w: wmax + bpad * 2, h: lines.length * lhT + bpad * 0.8 };
      }
      return { x: s.x - 3, y: s.y - 4, w: wmax + 6, h: lines.length * lhT + 8 };
    }
    var r = normRect(s.x1, s.y1, s.x2, s.y2);
    return { x: r.x - pad, y: r.y - pad, w: r.w + pad * 2, h: r.h + pad * 2 };
  }

  // M1：旋转后轴对齐外接框。把未旋转（含 pad）框的 4 个角绕核心 bbox 中心旋转 rot，取旋转后 4 点的外接 AABB。
  // 没有 rot 或 rot 不支持的类型与 shapeBBoxLocal 完全一致（箭头/直线/文字等 rot 未支持的类型保持不变）。
  function shapeBBox(s) {
    var b = shapeBBoxLocal(s);
    if (!rotatableType(s.type)) return b;
    var rot = shapeRot(s);
    if (!rot) return b;
    var pv = shapePivot(s);
    var cs = [{ x: b.x, y: b.y }, { x: b.x + b.w, y: b.y }, { x: b.x + b.w, y: b.y + b.h }, { x: b.x, y: b.y + b.h }];
    var minx = 1e9, miny = 1e9, maxx = -1e9, maxy = -1e9;
    for (var i = 0; i < 4; i++) {
      var q = rotatePoint(cs[i], pv, rot);
      if (q.x < minx) minx = q.x; if (q.x > maxx) maxx = q.x;
      if (q.y < miny) miny = q.y; if (q.y > maxy) maxy = q.y;
    }
    return { x: minx, y: miny, w: maxx - minx, h: maxy - miny };
  }

  // M1：把舞台坐标换算回形状未旋转的局部坐标（带 rot 的类型绕核心 bbox 中心逆旋转；其它类型原样返回）。
  function shapeLocalPoint(s, p) {
    if (!rotatableType(s.type)) return p;
    var rot = shapeRot(s);
    return rot ? rotatePoint(p, shapePivot(s), -rot) : p;
  }

  // M1：命中形状（选择工具用）。从最上层往下找：带 rot 的形状先把点逆旋转回未旋转坐标，
  // 再走原有的局部 bbox 判定——旋转后可见区域可选中，旋转前的原位置（已不在旋转后形状内）不误命中。
  function hitTest(p) {
    for (var i = state.shapes.length - 1; i >= 0; i--) {
      var s = state.shapes[i];
      // 2026-12-31：水印是整幅/九宫格位置对象，由水印参数栏管理，不拦截选择/拖动。
      if (s.type === 'watermark') continue;
      var lp = shapeLocalPoint(s, p);
      var bb = shapeBBoxLocal(s);
      if (lp.x >= bb.x && lp.x <= bb.x + bb.w && lp.y >= bb.y && lp.y <= bb.y + bb.h) return i;
    }
    return -1;
  }

  /* ---------- 对象编辑手柄（参考浮引：选中后显示缩放/端点/旋转手柄） ---------- */

  // 工具快捷键（无修饰键；焦点在输入框/控件或文字输入时不触发）
  var TOOL_KEYS = { v: 'select', b: 'pen', a: 'arrow', i: 'line', r: 'rect', u: 'roundRect', o: 'ellipse', n: 'number', t: 'text', h: 'highlight', k: 'sticker', m: 'mosaic', c: 'crop', z: 'magnifier', w: 'watermark' };
  function toolKeyOf(tool) {
    for (var k in TOOL_KEYS) if (TOOL_KEYS[k] === tool) return k.toUpperCase();
    return '';
  }
  // E-20：工具「名称 (键)」提示的统一出口（I18N *_tip；无 _tip 的图形沿用 tool_*，如多边形无单键快捷键）。
  var TOOL_TIP_KEYS = {
    select: 'tool_select_tip', pen: 'tool_pen_tip', arrow: 'tool_arrow_tip', line: 'tool_line_tip',
    rect: 'tool_rect_tip', roundRect: 'tool_round_tip', ellipse: 'tool_ellipse_tip', number: 'tool_number_tip',
    text: 'tool_text_tip', highlight: 'tool_highlight_tip', mosaic: 'tool_mosaic_tip', sticker: 'tool_sticker_tip',
    crop: 'tool_crop_tip', magnifier: 'tool_magnifier_tip', watermark: 'tool_watermark_tip', ocrSelect: 'tool_ocrSelect_tip'
  };
  function toolTipFor(tool) {
    var k = TOOL_TIP_KEYS[tool];
    if (k && I18N[k]) return T(k);
    var label = T(toolLabelKey(tool));
    var tk = toolKeyOf(tool);
    if (tk && label.indexOf('(' + tk + ')') < 0) label += ' (' + tk + ')';
    return label;
  }
  // 工具内部名 → i18n 文案键：roundRect 的文案键是 tool_round（editor.html 同款），此前直接拼 tool_roundRect 会导致 U 键/圆角矩形切不到工具。
  function toolLabelKey(tool) { return 'tool_' + (tool === 'roundRect' ? 'round' : tool); }

  // 对象本身的几何包围框（不含线宽 padding），手柄位置以此为基准
  function coreBBox(s) {
    var k = annK();
    if (isBrushType(s.type) && s.pts) {
      var pts = s.pts || []; if (!pts.length) return { x: 0, y: 0, w: 0, h: 0 };
      var minx = 1e9, miny = 1e9, maxx = -1e9, maxy = -1e9;
      for (var i = 0; i < pts.length; i++) { minx = Math.min(minx, pts[i].x); maxx = Math.max(maxx, pts[i].x); miny = Math.min(miny, pts[i].y); maxy = Math.max(maxy, pts[i].y); }
      // §4.3：单点/直线笔触包围盒可能为 0 宽高，导致 8 个手柄叠在同一点、缩放手柄点不动；
      // 至少展开到 max(8, 笔刷直径)，保证 8 个手柄可点、SE 缩放有意义。
      var minB = Math.max(8, toolStrokeWidth(s));
      var cx0 = (minx + maxx) / 2, cy0 = (miny + maxy) / 2;
      var bw0 = Math.max(minB, maxx - minx), bh0 = Math.max(minB, maxy - miny);
      return { x: cx0 - bw0 / 2, y: cy0 - bh0 / 2, w: bw0, h: bh0 };
    }
    if (s.type === 'arrow' || s.type === 'line') {
      return { x: Math.min(s.x1, s.x2), y: Math.min(s.y1, s.y2), w: Math.abs(s.x2 - s.x1), h: Math.abs(s.y2 - s.y1) };
    }
    if (s.type === 'number') {
      return stepCoreBBox(s);
    }
    if (s.type === 'sticker') {
      var skr2 = (s.r || 20) * k;
      return { x: s.x - skr2, y: s.y - skr2, w: skr2 * 2, h: skr2 * 2 };
    }
    if (s.type === 'text') return shapeBBoxLocal(s);
    var r = normRect(s.x1, s.y1, s.x2, s.y2);
    return { x: r.x, y: r.y, w: r.w, h: r.h };
  }

  // 返回手柄列表：框类/文字/画笔 四角+四边中点；箭头 两端+中点+旋转；步骤 四角+尾尖+旋转；
  // P1-6：矩形/圆角矩形/椭圆/步骤/贴纸在顶部中心上方另有 rot 圆点，手柄位置随形状 rot 绕中心旋转。
  function modelHandles(s) {
    var ds = state.displayScale || 1;
    var out = [];
    var bb = coreBBox(s);
    function add(id, x, y) { out.push({ id: id, x: x, y: y }); }
    if (s.type === 'arrow' || s.type === 'line') {
      add('p1', s.x1, s.y1); add('p2', s.x2, s.y2);
      var mx = (s.x1 + s.x2) / 2, my = (s.y1 + s.y2) / 2;
      add('mid', mx, my);
      var dx = s.x2 - s.x1, dy = s.y2 - s.y1, len = Math.hypot(dx, dy) || 1;
      var nx = -dy / len, ny = dx / len;
      if (ny > 0) { nx = -nx; ny = -ny; }
      var rd = 30 / ds;
      add('rot', mx + nx * rd, my + ny * rd);
      return out;
    }
    if (s.type === 'number') {
      // 4 角手柄按「圆心 ± radius」（以圆为准缩放 radius），新增 tail 尾尖手柄；
      // 选中框/命中盒（shapeBBox/coreBBox）包含圆+尾巴。
      var r0 = (s.radius || 18) * annK();
      add('nw', s.x - r0, s.y - r0); add('ne', s.x + r0, s.y - r0);
      add('se', s.x + r0, s.y + r0); add('sw', s.x - r0, s.y + r0);
      var tl = stepTail(s);
      add('tail', s.x + tl.dx * r0, s.y + tl.dy * r0);
    } else {
      add('nw', bb.x, bb.y); add('n', bb.x + bb.w / 2, bb.y); add('ne', bb.x + bb.w, bb.y);
      add('e', bb.x + bb.w, bb.y + bb.h / 2);
      add('se', bb.x + bb.w, bb.y + bb.h); add('s', bb.x + bb.w / 2, bb.y + bb.h);
      add('sw', bb.x, bb.y + bb.h); add('w', bb.x, bb.y + bb.h / 2);
    }
    if (rotatableType(s.type)) {
      add('rot', bb.x + bb.w / 2, bb.y - 30 / ds);
      var rot = shapeRot(s);
      if (rot) {
        var pv = { x: bb.x + bb.w / 2, y: bb.y + bb.h / 2 };
        for (var hi = 0; hi < out.length; hi++) {
          var hq = rotatePoint(out[hi], pv, rot);
          out[hi].x = hq.x; out[hi].y = hq.y;
        }
      }
    }
    return out;
  }

  function hitHandle(s, p) {
    if (!s) return '';
    var tol = 10 / (state.displayScale || 1);
    var hs = modelHandles(s), best = '', bd = tol;
    for (var i = 0; i < hs.length; i++) {
      var d = Math.hypot(hs[i].x - p.x, hs[i].y - p.y);
      if (d <= bd) { bd = d; best = hs[i].id; }
    }
    return best;
  }

  function cursorForHandle(h) {
    if (h === 'rot') return 'alias';
    if (h === 'nw' || h === 'se') return 'nwse-resize';
    if (h === 'ne' || h === 'sw') return 'nesw-resize';
    if (h === 'n' || h === 's') return 'ns-resize';
    if (h === 'e' || h === 'w') return 'ew-resize';
    if (h === 'p1' || h === 'p2' || h === 'mid') return 'move';
    if (h === 'tail') return 'move';
    return '';
  }

  // P1-3：裁剪框四角命中（图像坐标；容差按显示比例换算，与对象手柄一致）
  function cropCornerOf(p) {
    if (!state.cropDraft) return '';
    var r = normRect(state.cropDraft.x1, state.cropDraft.y1, state.cropDraft.x2, state.cropDraft.y2);
    var tol = 11 / (state.displayScale || 1);
    // P1-3：四角 + 四边中点（N/E/S/W）都可拖改边
    var corners = {
      nw: [r.x, r.y], ne: [r.x + r.w, r.y], se: [r.x + r.w, r.y + r.h], sw: [r.x, r.y + r.h],
      n: [r.x + r.w / 2, r.y], e: [r.x + r.w, r.y + r.h / 2], s: [r.x + r.w / 2, r.y + r.h], w: [r.x, r.y + r.h / 2]
    };
    for (var id in corners) {
      if (Math.hypot(p.x - corners[id][0], p.y - corners[id][1]) <= tol) return id;
    }
    return '';
  }

  // 裁剪确认按钮只在裁剪框可用时显示；显示/隐藏会改变就地工具条宽度，同步重新居中（夹在屏幕内）。
  function syncCropConfirmBtn(show) {
    if (els.cropConfirmBtn) els.cropConfirmBtn.hidden = !show;
    if (state.cropConfirmShown === show) return;
    state.cropConfirmShown = show;
    if (state.inPlace) { try { fitInPlaceBar(); } catch (e) { /* ignore */ } }
  }

  // 拖手柄时按 orig（拖动开始时的形状）重算，避免逐帧累积误差
  function applyHandleDrag(mv, p) {
    var sh = state.shapes[mv.idx]; if (!sh) return;
    var o = mv.orig, h = mv.handle;
    var minSize = 4;
    if (sh.type === 'arrow' || sh.type === 'line') {
      if (h === 'p1') { sh.x1 = p.x; sh.y1 = p.y; }
      else if (h === 'p2') { sh.x2 = p.x; sh.y2 = p.y; }
      else if (h === 'rot') {
        var cx = (o.x1 + o.x2) / 2, cy = (o.y1 + o.y2) / 2;
        var a0 = Math.atan2(o.y2 - o.y1, o.x2 - o.x1), a1 = Math.atan2(p.y - cy, p.x - cx);
        var da = a1 - a0, cos = Math.cos(da), sin = Math.sin(da);
        var r1x = cx + (o.x1 - cx) * cos - (o.y1 - cy) * sin, r1y = cy + (o.x1 - cx) * sin + (o.y1 - cy) * cos;
        var r2x = cx + (o.x2 - cx) * cos - (o.y2 - cy) * sin, r2y = cy + (o.x2 - cx) * sin + (o.y2 - cy) * cos;
        sh.x1 = r1x; sh.y1 = r1y; sh.x2 = r2x; sh.y2 = r2y;
      }
      return;
    }
    var rotA = rotatableType(sh.type) ? shapeRot(o) : 0;
    var pvA = rotatableType(sh.type) ? shapePivot(o) : null;
    if (pvA) {
      if (h === 'rot') {
        // P1-6：新角度 = 中心→指针角度 − 按下时的初始偏移（偏移在每次拖动开始时按指针与 orig.rot 现算）
        var offA = Math.atan2(mv.start.y - pvA.y, mv.start.x - pvA.x) - rotA;
        var nrot = Math.atan2(p.y - pvA.y, p.x - pvA.x) - offA;
        while (nrot > Math.PI) nrot -= Math.PI * 2;
        while (nrot <= -Math.PI) nrot += Math.PI * 2;
        sh.rot = nrot;
        return;
      }
      // 缩放/尾尖手柄：把指针换算回未旋转的局部坐标，再沿用未旋转 bbox 的算法（旋转状态下仍可用）
      if (rotA) p = rotatePoint(p, pvA, -rotA);
    }
    if (sh.type === 'number') {
      var k = annK();
      if (h === 'tail') {
        // 拖尾尖：改尾巴方向/长度（以半径倍数存，半径缩放时尾巴同步）
        var r0 = (o.radius || 18) * k;
        var dx = (p.x - o.x) / Math.max(1, r0), dy = (p.y - o.y) / Math.max(1, r0);
        var len = Math.hypot(dx, dy);
        if (len < 0.4) { var mul = 0.4 / Math.max(0.001, len); dx *= mul; dy *= mul; }
        if (len > 4) { var mul2 = 4 / len; dx *= mul2; dy *= mul2; }
        sh.tail = { dx: dx, dy: dy };
        return;
      }
      var dist = Math.hypot(p.x - o.x, p.y - o.y) / Math.SQRT2;
      sh.radius = Math.max(8, Math.min(220, dist / k));
      return;
    }
    var obase = coreBBox(o);
    var L = obase.x, T = obase.y, R = obase.x + obase.w, B = obase.y + obase.h;
    if (h.indexOf('w') >= 0) L = p.x;
    if (h.indexOf('e') >= 0) R = p.x;
    if (h.indexOf('n') >= 0) T = p.y;
    if (h.indexOf('s') >= 0) B = p.y;
    if (R - L < minSize) { if (h.indexOf('w') >= 0) L = R - minSize; else R = L + minSize; }
    if (B - T < minSize) { if (h.indexOf('n') >= 0) T = B - minSize; else B = T + minSize; }
    if (sh.type === 'text') {
      var ratio = Math.max(0.02, (B - T) / Math.max(1, obase.h));
      sh.size = Math.max(8, Math.min(400, (o.size || 28) * ratio));
      sh.wrap = (o.wrap || 0) * ratio;
      return;
    }
    if (sh.type === 'sticker') {
      var ks = annK();
      var half = (h === 'n' || h === 's') ? (B - T) / 2 : (h === 'e' || h === 'w') ? (R - L) / 2 : Math.max(R - L, B - T) / 2;
      sh.r = Math.max(6, Math.min(400, half / ks));
      return;
    }
    if (isBrushType(sh.type) && Array.isArray(o.pts)) {
      var sx = (R - L) / Math.max(1, obase.w), sy = (B - T) / Math.max(1, obase.h);
      sh.pts = (o.pts || []).map(function (q) { return { x: L + (q.x - obase.x) * sx, y: T + (q.y - obase.y) * sy }; });
      // S1：单点/零尺寸笔触（coreBBox 被展开到笔刷直径）拖手柄时同步按拖动比例改笔宽，圆点/笔刷才会真的放大缩小：
      // 缩放比例 = 拖动后的 bbox 尺寸 / 初始 bbox 尺寸（= 1 + 拖动距离相对初始半径的比例）；角手柄取 x/y 两轴平均，
      // 单轴手柄只取对应轴。零尺寸维度用对应轴的缩放比例（单点两轴都零 → 角手柄取平均，n/s 取 y，e/w 取 x）。
      // 有尺寸的轨迹保持原来的逻辑（只按比例映射 pts，笔宽不变）。
      var rawX0 = 1e9, rawY0 = 1e9, rawX1 = -1e9, rawY1 = -1e9;
      for (var pi = 0; pi < o.pts.length; pi++) {
        rawX0 = Math.min(rawX0, o.pts[pi].x); rawX1 = Math.max(rawX1, o.pts[pi].x);
        rawY0 = Math.min(rawY0, o.pts[pi].y); rawY1 = Math.max(rawY1, o.pts[pi].y);
      }
      var zeroX = o.pts.length > 0 && (rawX1 - rawX0) < 1, zeroY = o.pts.length > 0 && (rawY1 - rawY0) < 1;
      if (zeroX || zeroY) {
        var hHasX = h.indexOf('e') >= 0 || h.indexOf('w') >= 0;
        var hHasY = h.indexOf('n') >= 0 || h.indexOf('s') >= 0;
        var wScale = 1;
        if (zeroX && zeroY) wScale = (hHasX && hHasY) ? (sx + sy) / 2 : (hHasX ? sx : sy);
        else if (zeroX) wScale = hHasX ? sx : 1;
        else wScale = hHasY ? sy : 1;
        if (wScale > 0 && isFinite(wScale) && wScale !== 1) {
          // 2026-12-31：马赛克笔宽已固化为 widthPx（图像像素），单点笔触拖手柄时按比例改 widthPx；
          // 其它笔刷保持原逻辑（改 width，乘 annK 现算）。
          if (sh.type === 'mosaic' && o.widthPx > 0) {
            sh.widthPx = Math.max(6, Math.min(512, o.widthPx * wScale));
            // 同步旧字段 width，保持既有「单点笔触拖手柄笔宽变大」语义（渲染/导出只认 widthPx）
            sh.width = Math.max(0.5, Math.min(64, Math.round((o.width || 4) * wScale * 100) / 100));
          } else {
            sh.width = Math.max(0.5, Math.min(64, Math.round((o.width || 4) * wScale * 100) / 100));
          }
        }
      }
      return;
    }
    sh.x1 = L; sh.y1 = T; sh.x2 = R; sh.y2 = B;
  }

  function drawOverlay() {
    syncDeleteBtn();
    syncParamControls();
    var svg = els.svg;
    while (svg.firstChild) svg.removeChild(svg.firstChild);
    var ovSize = canvasSize();
    var ovW = ovSize.w, ovH = ovSize.h;
    if (state.cropDraft) {
      var cd = state.cropDraft;
      var r = normRect(cd.x1, cd.y1, cd.x2, cd.y2);
      // P1-3：裁剪确认前——框外压暗、虚线框、尺寸标签、四角 + 四边中点可拖手柄；原始画面不动。
      var hole = 'M0 0 H' + ovW + ' V' + ovH + ' H0 Z M' + r.x + ' ' + r.y + ' H' + (r.x + r.w) + ' V' + (r.y + r.h) + ' H' + r.x + ' Z';
      svg.appendChild(svgEl('path', { d: hole, 'fill-rule': 'evenodd', fill: 'rgba(12,18,32,0.42)', 'pointer-events': 'none' }));
      svg.appendChild(svgEl('rect', { x: r.x, y: r.y, width: r.w, height: r.h, fill: 'rgba(79,110,247,0.06)', stroke: '#4f6ef7', 'stroke-width': 1.5, 'stroke-dasharray': '6 4', 'vector-effect': 'non-scaling-stroke', 'pointer-events': 'none' }));
      var label = svgEl('text', { x: r.x + 8, y: Math.max(16, r.y + 18), fill: '#fff', 'font-size': 13, 'font-weight': 600, 'paint-order': 'stroke', stroke: 'rgba(20,28,48,0.75)', 'stroke-width': 3 });
      label.textContent = Math.round(r.w) + ' × ' + Math.round(r.h);
      svg.appendChild(label);
      var cds = state.displayScale || 1, csz = 9 / cds, csw = 1.5 / cds;
      var cps = [[r.x, r.y], [r.x + r.w, r.y], [r.x + r.w, r.y + r.h], [r.x, r.y + r.h],
                 [r.x + r.w / 2, r.y], [r.x + r.w, r.y + r.h / 2], [r.x + r.w / 2, r.y + r.h], [r.x, r.y + r.h / 2]];
      for (var ci = 0; ci < cps.length; ci++) {
        svg.appendChild(svgEl('rect', { x: cps[ci][0] - csz / 2, y: cps[ci][1] - csz / 2, width: csz, height: csz, rx: 1.5 / cds, fill: '#fff', stroke: '#4f6ef7', 'stroke-width': csw, 'pointer-events': 'none' }));
      }
      syncCropConfirmBtn(!!(r.w >= 16 && r.h >= 16));
    } else {
      syncCropConfirmBtn(false);
    }
    // 2026-12-31：识字窗口拖选范围（松手即清并裁剪该区域送 OCR）
    if (state.ocrDraft) {
      var orr = normRect(state.ocrDraft.x1, state.ocrDraft.y1, state.ocrDraft.x2, state.ocrDraft.y2);
      svg.appendChild(svgEl('rect', { x: orr.x, y: orr.y, width: orr.w, height: orr.h, fill: 'rgba(79,110,247,0.06)', stroke: '#4f6ef7', 'stroke-width': 1.5, 'stroke-dasharray': '6 4', 'vector-effect': 'non-scaling-stroke', 'pointer-events': 'none' }));
    }
    if (state.draft) {
      var nodes = buildDraftPreview(state.draft);
      for (var i = 0; i < nodes.length; i++) svg.appendChild(nodes[i]);
    }
    if (state.selected >= 0 && state.selected < state.shapes.length) {
      var selSh = state.shapes[state.selected];
      // M1：选中虚线框随对象旋转——带 rot 的类型用未旋转局部框 + rotate(deg cx cy)（与 drawShape 同向、同中心），
      // 与 modelHandles 已按 rot 旋转的手柄对齐；rot=0 或 rot 未支持的类型与原来完全一致。
      var selB = shapeBBoxLocal(selSh);
      var selAttrs = { id: 'edSelBox', x: selB.x, y: selB.y, width: selB.w, height: selB.h, fill: 'none', stroke: '#4f6ef7', 'stroke-width': 1.5, 'stroke-dasharray': '6 4', 'pointer-events': 'none' };
      var selRot = rotatableType(selSh.type) ? shapeRot(selSh) : 0;
      if (selRot) {
        var selPv = shapePivot(selSh);
        selAttrs.transform = 'rotate(' + (selRot * 180 / Math.PI) + ' ' + selPv.x + ' ' + selPv.y + ')';
      }
      svg.appendChild(svgEl('rect', selAttrs));
      // 编辑手柄：白底蓝边小方块；箭头旋转手柄为圆点并用细线连到中点
      var ds = state.displayScale || 1;
      var hsz = 9 / ds, sw = 1.5 / ds;
      var hs = modelHandles(selSh);
      if (selSh.type === 'arrow' || selSh.type === 'line') {
        var aMid = null;
        for (var ai = 0; ai < hs.length; ai++) if (hs[ai].id === 'mid') aMid = hs[ai];
        for (var aj = 0; aj < hs.length; aj++) if (hs[aj].id === 'rot' && aMid) {
          svg.appendChild(svgEl('line', { x1: aMid.x, y1: aMid.y, x2: hs[aj].x, y2: hs[aj].y, stroke: '#4f6ef7', 'stroke-width': sw, 'pointer-events': 'none' }));
        }
      }
      for (var hi = 0; hi < hs.length; hi++) {
        var hd = hs[hi];
        if (hd.id === 'rot') {
          svg.appendChild(svgEl('circle', { cx: hd.x, cy: hd.y, r: hsz * 0.62, fill: '#fff', stroke: '#4f6ef7', 'stroke-width': sw, 'pointer-events': 'none' }));
        } else if (hd.id === 'mid') {
          svg.appendChild(svgEl('circle', { cx: hd.x, cy: hd.y, r: hsz * 0.45, fill: '#4f6ef7', 'pointer-events': 'none' }));
        } else {
          svg.appendChild(svgEl('rect', { x: hd.x - hsz / 2, y: hd.y - hsz / 2, width: hsz, height: hsz, rx: 1.5 / ds, fill: '#fff', stroke: '#4f6ef7', 'stroke-width': sw, 'pointer-events': 'none' }));
        }
      }
    }
  }

  /* ---------- 舞台尺寸与信息 ---------- */

  /* ---------- 查看缩放（长图放大查看，2026-12-31） ---------- */
  function updateZoomUI() {
    if (!els.zoomPct) return;
    var s = state.displayScale || 1;
    els.zoomPct.textContent = state.viewZoomed ? (Math.round(s * 100) + '%') : L('适应', 'Fit');
    els.zoomPct.title = L('点击恢复适应窗口', 'Click to fit window');
    if (els.zoomFit) els.zoomFit.disabled = !state.viewZoomed;
  }
  function applyDisplayScale(scale) {
    if (!state.img) return;
    var W = state.crop.w, H = state.crop.h;
    state.displayScale = scale;
    els.stage.style.width = Math.max(1, Math.round(W * scale)) + 'px';
    els.stage.style.height = Math.max(1, Math.round(H * scale)) + 'px';
    updateInfo();
    updateZoomUI();
  }
  // 以屏幕点 (clientX, clientY) 为锚点缩放：该点下的图像像素保持不动（默认取视图中心）。
  function zoomTo(newScale, clientX, clientY) {
    if (!state.img || state.inPlace) return;
    var W = state.crop.w, H = state.crop.h;
    var minS = Math.min(0.05, Math.min(200 / W, 150 / H));
    newScale = Math.max(minS, Math.min(8, newScale));
    var old = state.displayScale || 1;
    if (!(newScale > 0) || Math.abs(newScale - old) < 0.0005) return;
    var wr = els.stageWrap.getBoundingClientRect();
    var ax = (clientX == null) ? (wr.left + wr.width / 2) : clientX;
    var ay = (clientY == null) ? (wr.top + wr.height / 2) : clientY;
    var cx = ax - wr.left + els.stageWrap.scrollLeft;
    var cy = ay - wr.top + els.stageWrap.scrollTop;
    var px = (cx - els.stage.offsetLeft) / old;
    var py = (cy - els.stage.offsetTop) / old;
    state.viewZoomed = true;
    applyDisplayScale(newScale);
    render();
    var nl = els.stage.offsetLeft, nt = els.stage.offsetTop;
    els.stageWrap.scrollLeft = Math.max(0, nl + px * newScale - (ax - wr.left));
    els.stageWrap.scrollTop = Math.max(0, nt + py * newScale - (ay - wr.top));
  }
  function zoomFit() {
    if (!state.img || state.inPlace) return;
    fitStage();
    render();
    els.stageWrap.scrollLeft = 0;
    els.stageWrap.scrollTop = 0;
  }
  function bindZoom() {
    if (!els.zoomIn) return;
    els.zoomOut.addEventListener('click', function () { zoomTo((state.displayScale || 1) / 1.25); });
    els.zoomIn.addEventListener('click', function () { zoomTo((state.displayScale || 1) * 1.25); });
    // 用户要求（2026-12-31）：底部「适应/百分比」按钮点击 = 恢复适应窗口（不再切到 100%）。
    els.zoomPct.addEventListener('click', zoomFit);
    els.zoomFit.addEventListener('click', zoomFit);
    els.stageWrap.addEventListener('wheel', function (e) {
      if (!state.img || state.inPlace) return;
      if (!(e.ctrlKey || e.metaKey)) return;
      e.preventDefault();
      zoomTo((state.displayScale || 1) * Math.exp(-e.deltaY * 0.002), e.clientX, e.clientY);
    }, { passive: false });
    window.addEventListener('keydown', function (e) {
      if (!state.img || state.inPlace) return;
      if (!(e.metaKey || e.ctrlKey) || e.altKey) return;
      var k = e.key;
      if (k === '=' || k === '+') { e.preventDefault(); zoomTo((state.displayScale || 1) * 1.25); }
      else if (k === '-' || k === '_') { e.preventDefault(); zoomTo((state.displayScale || 1) / 1.25); }
      else if (k === '0') { e.preventDefault(); zoomFit(); }
    });
  }

  function fitStage() {
    if (!state.img) return;
    state.viewZoomed = false;
    var W = state.crop.w, H = state.crop.h;
    if (state.inPlace && state.inPlaceScale > 0) {
      state.displayScale = state.inPlaceScale;
      els.stage.style.width = Math.max(1, Math.round(W * state.displayScale)) + 'px';
      els.stage.style.height = Math.max(1, Math.round(H * state.displayScale)) + 'px';
      updateInfo();
      updateZoomUI();
      return;
    }
    var availW = Math.max(200, els.stageWrap.clientWidth - 48);
    var availH = Math.max(150, els.stageWrap.clientHeight - 48);
    var scaleW = availW / W, scaleH = availH / H;
    // P1-11（2027-01-01）：长图（比可视区高、按高适配会把宽度缩成一小条）默认按“可读宽度”适配，纵向滚动查看；
    // 普通截图（能完整放进可视区或宽度受限的图）仍按窗口等比适应（min(宽适配, 高适配, 2.5)），缩放按钮与坐标换算不变
    // （displayScale 语义不变，zoomFit 重新走这里、zoomTo 仍按 displayScale 换算）。
    var scale = (H > availH && scaleH < scaleW) ? Math.min(scaleW, 2.5) : Math.min(scaleW, scaleH, 2.5);
    if (!isFinite(scale) || scale <= 0) scale = 1;
    state.displayScale = scale;
    els.stage.style.width = Math.max(1, Math.round(W * scale)) + 'px';
    els.stage.style.height = Math.max(1, Math.round(H * scale)) + 'px';
    updateInfo();
    updateZoomUI();
  }

  function updateInfo() {
    updateHudSize();
    if (!state.img) { els.info.textContent = ''; return; }
    if (state.cropDraft) {
      var r = normRect(state.cropDraft.x1, state.cropDraft.y1, state.cropDraft.x2, state.cropDraft.y2);
      els.info.textContent = L('裁剪区域：', 'Crop area: ') + Math.round(r.w) + ' × ' + Math.round(r.h) + ' px';
      return;
    }
    var W = canvasSize().w, H = canvasSize().h;
    var isTextTool = state.tool === 'text';
    var toolVal = isTextTool ? (Number(state.textSize) || 28) : state.width;
    var extra = '';
    if (state.tool === 'mosaic') extra = '  ·  ' + T('mosaicStrength') + ' ' + (Number(state.mosaicStrength) || 2);
    else if (state.tool === 'magnifier') extra = '  ·  ' + Number(state.magnifierZoom || 2).toFixed(1) + 'x';
    els.info.textContent = W + ' × ' + H + ' px  ·  ' + T(toolLabelKey(state.tool)) + '  ·  ' + String(state.color).toUpperCase() + '  · ' + L(isTextTool ? '字号 ' : '线宽 ', isTextTool ? 'Size ' : 'Width ') + toolVal + ' px' + extra;
  }

  // B5：顶部 HUD 尺寸常显——当前画布（裁剪后）宽高；裁剪框拖动时显示待确认裁剪区域宽高。
  function updateHudSize() {
    updateSelPanel();
    if (!els.hudSize) return;
    if (!state.img) { els.hudSize.textContent = ''; return; }
    if (state.cropDraft) {
      var cr = normRect(state.cropDraft.x1, state.cropDraft.y1, state.cropDraft.x2, state.cropDraft.y2);
      els.hudSize.textContent = Math.round(cr.w) + ' × ' + Math.round(cr.h) + ' px';
      return;
    }
    var sz = canvasSize();
    els.hudSize.textContent = sz.w + ' × ' + sz.h + ' px';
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
    syncDeleteBtn();
  }

  // B8：删除按钮只在选中有效对象时启用（无选中/画布空时 disabled）。
  function syncDeleteBtn() {
    if (!els.deleteBtn) return;
    els.deleteBtn.disabled = !state.img || !(state.selected >= 0 && state.selected < state.shapes.length);
  }

  function pushUndo() {
    state.undo.push(snapshot());
    state.modified = true;
    if (state.undo.length > MAX_HISTORY) state.undo.shift();
    state.redo = [];
    updateHistoryButtons();
  }

  function applySnapshot(s) {
    var prevCrop = state.crop ? { x: state.crop.x, y: state.crop.y, w: state.crop.w, h: state.crop.h } : null;
    state.shapes = JSON.parse(JSON.stringify(s.shapes));
    state.crop = { x: s.crop.x, y: s.crop.y, w: s.crop.w, h: s.crop.h };
    state.selected = -1; state.move = null;
    abortTextEdit();
    stopLiveMosaic(false);
    state.ocrDraft = null;
    state.draft = null;
    state.cropDraft = null;
    // 用户要求（2026-12-31）：撤销/重做不控制缩放——crop 没变时保持 displayScale 与 viewZoomed 原样，不调 fitStage。
    // 只有 crop 变了（撤销/重做裁剪）才动舞台：适应窗口模式下随新 crop 重新适应；
    // 手动缩放查看中保持当前缩放倍数，仅按新 crop 重算舞台尺寸，视图状态不改。
    var cropChanged = !prevCrop || prevCrop.x !== state.crop.x || prevCrop.y !== state.crop.y ||
      prevCrop.w !== state.crop.w || prevCrop.h !== state.crop.h;
    if (cropChanged) {
      if (state.viewZoomed && !state.inPlace) applyDisplayScale(state.displayScale || 1);
      else fitStage();
    }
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
    stopLiveMosaic(false);
    pushUndo();
    state.shapes = [];
    state.selected = -1; state.move = null;
    render();
    updateHistoryButtons();
  }

  // B10：步骤气泡只显示数字（无用户文案），删除后把剩余 number 对象按数组顺序重排为 1..k；
  // 与删除在同一次 pushUndo 快照内，一次撤销即可恢复原编号。undo/redo 直接回放快照，不重排。
  function renumberSteps() {
    var n = 0;
    for (var i = 0; i < state.shapes.length; i++) {
      if (state.shapes[i].type !== 'number') continue;
      n += 1;
      state.shapes[i].n = n;
    }
  }

  // B8/B10：删除选中对象（删除按钮 / 右键菜单 / Delete·Backspace 共用）；删除后重排步骤编号，可一步撤销。
  function deleteSelected() {
    if (state.selected < 0 || state.selected >= state.shapes.length) return false;
    if (state.textEdit) abortTextEdit();
    pushUndo();
    state.shapes.splice(state.selected, 1);
    state.selected = -1; state.move = null;
    renumberSteps();
    render();
    updateHistoryButtons();
    return true;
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

  /* ---------- 实时马赛克（rAF 节流 + dirty bbox 重画；不进撤销快照） ---------- */
  function cancelRafId(id) {
    if (!id) return;
    if (window.cancelAnimationFrame) { try { window.cancelAnimationFrame(id); } catch (e) { /* ignore */ } }
    else clearTimeout(id);
  }
  function rafFn(cb) {
    if (window.requestAnimationFrame) return window.requestAnimationFrame(cb);
    return setTimeout(cb, 16);
  }
  function stopLiveMosaic(repaint) {
    var live = state.liveMosaic;
    if (!live) return;
    cancelRafId(live.raf);
    if (live.timer) { clearTimeout(live.timer); live.timer = 0; }
    live.raf = 0;
    state.liveMosaic = null;
    if (repaint) render();
  }
  // pointermove 追加新点后调用：每帧最多一次，只重画「自上次已渲染点之后的新段」对齐网格的脏区。
  function scheduleLiveMosaic() {
    if (!state.liveMosaic) state.liveMosaic = { raf: 0, timer: 0, lastRendered: 0 };
    var live = state.liveMosaic;
    if (live.raf || live.timer) return;
    // rAF 节流：每帧最多画一次；离屏/后台窗口 rAF 可能被系统暂停，60ms 定时兜底保证效果仍会画出。
    var run = function () {
      if (live.raf) { cancelRafId(live.raf); live.raf = 0; }
      if (live.timer) { clearTimeout(live.timer); live.timer = 0; }
      if (state.liveMosaic !== live) return;
      var d = state.draft;
      if (!d || d.type !== 'mosaic') return;
      var from = live.lastRendered > 0 ? live.lastRendered - 1 : 0;
      var region = mosaicAlignedRect(d, from);
      live.lastRendered = (d.pts || []).length;
      if (region) paintLiveMosaic(region);
      updateInfo();
    };
    if (window.requestAnimationFrame) live.raf = window.requestAnimationFrame(run);
    live.timer = setTimeout(run, 60);
  }
  // 放大镜拖框：实时重画 canvas（放大内容直接画在 canvas 上，不走 SVG 虚框草稿）。
  function scheduleMagnifierLive() {
    if (state._magRaf || state._magTimer) return;
    var run = function () {
      if (state._magRaf) { cancelRafId(state._magRaf); state._magRaf = 0; }
      if (state._magTimer) { clearTimeout(state._magTimer); state._magTimer = 0; }
      if (state.img && state.dragging && state.draft && state.draft.type === 'magnifier') render();
    };
    if (window.requestAnimationFrame) state._magRaf = window.requestAnimationFrame(run);
    state._magTimer = setTimeout(run, 60);
  }
  // 识字窗口：把选区从「裁剪后的原图」裁成小图 dataURL（不含标注，交给 capture.ocr）。
  function regionPngDataURL(rect) {
    var cw = Math.max(1, Math.round(state.crop.w)), ch = Math.max(1, Math.round(state.crop.h));
    var x = Math.max(0, Math.round(rect.x)), y = Math.max(0, Math.round(rect.y));
    var w = Math.max(1, Math.min(cw - x, Math.round(rect.w))), h = Math.max(1, Math.min(ch - y, Math.round(rect.h)));
    if (w < 2 || h < 2) return null;
    var bc = ensureBaseCanvas();
    var out = makeCanvas(w, h);
    var oc = out.getContext('2d');
    oc.imageSmoothingEnabled = true;
    oc.imageSmoothingQuality = 'high';
    oc.drawImage(bc, x, y, w, h, 0, 0, w, h);
    return out.toDataURL('image/png');
  }
  // 水印：整幅/九宫格单对象（最多一个），参数栏与点击共用；不改 drawn shapes 的顺序语义。
  function watermarkShape() {
    for (var i = state.shapes.length - 1; i >= 0; i--) if (state.shapes[i].type === 'watermark') return state.shapes[i];
    return null;
  }
  function watermarkTextValue() { return state.watermarkText || T('wmDefault'); }
  function watermarkData() {
    var W = Math.max(1, Math.round(state.crop.w)), H = Math.max(1, Math.round(state.crop.h));
    return {
      type: 'watermark', x1: 0, y1: 0, x2: W, y2: H,
      text: watermarkTextValue(), opacity: Math.max(0.05, Math.min(0.8, Number(state.watermarkOpacity) || 0.25)),
      mode: state.watermarkMode === 'single' ? 'single' : 'tile', pos: state.watermarkPos || 'center',
      color: state.color, size: Math.max(22, Math.round(Math.min(W, H) / 15)), angle: -30
    };
  }
  // 点击画面即生成/更新水印对象；已存在时按当前参数更新（一次点击最多一步撤销）。
  function addWatermarkAt() {
    if (!state.img) return;
    var nd = watermarkData();
    var wm = watermarkShape();
    if (wm) {
      if (wm.text === nd.text && wm.opacity === nd.opacity && wm.mode === nd.mode && wm.pos === nd.pos && wm.color === nd.color) { render(); return; }
      pushUndo();
      wm.text = nd.text; wm.opacity = nd.opacity; wm.mode = nd.mode; wm.pos = nd.pos; wm.color = nd.color;
      wm.x1 = 0; wm.y1 = 0; wm.x2 = nd.x2; wm.y2 = nd.y2; wm.size = nd.size; wm.angle = nd.angle;
      render();
      return;
    }
    pushUndo();
    state.shapes.push(nd);
    render();
  }
  // 参数栏改动已有水印（文字失焦/透明度松手/方式/位置/颜色）：有变化才 pushUndo 并重画。
  function updateWatermarkFromState() {
    var wm = watermarkShape();
    if (!wm) return;
    var nd = watermarkData();
    if (wm.text === nd.text && wm.opacity === nd.opacity && wm.mode === nd.mode && wm.pos === nd.pos && wm.color === nd.color) return;
    pushUndo();
    wm.text = nd.text; wm.opacity = nd.opacity; wm.mode = nd.mode; wm.pos = nd.pos; wm.color = nd.color;
    render();
  }
  function removeWatermark() {
    var wm = watermarkShape();
    if (!wm) return;
    pushUndo();
    state.shapes = state.shapes.filter(function (s) { return s.type !== 'watermark'; });
    render();
    updateHistoryButtons();
  }

  function onPointerDown(ev) {
    if (ev.button !== 0 || !state.img || state.dragging) return;
    if (state.textEdit) {
      /* 点画布时先提交正在输入的文字 */
      commitTextEdit();
    }
    if (state.tool === 'mosaic' || state.tool === 'pen' || state.tool === 'highlight') {
      // 2027-01-01：开始在画布上涂抹时清掉选中（不显示选框/手柄，避免「打马赛克时一直有个框选框」）
      if (state.selected !== -1 || state.move) { state.selected = -1; state.move = null; drawOverlay(); }
    }
    if (state.tool === 'select') {
      ev.preventDefault();
      var sp = stagePoint(ev), hit = -1;
      // 先命中当前选中对象的手柄（缩放/端点/旋转），再才是拖动整对象
      var hhit = state.selected >= 0 ? hitHandle(state.shapes[state.selected], sp) : '';
      if (hhit) {
        state.dragging = true; state.pointerId = ev.pointerId;
        try { els.svg.setPointerCapture(ev.pointerId); } catch (e) { /* ignore */ }
        state.move = { idx: state.selected, start: sp, orig: JSON.parse(JSON.stringify(state.shapes[state.selected])), pushed: false, handle: hhit };
        els.svg.style.cursor = cursorForHandle(hhit) || '';
        updateInfo(); drawOverlay();
        return;
      }
      // M1：命中按旋转计算（hitTest 内对带 rot 形状把点逆旋转回局部坐标再判定）
      hit = hitTest(sp);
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
    // 2026-12-31：水印——点击画面即生成/更新水印（整幅平铺或九宫格单处），导出保持。
    if (state.tool === 'watermark') {
      ev.preventDefault();
      addWatermarkAt();
      return;
    }
    // 2026-12-31：识字窗口——拖出选区，松手后只识别该区域（裁剪小图交给 capture.ocr）。
    if (state.tool === 'ocrSelect') {
      ev.preventDefault();
      var spO = stagePoint(ev);
      state.dragging = true;
      state.pointerId = ev.pointerId;
      try { els.svg.setPointerCapture(ev.pointerId); } catch (e) { /* ignore */ }
      state.ocrDraft = { x1: spO.x, y1: spO.y, x2: spO.x, y2: spO.y };
      updateInfo();
      drawOverlay();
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
      case 'highlight':
        // P0-1 / P1-1：与画笔同构的自由笔刷——起笔 pts=[p]，move 采样追加，up 提交
        state.draft = { type: state.tool, pts: [p], color: base.color, width: base.width };
        break;
      case 'mosaic': {
        // 2026-12-31：实时马赛克——起笔即固化 widthPx/blockPx/gridX0/Y0；拖动中 rAF 脏区直接画最终效果。
        ensureBaseCanvas();
        state.draft = newMosaicShape(p);
        state.liveMosaic = { raf: 0, lastRendered: 0 };
        scheduleLiveMosaic();
        break;
      }
      case 'number':
        state.draft = {
          type: 'number', x: p.x, y: p.y, n: nextNumber(), color: state.color,
          radius: Math.max(14, Math.round(Math.max(16, Math.min(40, W / 46)) + state.width * 1.4)),
          tail: { dx: -0.95, dy: 1.45 }, rot: 0
        };
        break;
      case 'sticker':
        // P1-9/K：点击放置贴纸；自动大小按图宽，可在选中后用 8 手柄缩放/旋转。
        state.draft = { type: 'sticker', x: p.x, y: p.y, r: Math.max(18, Math.round(W / 30)), rot: 0, color: state.color };
        break;
      case 'crop': {
        // P1-3：已有裁剪框时，拖四角=调整、框内拖动=移动、框外=重画新框
        if (state.cropDraft) {
          var curCrop = normRect(state.cropDraft.x1, state.cropDraft.y1, state.cropDraft.x2, state.cropDraft.y2);
          var ccorner = cropCornerOf(p);
          var insideCrop = p.x >= curCrop.x && p.x <= curCrop.x + curCrop.w && p.y >= curCrop.y && p.y <= curCrop.y + curCrop.h;
          if (ccorner || insideCrop) {
            state.cropDrag = {
              mode: ccorner ? 'corner' : 'move', corner: ccorner, start: p,
              orig: { x1: state.cropDraft.x1, y1: state.cropDraft.y1, x2: state.cropDraft.x2, y2: state.cropDraft.y2 }
            };
            break;
          }
        }
        state.cropDraft = { x1: p.x, y1: p.y, x2: p.x, y2: p.y };
        state.cropDrag = { mode: 'new', start: p, orig: { x1: p.x, y1: p.y, x2: p.x, y2: p.y } };
        break;
      }
      case 'arrow':
      case 'line':
      case 'rect':
      case 'roundRect':
      case 'ellipse':
      case 'triangle':
      case 'diamond':
      case 'pentagon':
      case 'hexagon':
      case 'star':
      case 'bubble':
        state.draft = { type: state.tool, x1: p.x, y1: p.y, x2: p.x, y2: p.y, color: base.color, width: base.width, rot: 0,
          fill: (isFillShapeType(state.tool) && state.fillMode === 'fill') ? 'fill' : 'stroke',
          dash: (isOutlineShapeType(state.tool) && state.dashMode === 'dashed') ? 'dashed' : 'solid',
          head: state.tool === 'arrow' ? (state.arrowHead || 'solid') : undefined };
        break;
      case 'magnifier':
        // 2026-12-31：放大镜——拖框选区，canvas 实时显示放大内容（默认 2x，可 1.5/2/3x）。
        state.draft = { type: 'magnifier', x1: p.x, y1: p.y, x2: p.x, y2: p.y, zoom: state.magnifierZoom || 2, color: base.color, width: base.width, rot: 0 };
        scheduleMagnifierLive();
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
    updateBrushCursor(ev);
    if (!state.dragging) {
      if (state.tool === 'select' && state.selected >= 0 && state.selected < state.shapes.length) {
        var hp = stagePoint(ev);
        var hh = hitHandle(state.shapes[state.selected], hp);
        if (hh) els.svg.style.cursor = cursorForHandle(hh) || '';
      }
      return;
    }
    if (state.pointerId !== null && ev.pointerId !== state.pointerId) return;
    var p = stagePoint(ev);
    if (state.tool === 'select' && state.move) {
      var mv = state.move, dx = p.x - mv.start.x, dy = p.y - mv.start.y;
      if (!mv.pushed) { if (Math.abs(dx) < 2 && Math.abs(dy) < 2) return; pushUndo(); mv.pushed = true; }
      var sh = state.shapes[mv.idx]; if (!sh) return;
      if (mv.handle && mv.handle !== 'mid') { applyHandleDrag(mv, p); render(); return; }
      var o = mv.orig;
      if (o.pts) { sh.pts = o.pts.map(function (q) { return { x: q.x + dx, y: q.y + dy }; }); }
      if (o.x1 !== undefined && o.x2 !== undefined) { sh.x1 = o.x1 + dx; sh.y1 = o.y1 + dy; sh.x2 = o.x2 + dx; sh.y2 = o.y2 + dy; }
      if (o.x !== undefined) { sh.x = o.x + dx; if (o.y !== undefined) sh.y = o.y + dy; }
      render();
      return;
    }
    if (state.tool === 'ocrSelect' && state.ocrDraft) {
      state.ocrDraft.x2 = p.x;
      state.ocrDraft.y2 = p.y;
      updateInfo();
      drawOverlay();
      return;
    }
    if (state.tool === 'crop' && state.cropDraft) {
      var cd = state.cropDraft;
      var cw = state.crop.w, ch = state.crop.h;
      if (state.cropDrag) {
        var ob = state.cropDrag.orig;
        if (state.cropDrag.mode === 'move') {
          var dmx = p.x - state.cropDrag.start.x, dmy = p.y - state.cropDrag.start.y;
          var mvx = Math.max(-ob.x1, Math.min(cw - ob.x2, dmx));
          var mvy = Math.max(-ob.y1, Math.min(ch - ob.y2, dmy));
          cd.x1 = ob.x1 + mvx; cd.y1 = ob.y1 + mvy; cd.x2 = ob.x2 + mvx; cd.y2 = ob.y2 + mvy;
        } else if (state.cropDrag.mode === 'corner') {
          var r = {
            x1: Math.min(ob.x1, ob.x2), y1: Math.min(ob.y1, ob.y2),
            x2: Math.max(ob.x1, ob.x2), y2: Math.max(ob.y1, ob.y2)
          };
          var pcx = Math.max(0, Math.min(cw, p.x)), pcy = Math.max(0, Math.min(ch, p.y));
          if (state.cropDrag.corner === 'nw') { r.x1 = pcx; r.y1 = pcy; }
          else if (state.cropDrag.corner === 'ne') { r.x2 = pcx; r.y1 = pcy; }
          else if (state.cropDrag.corner === 'se') { r.x2 = pcx; r.y2 = pcy; }
          else if (state.cropDrag.corner === 'sw') { r.x1 = pcx; r.y2 = pcy; }
          else if (state.cropDrag.corner === 'n') { r.y1 = pcy; }
          else if (state.cropDrag.corner === 's') { r.y2 = pcy; }
          else if (state.cropDrag.corner === 'w') { r.x1 = pcx; }
          else if (state.cropDrag.corner === 'e') { r.x2 = pcx; }
          cd.x1 = r.x1; cd.y1 = r.y1; cd.x2 = r.x2; cd.y2 = r.y2;
        } else {
          cd.x2 = p.x; cd.y2 = p.y;
        }
      } else {
        cd.x2 = p.x;
        cd.y2 = p.y;
      }
    } else if (state.draft) {
      if (state.draft.type === 'pen' || state.draft.type === 'highlight' || state.draft.type === 'mosaic') {
        var pts = state.draft.pts;
        var last = pts[pts.length - 1];
        var moved = false;
        if (!last || Math.hypot(p.x - last.x, p.y - last.y) >= 1.2) { pts.push(p); moved = true; }
        if (state.draft.type === 'mosaic') {
          // 实时马赛克：新点追加后请求下一帧脏区重画；不画 SVG 半透明轨迹、不走 drawOverlay。
          if (moved) scheduleLiveMosaic();
          return;
        }
      } else if (state.draft.type === 'number' || state.draft.type === 'sticker') {
        /* 步骤/贴纸位置固定（点击即放置） */
      } else {
        state.draft.x2 = p.x;
        state.draft.y2 = p.y;
        if (state.draft.type === 'magnifier') { scheduleMagnifierLive(); return; }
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
    if (state._magRaf) { cancelRafId(state._magRaf); state._magRaf = 0; }
    if (state._magTimer) { clearTimeout(state._magTimer); state._magTimer = 0; }
    if (state.tool === 'select' && state.move) { state.move = null; render(); return; }
    if (state.tool === 'ocrSelect' && state.ocrDraft) {
      // 2026-12-31：识字窗口——松手裁剪选区小图并只识别该区域；不产生标注对象。
      var od = normRect(state.ocrDraft.x1, state.ocrDraft.y1, state.ocrDraft.x2, state.ocrDraft.y2);
      state.ocrDraft = null;
      updateInfo();
      drawOverlay();
      if (od.w >= 12 && od.h >= 12) startRegionOcr(od);
      else toast(T('ocrRegionTooSmall'), true);
      return;
    }
    if (state.tool === 'crop' && state.cropDraft) {
      // P1-3：不立即 applyCrop；保留 cropDraft（可调四角/框内移动），Enter 或 ✓ 才确认裁剪
      state.cropDrag = null;
      var r = normRect(state.cropDraft.x1, state.cropDraft.y1, state.cropDraft.x2, state.cropDraft.y2);
      if (r.w < 24 || r.h < 24) state.cropDraft = null;
      updateInfo();
      drawOverlay();
      return;
    }
    var d = state.draft;
    state.draft = null;
    var hadLive = !!state.liveMosaic;
    if (hadLive) stopLiveMosaic(false);
    if (d) commitDraft(d);
    else if (hadLive) render();
    drawOverlay();
  }

  function cancelDraft() {
    var hadLive = !!state.liveMosaic;
    var hadMag = !!(state.draft && state.draft.type === 'magnifier');
    if (!state.dragging && !state.draft && !state.cropDraft && !state.ocrDraft && !hadLive) return;
    state.dragging = false;
    if (state.pointerId !== null) {
      try { els.svg.releasePointerCapture(state.pointerId); } catch (e) { /* ignore */ }
      state.pointerId = null;
    }
    if (state._magRaf) { cancelRafId(state._magRaf); state._magRaf = 0; }
    if (state._magTimer) { clearTimeout(state._magTimer); state._magTimer = 0; }
    state.draft = null;
    state.cropDraft = null;
    state.cropDrag = null;
    state.ocrDraft = null;
    if (hadLive) stopLiveMosaic(false);
    if (hadLive || hadMag) { render(); return; }
    updateInfo();
    drawOverlay();
  }

  function commitDraft(d) {
    if (d.type === 'pen' || d.type === 'highlight' || d.type === 'mosaic') {
      // 马赛克/高亮：单击也提交（单点画成一个圆点块）；画笔保持至少 2 点
      if (!d.pts || !d.pts.length) return;
      if (d.type === 'pen' && d.pts.length < 2) return;
      if (d.type === 'mosaic') mosaicMetrics(d);
      pushUndo();
      state.shapes.push(d);
      // 2027-01-01 用户反馈「打马赛克的时候为什么一直有个框选的框」：松手即成品，不再自动选中
      // （不画选框/8 手柄；需要微调时切到「选择」工具点一下才出现手柄）。一笔一步撤销。
      state.selected = -1;
      render();
      updateHistoryButtons();
    } else if (d.type === 'number') {
      pushUndo();
      state.shapes.push(d);
      render();
    } else if (d.type === 'sticker') {
      // P1-9/K：贴纸点击即放置，一步 undo 一条
      pushUndo();
      state.shapes.push(d);
      render();
    } else if (d.type === 'arrow' || d.type === 'line') {
      if (Math.hypot(d.x2 - d.x1, d.y2 - d.y1) < 6) return;
      pushUndo();
      state.shapes.push(d);
      render();
    } else {
      var r = normRect(d.x1, d.y1, d.x2, d.y2);
      if (r.w < 4 || r.h < 4) return;
      if (d.type === 'magnifier' && (r.w < 12 || r.h < 12)) return;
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
      if (s.type === 'watermark') { s.x1 = 0; s.y1 = 0; s.x2 = w; s.y2 = h; return; }
      if (isBrushType(s.type) && s.pts) {
        (s.pts || []).forEach(function (p) { p.x -= x; p.y -= y; });
        // 马赛克块网格随内容平移（相位保持）；笔宽/块大小（图像像素）不因裁剪改变。
        if (s.type === 'mosaic') {
          if (isFinite(s.gridX0)) s.gridX0 -= x;
          if (isFinite(s.gridY0)) s.gridY0 -= y;
        }
      } else if (s.type === 'number' || s.type === 'text' || s.type === 'sticker') {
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

  // P1-3：确认裁剪（Enter / ✓ 按钮）。确认前 cropDraft 只在预览层显示，不改 state.crop / 原始画面。
  function confirmCrop() {
    if (!state.cropDraft) return false;
    var r = normRect(state.cropDraft.x1, state.cropDraft.y1, state.cropDraft.x2, state.cropDraft.y2);
    if (r.w < 16 || r.h < 16) { toast(L('裁剪区域太小', 'Crop area is too small'), true); return false; }
    state.cropDraft = null;
    state.cropDrag = null;
    applyCrop(r);
    updateInfo();
    drawOverlay();
    return true;
  }

  /* ---------- 文字输入 ---------- */

  // B9：p=落点（新文字）；editIdx>=0 时编辑该下标已有的 text 对象（预填原文字/字号/颜色/换行宽度/位置）。
  function beginTextEdit(p, editIdx) {
    abortTextEdit();
    var W = state.crop.w;
    var editShape = (typeof editIdx === 'number' && editIdx >= 0 && state.shapes[editIdx] && state.shapes[editIdx].type === 'text') ? state.shapes[editIdx] : null;
    // 2026-12-31：文字字号 = 参数栏「字号」数值下拉（12/14/16/18/20/24/28/32/40/48/64，默认 28）。
    // 重编辑时沿用原 shape 的 size，不改原对象属性；字号不是线宽。
    var size = editShape ? (editShape.size || 28) : (Number(state.textSize) || 28);
    var ta = els.textInput;
    ta.value = editShape ? String(editShape.text || '') : '';
    ta.style.color = editShape ? (editShape.color || state.color) : state.color;
    // 2026-12-31：Aa = 文字底色（不是字体选择器）——编辑框底色与提交后画布底色一致。
    var bgEdit = editShape ? (editShape.bg || '') : (state.textBg || '');
    ta.style.background = bgEdit || 'rgba(255,255,255,0.10)';
    var dispScale = state.displayScale || 1;
    var stageW = els.stage.clientWidth || 1;
    var stageH = els.stage.clientHeight || 1;
    var left = (editShape ? editShape.x : p.x) / W * stageW;
    var top = (editShape ? editShape.y : p.y) / state.crop.h * stageH;
    // WYSIWYG：编辑框字号/行高 = 提交后画布文字在屏幕上实际渲染的像素（见 textScreenMetrics）。
    var sm = textScreenMetrics(size);
    ta.style.fontSize = sm.screenFontPx + 'px';
    ta.style.lineHeight = sm.screenLineHeightPx + 'px';
    ta.style.left = Math.max(0, Math.min(stageW - 60, left)) + 'px';
    ta.style.top = Math.max(0, Math.min(stageH - 20, top)) + 'px';
    var taW = Math.max(140, Math.min(420, stageW - left - 8));
    if (editShape && editShape.wrap > 0) taW = Math.max(60, Math.min(stageW - left - 8, editShape.wrap * stageW / W));
    ta.style.width = taW + 'px';
    ta.style.height = sm.screenLineHeightPx + 'px';
    ta.hidden = false;
    // 编辑框当前内容宽度（屏幕 px）换算成图像像素：与绘制时同一坐标系（crop 坐标）。
    var wrapImg = stageW > 0 ? ta.clientWidth * W / stageW : 0;
    state.textEdit = { x: editShape ? editShape.x : p.x, y: editShape ? editShape.y : p.y, size: size,
      color: editShape ? (editShape.color || state.color) : state.color,
      wrap: editShape ? (editShape.wrap || 0) : wrapImg,
      bg: bgEdit,
      editIdx: editShape ? editIdx : -1 };
    autoGrowTextarea();
    state.lastEditMetrics = readTextareaMetrics();
    // B9 回修：进入重编辑后立刻重绘，把正在编辑的对象从 canvas 上撤下（textarea 变成唯一的文字来源）。
    if (editShape) render();
    setTimeout(function () { try { ta.focus(); } catch (e) { /* ignore */ } }, 0);
  }

  function abortTextEdit() {
    var ta = els.textInput;
    var had = !!state.textEdit;
    state.textEdit = null;
    if (!ta.hidden) { ta.hidden = true; ta.value = ''; }
    // B9 回修：取消/中止重编辑后恢复该对象的绘制。
    if (had) render();
  }

  // 提交/编辑文字后的度量记录（自检/离屏断言语义与原来一致）。
  function textCommitMetrics(te, shape) {
    var sm = textScreenMetrics(te.size);
    var cctx = els.canvas.getContext('2d');
    var wrapped = softWrapText(cctx, shape.text, sm.imageFontPx, shape.wrap);
    // F6：softWrapText 内部 save()/restore() 会把 ctx.font 恢复成默认（10px）；量宽度前必须重设字体
    cctx.font = textFont(sm.imageFontPx);
    var maxW = 0;
    for (var wi = 0; wi < wrapped.length; wi++) maxW = Math.max(maxW, cctx.measureText(wrapped[wi]).width);
    return { logicalSize: te.size, displayScale: (state.displayScale || 1), annK: annK(),
      imageFontPx: sm.imageFontPx, imageLineHeightPx: sm.imageLineHeightPx,
      screenFontPx: sm.screenFontPx, screenLineHeightPx: sm.screenLineHeightPx,
      lines: wrapped.length, wrap: shape.wrap,
      maxLineWidthImagePx: maxW, maxLineWidthScreenPx: maxW * (state.displayScale || 1),
      heightScreenPx: wrapped.length * sm.screenLineHeightPx };
  }

  function commitTextEdit() {
    var te = state.textEdit;
    if (!te) return;
    var ta = els.textInput;
    var text = String(ta.value || '').replace(/\s+$/, '');
    state.textEdit = null;
    ta.hidden = true;
    ta.value = '';
    // B9：编辑已有文字——更新同一个 shape（保留 id/顺序/位置/旋转字段），不新增对象；一次 undo 恢复旧文字。
    if (typeof te.editIdx === 'number' && te.editIdx >= 0) {
      var old = state.shapes[te.editIdx];
      if (!old || old.type !== 'text') { render(); return; }
      if (!text || text === String(old.text || '')) { render(); return; }  // 清空视为取消，不改原文
      pushUndo();
      old.text = text;
      old.size = te.size;
      old.color = te.color;
      old.wrap = te.wrap || old.wrap || 0;
      if (te.bg !== (old.bg || '')) old.bg = te.bg || '';
      state.lastCommitMetrics = textCommitMetrics(te, old);
      render();
      return;
    }
    if (text) {
      pushUndo();
      var shape = { type: 'text', x: te.x, y: te.y, text: text, color: te.color, size: te.size, wrap: te.wrap || 0 };
      if (te.bg) shape.bg = te.bg;
      state.shapes.push(shape);
      state.lastCommitMetrics = textCommitMetrics(te, shape);
      render();
    }
  }

  // B9：select 工具下双击已有文字对象 → 进入编辑态（预填原文字）；双击空白/非文字对象不触发。
  function onDblclick(ev) {
    if (!state.img || state.tool !== 'select' || state.textEdit) return;
    var sp = stagePoint(ev);
    var idx = hitTest(sp);
    if (idx < 0 || state.shapes[idx].type !== 'text') return;
    ev.preventDefault();
    state.selected = idx; state.move = null;
    beginTextEdit({ x: state.shapes[idx].x, y: state.shapes[idx].y }, idx);
    drawOverlay();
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

  // P1-11：toast 最小扩展一个可选动作按钮（如保存成功后的「在访达显示」）。
  // 按钮是真实 <button>：Tab 可达、Esc 只收起提示（不触发动作、也不会误关编辑器）、
  // 鼠标悬停/焦点在 toast 内时暂停自动隐藏，离开后再给 3 秒，保证可达。
  function toast(msg, bad, action) {
    var t = els.toast;
    var hasAction = !!(action && action.label);
    window.__lastToast = { text: String(msg || ''), bad: !!bad, action: hasAction ? String(action.label) : '' };
    t.innerHTML = '';
    var span = document.createElement('span');
    span.className = 'ed-toast-text';
    span.textContent = msg || '';
    t.appendChild(span);
    if (hasAction) {
      var btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'ed-toast-btn';
      btn.id = 'edToastBtn';
      btn.textContent = String(action.label);
      btn.addEventListener('click', function (ev) {
        ev.preventDefault();
        ev.stopPropagation();
        var fn = action.onClick;
        hideToast();
        if (typeof fn === 'function') { try { fn(); } catch (e) { /* ignore */ } }
      });
      btn.addEventListener('keydown', function (ev) {
        // Esc 不触发动作：只收起这条提示，并且不让它冒泡去触发编辑器的「Esc = 取消关闭」。
        if (ev.key === 'Escape') { ev.preventDefault(); ev.stopPropagation(); hideToast(); }
      });
      t.appendChild(btn);
    }
    t.className = 'ed-toast' + (bad ? ' bad' : '');
    t.hidden = false;
    scheduleToastHide(bad, hasAction);
  }

  function hideToast() {
    if (toastTimer) { clearTimeout(toastTimer); toastTimer = null; }
    if (els.toast) els.toast.hidden = true;
  }

  function toastHasAction() {
    return !!(els.toast && els.toast.querySelector && els.toast.querySelector('.ed-toast-btn'));
  }

  function scheduleToastHide(bad, hasAction, delay) {
    if (toastTimer) { clearTimeout(toastTimer); toastTimer = null; }
    var ms = (typeof delay === 'number') ? delay : (hasAction ? 8000 : (bad ? 4000 : 2600));
    toastTimer = setTimeout(function () { toastTimer = null; if (els.toast) els.toast.hidden = true; }, ms);
  }

  /* ---------- 语言 ---------- */

  function applyLang() {
    try { document.documentElement.lang = lang === 'en' ? 'en' : 'zh-CN'; } catch (e) { /* ignore */ }
    var all = els.app.querySelectorAll('[data-t]');
    for (var i = 0; i < all.length; i++) all[i].textContent = T(all[i].getAttribute('data-t'));
    // 确认框若正开着（替换新图的三选一），按当前模式重刷文案，避免被通用 data-t 覆盖回关闭模式。
    if (els.confirm && els.confirm.hidden === false) applyReplaceLabels(state.replaceScene);
    var titled = els.app.querySelectorAll('[data-t-title]');
    for (var j = 0; j < titled.length; j++) {
      var tip = T(titled[j].getAttribute('data-t-title'));
      var tok = titled[j].getAttribute('data-tool');
      // E-20：I18N 已带键时不再重复追加，避免出现「画笔 (B) (B)」。
      if (tok) { var tk = toolKeyOf(tok); if (tk && tip.indexOf('(' + tk + ')') < 0) tip += ' (' + tk + ')'; }
      titled[j].title = tip;
      // F-10 / P1-05：≤1500 时工具与动作文字被隐藏，图标按钮必须有本地化可读名称（aria-label），title 仅作补充。
      titled[j].setAttribute('aria-label', tip);
    }
    // 取色/线宽/目标语言控件的可读名称随界面语言；原先写死英文（"color"/"width"）或中文静态值。
    if (els.colorPick) els.colorPick.setAttribute('aria-label', T('customColor'));
    applyWidthLabel();
    if (els.transLang) els.transLang.setAttribute('aria-label', T('transTarget'));
    var sw = els.colors.querySelectorAll('.ed-swatch');
    for (var k = 0; k < sw.length; k++) {
      var key = sw[k].getAttribute('data-key');
      if (key) { sw[k].title = T(key); sw[k].setAttribute('aria-label', T(key)); }
    }
    document.title = T('appTitle');
    // 两个文本域没有可见 label：行内文字标注输入、识别结果文本，随界面语言设可读名称。
    if (els.textInput) els.textInput.setAttribute('aria-label', T('tool_text'));
    if (els.ocrText) els.ocrText.setAttribute('aria-label', T('ocrTitle'));
    if (els.ocrRetry) els.ocrRetry.textContent = T('retry');
    updateInfo();
    updateZoomUI();
    if (!els.ocrPanel.hidden) applyPanelModeLabels();
    applyLongTip();
    renderPartialBanner();
    syncShapeEntry();
    syncMoreEntry();
    if (els.textSize) els.textSize.setAttribute('aria-label', T('sizeLabel'));
    if (els.magZoom) els.magZoom.setAttribute('aria-label', T('magZoom'));
    if (els.wmText) els.wmText.setAttribute('aria-label', T('wmTextTitle'));
    if (els.wmOpacity) els.wmOpacity.setAttribute('aria-label', T('wmOpacity'));
    if (els.mosaicStyles) els.mosaicStyles.setAttribute('aria-label', T('mosaicStylesLabel'));
    if (els.mosaicBrush) els.mosaicBrush.setAttribute('aria-label', T('mosaicBrush'));
    if (els.mosaicStrength) els.mosaicStrength.setAttribute('aria-label', T('mosaicStrength'));
    if (els.wmPosGrid) els.wmPosGrid.setAttribute('aria-label', T('wmPos'));
    syncParamControls();
    // E-30：HUD 面板内动态文案/按钮状态随语言刷新
    updateSelPanel();
    syncThemeButtons();
    if (els.setPanel && !els.setPanel.hidden) {
      if (editorPrefs) renderEditorPrefs();
      else setPrefsStatus(editorPrefsUnavailable ? 'hudSetUnavailable' : 'hudSetLoading');
    }
  }

  /* ---------- 图片载入 ---------- */

  // CAP-02：打开/换图后把焦点显式放到画布容器（tabindex=-1，无可见焦点环）。
  // 这样 Enter=完成、⌘S/⌘C/⌘Z 直接生效；Tab 从容器按视觉顺序进入第一个控件。
  function focusCanvas() {
    var el = els.stageWrap || els.stage;
    if (!el || typeof el.focus !== 'function') return;
    try { el.focus({ preventScroll: true }); } catch (e) { try { el.focus(); } catch (e2) {} }
  }

  function loadImage(obj) {
    if (!obj || !obj.dataURL) { toast(L('缺少图片数据', 'Missing image data'), true); return; }
    showBusy(L('正在载入图片…', 'Loading image…'));
    abortTextEdit();
    var im = new Image();
    im.onload = function () {
      hideContextMenu();
      showShapeMenu(false);
      state.img = im;
      state.imgW = im.naturalWidth || im.width || 1;
      state.imgH = im.naturalHeight || im.height || 1;
      state.crop = { x: 0, y: 0, w: state.imgW, h: state.imgH };
      state.shapes = [];
      state.undo = [];
      state.redo = [];
      state.draft = null;
      state.cropDraft = null;
      // S2：复用同一个编辑器窗口载入新图时，清掉上一张图的选中/拖动/裁剪拖拽状态，
      // 否则新图第一笔会被残留的 selected 当成已选中对象画出手柄。
      state.cropDrag = null;
      state.selected = -1;
      state.move = null;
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
      // A4：partial 质量标记跟随新图重置（复用窗口 __captureSetImage 走同一路径）
      state.partial = !!obj.partial;
      state.partialReason = (typeof obj.partialReason === 'string') ? obj.partialReason : '';
      renderPartialBanner();
      // P0-2：原生可通过 boot.initialTool 指定初始工具（长截图「裁剪」→ 以裁剪工具打开编辑器）
      var bootTool = (obj && typeof obj.initialTool === 'string' && I18N[toolLabelKey(obj.initialTool)]) ? obj.initialTool : 'pen';
      state.tool = bootTool;
      applyToolWidth(bootTool);
      applyWidthLabel();
      hideOcrPanel();
      els.meta.textContent = L('原图：', 'Source: ') + (state.name || L('截图', 'Screenshot'));
      updateActiveTool();
      fitStage();
      render();
      updateHistoryButtons();
      hideBusy();
      focusCanvas();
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
      var dot = document.createElement('span');
      dot.className = 'ed-swatch-dot';
      dot.style.background = c.hex;
      b.appendChild(dot);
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
    // P1-07（2027-01-01）：参数栏改颜色对当前选中的已画对象即时生效（每次改动 push 一条 undo、modified=true、render），
    // 同时 state.color 已更新，下一笔默认值照旧。马赛克（样式/强度/笔粗单独管理）与水印（文字/透明度单独管理）除外。
    var selC = selectedShape();
    if (selC && selC.type !== 'watermark' && selC.type !== 'mosaic' && String(selC.color || '').toLowerCase() !== String(hex).toLowerCase()) {
      pushUndo();
      selC.color = hex;
      state.modified = true;
      render();
    }
    updateInfo();
  }

  // 2027-01-01：笔刷类工具（画笔/高亮/马赛克）的涂抹光标——圆环直径跟随当前笔宽（屏幕 CSS px）。
  function isBrushCursorTool() { return state.tool === 'mosaic' || state.tool === 'pen' || state.tool === 'highlight'; }
  function brushCursorDiameter() {
    var s = { type: state.tool, width: state.width };
    var px = toolStrokeWidth(s);                 // 图像像素宽（马赛克按 live 公式）
    return Math.max(6, px * (state.displayScale || 1));
  }
  function updateBrushCursor(ev) {
    var bc = els.brushCursor;
    if (!bc) return;
    if (!isBrushCursorTool() || !ev) { bc.classList.remove('on'); return; }
    var r = els.stage.getBoundingClientRect();
    var d = brushCursorDiameter();
    bc.style.width = d + 'px'; bc.style.height = d + 'px';
    bc.style.left = (ev.clientX - r.left) + 'px'; bc.style.top = (ev.clientY - r.top) + 'px';
    bc.classList.add('on');
  }

  function updateActiveTool() {
    var btns = els.tools.querySelectorAll('[data-tool]');
    for (var i = 0; i < btns.length; i++) {
      btns[i].classList.toggle('active', btns[i].getAttribute('data-tool') === state.tool);
    }
    syncShapeEntry();
    syncMoreEntry();
    syncParamControls();
    if (isBrushCursorTool()) {
      els.svg.style.cursor = 'none';           // 涂抹工具：隐藏系统十字光标，用自绘笔刷圆环
    } else {
      els.svg.style.cursor = state.tool === 'text' ? 'text' : (state.tool === 'select' ? 'default' : 'crosshair');
      if (els.brushCursor) els.brushCursor.classList.remove('on');
    }
    els.textInput.style.cursor = 'text';
  }

  // B3：形状入口按钮的激活态与 title/aria-label（选中形状子项时显示当前形状名）；
  // 子项 active 同步。入口按钮不用 .ed-tool 类，既有 13 个工具按钮计数与快捷键断言不变。
  function syncShapeEntry() {
    if (!els.shapeBtn) return;
    var isShape = isPolyType(state.tool);
    var tip = T(isShape ? toolLabelKey(state.tool) : 'tool_shapes');
    els.shapeBtn.title = tip;
    els.shapeBtn.setAttribute('aria-label', tip);
    els.shapeBtn.classList.toggle('active', isShape);
    if (els.shapeMenu) {
      var items = els.shapeMenu.querySelectorAll('[data-shape]');
      for (var i = 0; i < items.length; i++) {
        items[i].classList.toggle('active', items[i].getAttribute('data-shape') === state.tool);
      }
    }
  }

  // F2（B3 回修）：形状子菜单弹出时按视口夹取——下方空间不够且上方更宽裕则上翻（bottom:100%+4、top:auto），
  // 水平夹在视口内；极矮视口下用 maxHeight+overflowY 兜底保证可滚可点。就地（body.in-place）与普通模式共用。
  var SHAPE_MENU_GAP = 4;
  var SHAPE_MENU_PAD = 4;
  // 2026-12-31：通用弹出菜单定位（形状/更多/文字底色共用；菜单相对所在 wrap 定位，视口夹取、可上翻）。
  function positionMenu(menu, anchor) {
    if (!menu || !anchor || menu.hidden) return;
    var wrap = menu.parentElement || anchor;
    var vv = window.visualViewport;
    var vw = Math.max(1, (vv && vv.width) || window.innerWidth || 0);
    var vh = Math.max(1, (vv && vv.height) || window.innerHeight || 0);
    var vx = (vv && typeof vv.offsetLeft === 'number') ? vv.offsetLeft : 0;
    var vy = (vv && typeof vv.offsetTop === 'number') ? vv.offsetTop : 0;
    menu.style.left = ''; menu.style.right = ''; menu.style.top = ''; menu.style.bottom = '';
    menu.style.maxHeight = ''; menu.style.overflowY = '';
    var wr = wrap.getBoundingClientRect();
    var mr = menu.getBoundingClientRect();
    var mw = mr.width || menu.offsetWidth || 140;
    var mh = mr.height || menu.offsetHeight || 140;
    var below = (vy + vh - SHAPE_MENU_PAD) - (wr.bottom + SHAPE_MENU_GAP);
    var above = (wr.top - SHAPE_MENU_GAP) - (vy + SHAPE_MENU_PAD);
    var up = (below < mh && above > below);
    var avail = Math.max(24, up ? above : below);
    if (mh > avail) {
      menu.style.maxHeight = Math.floor(avail) + 'px';
      menu.style.overflowY = 'auto';
    }
    if (up) {
      menu.style.top = 'auto';
      menu.style.bottom = 'calc(100% + ' + SHAPE_MENU_GAP + 'px)';
    } else {
      menu.style.top = 'calc(100% + ' + SHAPE_MENU_GAP + 'px)';
      menu.style.bottom = 'auto';
    }
    var x0 = Math.max(vx + SHAPE_MENU_PAD, Math.min(wr.left, vx + vw - SHAPE_MENU_PAD - mw));
    menu.style.left = Math.round(x0 - wr.left) + 'px';
    menu.style.right = 'auto';
  }
  function positionShapeMenu() { if (els.shapeMenu && els.shapeBtn && !els.shapeMenu.hidden) positionMenu(els.shapeMenu, els.shapeBtn); }
  function positionMoreMenu() { if (els.moreMenu && els.moreBtn && !els.moreMenu.hidden) positionMenu(els.moreMenu, els.moreBtn); }
  function positionTextBgMenu() { if (els.textBgMenu && els.textBgBtn && !els.textBgMenu.hidden) positionMenu(els.textBgMenu, els.textBgBtn); }

  function showShapeMenu(show) {
    if (!els.shapeMenu || !els.shapeBtn) return;
    var open = (typeof show === 'boolean') ? show : els.shapeMenu.hidden;
    if (open) closeHudPanels();
    els.shapeMenu.hidden = !open;
    els.shapeBtn.setAttribute('aria-expanded', open ? 'true' : 'false');
    if (open) positionShapeMenu();
  }
  // 2026-12-31：更多工具菜单（高亮/马赛克/放大镜/水印/识字窗口/提取文字并翻译/识别二维码/延迟截图）。
  function showMoreMenu(show) {
    if (!els.moreMenu || !els.moreBtn) return;
    var open = (typeof show === 'boolean') ? show : els.moreMenu.hidden;
    if (open) { showShapeMenu(false); closeTextBgMenu(); closeHudPanels(); }
    els.moreMenu.hidden = !open;
    els.moreBtn.setAttribute('aria-expanded', open ? 'true' : 'false');
    if (open) positionMoreMenu();
  }
  function showTextBgMenu(show) {
    if (!els.textBgMenu || !els.textBgBtn) return;
    var open = (typeof show === 'boolean') ? show : els.textBgMenu.hidden;
    if (open) { showMoreMenu(false); showShapeMenu(false); closeHudPanels(); }
    els.textBgMenu.hidden = !open;
    els.textBgBtn.setAttribute('aria-expanded', open ? 'true' : 'false');
    if (open) positionTextBgMenu();
  }
  function closeTextBgMenu() { showTextBgMenu(false); }
  /* ---------- E-30（2027-01-01）：顶部 HUD 四项（选区 / 主题 / 设置 / 帮助） ---------- */

  function hudPanelDefs() {
    return [
      { name: 'sel', btn: els.selBtn, panel: els.selPanel },
      { name: 'theme', btn: els.themeBtn, panel: els.themePanel },
      { name: 'set', btn: els.setBtn, panel: els.setPanel },
      { name: 'help', btn: els.helpBtn, panel: els.helpPanel }
    ];
  }
  function anyHudPanelOpen() {
    var defs = hudPanelDefs();
    for (var i = 0; i < defs.length; i++) if (defs[i].panel && !defs[i].panel.hidden) return true;
    return false;
  }
  function closeHudPanels(exceptName) {
    var defs = hudPanelDefs();
    for (var i = 0; i < defs.length; i++) {
      var d = defs[i];
      if (!d.panel) continue;
      if (exceptName && d.name === exceptName) continue;
      d.panel.hidden = true;
      if (d.btn) d.btn.setAttribute('aria-expanded', 'false');
    }
  }
  function positionHudPanels() {
    var defs = hudPanelDefs();
    for (var i = 0; i < defs.length; i++) {
      var d = defs[i];
      if (d.panel && !d.panel.hidden) positionMenu(d.panel, d.btn);
    }
  }
  function showHudPanel(name) {
    var defs = hudPanelDefs();
    if (state.textEdit) commitTextEdit();
    showShapeMenu(false); showMoreMenu(false); closeTextBgMenu(); hideContextMenu();
    for (var i = 0; i < defs.length; i++) {
      var d = defs[i];
      if (!d.panel) continue;
      var open = d.name === name;
      d.panel.hidden = !open;
      if (d.btn) d.btn.setAttribute('aria-expanded', open ? 'true' : 'false');
      if (open) {
        if (name === 'sel') updateSelPanel();
        if (name === 'theme') syncThemeButtons();
        if (name === 'set') loadEditorPrefs();
        positionMenu(d.panel, d.btn);
      }
    }
  }
  function toggleHudPanel(name) {
    var defs = hudPanelDefs();
    for (var i = 0; i < defs.length; i++) {
      if (defs[i].name !== name) continue;
      var willOpen = !!(defs[i].panel && defs[i].panel.hidden);
      if (willOpen) showHudPanel(name); else closeHudPanels();
      return;
    }
  }

  /* E-30 选区：查看当前选区尺寸，真实改 crop（比例 / 宽高互换 / 重置整图），走撤销快照 */
  function updateSelPanel() {
    if (!els.selPanel) return;
    var hasImg = !!state.img;
    var sz = hasImg ? canvasSize() : null;
    if (els.selSize) els.selSize.textContent = hasImg ? (sz.w + ' × ' + sz.h + ' px') : '—';
    if (els.selImgSize) els.selImgSize.textContent = hasImg ? (state.imgW + ' × ' + state.imgH + ' px') : '—';
    var cur = (hasImg && state.crop.h > 0) ? (state.crop.w / state.crop.h) : 0;
    var rats = els.selPanel.querySelectorAll('[data-hud-ratio]');
    for (var i = 0; i < rats.length; i++) {
      var key = rats[i].getAttribute('data-hud-ratio');
      var rw = 0, rh = 0;
      if (key === 'original') { rw = state.imgW; rh = state.imgH; }
      else { var pp = String(key || '').split(':'); rw = parseFloat(pp[0]); rh = parseFloat(pp[1]); }
      var target = (rw > 0 && rh > 0) ? rw / rh : 0;
      var on = !!(hasImg && target > 0 && Math.abs(cur - target) / target <= 0.01);
      rats[i].disabled = !hasImg;
      rats[i].classList.toggle('active', on);
      rats[i].setAttribute('aria-pressed', on ? 'true' : 'false');
    }
    var isSquare = !!(hasImg && Math.round(state.crop.w) === Math.round(state.crop.h));
    if (els.selSwap) els.selSwap.disabled = !hasImg || isSquare;
    var isFull = !!(hasImg && state.crop.x === 0 && state.crop.y === 0 &&
      Math.round(state.crop.w) === state.imgW && Math.round(state.crop.h) === state.imgH);
    if (els.selReset) els.selReset.disabled = !hasImg || isFull;
  }
  // 把 crop 设为整图坐标 (nx,ny,nw,nh)：标注坐标随新原点平移（与 applyCrop 同语义），可一步撤销。
  function applyHudCropRect(nx, ny, nw, nh) {
    if (!state.img) return false;
    if (state.textEdit) commitTextEdit();
    nw = Math.round(nw); nh = Math.round(nh);
    if (!(nw >= 16 && nh >= 16)) return false;
    nw = Math.min(nw, state.imgW); nh = Math.min(nh, state.imgH);
    nx = Math.max(0, Math.min(state.imgW - nw, Math.round(nx)));
    ny = Math.max(0, Math.min(state.imgH - nh, Math.round(ny)));
    var c = state.crop;
    if (nx === c.x && ny === c.y && nw === c.w && nh === c.h) return false;
    if (state.cropDraft) { state.cropDraft = null; state.cropDrag = null; }
    pushUndo();
    var dx = c.x - nx, dy = c.y - ny;
    state.shapes.forEach(function (s) {
      if (s.type === 'watermark') { s.x1 = 0; s.y1 = 0; s.x2 = nw; s.y2 = nh; return; }
      if (isBrushType(s.type) && s.pts) {
        (s.pts || []).forEach(function (p) { p.x += dx; p.y += dy; });
        if (s.type === 'mosaic') {
          if (isFinite(s.gridX0)) s.gridX0 += dx;
          if (isFinite(s.gridY0)) s.gridY0 += dy;
        }
      } else if (s.type === 'number' || s.type === 'text' || s.type === 'sticker') {
        s.x += dx; s.y += dy;
      } else {
        s.x1 += dx; s.y1 += dy; s.x2 += dx; s.y2 += dy;
      }
    });
    state.crop = { x: nx, y: ny, w: nw, h: nh };
    state.selected = -1; state.move = null;
    fitStage();
    render();
    updateHistoryButtons();
    drawOverlay();
    updateInfo();
    return true;
  }
  // 在当前选区内居中裁出目标比例的最大内接矩形（不扩大选区、不引入未选区域）
  function applyRatioToCrop(rw, rh) {
    if (!state.img || !(rw > 0) || !(rh > 0)) return;
    if (state.textEdit) commitTextEdit();
    var c = state.crop;
    var nw = c.w, nh = c.h;
    if (c.w / c.h > rw / rh) { nh = c.h; nw = c.h * rw / rh; }
    else { nw = c.w; nh = c.w * rh / rw; }
    nw = Math.max(16, Math.min(c.w, Math.round(nw)));
    nh = Math.max(16, Math.min(c.h, Math.round(nh)));
    var nx = Math.round(c.x + (c.w - nw) / 2);
    var ny = Math.round(c.y + (c.h - nh) / 2);
    applyHudCropRect(nx, ny, nw, nh);
  }
  function applyHudRatioKey(key) {
    if (!state.img) return;
    if (key === 'original') { applyRatioToCrop(state.imgW, state.imgH); return; }
    var parts = String(key || '').split(':');
    var rw = parseFloat(parts[0]), rh = parseFloat(parts[1]);
    if (!(rw > 0) || !(rh > 0)) return;
    applyRatioToCrop(rw, rh);
  }
  // 宽高互换：以当前选区中心为锚；目标尺寸超出整图时等比缩到能放下，再夹回整图内。
  function swapCropWH() {
    if (!state.img) return;
    if (state.textEdit) commitTextEdit();
    var c = state.crop;
    var nw = c.h, nh = c.w;
    var k = Math.min(1, state.imgW / nw, state.imgH / nh);
    if (k < 1) { nw *= k; nh *= k; }
    nw = Math.max(16, Math.min(state.imgW, Math.round(nw)));
    nh = Math.max(16, Math.min(state.imgH, Math.round(nh)));
    var cx = c.x + c.w / 2, cy = c.y + c.h / 2;
    var nx = Math.round(cx - nw / 2), ny = Math.round(cy - nh / 2);
    applyHudCropRect(nx, ny, nw, nh);
  }
  function resetCropToImage() {
    if (!state.img) return;
    if (state.textEdit) commitTextEdit();
    applyHudCropRect(0, 0, state.imgW, state.imgH);
  }

  /* E-30 主题：浅色 / 深色 / 跟随系统；只改 html 属性与 CSS 变量，不动 canvas/导出 */
  function resolveThemePref(pref) {
    pref = (pref === 'dark' || pref === 'system') ? pref : 'light';
    if (pref === 'dark') return 'dark';
    if (pref === 'system') {
      try { if (window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches) return 'dark'; } catch (e) { /* ignore */ }
    }
    return 'light';
  }
  function applyTheme() {
    var pref = (state.themePref === 'dark' || state.themePref === 'system') ? state.themePref : 'light';
    var resolved = resolveThemePref(pref);
    var de = document.documentElement;
    de.setAttribute('data-ed-theme', resolved);
    de.setAttribute('data-ed-theme-pref', pref);
    if (de.classList) de.classList.toggle('ed-theme-dark', resolved === 'dark');
    syncThemeButtons();
  }
  function syncThemeButtons() {
    if (!els.themePanel) return;
    var pref = (state.themePref === 'dark' || state.themePref === 'system') ? state.themePref : 'light';
    var bs = els.themePanel.querySelectorAll('[data-theme-pref]');
    for (var i = 0; i < bs.length; i++) {
      var on = bs[i].getAttribute('data-theme-pref') === pref;
      bs[i].classList.toggle('active', on);
      bs[i].setAttribute('aria-pressed', on ? 'true' : 'false');
    }
  }
  function setThemePref(pref) {
    if (pref !== 'light' && pref !== 'dark' && pref !== 'system') return;
    state.themePref = pref;
    applyTheme();
  }
  function bindThemeMedia() {
    try {
      if (!window.matchMedia) return;
      var mq = window.matchMedia('(prefers-color-scheme: dark)');
      var on = function () { if (state.themePref === 'system') applyTheme(); };
      if (mq.addEventListener) mq.addEventListener('change', on);
      else if (mq.addListener) mq.addListener(on);
    } catch (e) { /* ignore */ }
  }

  /* E-30 设置：复用原生 capture.prefsGet / capture.prefsSet / capture.chooseSaveDir（与截图工具页同一套真实设置） */
  var editorPrefs = null;
  var editorPrefsUnavailable = false;
  function setPrefsStatus(key) {
    if (!els.setStatus) return;
    els.setStatus.textContent = key ? T(key) : '';
  }
  function renderEditorPrefs() {
    if (!els.setAskSave) return;
    var ok = !!(editorPrefs && editorPrefs.ok !== false);
    if (ok) {
      els.setAskSave.checked = !!editorPrefs.askSaveDir;
      els.setSaveOnDone.checked = !!editorPrefs.saveOnDone;
      if (els.setDirPath) { els.setDirPath.textContent = editorPrefs.saveDir || '—'; els.setDirPath.title = editorPrefs.saveDir || ''; }
    } else {
      els.setAskSave.checked = false;
      els.setSaveOnDone.checked = false;
      if (els.setDirPath) { els.setDirPath.textContent = '—'; els.setDirPath.title = ''; }
    }
    els.setAskSave.disabled = !ok;
    els.setSaveOnDone.disabled = !ok;
    if (els.setChooseDir) els.setChooseDir.disabled = !ok;
    setPrefsStatus(ok ? '' : 'hudSetUnavailable');
  }
  function loadEditorPrefs() {
    if (!els.setPanel) return;
    editorPrefs = null;
    editorPrefsUnavailable = false;
    renderEditorPrefs();
    setPrefsStatus('hudSetLoading');
    bridgeCall('capture.prefsGet', {}).then(function (r) {
      editorPrefs = (r && r.ok) ? r : null;
      editorPrefsUnavailable = !editorPrefs;
      renderEditorPrefs();
    }).catch(function () {
      editorPrefs = null;
      editorPrefsUnavailable = true;
      renderEditorPrefs();
    });
  }
  function saveEditorPref(patch) {
    if (!editorPrefs || editorPrefs.ok === false) { renderEditorPrefs(); return; }
    var prevAsk = !!editorPrefs.askSaveDir, prevDone = !!editorPrefs.saveOnDone;
    bridgeCall('capture.prefsSet', patch).then(function (r) {
      if (r && r.ok) { editorPrefs = r; renderEditorPrefs(); return; }
      if (editorPrefs) { editorPrefs.askSaveDir = prevAsk; editorPrefs.saveOnDone = prevDone; }
      renderEditorPrefs();
      toast((r && r.msg) || T('hudSetFail'), true);
    }).catch(function () {
      if (editorPrefs) { editorPrefs.askSaveDir = prevAsk; editorPrefs.saveOnDone = prevDone; }
      renderEditorPrefs();
      toast(T('hudSetFail'), true);
    });
  }
  function chooseEditorSaveDir() {
    if (!editorPrefs || editorPrefs.ok === false) return;
    bridgeCall('capture.chooseSaveDir', {}).then(function (r) {
      if (r && r.ok) {
        if (r.saveDir) editorPrefs = r;
        renderEditorPrefs();
        return;
      }
      toast((r && r.msg) || T('hudSetFail'), true);
    }).catch(function () { toast(T('hudSetFail'), true); });
  }
  // 更多入口激活态：放大镜/水印/识字窗口 属于「更多」，选中时入口高亮并显示当前工具名。
  function syncMoreEntry() {
    if (!els.moreBtn) return;
    var isMore = state.tool === 'magnifier' || state.tool === 'watermark' || state.tool === 'ocrSelect';
    els.moreBtn.classList.toggle('active', isMore);
    var tip = isMore ? toolTipFor(state.tool) : T('moreTip');
    els.moreBtn.title = tip;
    els.moreBtn.setAttribute('aria-label', tip);
    if (els.moreMenu) {
      var items = els.moreMenu.querySelectorAll('[data-tool]');
      for (var i = 0; i < items.length; i++) items[i].classList.toggle('active', items[i].getAttribute('data-tool') === state.tool);
    }
  }

  // B8：画布右键菜单（删除选中 / 清除全部）。
  function showContextMenu(clientX, clientY) {
    if (!els.ctxMenu) return;
    els.ctxDelete.disabled = !(state.selected >= 0 && state.selected < state.shapes.length);
    els.ctxClear.disabled = state.shapes.length === 0;
    els.ctxMenu.hidden = false;
    var mw = els.ctxMenu.offsetWidth || 160, mh = els.ctxMenu.offsetHeight || 80;
    var mx = Math.max(4, Math.min(Number(clientX) || 0, window.innerWidth - mw - 4));
    var my = Math.max(4, Math.min(Number(clientY) || 0, window.innerHeight - mh - 4));
    els.ctxMenu.style.left = mx + 'px';
    els.ctxMenu.style.top = my + 'px';
  }
  function hideContextMenu() { if (els.ctxMenu) els.ctxMenu.hidden = true; }
  // B8：画布右键 → 命中对象则先选中它；空白处保留当前选中（未选中时「删除选中」禁用、「清除全部」按是否为空启用）。
  function onContextMenu(ev) {
    ev.preventDefault();
    if (!state.img) return;
    if (state.textEdit) commitTextEdit();
    var idx = hitTest(stagePoint(ev));
    if (idx >= 0) { state.selected = idx; drawOverlay(); }
    showContextMenu(ev.clientX, ev.clientY);
  }

  /* ---------- 2026-12-31：参数栏随工具变化（图形样式/笔粗/强度/填充虚线/箭头端/字号+底色/倍率/水印） ---------- */
  var MOSAIC_STYLES = [['fine', 'mFine'], ['block', 'mBlock'], ['coarse', 'mCoarse'], ['dots', 'mDots'], ['blur', 'mBlur'], ['solid', 'mSolid']];
  var MOSAIC_BRUSHES = [[3, 'brushS', 5], [6, 'brushM', 8], [10, 'brushL', 12]];
  var TEXT_SIZES = [12, 14, 16, 18, 20, 24, 28, 32, 40, 48, 64];
  var TEXT_BGS = [['', 'textBgNone'], ['#ffffff', 'colorWhite'], ['#111111', 'colorBlack'], ['#ff3b30', 'colorRed'], ['#ff9500', 'colorOrange'], ['#ffcc00', 'colorYellow'], ['#34c759', 'colorGreen'], ['#2f6bff', 'colorBlue'], ['#af52de', 'colorPurple']];
  var WM_POS = ['topLeft', 'top', 'topRight', 'left', 'center', 'right', 'bottomLeft', 'bottom', 'bottomRight'];
  function mosaicStyleSvg(style) {
    var sv = '<svg viewBox="0 0 16 16" width="15" height="15" aria-hidden="true">';
    if (style === 'dots') {
      sv += '<g fill="currentColor"><circle cx="4" cy="4" r="1.8"/><circle cx="12" cy="4" r="1.8"/><circle cx="4" cy="12" r="1.8"/><circle cx="12" cy="12" r="1.8"/></g>';
    } else if (style === 'blur') {
      sv += '<circle cx="8" cy="8" r="5.5" fill="currentColor" opacity="0.25"/><circle cx="8" cy="8" r="4" fill="currentColor" opacity="0.45"/><circle cx="8" cy="8" r="2.4" fill="currentColor" opacity="0.85"/>';
    } else if (style === 'solid') {
      sv += '<rect x="2" y="2" width="12" height="12" rx="2" fill="currentColor"/>';
    } else {
      var n = style === 'fine' ? 4 : (style === 'coarse' ? 2 : 3);
      var cell = 12 / n, gap = n === 4 ? 0.6 : (n === 3 ? 0.9 : 1.6);
      for (var gy = 0; gy < n; gy++) for (var gx = 0; gx < n; gx++) {
        sv += '<rect x="' + (2 + gx * cell + gap / 2) + '" y="' + (2 + gy * cell + gap / 2) + '" width="' + (cell - gap) + '" height="' + (cell - gap) + '" fill="currentColor" opacity="' + (((gx + gy) % 2) ? 0.45 : 0.9) + '"/>';
      }
    }
    return sv + '</svg>';
  }
  // 动态控件（图形样式缩略/笔粗圆点/字号数值/文字底色/九宫格）：带 data-t-title 的由 applyLang 统一补 title+aria。
  function buildOptionControls() {
    if (els.mosaicStyles) {
      els.mosaicStyles.innerHTML = '';
      MOSAIC_STYLES.forEach(function (d) {
        var b = document.createElement('button');
        b.type = 'button';
        b.className = 'ed-mstyle';
        b.setAttribute('data-mstyle', d[0]);
        b.setAttribute('data-t-title', d[1]);
        b.innerHTML = mosaicStyleSvg(d[0]);
        b.addEventListener('click', function () { setMosaicStyle(d[0]); });
        els.mosaicStyles.appendChild(b);
      });
    }
    if (els.mosaicBrush) {
      els.mosaicBrush.innerHTML = '';
      MOSAIC_BRUSHES.forEach(function (d) {
        var b = document.createElement('button');
        b.type = 'button';
        b.className = 'ed-mbrush';
        b.setAttribute('data-brush', String(d[0]));
        b.setAttribute('data-t-title', d[1]);
        b.innerHTML = '<i style="width:' + d[2] + 'px;height:' + d[2] + 'px"></i>';
        b.addEventListener('click', function () { setMosaicBrush(d[0]); });
        els.mosaicBrush.appendChild(b);
      });
    }
    if (els.textSize) {
      els.textSize.innerHTML = '';
      TEXT_SIZES.forEach(function (v) { var o = document.createElement('option'); o.value = String(v); o.textContent = String(v); els.textSize.appendChild(o); });
    }
    if (els.textBgMenu) {
      els.textBgMenu.innerHTML = '';
      TEXT_BGS.forEach(function (d) {
        var b = document.createElement('button');
        b.type = 'button';
        b.className = 'ed-bgswatch' + (d[0] ? '' : ' ed-bgswatch-none');
        b.setAttribute('data-bg', d[0]);
        b.setAttribute('data-t-title', d[1]);
        if (d[0]) b.style.background = d[0];
        b.addEventListener('click', function () { setTextBg(d[0]); });
        els.textBgMenu.appendChild(b);
      });
    }
    if (els.wmPosGrid) {
      els.wmPosGrid.innerHTML = '';
      WM_POS.forEach(function (k) {
        var b = document.createElement('button');
        b.type = 'button';
        b.className = 'ed-pos-dot';
        b.setAttribute('data-pos', k);
        b.setAttribute('data-t-title', 'pos' + k.charAt(0).toUpperCase() + k.slice(1));
        b.addEventListener('click', function () { setWatermarkPos(k); });
        els.wmPosGrid.appendChild(b);
      });
    }
  }
  function selectedShape() {
    return (state.selected >= 0 && state.selected < state.shapes.length) ? state.shapes[state.selected] : null;
  }
  function syncParamControls() {
    if (!els.mosaicTools) return;
    var tool = state.tool;
    var sel = selectedShape();
    var isMosaic = tool === 'mosaic';
    if (els.mosaicStyle) els.mosaicStyle.value = state.mosaicStyle || 'block';
    els.mosaicTools.hidden = !isMosaic;
    if (isMosaic) {
      var mq = els.mosaicStyles.querySelectorAll('[data-mstyle]');
      for (var i = 0; i < mq.length; i++) mq[i].classList.toggle('active', mq[i].getAttribute('data-mstyle') === (state.mosaicStyle || 'block'));
      var bq = els.mosaicBrush.querySelectorAll('[data-brush]');
      var curW = Number(state.widths && state.widths.mosaic) || Number(state.width) || 4;
      for (var j = 0; j < bq.length; j++) bq[j].classList.toggle('active', Number(bq[j].getAttribute('data-brush')) === curW);
      if (els.mosaicStrength) els.mosaicStrength.value = String(Math.max(1, Math.min(3, Number(state.mosaicStrength) || 2)));
    }
    // 形状/直线：描边/实心 + 实线/虚线
    // P1-07（2027-01-01）：参数栏随“当前工具”或“当前选中的已画对象”显示，选中对象后也能改填充/虚线/箭头端/字号。
    var selType = sel ? sel.type : '';
    var outline = isOutlineShapeType(tool) || (!!sel && (isOutlineShapeType(selType) || selType === 'arrow'));
    els.shapeStyle.hidden = !outline;
    if (outline) {
      var canFill = isFillShapeType(tool) || (!!sel && isFillShapeType(selType));
      els.fillStroke.hidden = !canFill;
      els.fillSolid.hidden = !canFill;
      var isFill = canFill && ((!!sel && isFillShapeType(selType)) ? (sel.fill === 'fill') : (state.fillMode === 'fill'));
      els.fillStroke.setAttribute('aria-pressed', isFill ? 'false' : 'true');
      els.fillStroke.classList.toggle('active', !isFill);
      els.fillSolid.setAttribute('aria-pressed', isFill ? 'true' : 'false');
      els.fillSolid.classList.toggle('active', isFill);
      var isDash = (!!sel ? ((sel.dash || 'solid') === 'dashed') : (state.dashMode === 'dashed'));
      els.lineSolid.setAttribute('aria-pressed', isDash ? 'false' : 'true');
      els.lineSolid.classList.toggle('active', !isDash);
      els.lineDashed.setAttribute('aria-pressed', isDash ? 'true' : 'false');
      els.lineDashed.classList.toggle('active', isDash);
    }
    // 箭头端样式
    var isArrowParam = tool === 'arrow' || (!!sel && selType === 'arrow');
    els.arrowStyle.hidden = !isArrowParam;
    if (isArrowParam) {
      var ah = (!!sel && selType === 'arrow') ? (sel.head || 'solid') : (state.arrowHead || 'solid');
      var asl = [els.arrowSolid, els.arrowThin, els.arrowBoth];
      for (var a = 0; a < asl.length; a++) {
        if (!asl[a]) continue;
        var onA = asl[a].getAttribute('data-arrow') === ah;
        asl[a].setAttribute('aria-pressed', onA ? 'true' : 'false');
        asl[a].classList.toggle('active', onA);
      }
    }
    // 文字：字号数值 + Aa 底色
    var isTextParam = tool === 'text' || (!!sel && selType === 'text');
    els.textOpts.hidden = !isTextParam;
    if (isTextParam) {
      var tsz = Number((!!sel && selType === 'text') ? (sel.size || 28) : state.textSize) || 28;
      if (!TEXT_SIZES.some(function (v) { return v === tsz; })) tsz = 28;
      if (els.textSize) els.textSize.value = String(tsz);
      var bgs = els.textBgMenu.querySelectorAll('[data-bg]');
      for (var b = 0; b < bgs.length; b++) bgs[b].classList.toggle('active', (bgs[b].getAttribute('data-bg') || '') === (state.textBg || ''));
      if (els.textBgBtn) els.textBgBtn.classList.toggle('active', !!state.textBg);
    }
    // 放大镜倍率（工具=放大镜 或 选中放大镜对象）
    var magSel = !!(sel && sel.type === 'magnifier');
    var showMag = tool === 'magnifier' || magSel;
    els.magOpts.hidden = !showMag;
    if (showMag && els.magZoom) {
      var mz = magSel ? (Number(sel.zoom) || 2) : (Number(state.magnifierZoom) || 2);
      els.magZoom.value = String(mz === 1.5 ? '1.5' : (mz === 3 ? '3' : '2'));
    }
    // 水印
    var showWm = tool === 'watermark';
    els.wmOpts.hidden = !showWm;
    if (showWm) {
      if (els.wmText && document.activeElement !== els.wmText) els.wmText.value = watermarkTextValue();
      var op = Math.round((Number(state.watermarkOpacity) || 0.25) * 100);
      if (els.wmOpacity && document.activeElement !== els.wmOpacity) els.wmOpacity.value = String(op);
      if (els.wmOpacityVal) els.wmOpacityVal.textContent = op + '%';
      var single = state.watermarkMode === 'single';
      els.wmTile.setAttribute('aria-pressed', single ? 'false' : 'true');
      els.wmTile.classList.toggle('active', !single);
      els.wmSingle.setAttribute('aria-pressed', single ? 'true' : 'false');
      els.wmSingle.classList.toggle('active', single);
      els.wmPosGrid.hidden = !single;
      var dots = els.wmPosGrid.querySelectorAll('[data-pos]');
      for (var pp = 0; pp < dots.length; pp++) dots[pp].classList.toggle('active', dots[pp].getAttribute('data-pos') === (state.watermarkPos || 'center'));
      els.wmRemove.hidden = !watermarkShape();
    }
    // 线宽滑杆：文字工具改为字号数值下拉（滑杆/数值隐藏；标签文本与 aria 仍为「字号」，兼容既有测试）
    var isText = tool === 'text';
    if (els.width) els.width.style.display = isText ? 'none' : '';
    if (els.widthVal) els.widthVal.style.display = isText ? 'none' : '';
    if (els.widthLabel) els.widthLabel.style.display = isText ? 'none' : '';
  }
  function applyTabToolParams() {
    // 水印工具激活时，把已有水印对象的值回填到参数栏
    if (state.tool === 'watermark') {
      var wm = watermarkShape();
      if (wm) {
        state.watermarkText = wm.text || '';
        state.watermarkOpacity = wm.opacity;
        state.watermarkMode = wm.mode === 'single' ? 'single' : 'tile';
        state.watermarkPos = wm.pos || 'center';
      }
    }
  }
  // 2026-12-31：样式/强度/笔粗改动「即时反映」——若当前有选中的马赛克对象（松手后自动选中即此情形），
  // 先把改动应用到该对象（push 一条 undo、重画），同时更新当前笔的参数供下一笔使用。
  function setMosaicStyle(style) {
    state.mosaicStyle = style;
    if (els.mosaicStyle) els.mosaicStyle.value = style;
    var sel = selectedShape();
    if (sel && sel.type === 'mosaic') {
      if (sel.style !== style) { pushUndo(); sel.style = style; state.modified = true; render(); }
    }
    syncParamControls();
    updateInfo();
  }
  function setMosaicBrush(v) {
    v = Math.max(1, Math.min(16, Number(v) || 4));
    var sel = selectedShape();
    if (sel && sel.type === 'mosaic' && sel.widthPx > 0) {
      var oldSlider = Number(sel.brushSlider) || Number(sel.width) || 4;
      pushUndo();
      sel.widthPx = Math.max(6, Math.min(512, Math.round(sel.widthPx * (v / Math.max(1, oldSlider)))));
      sel.brushSlider = v;
      sel.width = v;
      state.modified = true;
      render();
    }
    state.width = v;
    if (state.widths) state.widths.mosaic = v;
    if (els.width) els.width.value = String(v);
    if (els.widthVal) els.widthVal.textContent = v + ' px';
    saveStylePrefs();
    syncParamControls();
    updateInfo();
  }
  // P1-07（2027-01-01）：参数栏对“当前选中的已画对象”即时生效——与马赛克 setMosaicStyle/setMosaicBrush 同一套路：
  // 值确实变化时 push 一条 undo、state.modified=true、render；state.* 同时更新为“下一笔默认值”。
  // 按对象类型只改它真正拥有的字段：填充只对可填充形状、虚线只对描边形状/箭头、箭头端只对箭头、字号只对文字、
  // 线宽只对用 width 渲染的对象（文字/步骤气泡/贴纸/马赛克不走这里，马赛克笔粗走 setMosaicBrush）。
  function shapeTakesWidth(s) {
    return !!s && (isOutlineShapeType(s.type) || s.type === 'arrow' || s.type === 'pen' || s.type === 'highlight' || s.type === 'magnifier');
  }
  function applyFillModeToSelected(mode) {
    var sel = selectedShape();
    if (sel && isFillShapeType(sel.type) && (sel.fill || 'stroke') !== mode) {
      pushUndo(); sel.fill = mode; state.modified = true; render();
    }
  }
  function applyDashModeToSelected(mode) {
    var sel = selectedShape();
    if (sel && (isOutlineShapeType(sel.type) || sel.type === 'arrow') && (sel.dash || 'solid') !== mode) {
      pushUndo(); sel.dash = mode; state.modified = true; render();
    }
  }
  function applyArrowHeadToSelected(head) {
    var sel = selectedShape();
    if (sel && sel.type === 'arrow' && (sel.head || 'solid') !== head) {
      pushUndo(); sel.head = head; state.modified = true; render();
    }
  }
  function applyWidthToSelected(v) {
    var sel = selectedShape();
    if (sel && shapeTakesWidth(sel) && sel.width !== v) {
      pushUndo(); sel.width = v; state.modified = true; render();
    }
  }
  function applyTextSizeToSelected(v) {
    var sel = selectedShape();
    if (sel && sel.type === 'text' && sel.size !== v) {
      pushUndo(); sel.size = v; state.modified = true; render();
    }
  }
  function setTextBg(v) {
    state.textBg = v || '';
    if (state.textEdit) {
      state.textEdit.bg = state.textBg;
      els.textInput.style.background = state.textBg || 'rgba(255,255,255,0.10)';
    } else {
      // P1-07：选中已画文字时 Aa 底色同样即时生效（与字号/颜色同一套路）；无选中只更新下一笔默认值。
      var selBg = selectedShape();
      if (selBg && selBg.type === 'text' && (selBg.bg || '') !== state.textBg) {
        pushUndo(); selBg.bg = state.textBg; state.modified = true; render();
      }
    }
    showTextBgMenu(false);
    syncParamControls();
  }
  function setWatermarkPos(k) {
    state.watermarkPos = k;
    updateWatermarkFromState();
    syncParamControls();
  }
  function setWatermarkMode(m) {
    state.watermarkMode = m === 'single' ? 'single' : 'tile';
    updateWatermarkFromState();
    syncParamControls();
  }

  function setTool(tool) {
    if (!I18N[toolLabelKey(tool)]) return;
    if (state.textEdit) commitTextEdit();
    cancelDraft();
    showShapeMenu(false);
    showMoreMenu(false);
    closeTextBgMenu();
    state.tool = tool;
    state.ocrDraft = null;
    applyToolWidth(tool);
    applyWidthLabel();
    applyTabToolParams();
    // 2027-01-01：切到马赛克工具时，若已用「选择」工具选中了一个马赛克对象 → 保留选中，
    // 这样仍可「选择工具点选 → 切回马赛克 → 改样式/强度/笔粗」微调；其它情况清掉选中。
    var keepSel = tool === 'mosaic' && state.selected >= 0 && state.shapes[state.selected] && state.shapes[state.selected].type === 'mosaic';
    if (!keepSel) state.selected = -1;
    state.move = null;
    updateActiveTool();
    updateInfo();
    syncDeleteBtn();
    syncParamControls();
  }

  // P1-7：文字工具的字号改为数值下拉（滑杆隐藏），标签/aria 仍为「字号」；马赛克滑杆是「笔粗」；其余是「线宽」。
  function applyWidthLabel() {
    var isText = state.tool === 'text';
    var isMosaic = state.tool === 'mosaic';
    var label = T(isText ? 'sizeLabel' : (isMosaic ? 'mosaicBrush' : 'widthLabel'));
    if (els.widthLabel) els.widthLabel.textContent = label;
    if (els.width) els.width.setAttribute('aria-label', label);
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
        // P1-11：成功提示用短文件名（不再整条长路径），并给一个可达的「在访达显示」动作（在 Finder 选中该文件）。
        var fileName = res.name || baseName(res.path) || baseName(res.savedPath) || state.name || '';
        var savedPath = res.path || res.savedPath || '';
        toast(L('已保存：', 'Saved: ') + fileName, false, savedPath ? {
          label: L('在访达显示', 'Show in Finder'),
          onClick: function () {
            bridgeCall('capture.historyReveal', { path: savedPath, id: res.id || state.id || '' }).then(function (r) {
              if (r && r.ok === false) toast((r.msg) || L('无法在访达中显示', 'Could not reveal in Finder'), true);
            }).catch(function () {});
          }
        } : null);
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
    }, function () { hideBusy(); toast(T('toastFail'), true); });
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

  // P1-01（2027-01-01）：从编辑器进入长截图/录屏前，若还有未保存标注/改动，先三选一确认
  //（保存并继续 / 不保存并继续 / 取消）；无改动直接继续；取消留在编辑器、标注保留。
  // 确认框复用 __captureConfirmReplace(scene)；「保存并继续」由确认框先 doSave，成功后才 resolve 'save'。
  function continueFromEditorWithConfirm(scene, proceed) {
    if (!isDirty()) { proceed(); return; }
    if (state.replaceChoice) return;   // 已有一个待确认（替换/长截图/录屏），不覆盖、不重复
    window.__captureConfirmReplace(scene).then(function (choice) {
      if (choice === 'save' || choice === 'discard') proceed();
    });
  }

  function doLongFromEditor() {
    if (!state.inPlace || !state.inPlaceRect || state.busyCount > 0) return;
    if (state.textEdit) commitTextEdit();
    continueFromEditorWithConfirm('long', function () {
      if (state.busyCount > 0) return;
      bridgeCall('capture.longFromEditor', { rect: currentScreenRect() || state.inPlaceRect }).then(function (res) {
        if (res && res.ok === false) toast((res.msg) || T('toastFail'), true);
      }).catch(function () {});
    });
  }

  function doRecordFromEditor() {
    if (!state.inPlace || !state.inPlaceRect || state.busyCount > 0 || state.recordPending) return;
    if (state.textEdit) commitTextEdit();
    continueFromEditorWithConfirm('record', function () {
      if (state.busyCount > 0 || state.recordPending) return;
      startRecordFromEditor();
    });
  }

  // 真正发起 capture.recordFromEditor（确认通过 / 无改动后调用）。
  function startRecordFromEditor() {
    // 2026-12-31 用户反馈：还没开始录，编辑器中间就显示「正在开始录屏…」不对。
    // 现在进入的是原生框选界面（顶部提示「请框选录屏范围 · 按回车键录制整屏 · Esc 取消」），
    // 录制真正开始前不再在画面中间显示“正在开始录屏”这类占位提示；用 recordPending 防重复点击。
    state.recordPending = true;
    bridgeCall('capture.recordFromEditor', { rect: currentScreenRect() || state.inPlaceRect }).then(function (res) {
      state.recordPending = false;
      if (res && res.ok === false) {
        // P1-06（2027-01-01）：取消录屏/取消选区是静默路径（用户主动取消不弹错误色 toast），与全局热键路径
        // （hotkeyFailure 静默名单含 canceled）和“取消不打扰”一致；权限缺失/其它真实失败仍红字提示。
        var code = String(res.code || '');
        if (res.canceled === true || res.cancelled === true || code === 'canceled' || code === 'cancelled') return;
        // P1-10：与工具箱开始录屏路径对齐——缺屏幕录制权限时给「打开系统设置」入口，其余失败只提示；
        // 失败时编辑器不关闭、标注保留（原生只有确实开始录制后才收起编辑器）。
        if (code.indexOf('permission') === 0) {
          toast((res.msg) || T('toastFail'), true, {
            label: L('打开系统设置', 'Open System Settings'),
            onClick: function () {
              bridgeCall('capture.openPermissionSettings', { kind: 'screen' }).then(function (r2) {
                if (r2 && r2.msg) toast(r2.msg, !r2.ok);
              }).catch(function () {});
            }
          });
        } else {
          toast((res.msg) || T('toastFail'), true);
        }
      }
    }).catch(function () { state.recordPending = false; });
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
    }, function () { hideBusy(); toast(T('toastFail'), true); });
  }

  // P1-9/P2-14：编辑器内分享——合成当前标注图，交给原生写临时 PNG 并弹出系统分享面板。
  function doShare() {
    if (!state.img || state.busyCount > 0) return;
    var dataURL = composeOrWarn();
    if (!dataURL) return;
    showBusy(T('busyShare'));
    bridgeCall('capture.shareImage', { dataURL: dataURL, name: state.name || '' }).then(function (res) {
      hideBusy();
      if (res && res.ok) {
        window.__lastShareOk = true;
      } else {
        window.__lastShareOk = false;
        toast((res && res.msg) || T('toastFail'), true);
      }
    }, function () {
      hideBusy();
      window.__lastShareOk = false;
      toast(T('toastFail'), true);
    });
  }

  // 2026-12-31：overrideDataURL 供识字窗口传「选区裁剪小图」；busyText 区分整图/选区文案。
  function requestOcr(overrideDataURL, busyText) {
    if (!state.img || state.busyCount > 0 || state.textBusy) return Promise.resolve({ ok: false, cancel: true });
    var dataURL = overrideDataURL || composeOrWarn();
    if (!dataURL) return Promise.resolve({ ok: false, cancel: true });
    clearOcrError();
    setTextBusy(true, busyText || T('busyOcr'));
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

  // 2026-12-31：识字窗口——只对选区裁剪的小图调用 capture.ocr（复用结果面板：可复制/翻译）。
  function startRegionOcr(rect) {
    if (!state.img || state.busyCount > 0 || state.textBusy) return;
    var dataURL = regionPngDataURL(rect);
    if (!dataURL) { toast(T('ocrRegionTooSmall'), true); return; }
    requestOcr(dataURL, T('ocrRegionBusy')).then(function (res) {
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
      runTranslate();
    });
  }

  // 只重译、不重跑 OCR：翻译按钮、目标语言切换、翻译失败后的「重试」共用。
  function runTranslate() {
    if (!state.ocrText || state.busyCount > 0 || state.textBusy) return;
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
  }

  /* ---------- 2026-12-31：识别二维码（capture.detectBarcodes）/ 延迟截图（capture.delayedCapture） ---------- */
  function isAllowedQrUrl(v) {
    var t = String(v || '').trim();
    return /^https?:\/\//i.test(t) || /^mailto:/i.test(t);
  }
  function hideQrPanel() { if (els.qrPanel) els.qrPanel.hidden = true; }
  function showQrPanel(items) {
    hideOcrPanel();
    if (!els.qrPanel) return;
    els.qrList.innerHTML = '';
    state.lastQrTexts = [];
    items.forEach(function (it) {
      var payload = String((it && it.payload) || '');
      if (!payload) return;
      state.lastQrTexts.push(payload);
      var row = document.createElement('div');
      row.className = 'ed-qr-item';
      var txt = document.createElement('div');
      txt.className = 'ed-qr-text';
      txt.textContent = payload;
      row.appendChild(txt);
      if (isAllowedQrUrl(payload)) {
        var btn = document.createElement('button');
        btn.type = 'button';
        btn.className = 'ed-btn small ed-qr-open';
        btn.textContent = T('qrOpen');
        btn.addEventListener('click', function () { openQrUrl(payload); });
        row.appendChild(btn);
      }
      els.qrList.appendChild(row);
    });
    if (els.qrMeta) els.qrMeta.textContent = state.lastQrTexts.length > 1 ? T('qrMany') : '';
    if (els.qrCopyBtn) els.qrCopyBtn.disabled = !state.lastQrTexts.length;
    els.qrPanel.hidden = false;
  }
  // 只允许 http(s)/mailto；由用户点击触发，绝不自动打开（二维码内容是不可信外部数据）。
  function openQrUrl(url) {
    if (!isAllowedQrUrl(url)) { toast(T('qrBadUrl'), true); return; }
    bridgeCall('capture.openURL', { url: String(url).trim() }).then(function (res) {
      if (res && res.ok === false) toast((res && res.msg) || T('qrBadUrl'), true);
    }, function () { toast(T('qrBadUrl'), true); });
  }
  function doQr() {
    if (!state.img || state.busyCount > 0 || state.textBusy) return;
    var compUrl = composeOrWarn();
    if (!compUrl) return;
    // 识别源：先裁剪后的原图（标注可能遮挡码时更稳），无结果再退回当前合成图；都无结果才提示未识别到。
    var baseUrl = ensureBaseCanvas().toDataURL('image/png');
    showBusy(T('busyQr'));
    function handle(res, isFallback) {
      if (!res || res.ok === false) {
        hideBusy();
        toast((res && res.msg) || L('二维码识别失败', 'QR scan failed'), true);
        return;
      }
      var items = Array.isArray(res.items) ? res.items.filter(function (it) { return it && it.payload; }) : [];
      if (!items.length) {
        if (!isFallback && compUrl && compUrl !== baseUrl) {
          bridgeCall('capture.detectBarcodes', { dataURL: compUrl }).then(function (r2) {
            handle(r2, true);
          }, function () { hideBusy(); toast(L('二维码识别失败', 'QR scan failed'), true); });
          return;
        }
        hideBusy();
        toast(T('qrEmpty'), true);
        return;
      }
      hideBusy();
      showQrPanel(items);
      toast(L('已识别到二维码：', 'QR code found: ') + items.length);
    }
    bridgeCall('capture.detectBarcodes', { dataURL: baseUrl }).then(function (res) {
      handle(res, false);
    }, function () { hideBusy(); toast(L('二维码识别失败', 'QR scan failed'), true); });
  }
  function copyQrText() {
    if (!state.lastQrTexts || !state.lastQrTexts.length) return;
    bridgeCall('capture.copyText', { text: state.lastQrTexts.join('\n') }).then(function (res) {
      if (res && res.ok) toast(T('qrCopyDone'));
      else toast((res && res.msg) || T('toastFail'), true);
    }, function () { toast(T('toastFail'), true); });
  }
  // 延迟截图：3s/5s；倒计时 HUD 由原生画，到点隐藏自身并抓屏；Esc 或菜单「取消」调 capture.cancelDelayedCapture。
  function doDelayedCapture(seconds) {
    if (state.delayedBusy || state.busyCount > 0) return;
    var sec = Number(seconds) === 3 ? 3 : 5;
    state.delayedBusy = true;
    updateDelayUI();
    showMoreMenu(false);
    toast(T('delayBusy'));
    bridgeCall('capture.delayedCapture', { seconds: sec }).then(function (res) {
      state.delayedBusy = false;
      updateDelayUI();
      if (res && res.ok) return;   // 原生已完成截图并打开新编辑器；本窗口可能已被收起
      if (res && (res.cancelled || res.canceled)) { toast(T('delayCancelled')); return; }
      toast((res && res.msg) || T('delayFail'), true);
    }, function () {
      state.delayedBusy = false;
      updateDelayUI();
      toast(T('delayFail'), true);
    });
  }
  function cancelDelayedCapture() {
    if (!state.delayedBusy) return;
    bridgeCall('capture.cancelDelayedCapture', {}).then(function () {}, function () {});
  }
  function updateDelayUI() {
    if (els.moreDelay) els.moreDelay.disabled = !!state.delayedBusy;
    if (els.delayCancel) els.delayCancel.hidden = !state.delayedBusy;
    if (els.delayChoice) {
      var bs = els.delayChoice.querySelectorAll('[data-delay]');
      for (var i = 0; i < bs.length; i++) bs[i].disabled = !!state.delayedBusy;
    }
  }
  function toggleDelayChoice() {
    if (!els.delayChoice) return;
    var show = els.delayChoice.hidden;
    els.delayChoice.hidden = !show;
    updateDelayUI();
    if (show) positionMoreMenu();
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
    if (els.ocrTransBtn) els.ocrTransBtn.hidden = !(state.panelMode !== 'translate' && !!state.ocrText);
    applyTransToggle();
  }

  function showOcr(res) {
    clearOcrError();
    hideQrPanel();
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
    if (!state.ocrText) showOcrEmpty();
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

  // 失败/空结果常驻显示在结果面板里（role=alert），不再只靠 4 秒 toast；重试/新结果时清除。
  function clearOcrError() {
    if (!els.ocrError) return;
    els.ocrError.hidden = true;
    els.ocrError.classList.remove('is-empty');
    if (els.ocrErrorText) els.ocrErrorText.textContent = '';
    if (els.ocrRetry) els.ocrRetry.hidden = true;
    state.ocrNoticeKind = '';
  }
  function showOcrNotice(kind, msg) {
    if (!els.ocrError) return;
    state.ocrNoticeKind = kind;
    var text = msg || '';
    if (els.ocrErrorText) els.ocrErrorText.textContent = text;
    else els.ocrError.textContent = text;
    els.ocrError.hidden = false;
    els.ocrError.classList.toggle('is-empty', kind === 'empty');
    if (els.ocrRetry) {
      els.ocrRetry.hidden = false;
      els.ocrRetry.textContent = T('retry');
      els.ocrRetry.setAttribute('aria-label', T('retry'));
    }
  }
  function showOcrEmpty() {
    showOcrNotice('empty', T('ocrEmpty'));
  }
  function retryOcrNotice() {
    var kind = state.ocrNoticeKind;
    if (!kind) return;
    if (kind === 'translate' && state.ocrText) runTranslate();
    else doOcr();
  }
  function showOcrError(kind, msg) {
    if (!els.ocrError) return;
    var title = kind === 'translate' ? T('transFailTitle') : T('ocrFailTitle');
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
    showOcrNotice(kind, title + '：' + (msg || T('toastFail')));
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
    }, function () { toast(T('toastFail'), true); });
  }

  function closeEditorNow() {
    bridgeCall('capture.closeEditor', {}).then(function (res) {
      if (!res || !res.ok) {
        try { window.close(); } catch (e) { /* ignore */ }
      }
    }, function () {
      try { window.close(); } catch (e) { /* ignore */ }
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

  // 未保存标注三选一确认的文案：scene = replace（再次截图/历史打开，默认）/ long（进入长截图）/ record（进入录屏）/ close（关闭编辑器）。
  function applyReplaceLabels(scene) {
    var title = $('edConfirmTitle');
    var text = els.confirm ? els.confirm.querySelector('.ed-confirm-text') : null;
    var sc = (scene === 'long' || scene === 'record' || scene === 'close') ? scene : 'replace';
    if (title) title.textContent = T('replaceTitle');
    if (text) text.textContent = sc === 'long' ? T('dirtyLongText') : (sc === 'record' ? T('dirtyRecordText') : (sc === 'close' ? T('dirtyCloseText') : T('replaceText')));
    if (els.confirmSave) els.confirmSave.textContent = sc === 'replace' ? T('replaceSave') : (sc === 'close' ? T('closeSave') : T('continueSave'));
    if (els.confirmDiscard) els.confirmDiscard.textContent = sc === 'replace' ? T('replaceDiscard') : (sc === 'close' ? T('closeDiscard') : T('continueDiscard'));
    if (els.confirmCancel) els.confirmCancel.textContent = sc === 'replace' ? T('keepEditing') : (sc === 'close' ? T('closeCancel') : T('continueCancel'));
  }

  function showReplaceConfirm(scene) {
    if (!els.confirm) return;
    state.replaceScene = (scene === 'long' || scene === 'record' || scene === 'close') ? scene : 'replace';
    applyReplaceLabels(state.replaceScene);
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
  // 仅离屏自动化测试用：只读快照（当前工具/选中对象/形状几何/撤销深度/画布手柄光标），不改变任何状态。
  window.__captureEditorState = function () {
    return JSON.parse(JSON.stringify({
      tool: state.tool, selected: state.selected, crop: state.crop,
      cropDraft: state.cropDraft || null,
      shapes: state.shapes || [], undoDepth: (state.undo || []).length,
      redoDepth: (state.redo || []).length, cursor: els.svg.style.cursor || '',
      dragging: !!state.dragging, moveActive: !!state.move, cropDragActive: !!state.cropDrag,
      textEditActive: !!state.textEdit,
      editingIdx: (state.textEdit && typeof state.textEdit.editIdx === 'number') ? state.textEdit.editIdx : -1,
      // 2026-12-31：实时马赛克/草稿/延迟/二维码测试只读字段
      liveMosaic: !!state.liveMosaic,
      draft: state.draft ? {
        type: state.draft.type, ptsLen: (state.draft.pts || []).length,
        widthPx: state.draft.widthPx, blockPx: state.draft.blockPx, gridX0: state.draft.gridX0, gridY0: state.draft.gridY0,
        style: state.draft.style, strength: state.draft.strength, zoom: state.draft.zoom
      } : null,
      ocrDraft: state.ocrDraft || null,
      delayedBusy: !!state.delayedBusy,
      lastQrTexts: (state.lastQrTexts || []).slice()
    }));
  };
  // 离屏自动化测试辅助（只读）：合成当前画面 PNG（走 composePNG/drawShape 同一路径）、读取对象手柄列表。
  window.__captureComposePNG = function () { return composeOrWarn(); };
  // B9 回修自动化辅助（只读，不提交编辑态）：走 composePNG 同一路径，用于断言「合成不含正在编辑的旧文本」。
  window.__captureComposePNGNoCommit = function () { try { return composePNG(); } catch (e) { return null; } };
  window.__captureModelHandles = function (idx) {
    var s = state.shapes[idx];
    return s ? JSON.parse(JSON.stringify(modelHandles(s))) : [];
  };
  // M1 离屏自动化测试辅助（只读）：旋转后轴对齐外接框 / 命中测试结果（不改变选中状态）。
  window.__captureShapeBBox = function (idx) {
    var s = state.shapes[idx];
    return s ? JSON.parse(JSON.stringify(shapeBBox(s))) : null;
  };
  window.__captureHitTest = function (x, y) { return hitTest({ x: Number(x), y: Number(y) }); };
  // 未保存标注确认（三选一），Promise 返回 save / discard / cancel。
  // scene 可选：replace（默认，再次截图/历史打开）/ long（进入长截图）/ record（进入录屏）。
  window.__captureConfirmReplace = function (scene) {
    return new Promise(function (resolve) {
      if (state.textEdit) commitTextEdit();
      if (!els.confirm) { resolve('cancel'); return; }
      state.replaceChoice = resolve;
      showReplaceConfirm(scene);
    });
  };

  // 关闭编辑器（Esc / 关闭按钮 / ⌘W / 窗口红叉 / 就地模式点选区外）：
  // P1-02（2027-01-01）：有未保存标注（state.modified 或正在编辑文字）时先走三选一确认
  // （保存并关闭 / 不保存并关闭 / 取消）；取消＝留在编辑器、标注保留；无改动时保持原行为直接关闭、不打扰。
  function doClose() {
    if (isDirty()) {
      if (state.replaceChoice) return;   // 已有待确认（替换/长截图/录屏/关闭），不覆盖、不重复弹
      continueFromEditorWithConfirm('close', function () { closeEditorNow(); });
      return;
    }
    if (state.textEdit) abortTextEdit();
    hideCloseConfirm();
    closeEditorNow();
  }
  // P1-02：窗口红叉 / ⌘W 走原生 windowShouldClose（同步 Bool），原生拦下后调用这里把关闭意图交给页面，
  // 由页面按“有改动才三选一”决定（与 Esc / 关闭按钮 / 点选区外同一入口）。返回 true = 页面已受理
  // （无改动会直接发 capture.closeEditor；有改动会弹确认框），false/不存在 = 原生回退为直接关闭。
  window.__captureRequestClose = function () { doClose(); return true; };

  /* ---------- 事件绑定 ---------- */

  function firstTabStop() {
    var sel = 'button, a[href], input, select, textarea, [tabindex]';
    var nodes = Array.prototype.slice.call(document.querySelectorAll(sel));
    for (var i = 0; i < nodes.length; i++) {
      var el = nodes[i];
      if (el.disabled) continue;
      var ti = el.getAttribute('tabindex');
      if (ti !== null && Number(ti) < 0) continue;
      if (el.hidden) continue;
      if (el.offsetParent === null) continue;
      if (!el.getClientRects().length) continue;
      return el;
    }
    return null;
  }

  function bindEvents() {
    els.svg.addEventListener('pointerdown', onPointerDown);
    els.svg.addEventListener('pointermove', onPointerMove);
    els.svg.addEventListener('pointerup', onPointerUp);
    els.svg.addEventListener('pointercancel', function (e) {
      if (state.dragging && (state.pointerId === null || e.pointerId === state.pointerId)) cancelDraft();
    });
    // B8：画布右键菜单（svg 的 contextmenu 冒泡到 stage，统一在 stage 上处理与 preventDefault）
    els.stage.addEventListener('contextmenu', onContextMenu);
    // B9：双击已有文字对象进入重编辑（仅 select 工具）
    els.svg.addEventListener('dblclick', onDblclick);
    els.svg.addEventListener('pointerleave', function () { if (els.brushCursor) els.brushCursor.classList.remove('on'); });
    // 点菜单/形状入口以外的地方关闭弹出层
    document.addEventListener('pointerdown', function (e) {
      var t = e.target;
      if (els.ctxMenu && !els.ctxMenu.hidden && !(t && t.closest && t.closest('.ed-ctxmenu'))) hideContextMenu();
      if (els.shapeMenu && !els.shapeMenu.hidden && !(t && t.closest && t.closest('#edShapeWrap'))) showShapeMenu(false);
      if (els.moreMenu && !els.moreMenu.hidden && !(t && t.closest && t.closest('#edMoreWrap'))) showMoreMenu(false);
      if (els.textBgMenu && !els.textBgMenu.hidden && !(t && t.closest && t.closest('#edTextBgWrap'))) closeTextBgMenu();
      if (anyHudPanelOpen() && !(t && t.closest && t.closest('.ed-hud'))) closeHudPanels();
    }, true);
    // P1-11：带动作按钮的 toast（如「在访达显示」）：鼠标悬停或焦点在 toast 内时暂停自动隐藏，
    // 离开/失焦后再给 3 秒，保证键盘和鼠标都能点到按钮。
    if (els.toast) {
      els.toast.addEventListener('mouseenter', function () { if (toastTimer) { clearTimeout(toastTimer); toastTimer = null; } });
      els.toast.addEventListener('mouseleave', function () {
        if (!els.toast.hidden) scheduleToastHide(els.toast.className.indexOf(' bad') >= 0, toastHasAction(), 3000);
      });
      els.toast.addEventListener('focusin', function () { if (toastTimer) { clearTimeout(toastTimer); toastTimer = null; } });
      els.toast.addEventListener('focusout', function () {
        if (!els.toast.hidden) scheduleToastHide(els.toast.className.indexOf(' bad') >= 0, toastHasAction(), 3000);
      });
    }

    els.tools.querySelectorAll('[data-tool]').forEach(function (b) {
      b.addEventListener('click', function () { setTool(b.getAttribute('data-tool')); });
    });
    // B3：形状子菜单入口与子项
    if (els.shapeBtn) els.shapeBtn.addEventListener('click', function (e) {
      e.preventDefault();
      e.stopPropagation();
      showShapeMenu(els.shapeMenu.hidden);
    });
    if (els.shapeMenu) els.shapeMenu.addEventListener('click', function (e) {
      var item = e.target && e.target.closest ? e.target.closest('[data-shape]') : null;
      if (!item) return;
      setTool(item.getAttribute('data-shape'));
      showShapeMenu(false);
    });
    // 2026-12-31：更多菜单（8 项）：工具项 setTool；翻译/二维码/延迟截图走动作；延迟截图展开 3s/5s/取消。
    if (els.moreBtn) els.moreBtn.addEventListener('click', function (e) {
      e.preventDefault();
      e.stopPropagation();
      showMoreMenu(els.moreMenu.hidden);
    });
    if (els.moreMenu) els.moreMenu.addEventListener('click', function (e) {
      var t = e.target;
      var delayBtn = t && t.closest ? t.closest('[data-delay]') : null;
      if (delayBtn) { doDelayedCapture(parseInt(delayBtn.getAttribute('data-delay'), 10)); return; }
      if (t && t.closest && t.closest('#edDelayCancel')) { cancelDelayedCapture(); return; }
      var item = t && t.closest ? t.closest('[data-more]') : null;
      if (!item) return;
      var kind = item.getAttribute('data-more');
      if (kind === 'delay') { toggleDelayChoice(); return; }
      showMoreMenu(false);
      if (kind === 'translate') { doTranslate(); return; }
      if (kind === 'qr') { doQr(); return; }
      var mt = item.getAttribute('data-tool');
      if (mt) setTool(mt);
    });
    if (els.textBgBtn) els.textBgBtn.addEventListener('click', function (e) {
      e.preventDefault();
      e.stopPropagation();
      showTextBgMenu(els.textBgMenu.hidden);
    });
    // E-30：HUD 四项入口（点击打开；再次点击/点外部/Esc 关闭）
    [['sel', els.selBtn], ['theme', els.themeBtn], ['set', els.setBtn], ['help', els.helpBtn]].forEach(function (p) {
      if (!p[1]) return;
      p[1].addEventListener('click', function (e) { e.preventDefault(); e.stopPropagation(); toggleHudPanel(p[0]); });
    });
    if (els.selPanel) els.selPanel.addEventListener('click', function (e) {
      var t = e.target;
      var rb = (t && t.closest) ? t.closest('[data-hud-ratio]') : null;
      if (rb) { applyHudRatioKey(rb.getAttribute('data-hud-ratio')); return; }
      if (t && t.closest && t.closest('#edSelSwap')) { swapCropWH(); return; }
      if (t && t.closest && t.closest('#edSelReset')) { resetCropToImage(); return; }
    });
    if (els.themePanel) els.themePanel.addEventListener('click', function (e) {
      var tb = (e.target && e.target.closest) ? e.target.closest('[data-theme-pref]') : null;
      if (tb) setThemePref(tb.getAttribute('data-theme-pref'));
    });
    if (els.setAskSave) els.setAskSave.addEventListener('change', function () { saveEditorPref({ askSaveDir: !!els.setAskSave.checked }); });
    if (els.setSaveOnDone) els.setSaveOnDone.addEventListener('change', function () { saveEditorPref({ saveOnDone: !!els.setSaveOnDone.checked }); });
    if (els.setChooseDir) els.setChooseDir.addEventListener('click', chooseEditorSaveDir);
    // B8：删除选中对象（工具栏按钮 / 右键菜单）
    if (els.deleteBtn) els.deleteBtn.addEventListener('click', function () { deleteSelected(); });
    if (els.ctxDelete) els.ctxDelete.addEventListener('click', function () { hideContextMenu(); deleteSelected(); });
    if (els.ctxClear) els.ctxClear.addEventListener('click', function () { hideContextMenu(); clearAll(); });
    els.undoBtn.addEventListener('click', doUndo);
    els.redoBtn.addEventListener('click', doRedo);
    els.clearBtn.addEventListener('click', clearAll);
    els.colorPick.addEventListener('input', function () { setColor(els.colorPick.value); saveStylePrefs(); });
    if (els.mosaicStyle) els.mosaicStyle.addEventListener('change', function () { setMosaicStyle(els.mosaicStyle.value || 'block'); });
    els.width.addEventListener('input', function () {
      state.width = Math.max(1, Math.min(16, parseInt(els.width.value, 10) || 4));
      if (state.widths) state.widths[state.tool] = state.width;
      els.widthVal.textContent = state.width + ' px';
      // P1-07：线宽对当前选中的已画对象即时生效（下一笔默认值 state.width 已更新）。
      applyWidthToSelected(state.width);
      saveStylePrefs();
      updateInfo();
      syncParamControls();
    });
    // 2026-12-31：参数栏控件（马赛克强度/形状填充描边/线型/箭头端/字号/底色/倍率/水印）
    if (els.mosaicStrength) els.mosaicStrength.addEventListener('input', function () {
      var sv = Math.max(1, Math.min(3, parseInt(els.mosaicStrength.value, 10) || 2));
      var selS = selectedShape();
      if (selS && selS.type === 'mosaic' && selS.strength !== sv) {
        // 强度即时反映到选中对象：块大小按 strength 因子比例换算（纯色只改不透明度档，块不变）
        pushUndo();
        var oldF = mosaicStrengthFactor(selS.strength || 2), newF = mosaicStrengthFactor(sv);
        selS.strength = sv;
        if (selS.style !== 'solid' && selS.blockPx > 0) {
          var minB = selS.style === 'fine' ? 5 : (selS.style === 'coarse' ? 14 : (selS.style === 'blur' ? 3 : 8));
          selS.blockPx = Math.max(minB, Math.round(selS.blockPx * newF / oldF));
        }
        state.modified = true;
        render();
      }
      state.mosaicStrength = sv;
      updateInfo();
    });
    if (els.fillStroke) els.fillStroke.addEventListener('click', function () { state.fillMode = 'stroke'; applyFillModeToSelected('stroke'); syncParamControls(); });
    if (els.fillSolid) els.fillSolid.addEventListener('click', function () { state.fillMode = 'fill'; applyFillModeToSelected('fill'); syncParamControls(); });
    if (els.lineSolid) els.lineSolid.addEventListener('click', function () { state.dashMode = 'solid'; applyDashModeToSelected('solid'); syncParamControls(); });
    if (els.lineDashed) els.lineDashed.addEventListener('click', function () { state.dashMode = 'dashed'; applyDashModeToSelected('dashed'); syncParamControls(); });
    [els.arrowSolid, els.arrowThin, els.arrowBoth].forEach(function (b) {
      if (!b) return;
      b.addEventListener('click', function () { state.arrowHead = b.getAttribute('data-arrow') || 'solid'; applyArrowHeadToSelected(state.arrowHead); syncParamControls(); });
    });
    if (els.textSize) els.textSize.addEventListener('change', function () {
      var v = parseInt(els.textSize.value, 10) || 28;
      state.textSize = v;
      if (state.textEdit) {
        state.textEdit.size = v;
        var sm2 = textScreenMetrics(v);
        els.textInput.style.fontSize = sm2.screenFontPx + 'px';
        els.textInput.style.lineHeight = sm2.screenLineHeightPx + 'px';
        autoGrowTextarea();
        state.lastEditMetrics = readTextareaMetrics();
      } else {
        // P1-07：选中已画文字时改字号即时生效（下一笔默认值 state.textSize 已更新）。
        applyTextSizeToSelected(v);
      }
      updateInfo();
    });
    if (els.magZoom) els.magZoom.addEventListener('change', function () {
      var v = parseFloat(els.magZoom.value) || 2;
      state.magnifierZoom = v;
      var selM = selectedShape();
      if (state.tool === 'select' && selM && selM.type === 'magnifier') {
        pushUndo();
        selM.zoom = v;
        state.modified = true;
        render();
      }
      updateInfo();
    });
    if (els.wmText) els.wmText.addEventListener('change', function () {
      state.watermarkText = els.wmText.value;
      updateWatermarkFromState();
      syncParamControls();
    });
    if (els.wmOpacity) {
      els.wmOpacity.addEventListener('input', function () {
        if (els.wmOpacityVal) els.wmOpacityVal.textContent = els.wmOpacity.value + '%';
      });
      els.wmOpacity.addEventListener('change', function () {
        state.watermarkOpacity = Math.max(0.05, Math.min(0.8, (parseInt(els.wmOpacity.value, 10) || 25) / 100));
        updateWatermarkFromState();
        syncParamControls();
        updateInfo();
      });
    }
    if (els.wmTile) els.wmTile.addEventListener('click', function () { setWatermarkMode('tile'); });
    if (els.wmSingle) els.wmSingle.addEventListener('click', function () { setWatermarkMode('single'); });
    if (els.wmRemove) els.wmRemove.addEventListener('click', function () { removeWatermark(); syncParamControls(); });
    els.saveBtn.addEventListener('click', doSave);
    if (els.shareBtn) els.shareBtn.addEventListener('click', doShare);
    els.copyBtn.addEventListener('click', doDone);
    els.pinBtn.addEventListener('click', doPin);
    els.ocrBtn.addEventListener('click', doOcr);
    if (els.transBtn) els.transBtn.addEventListener('click', doTranslate);
    els.closeBtn.addEventListener('click', function () { doClose(); });
    if (els.cropBtn) els.cropBtn.addEventListener('click', function () {
      if (state.busyCount > 0) return;
      setTool('crop');
      toast(L('在画面上拖出要保留的区域，回车或点 ✓ 确认', 'Drag over the area to keep, then press Return or click ✓'));
    });
    if (els.cropConfirmBtn) els.cropConfirmBtn.addEventListener('click', function () { confirmCrop(); });
    if (els.longBtn) els.longBtn.addEventListener('click', doLongFromEditor);
    if (els.recBtn) els.recBtn.addEventListener('click', doRecordFromEditor);
    // 就地编辑：点选区图像、动作条、工具条、OCR 面板以外的地方（压暗区域）即关闭。
    document.addEventListener('pointerdown', function (e) {
      if (!state.inPlace) return;
      var t = e.target;
      // .ed-toast 也要放行：否则就地编辑时点 toast 上的「在访达显示」会被当成「点选区外」而关闭编辑器。
      if (t && t.closest && t.closest('.ed-stage, .ed-top, .ed-toolbar, .ed-ocrpanel, .tb-help-pop, .ed-busy, .ed-confirm, .ed-toast, .ed-ctxmenu')) return;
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
      runTranslate();  // 只重译，不重跑 OCR（H-16 对齐）
    });
    if (els.ocrRetry) els.ocrRetry.addEventListener('click', retryOcrNotice);
    els.ocrCopyBtn.addEventListener('click', copyOcrText);
    els.ocrCloseBtn.addEventListener('click', hideOcrPanel);
    if (els.ocrTransBtn) els.ocrTransBtn.addEventListener('click', function () { runTranslate(); });
    if (els.qrCopyBtn) els.qrCopyBtn.addEventListener('click', copyQrText);
    if (els.qrCloseBtn) els.qrCloseBtn.addEventListener('click', hideQrPanel);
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
      // CAP-02：焦点在画布容器（程序化焦点，tabindex=-1）时，Tab 第一次进入按 DOM/视觉顺序的第一个可聚焦控件
      // （普通编辑器=顶部动作 edPinBtn；就地编辑器=就地工具条首个工具）。不依赖 WKWebView 默认焦点导航。
      var onCanvas = !ae || ae === document.body || ae === els.stageWrap || ae === els.stage || ae === els.svg || ae === els.canvas;
      if (e.key === 'Tab' && !e.shiftKey && !e.metaKey && !e.ctrlKey && !e.altKey && onCanvas) {
        var first = firstTabStop();
        if (first) { e.preventDefault(); try { first.focus(); } catch (e0) {} return; }
      }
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
        // E-30：HUD 面板打开时 Esc 只关面板，不落到关闭编辑器/丢标注
        if (anyHudPanelOpen()) { e.preventDefault(); closeHudPanels(); return; }
        // 2026-12-31：延迟截图等待中，Esc 只取消倒计时（不会关闭编辑器/丢标注）。
        if (state.delayedBusy) { e.preventDefault(); cancelDelayedCapture(); return; }
        if (els.ctxMenu && !els.ctxMenu.hidden) { e.preventDefault(); hideContextMenu(); return; }
        if (els.shapeMenu && !els.shapeMenu.hidden) { e.preventDefault(); showShapeMenu(false); return; }
        if (els.moreMenu && !els.moreMenu.hidden) { e.preventDefault(); showMoreMenu(false); return; }
        if (els.textBgMenu && !els.textBgMenu.hidden) { e.preventDefault(); closeTextBgMenu(); return; }
        if (state.textEdit) return;
        // M2：裁剪工具下无论有没有裁剪框，Esc 都只取消本次裁剪并回 pen，绝不落到 doClose 丢标注；
        // 其它工具下的 Esc 层级（先取消草稿/选中/OCR 面板，最后才关闭）保持原样。
        if (state.dragging || state.draft || state.cropDraft || state.ocrDraft || state.tool === 'crop') {
          var cancelingCrop = state.tool === 'crop';
          cancelDraft();
          // P1-3 验收：Esc 取消未确认的裁剪后回到画笔（通用截图编辑器的取消语义）
          if (cancelingCrop) setTool('pen');
          return;
        }
        if (state.selected >= 0) { state.selected = -1; state.move = null; drawOverlay(); return; }
        if (!els.ocrPanel.hidden) { hideOcrPanel(); return; }
        // 普通编辑器与就地编辑器一样：Esc 在最后一层取消并直接关闭（不确认、不保存）。
        e.preventDefault();
        doClose();
        return;
      }
      if ((e.key === 'Delete' || e.key === 'Backspace') && !typing && !state.textEdit && state.selected >= 0 && state.selected < state.shapes.length) {
        e.preventDefault();
        deleteSelected();
        return;
      }
      // P1-3：裁剪框待确认时，Enter = 确认裁剪（不是「完成并关闭编辑器」）
      if (e.key === 'Enter' && !e.metaKey && !e.ctrlKey && !e.altKey && !e.shiftKey && state.cropDraft && !typing && !inControl) {
        e.preventDefault();
        confirmCrop();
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
      // 工具快捷键（单字母、无修饰键；输入框/控件/文字输入时不触发），提示在工具 title/aria-label 里带 (V)(B)…
      if (!typing && !state.textEdit && !e.metaKey && !e.ctrlKey && !e.altKey && !e.shiftKey && typeof e.key === 'string' && e.key.length === 1) {
        var lk = e.key.toLowerCase();
        var tl = TOOL_KEYS[lk];
        if (tl) { e.preventDefault(); setTool(tl); return; }
        // P1-9：动作快捷键（与工具键不冲突）——L 长截图、P 钉图、Y 翻译。
        // R 保持「矩形」（通用截图工具惯例优先；浮引 R=原图选字，录屏未见点击后果，取舍见修复记录）。
        // K 贴纸在 TOOL_KEYS 里（本轮新增），不走这里。
        if (lk === 'l') { e.preventDefault(); doLongFromEditor(); return; }
        if (lk === 'p') { e.preventDefault(); doPin(); return; }
        if (lk === 'y') { e.preventDefault(); doTranslate(); return; }
        // 2026-12-31：Q 识别二维码；D 打开延迟截图（3s/5s 选择）
        if (lk === 'q') { e.preventDefault(); doQr(); return; }
        if (lk === 'd') {
          e.preventDefault();
          showMoreMenu(true);
          if (els.delayChoice) els.delayChoice.hidden = false;
          positionMoreMenu();
          updateDelayUI();
          return;
        }
      }
      // 2026-12-31：⇧R 识字窗口（拖出区域只识别该区块）
      if (!typing && !state.textEdit && e.shiftKey && !e.metaKey && !e.ctrlKey && !e.altKey && typeof e.key === 'string' && e.key.length === 1 && e.key.toLowerCase() === 'r') {
        e.preventDefault();
        setTool('ocrSelect');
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

    // F2（B3 回修）：窗口/页面滚动时重算形状子菜单位置（菜单内部滚动除外），保证始终在视口内。
    window.addEventListener('scroll', function (e) {
      var t = e && e.target;
      // 只忽略菜单内部元素自己的滚动；window/document（nodeType 非 1）不能传给 contains，否则 TypeError
      if (t && t.nodeType === 1) {
        if (els.shapeMenu && !els.shapeMenu.hidden && els.shapeMenu.contains(t)) return;
        if (els.moreMenu && !els.moreMenu.hidden && els.moreMenu.contains(t)) return;
        if (els.textBgMenu && !els.textBgMenu.hidden && els.textBgMenu.contains(t)) return;
        if (els.helpPanel && !els.helpPanel.hidden && els.helpPanel.contains(t)) return;
      }
      positionShapeMenu();
      positionMoreMenu();
      positionTextBgMenu();
      positionHudPanels();
    }, true);
    window.addEventListener('resize', function () {
      hideContextMenu();
      showShapeMenu(false);
      showMoreMenu(false);
      closeTextBgMenu();
      closeHudPanels();
      if (state.img && !state.textEdit && !state.viewZoomed) fitStage();
    });
    // 应用回到前台且焦点不在任何控件上时，把焦点落回画布（CAP-02）。
    window.addEventListener('focus', function () {
      if (els.confirm && !els.confirm.hidden) return;
      var ae = document.activeElement;
      if (!ae || ae === document.body) focusCanvas();
    });
  }

  /** 内容自适应宽度后，把工具条按原固定宽度时的中心重新居中，并夹在屏幕内。 */
  function fitInPlaceBar() {
    if (!state.inPlace || !els.toolbar) return;
    var tb = els.toolbar, root = document.documentElement.style;
    var w = Math.round(tb.getBoundingClientRect().width);
    if (!w) return;
    var baseW = Number(state.inPlaceNativeBarW) || 0, baseL = Number(state.inPlaceNativeBarL) || 0;
    var left = baseW > 0 ? baseL + (baseW - w) / 2 : (parseFloat(getComputedStyle(tb).left) || 0);
    left = Math.max(2, Math.min(left, window.innerWidth - w - 2));
    root.setProperty('--ip-bar-left', left + 'px');
    root.setProperty('--ip-bar-width', w + 'px');
  }

  /** 就地工具条可拖动（用户要求）：拖握把移动，夹在屏幕内；只改 --ip-bar-left/top，不影响选区与按钮。 */
  function initBarDrag(grip) {
    var drag = null;
    function start(e) {
      if (e.button !== 0 || !els.toolbar) return;
      var tb = els.toolbar;
      var cs = window.getComputedStyle(tb);
      drag = { id: e.pointerId, x: e.clientX, y: e.clientY, left: parseFloat(cs.left) || 0, top: parseFloat(cs.top) || 0, w: tb.offsetWidth, h: tb.offsetHeight };
      try { grip.setPointerCapture(e.pointerId); } catch (err) {}
      grip.classList.add('dragging');
      e.preventDefault();
      e.stopPropagation();
    }
    function move(e) {
      if (!drag || e.pointerId !== drag.id) return;
      var root = document.documentElement.style;
      var left = drag.left + (e.clientX - drag.x);
      var top = drag.top + (e.clientY - drag.y);
      left = Math.max(2, Math.min(left, window.innerWidth - drag.w - 2));
      top = Math.max(2, Math.min(top, window.innerHeight - drag.h - 2));
      root.setProperty('--ip-bar-left', left + 'px');
      root.setProperty('--ip-bar-top', top + 'px');
      e.preventDefault();
    }
    function end(e) {
      if (!drag || (e && e.pointerId !== drag.id)) return;
      drag = null;
      grip.classList.remove('dragging');
    }
    grip.addEventListener('pointerdown', start);
    grip.addEventListener('pointermove', move);
    grip.addEventListener('pointerup', end);
    grip.addEventListener('pointercancel', end);
  }

  /* ---------- 启动 ---------- */

  function init() {
    cacheEls();
    bindZoom();
    buildColors();
    buildOptionControls();
    bindEvents();
    updateDelayUI();
    var boot = window.__CAPTURE_INIT__ || null;
    if (boot && (boot.lang === 'en' || boot.lang === 'zh')) lang = boot.lang;
    if (boot && boot.inPlace) {
      // 就地模式：窗口铺满所需屏幕，选区图按原位置贴回，压暗由样式负责。
      // 双排（用户 09:58 标注的最终要求，不是单排）：
      //   第一排：标注工具（矩形框/箭头…）+ 撤销/重做/清除 + 钉在桌面/提取文字/翻译/裁剪/长截图/录屏
      //   第二排：颜色/线宽 + 保存/分享/完成/关闭
      if (els.actions && els.toolbar) {
        var tb = els.toolbar;
        var acts = els.actions;
        var allActs = Array.prototype.slice.call(acts.children);
        var tail = document.createElement('div');
        tail.className = 'ed-actions ed-actions-tail';
        allActs.slice(6).forEach(function (el) { tail.appendChild(el); });
        acts.classList.add('ed-actions-primary');
        var row1 = document.createElement('div');
        row1.className = 'ed-row ed-row-primary';
        var row2 = document.createElement('div');
        row2.className = 'ed-row ed-row-secondary';
        // 第一排：工具 + 前 6 个动作；第二排：颜色/线宽 + 撤销/重做/清除 + 保存/分享/完成/关闭。
        // 两排都紧凑连续（不再用 margin-left:auto 把动作推到最右，消除行内大段空白）。
        var seps = Array.prototype.slice.call(tb.querySelectorAll('.ed-sep'));
        var toolsEl = tb.querySelector('.ed-tools');
        var histEl = tb.querySelector('.ed-hist');
        var optsEl = tb.querySelector('.ed-options');
        if (toolsEl) row1.appendChild(toolsEl);
        if (seps[0]) row1.appendChild(seps[0]);
        row1.appendChild(acts);
        if (optsEl) row2.appendChild(optsEl);
        if (seps[1]) row2.appendChild(seps[1]);
        if (histEl) row2.appendChild(histEl);
        row2.appendChild(tail);
        tb.appendChild(row1);
        tb.appendChild(row2);
        // 用户要求：工具条位置可拖动。左端细握把（不占按钮热区），拖动只改工具条 CSS 变量，不触发画笔/选区。
        var grip = document.createElement('div');
        grip.className = 'ed-bar-grip';
        grip.id = 'edBarGrip';
        grip.setAttribute('role', 'separator');
        grip.setAttribute('aria-label', L('拖动工具条', 'Move toolbar'));
        grip.title = L('按住拖动工具条', 'Drag to move toolbar');
        row1.insertBefore(grip, row1.firstChild);
        initBarDrag(grip);
      }
      state.inPlace = true;
      // 原生按固定 1090/1430 算的 left/top 作为基准；内容自适应后把工具条重新居中。
      state.inPlaceNativeBarW = Number(boot.inPlaceBarWidth) || 0;
      state.inPlaceNativeBarL = Number(boot.inPlaceBarLeft) || 0;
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
      // 钉图就地标注：不压暗（周围保持桌面原样），隐藏用不到的长截图/录屏入口；无大窗口/标题栏。
      state.pinEdit = !!boot.pinEdit;
      if (state.pinEdit) document.body.classList.add('pin-edit');
      if (boot.inPlaceDim === false) {
        state.inPlaceDim = false;
        document.body.classList.add('in-place-nodim');
      }
    }
    applyTheme();
    bindThemeMedia();
    applyLang();
    loadLongDirection();
    updateHistoryButtons();
    loadStylePrefs();
    if (state.inPlace) {
      requestAnimationFrame(fitInPlaceBar);
      window.addEventListener('resize', function () { if (state.inPlace) fitInPlaceBar(); });
      if (document.fonts && document.fonts.ready) { try { document.fonts.ready.then(function () { if (state.inPlace) fitInPlaceBar(); }); } catch (e) {} }
    }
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
