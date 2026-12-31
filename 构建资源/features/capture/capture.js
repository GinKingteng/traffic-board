/* 流光拾账 · 截图 / 长截图 / OCR 工具箱入口（通过 TBFeatures.register 接入，所有动作走 capture.* 桥接） */
(function () {
  'use strict';
  if (!window.TBFeatures || typeof window.TBFeatures.register !== 'function') return;

  var DICT = {
    zh: {
      title: '截图与长截图',
      desc: '框选区域或整屏截图，自动进入深度标注编辑器；支持手动滚动长截图、置顶贴图与 OCR 识字（提取文字）。快捷键：⌥A 区域截图 · ⌥L 长截图。',
      chipScreen: '屏幕录制',
      chipAx: '辅助功能',
      granted: '已授权',
      notGranted: '未授权',
      axOptional: '可选，不影响截图',
      secShot: '截图',
      secShotDesc: '框选区域或截取整屏，完成后自动打开标注编辑器',
      btnRegion: '立即区域截图',
      btnScreen: '截取当前屏幕',
      btnAllScreens: '截取所有屏幕',
      runHintShot: '点击按钮立即开始；框选时按 Esc 或右键取消。',
      longDir: '滚动方向',
      runHintLong: '点击「开始长截图」后，在屏幕上框选区域；随后请自行上下滚动，完成后点浮动条上的「完成」或回车保存。',
      shotNote: '框选时按 Esc 或右键可取消。截图会先保存到本地截图库，可在下方「最近截图」中再次打开、复制或 OCR。编辑器里：回车或点「完成」= 复制到剪贴板并关闭；「保存」= 存到下面设置的保存文件夹；关闭窗口或按 Esc = 取消、不保存。',
      secSave: '保存',
      secSaveDesc: '「完成」默认只复制到剪贴板并关闭；「保存」直接存进下面的文件夹（自动命名，同名自动加 -2/-3，不覆盖已有文件）。',
      saveDirLabel: '保存目录',
      saveDirPick: '选择文件夹…',
      saveDirReset: '恢复默认',
      askSaveDir: '每次保存都询问位置',
      askSaveDirDesc: '关闭（默认）：点「保存」直接存到上面的目录，不弹选择框；开启后每次保存都会弹出保存位置选择。',
      saveOnDone: '完成时同时保存一份文件',
      saveOnDoneDesc: '关闭（默认）：「完成」只复制到剪贴板并关闭编辑器；开启后同时自动保存一份 PNG 到上面的目录。',
      savePrefsSaved: '设置已保存',
      savePrefsFail: '设置保存失败',
      saveDirChosen: '保存目录已更新',
      saveDirChooseCancel: '已取消，保存目录未改',
      saveDirResetDone: '已恢复默认保存目录',
      secLong: '长截图',
      secLongDesc: '选择方向后框选区域，自行上下滚动（可来回回看），程序自动拼接',
      modeVertical: '竖向',
      modeHorizontal: '横向',
      btnLong: '开始长截图',
      longDone: '完成并拼接',
      longCancel: '取消',
      longNote: '请在选区内自行滚动，可上下来回滚动；程序定时截图并拼接（不重复、不丢块）。完成后点浮动条上的「完成」或回车保存；Esc 取消、不保存。长截图完全由你控制滚动，不需要辅助功能权限。',
      longFrames: '已合成帧数',
      longModeLabel: '模式',
      longMsg_selecting: '请在屏幕上框选长截图区域（Esc 或右键取消）',
      longMsg_capturing: '正在采集并拼接…',
      longMsg_finishing: '正在拼接结果…',
      longMsg_done: '长截图完成',
      longMsg_failed: '长截图失败',
      longMsg_cancelled: '已取消长截图',
      longDoneToast: '长截图已完成并保存到截图库',
      longFailToast: '长截图失败',
      longCancelToast: '已取消长截图',
      longTimeoutToast: '长时间未收到长截图状态，已停止刷新；请查看截图库或重新开始',
      secOcr: 'OCR 识字',
      secOcrDesc: '本地 Vision 识别（简体中文 + 英文），不上传网络',
      btnOcrPick: '选择图片识别',
      btnOcrClip: '识别剪贴板图片',
      ocrNote: '从文件选择图片或读取剪贴板图片；识别准确度受图片清晰度影响，关闭了语言校正以尽量保留原文。',
      ocrTitle: '识别结果',
      copyText: '复制文字',
      ocrTrans: '翻译', ocrTransTitle: '译文', ocrTransBusy: '正在翻译…', ocrTransFail: '翻译失败，请检查网络后重试',
      ocrTransSame: '译文与原文相同：目标语言与源语言相同，可在工具箱 › 翻译里更换',
      retry: '重试', ocrShowSource: '查看原文', ocrShowResult: '查看译文', ocrTransTarget: '目标语言',
      close: '关闭',
      msgOcrDone: '识别完成',
      msgOcrNoText: '未识别到文字',
      msgOcrRunning: '正在识别文字…',
      msgOcrCancelled: '已取消选择图片',
      msgOcrFail: 'OCR 识别失败',
      msgOcrCopied: '已复制识别文字',
      msgOcrCopyFail: '复制文字失败',
      secPerm: '权限与状态',
      permScreen: '屏幕录制',
      permAx: '辅助功能',
      permScreenHint: '截图、长截图需要此权限。首次使用请先点一次「区域截图」触发系统授权弹窗；若系统设置列表里还没有本应用，点列表下方「+」加入；已授权仍提示未授权请重启 App。',
      permAxHint: '可选，不影响截图与长截图（长截图是手动滚动）。只在你想于其他应用里按全局 Esc 取消长截图、或使用单键被动快捷键时才需要授权。',
      permRefresh: '重新检测',
      permOpenScreen: '打开屏幕录制设置',
      permOpenAx: '打开辅助功能设置',
      permRequestScreen: '申请屏幕录制权限',
      permRequestAx: '申请辅助功能权限',
      permGoScreen: '屏幕录制未授权 · 去系统设置授权', permGoAx: '辅助功能未授权 · 去系统设置授权',
      msgPermChecked: '已重新检测权限状态',
      msgViewDir: '数据目录',
      msgSelecting: '请在屏幕上拖动选择截图区域（Esc 或右键取消）…',
      msgCapturing: '正在截取画面…',
      msgOpeningEditor: '正在打开标注编辑器…',
      msgOpenedEditor: '已打开标注编辑器',
      msgOpenEditorFail: '打开标注编辑器失败',
      msgCancelled: '已取消截图',
      msgCaptureFail: '截图失败',
      msgScreenAll: '已截取所有屏幕共 {n} 张：第 1 张已打开标注编辑器，其余 {m} 张已存入「最近截图」',
      msgScreenAllOne: '已截取所有屏幕（1 张），已打开标注编辑器',
      msgScreenOne: '截图完成，已打开标注编辑器',
      msgLongRunning: '已有长截图任务在进行中',
      secHistory: '最近截图',
      refresh: '刷新',
      histEmpty: '还没有截图记录，先来一张区域截图吧。',
      histLoading: '正在读取截图记录…',
      histError: '读取截图记录失败，请点「刷新」重试。',
      noThumb: '无缩略图',
      hOpen: '打开',
      hCopy: '复制',
      hOcr: '提取文字',
      hDelete: '删除',
      confirmDeleteTitle: '删除截图',
      confirmDelete: '删除这条截图记录？截图库文件与缩略图会一并删除，此操作不可撤销。',
      confirmOk: '删除',
      cancel: '取消',
      msgCopied: '已复制到剪贴板',
      msgCopyFail: '复制到剪贴板失败',
      msgDeleted: '已删除截图记录',
      msgDeleteFail: '删除失败',
      msgOpenFail: '打开失败',
      msgHistOpen: '已打开标注编辑器',
      histPartial: '已截断',
      histPathLabel: '截图库'
    },
    en: {
      title: 'Screenshot & Long Capture',
      desc: 'Select a region or capture the whole screen, then annotate in the editor. Also supports scrolling long capture, pin-on-top and OCR (Extract Text). Shortcuts: ⌥A screenshot · ⌥L long capture.',
      chipScreen: 'Screen Recording',
      chipAx: 'Accessibility',
      granted: 'Granted',
      notGranted: 'Not granted',
      axOptional: 'Optional; not needed for capture',
      secShot: 'Screenshot',
      secShotDesc: 'Capture a region or the full screen, then opens the annotation editor',
      btnRegion: 'Capture Region Now',
      btnScreen: 'Capture Current Screen',
      btnAllScreens: 'Capture All Screens',
      runHintShot: 'Click a button to start now; press Esc or right-click to cancel while selecting.',
      longDir: 'Scroll direction',
      runHintLong: 'Click "Start Long Capture", then select the area on screen; scroll up and down yourself, then click Done on the floating bar or press Return to save.',
      shotNote: 'Press Esc or right-click to cancel while selecting. Captures are saved to the local library and can be reopened, copied or OCRed from Recent Screenshots below. In the editor: Return or Done = copy to the clipboard and close; Save = write into the save folder below; closing the window or pressing Esc = cancel, nothing saved.',
      secSave: 'Saving',
      secSaveDesc: 'Done copies to the clipboard and closes. Save writes straight into the folder below (auto-named; duplicates get -2/-3, never overwriting).',
      saveDirLabel: 'Save folder',
      saveDirPick: 'Choose Folder…',
      saveDirReset: 'Reset to Default',
      askSaveDir: 'Ask for location on every save',
      askSaveDirDesc: 'Off (default): Save writes straight into the folder above with no dialog. On: every Save opens a location picker.',
      saveOnDone: 'Also save a file when Done',
      saveOnDoneDesc: 'Off (default): Done only copies to the clipboard and closes the editor. On: Done also saves a PNG into the folder above.',
      savePrefsSaved: 'Settings saved',
      savePrefsFail: 'Could not save settings',
      saveDirChosen: 'Save folder updated',
      saveDirChooseCancel: 'Canceled; the save folder is unchanged',
      saveDirResetDone: 'Save folder reset to default',
      secLong: 'Long Capture',
      secLongDesc: 'Pick a direction, select an area, then scroll up and down yourself (back and forth is fine) to stitch',
      modeVertical: 'Vertical',
      modeHorizontal: 'Horizontal',
      btnLong: 'Start Long Capture',
      longDone: 'Finish & Stitch',
      longCancel: 'Cancel',
      longNote: 'Scroll inside the selection yourself; you can scroll up and down as needed. Frames are captured and stitched without duplicates or gaps. Click Done on the floating bar or press Return to save; Esc cancels without saving. Scrolling is entirely under your control; no Accessibility permission is needed.',
      longFrames: 'Frames stitched',
      longModeLabel: 'Mode',
      longMsg_selecting: 'Select the long-capture area on screen (Esc or right-click to cancel)',
      longMsg_capturing: 'Capturing and stitching…',
      longMsg_finishing: 'Stitching result…',
      longMsg_done: 'Long capture finished',
      longMsg_failed: 'Long capture failed',
      longMsg_cancelled: 'Long capture cancelled',
      longDoneToast: 'Long capture finished and saved to the library',
      longFailToast: 'Long capture failed',
      longCancelToast: 'Long capture cancelled',
      longTimeoutToast: 'No long-capture status received for a while; stopped refreshing. Check the library or start again.',
      secOcr: 'OCR',
      secOcrDesc: 'Local Vision recognition (Simplified Chinese + English), no network upload',
      btnOcrPick: 'Choose Image',
      btnOcrClip: 'Recognize Clipboard Image',
      ocrNote: 'Pick an image file or read the clipboard image. Accuracy depends on image clarity; language correction is off to keep original wording.',
      ocrTitle: 'Recognized Text',
      copyText: 'Copy Text',
      ocrTrans: 'Translate', ocrTransTitle: 'Translation', ocrTransBusy: 'Translating…', ocrTransFail: 'Translation failed; check your network and retry',
      ocrTransSame: 'Same as the source: target language equals the detected source; change it in Toolbox › Translate',
      retry: 'Retry', ocrShowSource: 'Show original', ocrShowResult: 'Show translation', ocrTransTarget: 'Target language',
      close: 'Close',
      msgOcrDone: 'Recognition complete',
      msgOcrNoText: 'No text recognized',
      msgOcrRunning: 'Recognizing text…',
      msgOcrCancelled: 'Image selection cancelled',
      msgOcrFail: 'OCR failed',
      msgOcrCopied: 'Recognized text copied',
      msgOcrCopyFail: 'Failed to copy text',
      secPerm: 'Permissions & Status',
      permScreen: 'Screen Recording',
      permAx: 'Accessibility',
      permScreenHint: 'Required for screenshots and long capture. On first use, take a region screenshot once to trigger the system permission prompt. If this app is not listed in System Settings, add it with “+”; if it still shows as not granted after granting, restart the app.',
      permAxHint: 'Optional; not needed for screenshots or long capture (long capture scrolls manually). Grant it only if you want a global Esc to cancel long capture while another app is active, or if you use passive single-key hotkeys.',
      permRefresh: 'Check Again',
      permOpenScreen: 'Open Screen Recording Settings',
      permOpenAx: 'Open Accessibility Settings',
      permRequestScreen: 'Request Screen Recording',
      permRequestAx: 'Request Accessibility',
      permGoScreen: 'Screen Recording not granted · Open System Settings', permGoAx: 'Accessibility not granted · Open System Settings',
      msgPermChecked: 'Permission status refreshed',
      msgViewDir: 'Data folder',
      msgSelecting: 'Drag on screen to select the capture area (Esc or right-click to cancel)…',
      msgCapturing: 'Capturing the screen…',
      msgOpeningEditor: 'Opening the annotation editor…',
      msgOpenedEditor: 'Annotation editor opened',
      msgOpenEditorFail: 'Failed to open the annotation editor',
      msgCancelled: 'Capture cancelled',
      msgCaptureFail: 'Capture failed',
      msgScreenAll: 'Captured all screens ({n} in total): the first is open in the editor, the other {m} were saved to Recent Screenshots',
      msgScreenAllOne: 'Captured all screens (1 image); it is open in the editor',
      msgScreenOne: 'Capture complete; annotation editor opened',
      msgLongRunning: 'A long capture is already in progress',
      secHistory: 'Recent Screenshots',
      refresh: 'Refresh',
      histEmpty: 'No screenshots yet. Take a region capture to get started.',
      histLoading: 'Reading screenshots…',
      histError: 'Could not read the screenshot history. Click Refresh to retry.',
      noThumb: 'No thumbnail',
      hOpen: 'Open',
      hCopy: 'Copy',
      hOcr: 'Extract Text',
      hDelete: 'Delete',
      confirmDeleteTitle: 'Delete Screenshot',
      confirmDelete: 'Delete this screenshot record? The library file and thumbnail will be removed too. This cannot be undone.',
      confirmOk: 'Delete',
      cancel: 'Cancel',
      msgCopied: 'Copied to clipboard',
      msgCopyFail: 'Failed to copy to clipboard',
      msgDeleted: 'Screenshot record deleted',
      msgDeleteFail: 'Delete failed',
      msgOpenFail: 'Failed to open',
      msgHistOpen: 'Annotation editor opened',
      histPartial: 'Truncated',
      histPathLabel: 'Library'
    }
  };

  var ICONS = {
    region: '<svg viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4 8V5a1 1 0 0 1 1-1h3"/><path d="M16 4h3a1 1 0 0 1 1 1v3"/><path d="M20 16v3a1 1 0 0 1-1 1h-3"/><path d="M8 20H5a1 1 0 0 1-1-1v-3"/><rect x="8" y="8" width="8" height="8" rx="1.5"/></svg>',
    screen: '<svg viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="3" y="4" width="18" height="12" rx="2"/><path d="M8 20h8"/><path d="M12 16v4"/></svg>',
    allScreens: '<svg viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="2.5" y="5" width="12" height="9" rx="1.6"/><rect x="9.5" y="10" width="12" height="9" rx="1.6"/><path d="M4.5 17.5h4"/></svg>',
    long: '<svg viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="6" y="3" width="12" height="18" rx="2"/><path d="M12 7v10"/><path d="M9 14l3 3 3-3"/></svg>',
    ocr: '<svg viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4 7V5a1 1 0 0 1 1-1h2"/><path d="M17 4h2a1 1 0 0 1 1 1v2"/><path d="M20 17v2a1 1 0 0 1-1 1h-2"/><path d="M7 20H5a1 1 0 0 1-1-1v-2"/><path d="M8 9h8"/><path d="M8 12h8"/><path d="M8 15h5"/></svg>',
    clip: '<svg viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="6" y="4" width="12" height="17" rx="2"/><path d="M9.5 4V3h5v1"/><path d="M9 10h6"/><path d="M9 14h6"/><path d="M9 18h4"/></svg>'
  };

  var SHELL = [
    '<div class="cap-root">',
    '  <section class="cap-hero">',
    '    <div class="cap-hero-main">',
    '      <h2 class="cap-title" data-t="title">截图与长截图</h2>',
    '      <p class="cap-desc" data-t="desc"></p>',
    '    </div>',
    '    <div class="cap-hero-side">',
    '      <span class="cap-chip warn" id="capChipScreen"></span>',
    '      <span class="cap-chip warn" id="capChipAx"></span>',
    '    </div>',
    '  </section>',
    '  <div class="cap-status" id="capStatus" hidden></div>',
    '  <button type="button" class="cap-permbtn" id="capPermBtn" hidden></button>',
    '  <div class="cap-grid">',
    '    <section class="cap-card span2">',
    '      <div class="cap-card-head">',
    '        <div class="cap-card-ico">' + ICONS.region + '</div>',
    '        <div><div class="cap-card-title" data-t="secShot">截图</div><div class="cap-card-desc" data-t="secShotDesc"></div></div>',
    '      </div>',
    '      <div class="cap-btnrow">',
    '        <button type="button" class="cap-big primary" id="capRegionBtn">' + ICONS.region + '<span data-t="btnRegion">区域截图</span></button>',
    '        <button type="button" class="cap-big" id="capScreenBtn">' + ICONS.screen + '<span data-t="btnScreen">当前屏幕</span></button>',
    '        <button type="button" class="cap-big" id="capAllScreensBtn">' + ICONS.allScreens + '<span data-t="btnAllScreens">所有屏幕</span></button>',
    '      </div>',
    '      <div class="cap-runhint" data-t="runHintShot"></div>',
    '      <div class="cap-note" data-t="shotNote"></div>',
    '    </section>',
    '    <section class="cap-card">',
    '      <div class="cap-card-head">',
    '        <div class="cap-card-ico">' + ICONS.long + '</div>',
    '        <div><div class="cap-card-title" data-t="secLong">长截图</div><div class="cap-card-desc" data-t="secLongDesc"></div></div>',
    '      </div>',
    '      <div class="cap-longrow">',
    '        <span class="cap-rowlabel" data-t="longDir"></span>',
    '        <div class="cap-seg" id="capLongMode" role="group">',
    '          <button type="button" class="cap-seg-btn active" data-mode="vertical" data-t="modeVertical">竖向</button>',
    '          <button type="button" class="cap-seg-btn" data-mode="horizontal" data-t="modeHorizontal">横向</button>',
    '        </div>',
    '        <button type="button" class="cap-big primary" id="capLongBtn">' + ICONS.long + '<span data-t="btnLong">开始长截图</span></button>',
    '      </div>',
    '      <div class="cap-runhint" data-t="runHintLong"></div>',
    '      <div class="cap-longbar" id="capLongBar" hidden>',
    '        <div class="cap-longbar-top"><span class="cap-dot"></span><span class="cap-longmsg" id="capLongMsg"></span></div>',
    '        <div class="cap-longmeta" id="capLongMeta"></div>',
    '        <div class="cap-longactions">',
    '          <button type="button" class="cap-btn small primary" id="capLongDoneBtn" data-t="longDone">完成并拼接</button>',
    '          <button type="button" class="cap-btn small" id="capLongCancelBtn" data-t="longCancel">取消</button>',
    '        </div>',
    '      </div>',
    '      <div class="cap-note" data-t="longNote"></div>',
    '    </section>',
    '    <section class="cap-card">',
    '      <div class="cap-card-head">',
    '        <div class="cap-card-ico">' + ICONS.ocr + '</div>',
    '        <div><div class="cap-card-title" data-t="secOcr">OCR 识字</div><div class="cap-card-desc" data-t="secOcrDesc"></div></div>',
    '      </div>',
    '      <div class="cap-btnrow">',
    '        <button type="button" class="cap-big" id="capOcrPickBtn">' + ICONS.ocr + '<span data-t="btnOcrPick">选择图片识别</span></button>',
    '        <button type="button" class="cap-big" id="capOcrClipBtn">' + ICONS.clip + '<span data-t="btnOcrClip">识别剪贴板图片</span></button>',
    '      </div>',
    '      <div class="cap-ocrres" id="capOcrRes" hidden>',
    '        <div class="cap-ocrhead">',
    '          <span class="cap-ocrtitle" data-t="ocrTitle">识别结果</span>',
    '          <span class="cap-ocrmeta" id="capOcrMeta"></span>',
    '          <button type="button" class="cap-btn small" id="capOcrCopyBtn" data-t="copyText">复制文字</button>',
    '          <button type="button" class="cap-btn small" id="capOcrTransBtn" data-t="ocrTrans">翻译</button>',
    '          <button type="button" class="cap-btn small ghost" id="capOcrCloseBtn" data-t="close">关闭</button>',
    '        </div>',
    '        <div class="cap-ocrerror" id="capOcrError" role="alert" hidden>',
    '          <span id="capOcrErrorText"></span>',
    '          <button type="button" class="cap-btn small" id="capOcrRetry" hidden data-t="retry">重试</button>',
    '        </div>',
    '        <textarea class="cap-ocrtext" id="capOcrText" readonly spellcheck="false" aria-label="识别结果"></textarea>',
    '        <div class="cap-occtrans" id="capOcrTrans" hidden>',
    '          <div class="cap-ocrhead"><span class="cap-ocrtitle" data-t="ocrTransTitle">译文</span><span class="cap-ocrmeta" id="capOcrTransMeta"></span><span style="flex:1"></span>',
    '            <select class="cap-ocrlang" id="capOcrTransLang" aria-label="目标语言"></select>',
    '            <button type="button" class="cap-btn small" id="capOcrToggle">查看原文</button>',
    '            <button type="button" class="cap-btn small" id="capOcrTransCopyBtn" data-t="copyText">复制文字</button></div>',
    '          <textarea class="cap-ocrtext" id="capOcrTransText" readonly spellcheck="false" aria-label="译文"></textarea>',
    '        </div>',
    '      </div>',
    '      <div class="cap-note" data-t="ocrNote"></div>',
    '    </section>',
    '  </div>',
    '  <section class="cap-card cap-savecard">',
    '    <div class="cap-card-head">',
    '      <div class="cap-card-ico">' + ICONS.clip + '</div>',
    '      <div><div class="cap-card-title" data-t="secSave">保存</div><div class="cap-card-desc" data-t="secSaveDesc"></div></div>',
    '    </div>',
    '    <div class="cap-save-row">',
    '      <span class="cap-rowlabel" data-t="saveDirLabel"></span>',
    '      <span class="cap-save-path" id="capSaveDirPath"></span>',
    '      <button type="button" class="cap-btn small" id="capSaveDirPickBtn" data-t="saveDirPick">选择文件夹…</button>',
    '      <button type="button" class="cap-btn small ghost" id="capSaveDirResetBtn" data-t="saveDirReset">恢复默认</button>',
    '    </div>',
    '    <label class="cap-opt-row"><span class="cap-opt-check"><input type="checkbox" id="capAskSaveDir"> <span data-t="askSaveDir">每次保存都询问位置</span></span><span class="cap-opt-desc" data-t="askSaveDirDesc"></span></label>',
    '    <label class="cap-opt-row"><span class="cap-opt-check"><input type="checkbox" id="capSaveOnDone"> <span data-t="saveOnDone">完成时同时保存一份文件</span></span><span class="cap-opt-desc" data-t="saveOnDoneDesc"></span></label>',
    '  </section>',

    '  <section class="cap-card cap-perm">',
    '    <div class="cap-perm-main">',
    '      <div class="cap-card-title" data-t="secPerm">权限与状态</div>',
    '      <div class="cap-perm-rows">',
    '        <div class="cap-perm-row"><span class="cap-perm-k" data-t="permScreen">屏幕录制</span><span class="cap-pill warn" id="capPermScreen">…</span><span class="cap-perm-hint" data-t="permScreenHint"></span></div>',
    '        <div class="cap-perm-row"><span class="cap-perm-k" data-t="permAx">辅助功能</span><span class="cap-pill warn" id="capPermAx">…</span><span class="cap-perm-hint" data-t="permAxHint"></span></div>',
    '      </div>',
    '      <div class="cap-perm-sys" id="capPermSys"></div>',
    '    </div>',
    '    <div class="cap-perm-actions">',
    '      <button type="button" class="cap-btn primary" id="capPermMainBtn" hidden></button>',
    '      <button type="button" class="cap-btn" id="capPermRefreshBtn" data-t="permRefresh">重新检测</button>',
    '      <button type="button" class="cap-btn" id="capPermAxBtn" data-t="permOpenAx" hidden>打开辅助功能设置</button>',
    '    </div>',
    '  </section>',
    '  <section class="cap-card cap-history">',
    '    <div class="cap-hist-head">',
    '      <div class="cap-hist-title"><span data-t="secHistory">最近截图</span><span class="cap-hist-count" id="capHistCount"></span></div>',
    '      <div class="cap-hist-actions">',
    '        <span class="cap-hist-path" id="capHistPath"></span>',
    '        <button type="button" class="cap-btn small" id="capHistRefreshBtn" data-t="refresh">刷新</button>',
    '      </div>',
    '    </div>',
    '    <div class="cap-hist-list" id="capHistList"></div>',
    '    <div class="cap-empty" id="capHistEmpty" hidden></div>',
    '  </section>',
    '</div>'
  ].join('\n');

  var S = {
    lang: 'zh',
    root: null,
    api: null,
    els: {},
    status: null,
    dataDir: '',
    history: [],
    histLoading: false,
    histError: '',
    captureBusy: false,
    ocrBusy: false,
    ocr: null,
    ocrKind: '',
    ocrNoticeKind: '',
    ocrShowSource: false,
    ocrTransLang: '',
    longMode: 'vertical',
    longState: 'idle',
    longMessage: '',
    longFrames: 0,
    longManual: false,
    longTimer: null,
    longPollStart: 0,
    longToastKey: '',
    longHideTimer: null,
    prefs: null
  };

  function langKey(v) {
    var s = String(v || '').toLowerCase();
    if (s.indexOf('en') === 0) return 'en';
    return 'zh';
  }

  function t(key) {
    var d = DICT[S.lang] || DICT.zh;
    if (Object.prototype.hasOwnProperty.call(d, key)) return d[key];
    if (Object.prototype.hasOwnProperty.call(DICT.zh, key)) return DICT.zh[key];
    return key;
  }

  function $(id) { return document.getElementById(id); }

  function call(action, params) {
    if (!S.api || typeof S.api.call !== 'function') return Promise.reject({ ok: false, msg: 'host api unavailable' });
    return S.api.call(action, params || {});
  }

  function toast(msg, bad) {
    if (S.api && typeof S.api.toast === 'function') S.api.toast(String(msg || ''), !!bad);
  }

  function pad2(n) { return n < 10 ? '0' + n : '' + n; }

  function fmtTime(ms) {
    var d = new Date(Number(ms) || 0);
    if (isNaN(d.getTime()) || Number(ms) <= 0) return '';
    return d.getFullYear() + '-' + pad2(d.getMonth() + 1) + '-' + pad2(d.getDate()) + ' ' + pad2(d.getHours()) + ':' + pad2(d.getMinutes());
  }

  function fmtSize(b) {
    var n = Number(b) || 0;
    if (n < 1024) return n + ' B';
    if (n < 1024 * 1024) return Math.round(n / 1024) + ' KB';
    return (n / 1048576).toFixed(1) + ' MB';
  }

  function errMsg(e, fallback) {
    if (e && typeof e === 'object' && e.msg) return String(e.msg);
    if (e && typeof e === 'string') return e;
    return fallback;
  }

  /* ---------- 状态提示 ---------- */

  function setStatus(msg, bad) {
    var el = S.els.status;
    if (!el) return;
    if (!msg) { el.hidden = true; el.textContent = ''; return; }
    el.hidden = false;
    el.textContent = msg;
    el.className = 'cap-status' + (bad ? ' bad' : '');
  }

  function setCaptureBusy(b) {
    S.captureBusy = !!b;
    var e = S.els;
    ['regionBtn', 'screenBtn', 'allScreensBtn'].forEach(function (k) { if (e[k]) e[k].disabled = !!b; });
    if (e.longBtn) e.longBtn.disabled = !!b || isLongActive();
    if (e.longMode) {
      var btns = e.longMode.querySelectorAll('.cap-seg-btn');
      for (var i = 0; i < btns.length; i++) btns[i].disabled = !!b;
    }
  }

  function setOcrBusy(b) {
    S.ocrBusy = !!b;
    var e = S.els;
    if (e.ocrPickBtn) e.ocrPickBtn.disabled = !!b;
    if (e.ocrClipBtn) e.ocrClipBtn.disabled = !!b;
  }

  /* ---------- 语言 ---------- */

  // H-17：说明里的快捷键从 hotkeys.get 取当前键位，不写死（改键后重进页面/刷新即变）
  var hotkeyLabels = {};
  function loadHotkeys() {
    try {
      if (!S.api || typeof S.api.call !== 'function') return;
      S.api.call('hotkeys.get', {}).then(function (r) {
        if (r && r.ok !== false && Array.isArray(r.items)) {
          r.items.forEach(function (it) { if (it && it.id && it.label) hotkeyLabels[it.id] = it.label; });
          applyLang();
        }
      }).catch(function () {});
    } catch (e) {}
  }
  function applyLang() {
    var root = S.root;
    if (!root) return;
    var nodes = root.querySelectorAll('[data-t]');
    for (var i = 0; i < nodes.length; i++) nodes[i].textContent = t(nodes[i].getAttribute('data-t'));
    var descEl = root.querySelector('.cap-desc');
    if (descEl) {
      var dt = descEl.textContent || '';
      var ka = hotkeyLabels['capture.region'] || '⌥A', kl = hotkeyLabels['capture.long'] || '⌥L';
      descEl.textContent = dt.replace('⌥A', ka).replace('⌥L', kl);
    }
    var empty = S.els.histEmpty;
    if (empty) empty.textContent = t('histEmpty');
    if (S.els.ocrText) S.els.ocrText.setAttribute('aria-label', t('ocrTitle'));
    if (S.els.ocrTransText) S.els.ocrTransText.setAttribute('aria-label', t('ocrTransTitle'));
    if (S.els.ocrTransLang) S.els.ocrTransLang.setAttribute('aria-label', t('ocrTransTarget'));
    if (S.els.ocrRetry) S.els.ocrRetry.textContent = t('retry');
    if (S.els.ocrToggle && S.ocrTrans) S.els.ocrToggle.textContent = S.ocrShowSource ? t('ocrShowResult') : t('ocrShowSource');
    renderStatus();
    renderHistory();
    renderLongBar();
    renderOcr();
  }

  /* ---------- 权限与状态 ---------- */

  function sep() { return S.lang === 'en' ? ': ' : '：'; }

  function renderStatus() {
    var st = S.status || {};
    var e = S.els;
    if (!e.chipScreen) return;
    var granted = t('granted'), denied = t('notGranted');
    var screenOk = !!st.screenRecording;
    var axOk = !!st.accessibility;
    e.chipScreen.textContent = t('chipScreen') + sep() + (screenOk ? granted : denied);
    e.chipScreen.className = 'cap-chip ' + (screenOk ? 'ok' : 'warn');
    // P2-04：辅助功能是可选项（长截图已纯手动滚动，不再需要它）。只有屏幕录制已授权时，页首才把未授权的
    // 辅助功能显示成「可选，不影响截图」；屏幕录制也没授权时保持「未授权」不改变原有提示。
    var axLabel = axOk ? granted : (screenOk ? t('axOptional') : denied);
    e.chipAx.textContent = t('chipAx') + sep() + axLabel;
    e.chipAx.className = 'cap-chip ' + (axOk ? 'ok' : (screenOk ? 'opt' : 'warn'));
    e.permScreen.textContent = screenOk ? granted : denied;
    e.permScreen.className = 'cap-pill ' + (screenOk ? 'ok' : 'warn');
    e.permAx.textContent = axOk ? granted : denied;
    e.permAx.className = 'cap-pill ' + (axOk ? 'ok' : 'warn');
    // 缺屏幕录制权限时在页首直接给一个按钮，一点就进系统设置对应面板（不用滚到页面底部找权限卡）。
    // P2-04：只缺辅助功能不再给「去系统设置授权」按钮（可选，不影响截图/长截图）。
    if (e.permBtn) {
      var needKind = !screenOk ? 'screen' : '';
      e.permBtn.hidden = !needKind;
      if (needKind) {
        e.permBtn.setAttribute('data-kind', needKind);
        e.permBtn.textContent = t(needKind === 'screen' ? 'permGoScreen' : 'permGoAx');
      }
    }
    // 权限卡按钮收敛（P0-4）：主按钮只在缺屏幕录制时出现（P2-04：只缺可选辅助功能时不显示阻塞入口），
    // 次按钮固定「重新检测」；两个都缺时保留「打开辅助功能设置」作次要入口，否则隐藏。
    if (e.permMainBtn) {
      var mainKind = !screenOk ? 'screen' : '';
      e.permMainBtn.hidden = !mainKind;
      if (mainKind) {
        e.permMainBtn.setAttribute('data-kind', mainKind);
        e.permMainBtn.textContent = t(mainKind === 'screen' ? 'permOpenScreen' : 'permOpenAx');
      }
    }
    if (e.permAxBtn) e.permAxBtn.hidden = !(!screenOk && !axOk);
    // P2-04：只有屏幕录制未授权才展示阻塞式权限卡；屏幕录制已授权（即使辅助功能未授权）就把整卡收起来，
    // 页首徽标仍给出「辅助功能：可选，不影响截图」的可选提示。
    var cr = S.root && S.root.querySelector ? S.root.querySelector('.cap-root') : null;
    if (cr) cr.classList.toggle('cap-perm-ok', screenOk);
    var sys = st.platform || '';
    if (S.dataDir) sys += (sys ? '  ·  ' : '') + t('msgViewDir') + sep() + S.dataDir;
    e.permSys.textContent = sys;
    e.histPath.textContent = S.dataDir || '';
    e.histPath.title = S.dataDir || '';
  }

  async function refreshStatus() {
    try {
      var st = await call('capture.status', {});
      if (st && st.ok !== false) {
        S.status = st;
        if (st.dataDir) S.dataDir = st.dataDir;
        renderStatus();
        return { ok: true };
      }
      // 失败时不改旧值，并把原因返回给调用方（「重新检测」不能报假成功）。
      return { ok: false, msg: (st && st.msg) || '' };
    } catch (e) {
      return { ok: false, msg: errMsg(e, t('msgCaptureFail')) };
    }
  }

  async function doPermRequest() {
    try {
      var res = await call('capture.requestPermission', { kind: 'screen' });
      if (res && res.msg) toast(res.msg, !res.granted);
      await refreshStatus();
    } catch (e) {
      toast(errMsg(e, t('msgCaptureFail')), true);
    }
  }

  var S_permTimer = 0;
  function schedulePermRecheck() {
    if (!S.root || !document.body.contains(S.root)) return;
    if (S_permTimer) clearTimeout(S_permTimer);
    S_permTimer = setTimeout(function () {
      S_permTimer = 0;
      if (!S.root || !document.body.contains(S.root)) return;
      refreshStatus();
      refreshLongOnce();
    }, 250);
  }

  async function doPermRefresh() {
    var r = await refreshStatus();
    if (r && r.ok) toast(t('msgPermChecked'), false);
    else toast((r && r.msg) || t('msgCaptureFail'), true);
  }

  async function doOpenSettings(kind) {
    try {
      var res = await call('capture.openPermissionSettings', { kind: kind });
      if (res && res.msg) toast(res.msg, !res.ok);
    } catch (e) {
      toast(errMsg(e, t('msgCaptureFail')), true);
    }
  }

  /* ---------- 截图 ---------- */

  async function openEditorFromShot(shot) {
    var params = {};
    if (shot.dataURL) params.dataURL = shot.dataURL;
    if (shot.path) params.path = shot.path;
    if (shot.id) params.id = shot.id;
    if (shot.name) params.name = shot.name;
    if (shot.inPlace) { params.inPlace = true; params.rect = shot.rect; }
    try {
      var ed = await call('capture.openEditor', params);
      return !!(ed && ed.ok);
    } catch (e) {
      return false;
    }
  }

  // 区域截图 / 整屏截图走 capture.quick：原生侧在隐藏本应用窗口完成截屏后，
  // 直接调用 openEditorAction 打开编辑器（与菜单/快捷键路径一致），不再依赖
  // 隐藏期间网页 JS 的 promise 回调——以前页面等 capture.capture 回包时窗口已隐藏，
  // 回包到不了：编辑器不出现，状态永远停在「正在截取画面…」，截图按钮卡在忙状态。
  function afterNativeShot() {
    setTimeout(function () { refreshHistory(); }, 2500);
    setTimeout(function () { refreshHistory(); }, 6000);
  }

  async function doRegion() {
    if (S.captureBusy) return;
    setCaptureBusy(true);
    setStatus(t('msgSelecting'), false);
    try {
      var res = await call('capture.quick', { mode: 'region' });
      setStatus('', false);
      if (res && res.ok === false) {
        var m = errMsg(res, t('msgCaptureFail'));
        setStatus(m, true);
        toast(m, true);
        if (res.code === 'permission') refreshStatus();
      } else {
        afterNativeShot();
      }
    } catch (e) {
      var m2 = errMsg(e, t('msgCaptureFail'));
      setStatus(m2, true);
      toast(m2, true);
    }
    setCaptureBusy(false);
  }

  async function doScreen(scope) {
    if (S.captureBusy) return;
    setCaptureBusy(true);
    setStatus(t('msgCapturing'), false);
    // P1-09：先记下「本次触发前」的整屏结果序号（原生 capture.status.lastScreenShot.seq），
    // 之后再轮询拿到更大的 seq，才提示「共 N 张」，避免把上一次的结果当成本次。
    var beforeSeq = 0;
    try {
      var st0 = await call('capture.status', {});
      if (st0 && st0.ok !== false) {
        S.status = st0;
        var ls0 = st0.lastScreenShot || {};
        beforeSeq = Number(ls0.seq) || 0;
      }
    } catch (e0) { /* 读不到基线时按 0 处理，下面仍以 seq 递增判断本次结果 */ }
    try {
      var res = await call('capture.quick', { mode: scope === 'all' ? 'screenAll' : 'screen' });
      setStatus('', false);
      if (res && res.ok === false) {
        var m = errMsg(res, t('msgCaptureFail'));
        setStatus(m, true);
        toast(m, true);
        if (res.code === 'permission') refreshStatus();
      } else {
        afterNativeShot();
        waitForScreenNotice(scope, beforeSeq);
      }
    } catch (e) {
      var m2 = errMsg(e, t('msgCaptureFail'));
      setStatus(m2, true);
      toast(m2, true);
    }
    setCaptureBusy(false);
  }

  // P1-09：所有屏幕截图时，原生在隐藏窗口完成截屏并把张数写进 capture.status.lastScreenShot（seq 递增）。
  // 轮询到本次结果（seq > 触发前基线）后提示：共 N 张、已打开第 1 张、其余已存入「最近截图」；
  // 单屏/当前屏只提示「已打开标注编辑器」，不显示「所有屏幕」文案。
  function waitForScreenNotice(scope, beforeSeq) {
    var isAll = scope === 'all';
    var tries = 0;
    function tick() {
      tries += 1;
      call('capture.status', {}).then(function (st) {
        if (!st || st.ok === false) { if (tries < 30) setTimeout(tick, 250); return; }
        S.status = st;
        if (st.dataDir) S.dataDir = st.dataDir;
        var info = st.lastScreenShot || {};
        var seq = Number(info.seq) || 0;
        if (seq > beforeSeq) {
          renderStatus();
          var n = Number(info.count) || 1;
          var mine = String(info.scope || '') === (isAll ? 'all' : 'current');
          if (mine) {
            if (isAll) {
              toast(n > 1
                ? t('msgScreenAll').replace('{n}', String(n)).replace('{m}', String(n - 1))
                : t('msgScreenAllOne'), false);
            } else {
              toast(t('msgScreenOne'), false);
            }
          }
          return;
        }
        if (tries < 30) setTimeout(tick, 250);
      }).catch(function () { if (tries < 30) setTimeout(tick, 250); });
    }
    setTimeout(tick, 200);
  }

  /* ---------- 长截图 ---------- */

  function isLongActive() {
    return ['selecting', 'capturing', 'finishing'].indexOf(S.longState) >= 0;
  }

  function stopLongPolling() {
    if (S.longTimer) { clearInterval(S.longTimer); S.longTimer = null; }
  }

  function startLongPolling() {
    if (S.longTimer) return;
    S.longPollStart = Date.now();
    S.longTimer = setInterval(function () {
      if (Date.now() - S.longPollStart > 20 * 60 * 1000) {
        stopLongPolling();
        toast(t('longTimeoutToast'), true);
        return;
      }
      pollLong();
    }, 800);
  }

  async function pollLong() {
    try {
      var st = await call('capture.longStatus', {});
      if (st && st.ok !== false) applyLongStatus(st);
    } catch (e) { /* 轮询失败忽略，下次重试 */ }
  }

  function applyLongStatus(st, fromRefresh) {
    if (!st || st.ok === false) return;
    var state = st.state || st.status || 'idle';
    if (S.longHideTimer) { clearTimeout(S.longHideTimer); S.longHideTimer = null; }
    S.longState = state;
    S.longFrames = Number(st.frames) || 0;
    S.longMessage = st.message || '';
    S.longManual = !!st.manual;
    if (st.mode === 'vertical' || st.mode === 'horizontal') S.longMode = st.mode; else if (st.mode === 'auto') S.longMode = 'vertical';
    if (state === 'idle') {
      stopLongPolling();
      renderLongBar();
      setCaptureBusy(S.captureBusy);
      return;
    }
    renderLongBar();
    setCaptureBusy(S.captureBusy);
    if (state === 'done' || state === 'failed' || state === 'cancelled') {
      stopLongPolling();
      var key = state + '|' + (st.message || '') + '|' + (st.id || '');
      if (S.longToastKey !== key) {
        S.longToastKey = key;
        if (state === 'done') {
          toast(st.message || t('longDoneToast'), false);
          refreshHistory();
          refreshStatus();
        } else if (state === 'failed') {
          toast(st.message || t('longFailToast'), true);
          refreshHistory();
        } else {
          toast(st.message || t('longCancelToast'), false);
        }
      }
      // V6：重新进入工具页时（fromRefresh）完成/失败/已取消状态只提示一次，不再恢复旧完成条；
      // 正在轮询时保留原来的 6 秒自动隐藏行为。
      if (fromRefresh) {
        if (S.longHideTimer) { clearTimeout(S.longHideTimer); S.longHideTimer = null; }
        S.longState = 'idle';
        S.longMessage = '';
        S.longFrames = 0;
        renderLongBar();
        setCaptureBusy(S.captureBusy);
        return;
      }
      var finState = state;
      S.longHideTimer = setTimeout(function () {
        if (S.longState === finState) {
          S.longState = 'idle';
          S.longMessage = '';
          renderLongBar();
          setCaptureBusy(S.captureBusy);
        }
      }, 6000);
    }
  }

  function renderLongBar() {
    var e = S.els;
    if (!e.longBar) return;
    var state = S.longState;
    if (state === 'idle') {
      e.longBar.hidden = true;
      if (e.longBtn) e.longBtn.disabled = S.captureBusy;
      return;
    }
    e.longBar.hidden = false;
    e.longBar.className = 'cap-longbar' + (state === 'failed' ? ' bad' : (state === 'done' ? ' ok' : ''));
    var msg = S.longMessage || t('longMsg_' + state) || state;
    e.longMsg.textContent = msg;
    var modeKey = { vertical: 'modeVertical', horizontal: 'modeHorizontal' }[S.longMode] || 'modeVertical';
    var parts = [t('longFrames') + ' ' + S.longFrames, t('longModeLabel') + ' ' + t(modeKey)];
    e.longMeta.textContent = parts.join('  ·  ');
    e.longDoneBtn.hidden = state !== 'capturing';
    e.longCancelBtn.hidden = !(state === 'selecting' || state === 'capturing');
    if (e.longBtn) e.longBtn.disabled = S.captureBusy || isLongActive();
    var segBtns = e.longMode ? e.longMode.querySelectorAll('.cap-seg-btn') : [];
    for (var i = 0; i < segBtns.length; i++) {
      segBtns[i].classList.toggle('active', segBtns[i].getAttribute('data-mode') === S.longMode);
    }
  }

  async function doLongStart() {
    if (S.captureBusy) return;
    if (isLongActive()) { toast(t('msgLongRunning'), true); return; }
    setCaptureBusy(true);
    S.longToastKey = '';
    S.longState = 'idle';
    S.longFrames = 0;
    S.longMessage = '';
    if (S.longHideTimer) { clearTimeout(S.longHideTimer); S.longHideTimer = null; }
    renderLongBar();
    setStatus(t('longMsg_selecting'), false);
    try {
      var res = await call('capture.longStart', { mode: S.longMode || 'vertical', openEditor: true });
      if (res && res.ok) {
        startLongPolling();
      } else if (res && res.cancelled) {
        setStatus(t('msgCancelled'), false);
      } else {
        var m = errMsg(res, t('longFailToast'));
        setStatus(m, true);
        toast(m, true);
        if (res && res.code === 'permission') refreshStatus();
      }
    } catch (e) {
      var m2 = errMsg(e, t('longFailToast'));
      setStatus(m2, true);
      toast(m2, true);
    }
    setCaptureBusy(false);
  }

  async function doLongStop() {
    try {
      var res = await call('capture.longStop', {});
      if (res && res.ok === false && res.msg) toast(res.msg, false);
      pollLong();
    } catch (e) {
      toast(errMsg(e, t('longFailToast')), true);
    }
  }

  async function doLongCancel() {
    try {
      var res = await call('capture.longCancel', {});
      if (res && res.ok === false && res.msg) toast(res.msg, false);
      pollLong();
    } catch (e) {
      toast(errMsg(e, t('longFailToast')), true);
    }
  }

  async function refreshLongOnce() {
    try {
      var st = await call('capture.longStatus', {});
      if (st && st.ok !== false) {
        applyLongStatus(st, true);
        if (isLongActive()) startLongPolling();
      }
    } catch (e) { /* ignore */ }
  }

  /* ---------- OCR ---------- */

  var OCR_TRANS_LANGS = [
    ['zh-CN', '简体中文', 'Simplified Chinese'], ['zh-TW', '繁體中文', 'Traditional Chinese'],
    ['en', '英语', 'English'], ['ja', '日语', 'Japanese'], ['ko', '韩语', 'Korean'],
    ['fr', '法语', 'French'], ['de', '德语', 'German'], ['es', '西班牙语', 'Spanish'],
    ['ru', '俄语', 'Russian'], ['pt', '葡萄牙语', 'Portuguese'], ['it', '意大利语', 'Italian'],
    ['ar', '阿拉伯语', 'Arabic'], ['th', '泰语', 'Thai'], ['vi', '越南语', 'Vietnamese']
  ];

  function ensureOcrLangOptions() {
    var sel = S.els.ocrTransLang;
    if (!sel || sel.options.length) return;
    OCR_TRANS_LANGS.forEach(function (x) {
      var o = document.createElement('option');
      o.value = x[0]; o.textContent = S.lang === 'en' ? x[2] : x[1];
      sel.appendChild(o);
    });
  }

  function clearOcrError() {
    var e = S.els;
    if (e.ocrError) { e.ocrError.hidden = true; e.ocrError.classList.remove('is-empty'); }
    if (e.ocrErrorText) e.ocrErrorText.textContent = '';
    if (e.ocrRetry) e.ocrRetry.hidden = true;
    S.ocrNoticeKind = '';
  }

  // 空结果/失败/翻译失败都留在卡内（#capOcrRes），不只靠 toast；配套「重试 / Retry」
  function showOcrNotice(kind, msg) {
    var e = S.els;
    if (!e.ocrError) return;
    S.ocrNoticeKind = kind;
    if (e.ocrErrorText) e.ocrErrorText.textContent = msg || '';
    e.ocrError.hidden = false;
    e.ocrError.classList.toggle('is-empty', kind === 'empty');
    if (e.ocrRetry) { e.ocrRetry.hidden = false; e.ocrRetry.textContent = t('retry'); }
  }

  function applyOcrToggle() {
    var e = S.els;
    if (!e.ocrTrans || !e.ocrTransText || !S.ocrTrans) return;
    var showSource = !!S.ocrShowSource;
    e.ocrTrans.hidden = false;
    e.ocrTransText.hidden = showSource;
    e.ocrText.hidden = !showSource;
    if (e.ocrToggle) {
      e.ocrToggle.hidden = false;
      e.ocrToggle.textContent = showSource ? t('ocrShowResult') : t('ocrShowSource');
      e.ocrToggle.setAttribute('aria-pressed', showSource ? 'true' : 'false');
    }
  }

  function renderOcr() {
    var e = S.els;
    if (!e.ocrRes) return;
    if (!S.ocr) { e.ocrRes.hidden = true; clearOcrError(); return; }
    var r = S.ocr;
    e.ocrRes.hidden = false;
    ensureOcrLangOptions();
    e.ocrText.value = r.text || '';
    e.ocrText.hidden = false;
    var pct = Math.round((Number(r.confidence) || 0) * 100);
    var count = Number(r.lineCount) || (r.lines ? r.lines.length : 0);
    e.ocrMeta.textContent = count + (S.lang === 'en' ? ' lines · avg confidence ' : ' 行 · 平均置信度 ') + pct + '%';
    e.ocrCopyBtn.disabled = !r.text;
    if (e.ocrTrans) e.ocrTrans.hidden = true;
    if (e.ocrTransBtn) e.ocrTransBtn.disabled = !r.text;
    if (e.ocrToggle) e.ocrToggle.hidden = true;
    S.ocrTrans = null;
    S.ocrShowSource = false;
  }

  function showOcrFailed(kind, msg) {
    // 失败/空：结果区照样打开，卡内显示原因或空态 + 重试（编辑器面板同样行为）
    S.ocr = { ok: true, text: '', lineCount: 0, confidence: 0 };
    renderOcr();
    showOcrNotice(kind, msg);
  }

  function handleOcrResult(res) {
    clearOcrError();
    if (res && res.ok) {
      S.ocr = res;
      renderOcr();
      if (!res.text) {
        showOcrNotice('empty', t('msgOcrNoText'));
        setStatus(t('msgOcrNoText'), true);
        toast(t('msgOcrNoText'), true);
      } else {
        setStatus(t('msgOcrDone'), false);
        toast(t('msgOcrDone'), false);
      }
    } else if (res && res.cancelled) {
      setStatus(t('msgOcrCancelled'), false);
    } else {
      var m = errMsg(res, t('msgOcrFail'));
      showOcrFailed('ocr', m);
      setStatus(m, true);
      toast(m, true);
    }
  }

  function handleOcrFailure(e) {
    var m = errMsg(e, t('msgOcrFail'));
    showOcrFailed('ocr', m);
    setStatus(m, true);
    toast(m, true);
  }

  function retryOcr() {
    if (S.ocrBusy) return;
    if (S.ocrNoticeKind === 'translate' && S.ocr && S.ocr.text) { doOcrTrans(); return; }
    if (S.ocrKind === 'clip') doOcrClipboard(); else doOcrPick();
  }

  async function doOcrPick() {
    if (S.ocrBusy) return;
    S.ocrKind = 'pick';
    setOcrBusy(true);
    setStatus(t('msgOcrRunning'), false);
    try {
      var res = await call('capture.ocrPick', {});
      handleOcrResult(res);
    } catch (e) { handleOcrFailure(e); }
    setOcrBusy(false);
  }

  async function doOcrClipboard() {
    if (S.ocrBusy) return;
    S.ocrKind = 'clip';
    setOcrBusy(true);
    setStatus(t('msgOcrRunning'), false);
    try {
      var res = await call('capture.ocrClipboard', {});
      handleOcrResult(res);
    } catch (e) { handleOcrFailure(e); }
    setOcrBusy(false);
  }

  async function doOcrCopy() {
    if (!S.ocr || !S.ocr.text) return;
    try {
      var res = await call('capture.copyText', { text: S.ocr.text });
      if (res && res.ok) toast(t('msgOcrCopied'), false);
      else toast((res && res.msg) || t('msgOcrCopyFail'), true);
    } catch (e) {
      toast(errMsg(e, t('msgOcrCopyFail')), true);
    }
  }

  async function doOcrTrans() {
    if (!S.ocr || !S.ocr.text || S.ocrTransBusy) return;
    S.ocrTransBusy = true;
    clearOcrError();
    var btn = S.els.ocrTransBtn;
    if (btn) { btn.disabled = true; btn.textContent = t('ocrTransBusy'); }
    var req = { text: S.ocr.text, from: 'auto' };
    if (S.ocrTransLang) req.to = S.ocrTransLang;
    try {
      var tr = await call('capture.translate', req);
      if (tr && tr.ok) {
        S.ocrTrans = tr;
        if (tr.to) {
          S.ocrTransLang = tr.to;
          ensureOcrLangOptions();
          if (S.els.ocrTransLang) S.els.ocrTransLang.value = tr.to;
        }
        if (S.els.ocrTransText) S.els.ocrTransText.value = tr.text || '';
        var sameText = String(tr.text || '').replace(/\s+/g, '').toLowerCase() === String(S.ocr.text || '').replace(/\s+/g, '').toLowerCase();
        if (S.els.ocrTransMeta) S.els.ocrTransMeta.textContent = sameText ? t('ocrTransSame') : ((tr.from ? tr.from : '') + (tr.to ? (' → ' + tr.to) : ''));
        if (S.els.ocrTransCopyBtn) S.els.ocrTransCopyBtn.disabled = !tr.text;
        S.ocrShowSource = false;
        applyOcrToggle();
      } else {
        var tm = (tr && tr.msg) || t('ocrTransFail');
        showOcrNotice('translate', tm);
        toast(tm, true);
      }
    } catch (e) {
      var tm2 = errMsg(e, t('ocrTransFail'));
      showOcrNotice('translate', tm2);
      toast(tm2, true);
    }
    S.ocrTransBusy = false;
    if (btn) { btn.disabled = !(S.ocr && S.ocr.text); btn.textContent = t('ocrTrans'); }
  }

  async function doOcrTransCopy() {
    if (!S.ocrTrans || !S.ocrTrans.text) return;
    try {
      var res = await call('capture.copyText', { text: S.ocrTrans.text });
      if (res && res.ok) toast(t('msgOcrCopied'), false);
      else toast((res && res.msg) || t('msgOcrCopyFail'), true);
    } catch (e) { toast(errMsg(e, t('msgOcrCopyFail')), true); }
  }

  /* ---------- 历史记录 ---------- */

  function makeHBtn(act, label, cls, id) {
    var b = document.createElement('button');
    b.type = 'button';
    b.className = 'cap-hbtn' + (cls ? ' ' + cls : '');
    b.setAttribute('data-hact', act);
    b.setAttribute('data-id', id);
    b.textContent = label;
    return b;
  }

  function renderHistory() {
    var e = S.els;
    var list = e.histList;
    if (!list) return;
    list.innerHTML = '';
    var items = S.history || [];
    e.histCount.textContent = items.length ? '(' + items.length + ')' : '';
    e.histEmpty.hidden = items.length > 0;
    e.histEmpty.textContent = S.histError ? t('histError') : (S.histLoading ? t('histLoading') : t('histEmpty'));
    items.forEach(function (it) {
      var id = String(it.id || '');
      var card = document.createElement('div');
      card.className = 'cap-hitem';

      var thumbWrap = document.createElement('div');
      thumbWrap.className = 'cap-hthumb' + (it.exists === false ? ' missing' : '');
      if (it.thumb) {
        var img = document.createElement('img');
        img.src = it.thumb;
        img.alt = '';
        img.draggable = false;
        thumbWrap.appendChild(img);
      } else {
        var ph = document.createElement('div');
        ph.className = 'cap-hnothumb';
        ph.textContent = t('noThumb');
        thumbWrap.appendChild(ph);
      }

      var body = document.createElement('div');
      body.className = 'cap-hbody';
      var name = document.createElement('div');
      name.className = 'cap-hname';
      name.textContent = it.name || ('shot-' + id);
      name.title = it.name || '';
      var meta = document.createElement('div');
      meta.className = 'cap-hmeta';
      // P2-03：长截图到长度/帧数上限等被截断时，原生在历史项写 "partial": true；这里追加醒目的「已截断」标记。
      // 旧数据/普通截图没有该字段，按完整截图显示（兼容）。
      meta.textContent = fmtTime(it.createdAt) + '  ·  ' + (it.width || 0) + '×' + (it.height || 0) + '  ·  ' + fmtSize(it.bytes);
      if (it.partial) {
        var htag = document.createElement('span');
        htag.className = 'cap-htag';
        htag.textContent = '  ·  ' + t('histPartial');
        meta.appendChild(htag);
      }
      var btns = document.createElement('div');
      btns.className = 'cap-hbtns';
      btns.appendChild(makeHBtn('open', t('hOpen'), 'primary', id));
      btns.appendChild(makeHBtn('copy', t('hCopy'), '', id));
      btns.appendChild(makeHBtn('ocr', t('hOcr'), '', id));
      btns.appendChild(makeHBtn('delete', t('hDelete'), 'danger', id));
      body.appendChild(name);
      body.appendChild(meta);
      body.appendChild(btns);

      card.appendChild(thumbWrap);
      card.appendChild(body);
      list.appendChild(card);
    });
  }

  async function refreshHistory() {
    if (S.histLoading) return;
    S.histLoading = true;
    S.histError = '';
    var e = S.els;
    if (e.histRefreshBtn) e.histRefreshBtn.disabled = true;
    renderHistory();
    try {
      var res = await call('capture.history', {});
      if (res && res.ok) {
        S.history = res.items || [];
      } else {
        // 保留已有列表，不把读取失败伪装成「还没有截图」；只在空列表时显示错误态。
        S.histError = (res && res.msg) || t('histError');
        if (S.history.length && typeof toast === 'function') toast(S.histError, true);
      }
    } catch (err) {
      S.histError = t('histError');
      if (S.history.length && typeof toast === 'function') toast(S.histError, true);
    } finally {
      S.histLoading = false;
      if (e.histRefreshBtn) e.histRefreshBtn.disabled = false;
      renderHistory();
    }
  }

  function findItem(id) {
    var items = S.history || [];
    for (var i = 0; i < items.length; i++) {
      if (String(items[i].id) === String(id)) return items[i];
    }
    return null;
  }

  async function withBtn(btn, fn) {
    if (btn) btn.disabled = true;
    try { await fn(); } finally { if (btn) btn.disabled = false; }
  }

  async function histOpen(item, btn) {
    await withBtn(btn, async function () {
      try {
        var res = await call('capture.historyOpen', { id: item.id });
        if (res && res.ok) toast(t('msgHistOpen'), false);
        else {
          var m = errMsg(res, t('msgOpenFail'));
          toast(m, true);
          if (res && /不存在|no longer|missing/i.test(m)) refreshHistory();
        }
      } catch (e) { toast(errMsg(e, t('msgOpenFail')), true); }
    });
  }

  async function histCopy(item, btn) {
    await withBtn(btn, async function () {
      try {
        var res = await call('capture.historyCopy', { id: item.id });
        if (res && res.ok) toast(t('msgCopied'), false);
        else toast(errMsg(res, t('msgCopyFail')), true);
      } catch (e) { toast(errMsg(e, t('msgCopyFail')), true); }
    });
  }

  async function histDelete(item, btn) {
    var ok = false;
    try {
      if (S.api && typeof S.api.confirm === 'function') {
        ok = await S.api.confirm(t('confirmDelete'), { title: t('confirmDeleteTitle'), okText: t('confirmOk'), danger: true });
      } else {
        ok = window.confirm(t('confirmDelete'));
      }
    } catch (e) { ok = false; }
    if (!ok) return;
    await withBtn(btn, async function () {
      try {
        var res = await call('capture.historyDelete', { id: item.id });
        if (res && res.ok) {
          toast(t('msgDeleted'), false);
          await refreshHistory();
          await refreshStatus();
        } else {
          toast(errMsg(res, t('msgDeleteFail')), true);
        }
      } catch (e) { toast(errMsg(e, t('msgDeleteFail')), true); }
    });
  }

  async function histOcr(item, btn) {
    await withBtn(btn, async function () {
      setStatus(t('msgOcrRunning'), false);
      try {
        var res = await call('capture.historyOcr', { id: item.id });
        handleOcrResult(res);
        if (res && res.ok) {
          try {
            var el = S.els.ocrRes;
            if (el && el.scrollIntoView) el.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
          } catch (e) { /* ignore */ }
        }
      } catch (e) {
        var m = errMsg(e, t('msgOcrFail'));
        setStatus(m, true);
        toast(m, true);
      }
    });
  }

  /* ---------- 事件绑定 ---------- */

  function cacheEls(root) {
    var e = S.els;
    e.status = $('capStatus');
    e.chipScreen = $('capChipScreen');
    e.chipAx = $('capChipAx');
    e.permBtn = $('capPermBtn');
    e.regionBtn = $('capRegionBtn');
    e.screenBtn = $('capScreenBtn');
    e.allScreensBtn = $('capAllScreensBtn');
    e.longMode = $('capLongMode');
    e.longBtn = $('capLongBtn');
    e.longBar = $('capLongBar');
    e.longMsg = $('capLongMsg');
    e.longMeta = $('capLongMeta');
    e.longDoneBtn = $('capLongDoneBtn');
    e.longCancelBtn = $('capLongCancelBtn');
    e.ocrPickBtn = $('capOcrPickBtn');
    e.ocrClipBtn = $('capOcrClipBtn');
    e.ocrRes = $('capOcrRes');
    e.ocrText = $('capOcrText');
    e.ocrMeta = $('capOcrMeta');
    e.ocrCopyBtn = $('capOcrCopyBtn');
    e.ocrTransBtn = $('capOcrTransBtn');
    e.ocrTrans = $('capOcrTrans');
    e.ocrTransMeta = $('capOcrTransMeta');
    e.ocrTransText = $('capOcrTransText');
    e.ocrTransCopyBtn = $('capOcrTransCopyBtn');
    e.ocrCloseBtn = $('capOcrCloseBtn');
    e.ocrError = $('capOcrError');
    e.ocrErrorText = $('capOcrErrorText');
    e.ocrRetry = $('capOcrRetry');
    e.ocrTransLang = $('capOcrTransLang');
    e.ocrToggle = $('capOcrToggle');
    e.permScreen = $('capPermScreen');
    e.permAx = $('capPermAx');
    e.permSys = $('capPermSys');
    e.permMainBtn = $('capPermMainBtn');
    e.permRefreshBtn = $('capPermRefreshBtn');
    e.permAxBtn = $('capPermAxBtn');
    e.histCount = $('capHistCount');
    e.histPath = $('capHistPath');
    e.histRefreshBtn = $('capHistRefreshBtn');
    e.histList = $('capHistList');
    e.histEmpty = $('capHistEmpty');
    e.saveDirPath = $('capSaveDirPath');
    e.saveDirPickBtn = $('capSaveDirPickBtn');
    e.saveDirResetBtn = $('capSaveDirResetBtn');
    e.askSaveDir = $('capAskSaveDir');
    e.saveOnDone = $('capSaveOnDone');
  }

  function bind() {
    var e = S.els;
    e.regionBtn.addEventListener('click', doRegion);
    e.screenBtn.addEventListener('click', function () { doScreen('current'); });
    e.allScreensBtn.addEventListener('click', function () { doScreen('all'); });
    e.longBtn.addEventListener('click', doLongStart);
    e.longDoneBtn.addEventListener('click', doLongStop);
    e.longCancelBtn.addEventListener('click', doLongCancel);
    e.longMode.addEventListener('click', function (ev) {
      var b = ev.target && ev.target.closest ? ev.target.closest('.cap-seg-btn') : null;
      if (!b || b.disabled) return;
      var mode = b.getAttribute('data-mode');
      if (mode !== 'vertical' && mode !== 'horizontal') return;
      S.longMode = mode;
      renderLongBar();
      updateModeSeg();
    });
    e.ocrPickBtn.addEventListener('click', doOcrPick);
    e.ocrClipBtn.addEventListener('click', doOcrClipboard);
    e.ocrCopyBtn.addEventListener('click', doOcrCopy);
    if (e.permBtn) e.permBtn.addEventListener('click', function () { doOpenSettings(e.permBtn.getAttribute('data-kind') || 'screen'); });
    if (e.ocrTransBtn) e.ocrTransBtn.addEventListener('click', doOcrTrans);
    if (e.ocrTransCopyBtn) e.ocrTransCopyBtn.addEventListener('click', doOcrTransCopy);
    if (e.ocrRetry) e.ocrRetry.addEventListener('click', retryOcr);
    if (e.ocrToggle) e.ocrToggle.addEventListener('click', function () {
      if (!S.ocrTrans) return;
      S.ocrShowSource = !S.ocrShowSource;
      applyOcrToggle();
    });
    if (e.ocrTransLang) e.ocrTransLang.addEventListener('change', function () {
      if (!S.ocr || !S.ocr.text || S.ocrBusy || S.ocrTransBusy) return;
      S.ocrTransLang = e.ocrTransLang.value;
      doOcrTrans();  // H-16：选目标语言只重译，不重跑 OCR
    });
    e.ocrCloseBtn.addEventListener('click', function () { S.ocr = null; S.ocrShowSource = false; renderOcr(); });
    if (e.permMainBtn) e.permMainBtn.addEventListener('click', function () { doOpenSettings(e.permMainBtn.getAttribute('data-kind') || 'screen'); });
    if (e.permRefreshBtn) e.permRefreshBtn.addEventListener('click', doPermRefresh);
    if (e.permAxBtn) e.permAxBtn.addEventListener('click', function () { doOpenSettings('accessibility'); });
    // 应用回前台 / 窗口重新获得焦点 / 页面重新可见：自动复检权限与状态（授权后切回 ≤2s 内刷新）
    window.addEventListener('focus', schedulePermRecheck);
    window.addEventListener('tb-app-active', schedulePermRecheck);
    document.addEventListener('visibilitychange', function () { if (!document.hidden) schedulePermRecheck(); });
    if (e.saveDirPickBtn) e.saveDirPickBtn.addEventListener('click', function () {
      e.saveDirPickBtn.disabled = true;
      call('capture.chooseSaveDir', {}).then(function (r) {
        e.saveDirPickBtn.disabled = false;
        if (r && r.ok) {
          S.prefs = r; renderPrefs();
          toast(r.cancelled ? t('saveDirChooseCancel') : t('saveDirChosen'), false);
        } else {
          toast((r && r.msg) || t('savePrefsFail'), true);
        }
      }).catch(function (err) {
        e.saveDirPickBtn.disabled = false;
        toast(errMsg(err, t('savePrefsFail')), true);
      });
    });
    if (e.saveDirResetBtn) e.saveDirResetBtn.addEventListener('click', function () {
      setPrefs({ resetSaveDir: true }, 'saveDirResetDone');
    });
    if (e.askSaveDir) e.askSaveDir.addEventListener('change', function () {
      setPrefs({ askSaveDir: !!e.askSaveDir.checked }, 'savePrefsSaved');
    });
    if (e.saveOnDone) e.saveOnDone.addEventListener('change', function () {
      setPrefs({ saveOnDone: !!e.saveOnDone.checked }, 'savePrefsSaved');
    });
    e.histRefreshBtn.addEventListener('click', function () { refreshStatus(); refreshHistory(); });
    e.histList.addEventListener('click', function (ev) {
      var b = ev.target && ev.target.closest ? ev.target.closest('button[data-hact]') : null;
      if (!b || b.disabled) return;
      var id = b.getAttribute('data-id');
      var item = findItem(id);
      if (!item) return;
      var act = b.getAttribute('data-hact');
      if (act === 'open') histOpen(item, b);
      else if (act === 'copy') histCopy(item, b);
      else if (act === 'delete') histDelete(item, b);
      else if (act === 'ocr') histOcr(item, b);
    });
  }

  function updateModeSeg() {
    var e = S.els;
    if (!e.longMode) return;
    var segBtns = e.longMode.querySelectorAll('.cap-seg-btn');
    for (var i = 0; i < segBtns.length; i++) {
      segBtns[i].classList.toggle('active', segBtns[i].getAttribute('data-mode') === S.longMode);
    }
  }

  /* ---------- 保存设置（目录 / 每次询问 / 完成时同时保存） ---------- */

  async function loadPrefs() {
    try {
      var r = await call('capture.prefsGet', {});
      if (r && r.ok) { S.prefs = r; renderPrefs(); }
    } catch (e) { /* 读不到设置时保持默认显示 */ }
  }

  function renderPrefs() {
    var p = S.prefs || {};
    var e = S.els;
    if (e.saveDirPath) {
      e.saveDirPath.textContent = p.saveDir || '';
      e.saveDirPath.title = p.saveDir || '';
    }
    if (e.askSaveDir) e.askSaveDir.checked = !!p.askSaveDir;
    if (e.saveOnDone) e.saveOnDone.checked = !!p.saveOnDone;
  }

  function setPrefs(patch, okMsgKey) {
    return call('capture.prefsSet', patch).then(function (r) {
      if (r && r.ok) {
        S.prefs = r;
        renderPrefs();
        if (okMsgKey) toast(t(okMsgKey), false);
        return true;
      }
      renderPrefs();
      toast((r && r.msg) || t('savePrefsFail'), true);
      return false;
    }).catch(function (err) {
      renderPrefs();
      toast(errMsg(err, t('savePrefsFail')), true);
      return false;
    });
  }

  async function mount(root, apiObj) {
    S.root = root;
    S.api = apiObj || (window.TBFeatures && window.TBFeatures.api) || {};
    var lv = typeof S.api.lang === 'function' ? S.api.lang() : S.api.lang;
    S.lang = langKey(lv || (document.documentElement && document.documentElement.lang) || 'zh');
    root.innerHTML = SHELL;
    cacheEls(root);
    bind();
    applyLang();
    updateModeSeg();
    renderHistory();
    renderStatus();
    renderLongBar();
    await Promise.all([refreshStatus(), refreshHistory(), loadPrefs()]);
    await refreshLongOnce();
    loadHotkeys();
  }

  function onShow() {
    refreshStatus();
    refreshHistory();
    refreshLongOnce();
    loadPrefs();
  }

  function onHide() {
    stopLongPolling();
  }

  function onLanguage(lang) {
    S.lang = langKey(lang);
    applyLang();
  }

  window.TBFeatures.register({
    id: 'capture',
    kind: 'tool',
    mount: mount,
    onShow: onShow,
    onHide: onHide,
    onLanguage: onLanguage
  });
})();
