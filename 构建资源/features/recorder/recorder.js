/* 流光拾账 · 屏幕录制前端（工具箱模块）
 * 与 RecorderModule.swift 通过 recorder.* 动作通信；所有用户/原生字符串用 textContent 写入 DOM。
 */
(function () {
  'use strict';

  var DICT = {
    zh: {
      kicker: '屏幕录制',
      title: '屏幕录制',
      subtitle: '全屏或框选区域，保存为高画质 H.264 MP4；系统声音、麦克风、鼠标指针可选。录制开始后可离开本页或关掉主窗口，屏幕顶部的置顶控制条会继续计时并控制录制。快捷键：⌥R 开始/停止录制。',
      stateIdle: '待机',
      stateSelecting: '选择区域',
      statePreparing: '准备中',
      stateCountdown: '倒计时',
      stateRecording: '录制中',
      statePaused: '已暂停',
      stateFinishing: '正在保存',
      stateUnknown: '未知状态',
      errorTitle: '录制没有开始，或已中断',
      dismiss: '知道了',
      openSettings: '打开系统设置',
      permGoScreen: '屏幕录制未授权 · 去系统设置授权', permGoMic: '麦克风未授权 · 去系统设置授权',
      permOpenAllow: '去系统设置授权', permRecheck: '重新检测', permChecked: '已重新检测权限', permCheckFail: '重新检测失败',
      cardSettings: '录制设置',
      cardSettingsSub: '设置会自动记住，下次打开仍然保留；录制中不能更改。',
      mode: '录制模式',
      modeFull: '全屏',
      modeArea: '区域',
      modeFullHint: '录制所选显示器的整个屏幕（含桌面与程序坞）。',
      modeAreaHint: '在屏幕上拖拽框选任意矩形区域，按逻辑点坐标精确映射，Retina 屏保持清晰。',
      screen: '录制屏幕',
      screenHint: '多屏时选择要录制的显示器；全屏模式默认主屏。',
      mainScreenSuffix: '（主屏）',
      areaLabel: '录制区域',
      areaUnset: '还没有选择区域，开始时再框选也可以',
      areaSelectedPrefix: '已选择：',
      areaSelectBtn: '框选区域',
      areaReselectBtn: '重新框选',
      areaHint: '点击后在屏幕上拖拽选择，按 Esc 取消。未预先选择时，点击「开始录屏」会先进入框选。',
      pointsUnit: '逻辑点',
      captureLabel: '画面与声音',
      optAudio: '系统声音',
      optAudioOn: '录制电脑正在播放的声音（macOS 13 及以上），不包含本应用自身的提示音。',
      optAudioUnsupported: '当前系统低于 macOS 13，无法录制系统声音；画面与麦克风不受影响。',
      optMic: '麦克风',
      optMicDesc: '录制讲解声音，作为独立音轨合入 MP4。',
      optMicDenied: '麦克风权限被拒绝，请到「系统设置 → 隐私与安全性 → 麦克风」中允许。',
      optMicUndetermined: '首次打开麦克风并开始录制时，系统会请求麦克风权限。',
      optCursor: '显示鼠标指针',
      optCursorOn: '画面会录入鼠标指针，移动与拖动都会被录下来。',
      quality: '画质',
      qualityHigh: '高画质',
      qualityStandard: '标准',
      qualityHighDesc: 'Retina 屏按原生像素（2x）录制，码率最高 20 Mbps，适合演示与教学。',
      qualityStandardDesc: '按逻辑点 1x 录制，码率最高 8 Mbps，文件更小。',
      countdown: '开始前倒计时',
      countdownOff: '不倒数，立即开始',
      countdown3: '3 秒',
      countdown5: '5 秒',
      countdown10: '10 秒',
      saveTo: '保存位置',
      saveHint: '自动保存为 录屏-YYYYMMDD-HHmmss.mp4，并记录到下方最近录屏；重名时追加序号。',
      start: '开始录屏',
      startPreparing: '正在准备录制…',
      startAreaPicking: '请先在屏幕上框选区域…',
      startHint: '首次使用会请求屏幕录制权限；授权后若仍提示无权限，请重新打开应用。',
      cancel: '取消',
      pause: '暂停',
      resume: '继续',
      stop: '停止并保存',
      stopping: '正在保存…',
      timerTitle: '录制状态',
      timerSub: '录制期间可离开本页或关掉主窗口；屏幕顶部的独立控制条可以暂停、继续和停止。',
      currentInfo: '本次录制',
      savedBadge: '已保存',
      savedMetaJoin: ' · ',
      play: '播放',
      reveal: '在访达中显示',
      savedWarnPrefix: '提示：',
      statusSelectingNote: '请在屏幕上拖拽选择录制区域，按 Esc 取消。',
      statusPreparingNote: '正在获取屏幕内容并准备编码器…',
      statusCountdownBefore: '倒计时 ',
      statusCountdownAfter: ' 秒后开始录制…',
      statusPausedNote: '已暂停，计时已停止；继续后会接着写进同一个文件。',
      statusSavingNote: '正在写入录制文件并生成 MP4，稍候…',
      secondsUnit: ' 秒',
      cardPermission: '权限说明',
      permNote: '屏幕录制和麦克风由 macOS 隐私权限控制，只在需要时申请；应用不会在后台录音或上传任何内容。',
      permScreen: '屏幕录制',
      permScreenDesc: '用于采集屏幕画面（ScreenCaptureKit）。首次开始录制时由系统弹出授权提示。',
      permMic: '麦克风',
      permMicDesc: '只在打开「麦克风」并开始录制时使用；不会常驻占用。',
      permOn: '已授权',
      permOff: '未授权',
      permDenied: '已拒绝',
      permUndetermined: '未请求',
      permRestricted: '受系统限制',
      cardHistory: '最近录屏',
      historySub: '记录只保存在本机，最多保留 200 条；删除会把文件移到废纸篓。',
      refresh: '刷新',
      openFolder: '打开录屏文件夹',
      historyEmptyTitle: '还没有录屏记录',
      historyEmpty: '点击「开始录屏」录下第一段屏幕；保存后会自动出现在这里，可以播放、在访达中显示或删除。',
      historyLoading: '正在读取录屏记录…',
      delete: '删除',
      deleteTitle: '删除录屏',
      deleteOk: '移到废纸篓',
      deleteMsgPrefix: '将把这段录屏移到废纸篓：\n',
      savedToast: '录制已保存',
      settingsSaveFail: '设置保存失败，已恢复为上次保存的值',
      openFailed: '操作没有成功，请稍后重试。',
      unsupportedOs: '当前 macOS 版本低于 12.3，无法使用屏幕录制。请升级系统后再试。',
      footNote: '能力说明：屏幕录制需要 macOS 12.3 及以上；系统声音需要 macOS 13 及以上；MP4 内含 H.264 视频与 AAC 音频（48 kHz 双声道）。',
      modeShortFull: '全屏',
      modeShortArea: '区域',
      qualityShortHigh: '高画质',
      qualityShortStandard: '标准'
    },
    en: {
      kicker: 'Screen Recording',
      title: 'Screen Recording',
      subtitle: 'Record the full screen or a selected area as a high-quality H.264 MP4, with optional system audio, microphone and cursor. Once recording starts you can leave this page or close the main window; the floating control bar at the top of the screen keeps the timer and controls running.',
      stateIdle: 'Idle',
      stateSelecting: 'Selecting area',
      statePreparing: 'Preparing',
      stateCountdown: 'Countdown',
      stateRecording: 'Recording',
      statePaused: 'Paused',
      stateFinishing: 'Saving',
      stateUnknown: 'Unknown',
      errorTitle: 'Recording did not start or was interrupted',
      dismiss: 'Dismiss',
      openSettings: 'Open System Settings',
      permGoScreen: 'Screen Recording not granted · Open System Settings', permGoMic: 'Microphone not granted · Open System Settings',
      permOpenAllow: 'Open System Settings to Allow', permRecheck: 'Check Again', permChecked: 'Permissions checked', permCheckFail: 'Could not check permissions',
      cardSettings: 'Recording settings',
      cardSettingsSub: 'Your settings are remembered for next time and cannot be changed while recording.',
      mode: 'Mode',
      modeFull: 'Full screen',
      modeArea: 'Area',
      modeFullHint: 'Records the whole selected display, including the desktop and Dock.',
      modeAreaHint: 'Drag to select any rectangular area on a screen. The selection maps precisely in point coordinates, so Retina screens stay crisp.',
      screen: 'Display',
      screenHint: 'With multiple displays, choose which one to record. Full screen defaults to the main display.',
      mainScreenSuffix: ' (main)',
      areaLabel: 'Recording area',
      areaUnset: 'No area selected yet; you can also pick one when starting',
      areaSelectedPrefix: 'Selected: ',
      areaSelectBtn: 'Select area',
      areaReselectBtn: 'Select again',
      areaHint: 'Click, then drag on the screen; press Esc to cancel. If no area is preselected, Start recording will ask you to select one first.',
      pointsUnit: 'pt',
      captureLabel: 'Video and audio',
      optAudio: 'System audio',
      optAudioOn: 'Records audio playing on this Mac (macOS 13 or later), excluding the app’s own sounds.',
      optAudioUnsupported: 'This system is older than macOS 13, so system audio cannot be recorded; video and microphone are unaffected.',
      optMic: 'Microphone',
      optMicDesc: 'Records your voice and muxes it into the MP4 as a separate track.',
      optMicDenied: 'Microphone permission was denied. Allow it in System Settings → Privacy & Security → Microphone.',
      optMicUndetermined: 'macOS asks for microphone permission the first time you enable it and start recording.',
      optCursor: 'Show mouse cursor',
      optCursorOn: 'The mouse pointer is included and recorded, including movement and dragging.',
      quality: 'Quality',
      qualityHigh: 'High',
      qualityStandard: 'Standard',
      qualityHighDesc: 'Native Retina pixels (2x), up to 20 Mbps — best for demos and tutorials.',
      qualityStandardDesc: 'Logical 1x resolution, up to 8 Mbps — smaller files.',
      countdown: 'Start countdown',
      countdownOff: 'No countdown, start now',
      countdown3: '3 seconds',
      countdown5: '5 seconds',
      countdown10: '10 seconds',
      saveTo: 'Save location',
      saveHint: 'Saved automatically as Recording-YYYYMMDD-HHmmss.mp4 and listed under Recent recordings; a numeric suffix is added on name clashes.',
      start: 'Start recording',
      startPreparing: 'Preparing recording…',
      startAreaPicking: 'Select an area on the screen first…',
      startHint: 'The first use asks for Screen Recording permission. If access is still reported as missing after granting, reopen the app.',
      cancel: 'Cancel',
      pause: 'Pause',
      resume: 'Resume',
      stop: 'Stop and save',
      stopping: 'Saving…',
      timerTitle: 'Recording status',
      timerSub: 'You may leave this page or close the main window while recording; the floating control bar at the top of the screen can pause, resume and stop.',
      currentInfo: 'This recording',
      savedBadge: 'Saved',
      savedMetaJoin: ' · ',
      play: 'Play',
      reveal: 'Show in Finder',
      savedWarnPrefix: 'Note: ',
      statusSelectingNote: 'Drag on the screen to select the recording area, or press Esc to cancel.',
      statusPreparingNote: 'Acquiring screen content and preparing the encoder…',
      statusCountdownBefore: 'Countdown: ',
      statusCountdownAfter: ' seconds until recording starts…',
      statusPausedNote: 'Paused. The timer is stopped; resuming continues into the same file.',
      statusSavingNote: 'Writing the recording and finishing the MP4, please wait…',
      secondsUnit: 's',
      cardPermission: 'Permissions',
      permNote: 'Screen Recording and Microphone are controlled by macOS privacy permissions and requested only when needed. Nothing is recorded or uploaded in the background.',
      permScreen: 'Screen Recording',
      permScreenDesc: 'Used to capture the screen (ScreenCaptureKit). macOS shows the authorization prompt on first use.',
      permMic: 'Microphone',
      permMicDesc: 'Used only when Microphone is on and recording starts; it is not held in the background.',
      permOn: 'Authorized',
      permOff: 'Not authorized',
      permDenied: 'Denied',
      permUndetermined: 'Not requested',
      permRestricted: 'Restricted',
      cardHistory: 'Recent recordings',
      historySub: 'Kept locally only, up to 200 entries. Deleting moves files to the Trash.',
      refresh: 'Refresh',
      openFolder: 'Open recordings folder',
      historyEmptyTitle: 'No recordings yet',
      historyEmpty: 'Click Start recording to capture your first screen. Saved files appear here automatically and can be played, shown in Finder or deleted.',
      historyLoading: 'Reading recordings…',
      delete: 'Delete',
      deleteTitle: 'Delete recording',
      deleteOk: 'Move to Trash',
      deleteMsgPrefix: 'Move this recording to the Trash?\n',
      savedToast: 'Recording saved',
      settingsSaveFail: 'Could not save settings; reverted to the last saved values',
      openFailed: 'The action did not succeed. Please try again.',
      unsupportedOs: 'Screen recording requires macOS 12.3 or later. Please update macOS and try again.',
      footNote: 'Capabilities: screen recording needs macOS 12.3+; system audio needs macOS 13+; the MP4 holds H.264 video and AAC audio (48 kHz stereo).',
      modeShortFull: 'Full screen',
      modeShortArea: 'Area',
      qualityShortHigh: 'High',
      qualityShortStandard: 'Standard'
    }
  };

  var TEMPLATE = [
    '<div class="rec-root">',
    '  <section class="rec-hero">',
    '    <div class="rec-hero-main">',
    '      <div class="rec-kicker" data-i18n="kicker"></div>',
    '      <h2 data-i18n="title"></h2>',
    '      <p data-i18n="subtitle"></p>',
    '    </div>',
    '    <div class="rec-state" data-state><i class="rec-state-dot"></i><span data-state-text></span></div>',
    '  </section>',
    '  <div class="rec-error" data-error hidden>',
    '    <div class="rec-error-main">',
    '      <div class="rec-error-title" data-i18n="errorTitle"></div>',
    '      <div class="rec-error-text" data-error-text></div>',
    '    </div>',
    '    <div class="rec-error-actions">',
    '      <button type="button" class="rec-btn rec-btn-amber" data-error-settings hidden></button>',
    '      <button type="button" class="rec-btn rec-btn-ghost" data-error-dismiss data-i18n="dismiss"></button>',
    '    </div>',
    '  </div>',
    '  <div class="rec-grid">',
    '    <section class="rec-card rec-card-settings">',
    '      <div class="rec-card-head">',
    '        <h3 data-i18n="cardSettings"></h3>',
    '        <p data-i18n="cardSettingsSub"></p>',
    '      </div>',
    '      <div class="rec-field">',
    '        <div class="rec-field-label" data-i18n="mode"></div>',
    '        <div class="rec-seg" data-seg="mode" role="group">',
    '          <button type="button" data-val="full" data-i18n="modeFull"></button>',
    '          <button type="button" data-val="area" data-i18n="modeArea"></button>',
    '        </div>',
    '        <div class="rec-hint" data-mode-hint></div>',
    '      </div>',
    '      <div class="rec-field" data-screen-field>',
    '        <div class="rec-field-label" data-i18n="screen"></div>',
    '        <select class="rec-select" data-screen-select></select>',
    '        <div class="rec-hint" data-i18n="screenHint"></div>',
    '      </div>',
    '      <div class="rec-field" data-area-field hidden>',
    '        <div class="rec-field-label" data-i18n="areaLabel"></div>',
    '        <div class="rec-area">',
    '          <div class="rec-area-text" data-area-text></div>',
    '          <button type="button" class="rec-btn rec-btn-soft rec-btn-sm" data-select-area></button>',
    '        </div>',
    '        <div class="rec-hint" data-i18n="areaHint"></div>',
    '      </div>',
    '      <div class="rec-field">',
    '        <div class="rec-field-label" data-i18n="captureLabel"></div>',
    '        <div class="rec-switches">',
    '          <div class="rec-switch-row">',
    '            <div class="rec-switch-text"><div class="rec-switch-name" data-i18n="optAudio"></div><div class="rec-switch-desc" data-audio-desc></div></div>',
    '            <button type="button" class="rec-toggle" role="switch" aria-checked="false" data-toggle="systemAudio"><span class="rec-toggle-knob"></span></button>',
    '          </div>',
    '          <div class="rec-switch-row">',
    '            <div class="rec-switch-text"><div class="rec-switch-name" data-i18n="optMic"></div><div class="rec-switch-desc" data-mic-desc></div></div>',
    '            <button type="button" class="rec-toggle" role="switch" aria-checked="false" data-toggle="microphone"><span class="rec-toggle-knob"></span></button>',
    '          </div>',
    '          <div class="rec-switch-row">',
    '            <div class="rec-switch-text"><div class="rec-switch-name" data-i18n="optCursor"></div><div class="rec-switch-desc" data-cursor-desc></div></div>',
    '            <button type="button" class="rec-toggle" role="switch" aria-checked="false" data-toggle="showCursor"><span class="rec-toggle-knob"></span></button>',
    '          </div>',
    '        </div>',
    '      </div>',
    '      <div class="rec-field">',
    '        <div class="rec-field-label" data-i18n="quality"></div>',
    '        <div class="rec-seg" data-seg="quality" role="group">',
    '          <button type="button" data-val="high" data-i18n="qualityHigh"></button>',
    '          <button type="button" data-val="standard" data-i18n="qualityStandard"></button>',
    '        </div>',
    '        <div class="rec-hint" data-quality-hint></div>',
    '      </div>',
    '      <div class="rec-field">',
    '        <div class="rec-field-label" data-i18n="countdown"></div>',
    '        <select class="rec-select rec-select-sm" data-countdown-select>',
    '          <option value="0" data-i18n="countdownOff"></option>',
    '          <option value="3" data-i18n="countdown3"></option>',
    '          <option value="5" data-i18n="countdown5"></option>',
    '          <option value="10" data-i18n="countdown10"></option>',
    '        </select>',
    '      </div>',
    '      <div class="rec-field">',
    '        <div class="rec-field-label" data-i18n="saveTo"></div>',
    '        <div class="rec-save">',
    '          <code class="rec-path" data-dir>~/Movies/流光拾账录屏/</code>',
    '        </div>',
    '        <div class="rec-hint" data-i18n="saveHint"></div>',
    '      </div>',
    '    </section>',
    '    <section class="rec-card rec-card-status">',
    '      <div class="rec-card-head">',
    '        <h3 data-i18n="timerTitle"></h3>',
    '        <p data-i18n="timerSub"></p>',
    '      </div>',
    '      <div class="rec-actions rec-actions-top">',
    '        <button type="button" class="rec-btn rec-btn-primary rec-btn-lg" data-start data-i18n="start"></button>',
    '      </div>',
    '      <div class="rec-hint rec-hint-strong" data-i18n="startHint"></div>',
    '      <div class="rec-timer-wrap">',
    '        <div class="rec-timer" data-timer>00:00</div>',
    '        <div class="rec-timer-state" data-timer-state></div>',
    '      </div>',
    '      <div class="rec-controls">',
    '        <button type="button" class="rec-btn rec-btn-soft rec-btn-lg" data-pause data-i18n="pause"></button>',
    '        <button type="button" class="rec-btn rec-btn-danger rec-btn-lg" data-stop data-i18n="stop"></button>',
    '        <button type="button" class="rec-btn rec-btn-ghost rec-btn-lg" data-cancel data-i18n="cancel" hidden></button>',
    '      </div>',
    '      <div class="rec-status-note" data-status-note hidden></div>',
    '      <div class="rec-current" data-current hidden>',
    '        <div class="rec-current-label" data-i18n="currentInfo"></div>',
    '        <div class="rec-current-info" data-current-info></div>',
    '        <div class="rec-current-path" data-current-path></div>',
    '      </div>',
    '      <div class="rec-saved" data-saved hidden>',
    '        <div class="rec-saved-head"><span class="rec-badge" data-i18n="savedBadge"></span><span class="rec-saved-name" data-saved-name></span></div>',
    '        <div class="rec-saved-meta" data-saved-meta></div>',
    '        <div class="rec-saved-warn" data-saved-warn hidden></div>',
    '        <div class="rec-saved-actions">',
    '          <button type="button" class="rec-btn rec-btn-soft rec-btn-sm" data-saved-play data-i18n="play"></button>',
    '          <button type="button" class="rec-btn rec-btn-ghost rec-btn-sm" data-saved-reveal data-i18n="reveal"></button>',
    '        </div>',
    '      </div>',
    '    </section>',
    '  </div>',
    '  <section class="rec-card rec-card-perm">',
    '    <div class="rec-card-head"><h3 data-i18n="cardPermission"></h3><p data-i18n="permNote"></p></div>',
    '    <div class="rec-perm-grid">',
    '      <div class="rec-perm-item">',
    '        <div class="rec-perm-top"><span class="rec-perm-name" data-i18n="permScreen"></span><span class="rec-pill" data-perm-screen-pill></span></div>',
    '        <div class="rec-perm-desc" data-i18n="permScreenDesc"></div>',
    '      </div>',
    '      <div class="rec-perm-item">',
    '        <div class="rec-perm-top"><span class="rec-perm-name" data-i18n="permMic"></span><span class="rec-pill" data-perm-mic-pill></span></div>',
    '        <div class="rec-perm-desc" data-i18n="permMicDesc"></div>',
    '      </div>',
    '    </div>',
    '    <div class="rec-perm-actions">',
    '      <button type="button" class="rec-btn rec-btn-primary rec-btn-sm" id="recPermMainBtn" data-open-perm="screen" data-i18n="permOpenAllow" hidden></button>',
    '      <button type="button" class="rec-btn rec-btn-ghost rec-btn-sm" id="recPermRefreshBtn" data-i18n="permRecheck"></button>',
    '    </div>',
    '  </section>',
    '  <section class="rec-card rec-card-history">',
    '    <div class="rec-card-head rec-head-row">',
    '      <div><h3 data-i18n="cardHistory"></h3><p data-i18n="historySub"></p></div>',
    '      <div class="rec-head-actions">',
    '        <button type="button" class="rec-btn rec-btn-ghost rec-btn-sm" data-refresh-history data-i18n="refresh"></button>',
    '        <button type="button" class="rec-btn rec-btn-ghost rec-btn-sm" data-open-folder data-i18n="openFolder"></button>',
    '      </div>',
    '    </div>',
    '    <div class="rec-history" data-history></div>',
    '    <div class="rec-loading" data-history-loading hidden><span class="rec-spinner" aria-hidden="true"></span><span data-i18n="historyLoading">正在读取录屏记录…</span></div>',
    '    <div class="rec-empty" data-history-empty hidden>',
    '      <div class="rec-empty-title" data-i18n="historyEmptyTitle"></div>',
    '      <div class="rec-empty-desc" data-i18n="historyEmpty"></div>',
    '    </div>',
    '  </section>',
    '  <div class="rec-foot" data-i18n="footNote"></div>',
    '</div>'
  ].join('\n');

  var ACTIVE_PHASES = { selecting: 1, preparing: 1, countdown: 1, recording: 1, paused: 1, finishing: 1 };
  var ALLOWED_COUNTDOWNS = [0, 3, 5, 10];

  var state = {
    root: null,
    api: null,
    lang: 'zh',
    nodes: {},
    visible: false,
    status: null,
    entries: [],
    dir: '',
    settingsLoaded: false,
    savedOptions: null,
    options: { mode: 'full', systemAudio: false, microphone: false, quality: 'high', countdown: 3, showCursor: true },
    screenId: null,
    screensSig: '',
    area: null,
    pendingOp: '',
    errorMsg: '',
    errorPerm: '',
    serverError: '',
    lastResult: null,
    prevPhase: 'idle',
    toastShownResultAt: 0,
    dismissedError: '',
    pollTimer: null,
    pollInFlight: false,
    historySig: '',
    hotkeys: {},
    historyLoaded: false,
    historyLoading: false,
    historyShowLoading: false,
    historyError: false,
    historyLoadSeq: 0,
    historyDelayTimer: null,
    bound: false
  };

  function t(key) {
    var table = DICT[state.lang] || DICT.zh;
    if (Object.prototype.hasOwnProperty.call(table, key)) return table[key];
    return DICT.zh[key] != null ? DICT.zh[key] : key;
  }

  function langOf(a) {
    var v = a && a.lang;
    if (typeof v === 'function') {
      try { v = v(); } catch (e) { v = ''; }
    }
    return String(v || '').toLowerCase().indexOf('en') === 0 ? 'en' : 'zh';
  }

  function phaseOf() {
    if (state.status && state.status.phase) return String(state.status.phase);
    return state.status && state.status.recording ? 'recording' : 'idle';
  }

  function isLocked() {
    var ph = phaseOf();
    return !!state.pendingOp || (!!ph && ph !== 'idle');
  }

  function pad2(n) { return n < 10 ? '0' + n : '' + n; }

  function fmtDur(sec) {
    var total = Math.max(0, Math.floor(Number(sec) || 0));
    var h = Math.floor(total / 3600);
    var m = Math.floor((total % 3600) / 60);
    var s = total % 60;
    if (h > 0) return h + ':' + pad2(m) + ':' + pad2(s);
    return pad2(m) + ':' + pad2(s);
  }

  function fmtSize(bytes) {
    var n = Number(bytes) || 0;
    if (n < 0) n = 0;
    if (n < 1024) return Math.round(n) + ' B';
    var units = ['KB', 'MB', 'GB', 'TB'];
    var v = n / 1024, i = 0;
    while (v >= 1024 && i < units.length - 1) { v /= 1024; i++; }
    var num = v >= 100 ? String(Math.round(v)) : v >= 10 ? (Math.round(v * 10) / 10).toFixed(1) : v.toFixed(2);
    return num + ' ' + units[i];
  }

  function fmtDate(epochSec) {
    var ms = (Number(epochSec) || 0) * 1000;
    if (!ms) return '—';
    var d = new Date(ms);
    if (isNaN(d.getTime())) return '—';
    return d.getFullYear() + '-' + pad2(d.getMonth() + 1) + '-' + pad2(d.getDate()) + ' ' + pad2(d.getHours()) + ':' + pad2(d.getMinutes()) + ':' + pad2(d.getSeconds());
  }

  function normCountdown(cd) {
    var n = Math.round(Number(cd));
    if (!isFinite(n)) return 3;
    n = Math.max(0, Math.min(10, n));
    var best = ALLOWED_COUNTDOWNS[0];
    for (var i = 0; i < ALLOWED_COUNTDOWNS.length; i++) {
      if (Math.abs(ALLOWED_COUNTDOWNS[i] - n) < Math.abs(best - n)) best = ALLOWED_COUNTDOWNS[i];
    }
    return best;
  }

  function modeShort(m) { return m === 'area' ? t('modeShortArea') : t('modeShortFull'); }
  function qualityShort(q) { return q === 'standard' ? t('qualityShortStandard') : t('qualityShortHigh'); }

  /* tbCall 在回复 ok:false 时会以「回复对象」reject；把各种失败形态统一成 {ok:false, code, msg}，保留后端给的可读提示与错误码 */
  function failOf(e) {
    if (e && typeof e === 'object') {
      if (e.ok === false || typeof e.code === 'string' || typeof e.msg === 'string') {
        return { ok: false, code: e.code || '', msg: e.msg || e.error || e.message || '' };
      }
      if (e.message) return { ok: false, code: '', msg: String(e.message) };
    }
    return { ok: false, code: '', msg: typeof e === 'string' ? e : '' };
  }

  function el(tag, cls, text) {
    var n = document.createElement(tag);
    if (cls) n.className = cls;
    if (text != null) n.textContent = text;
    return n;
  }

  // ---------- DOM 缓存与 i18n ----------

  function cacheNodes() {
    var r = state.root;
    var n = state.nodes;
    n.stateChip = r.querySelector('[data-state]');
    n.stateText = r.querySelector('[data-state-text]');
    n.errorBox = r.querySelector('[data-error]');
    n.errorText = r.querySelector('[data-error-text]');
    n.errorSettings = r.querySelector('[data-error-settings]');
    n.modeSeg = r.querySelector('[data-seg="mode"]');
    n.qualitySeg = r.querySelector('[data-seg="quality"]');
    n.modeHint = r.querySelector('[data-mode-hint]');
    n.qualityHint = r.querySelector('[data-quality-hint]');
    n.screenField = r.querySelector('[data-screen-field]');
    n.screenSelect = r.querySelector('[data-screen-select]');
    n.areaField = r.querySelector('[data-area-field]');
    n.areaText = r.querySelector('[data-area-text]');
    n.selectAreaBtn = r.querySelector('[data-select-area]');
    n.audioDesc = r.querySelector('[data-audio-desc]');
    n.micDesc = r.querySelector('[data-mic-desc]');
    n.cursorDesc = r.querySelector('[data-cursor-desc]');
    n.countdownSelect = r.querySelector('[data-countdown-select]');
    n.dir = r.querySelector('[data-dir]');
    n.startBtn = r.querySelector('[data-start]');
    n.timer = r.querySelector('[data-timer]');
    n.timerState = r.querySelector('[data-timer-state]');
    n.pauseBtn = r.querySelector('[data-pause]');
    n.stopBtn = r.querySelector('[data-stop]');
    n.cancelBtn = r.querySelector('[data-cancel]');
    n.statusNote = r.querySelector('[data-status-note]');
    n.currentBox = r.querySelector('[data-current]');
    n.currentInfo = r.querySelector('[data-current-info]');
    n.currentPath = r.querySelector('[data-current-path]');
    n.savedBox = r.querySelector('[data-saved]');
    n.savedName = r.querySelector('[data-saved-name]');
    n.savedMeta = r.querySelector('[data-saved-meta]');
    n.savedWarn = r.querySelector('[data-saved-warn]');
    n.savedPlay = r.querySelector('[data-saved-play]');
    n.savedReveal = r.querySelector('[data-saved-reveal]');
    n.permScreenPill = r.querySelector('[data-perm-screen-pill]');
    n.permMicPill = r.querySelector('[data-perm-mic-pill]');
    n.permGo = null; // 旧顶部快捷按钮已收进权限卡（收敛为一主一次）
    n.permMain = r.querySelector('#recPermMainBtn');
    n.permRefresh = r.querySelector('#recPermRefreshBtn');
    n.history = r.querySelector('[data-history]');
    n.historyEmpty = r.querySelector('[data-history-empty]');
    n.historyLoading = r.querySelector('[data-history-loading]');
  }

  // H-17：副标题里的录屏快捷键从 hotkeys.get 取当前键位（不写死 ⌥R）
  function loadHotkeys() {
    try {
      if (!state.api || typeof state.api.call !== 'function') return;
      state.api.call('hotkeys.get', {}).then(function (r) {
        if (r && r.ok !== false && Array.isArray(r.items)) {
          r.items.forEach(function (it) { if (it && it.id && it.label) state.hotkeys[it.id] = it.label; });
          applyLang();
        }
      }).catch(function () {});
    } catch (e) {}
  }
  function applyLang() {
    state.lang = typeof arguments[0] === 'string' ? (arguments[0].toLowerCase().indexOf('en') === 0 ? 'en' : 'zh') : langOf(state.api);
    if (!state.root) return;
    var els = state.root.querySelectorAll('[data-i18n]');
    for (var i = 0; i < els.length; i++) {
      var k = els[i].getAttribute('data-i18n');
      if (k) els[i].textContent = t(k);
    }
    var subEl = state.root.querySelector('[data-i18n="subtitle"]');
    if (subEl) subEl.textContent = (subEl.textContent || '').replace('⌥R', state.hotkeys['recorder'] || '⌥R');
    // 录屏页的三个开关与两个下拉旁边只有可见文字，没有 label 关联：
    // 给控件本身补 aria-label（随界面语言更新），读屏才知道这个开关/下拉是什么。
    var recToggleKeys = { systemAudio: 'optAudio', microphone: 'optMic', showCursor: 'optCursor' };
    var recTg = state.root.querySelectorAll('[data-toggle]');
    for (var rt = 0; rt < recTg.length; rt++) {
      var rk = recToggleKeys[recTg[rt].getAttribute('data-toggle')];
      if (rk) recTg[rt].setAttribute('aria-label', t(rk));
    }
    var recScreen = state.root.querySelector('[data-screen-select]');
    if (recScreen) recScreen.setAttribute('aria-label', t('screen'));
    var recCount = state.root.querySelector('[data-countdown-select]');
    if (recCount) recCount.setAttribute('aria-label', t('countdown'));
    state.screensSig = '';
    state.historySig = '';
    renderAll();
  }

  // ---------- 轮询 ----------

  function startPolling() {
    stopPolling();
    state.pollTimer = window.setInterval(poll, 600);
  }

  function stopPolling() {
    if (state.pollTimer) {
      window.clearInterval(state.pollTimer);
      state.pollTimer = null;
    }
  }

  async function poll() {
    if (!state.visible || state.pollInFlight) return;
    state.pollInFlight = true;
    try {
      var r = await state.api.call('recorder.status', {});
      if (r && r.ok !== false) applyStatus(r);
    } catch (e) {
      /* 单次读取失败忽略，下一次轮询重试 */
    } finally {
      state.pollInFlight = false;
    }
  }

  // ---------- 数据读取 ----------

  function applyStatus(r) {
    var prev = state.prevPhase;
    var phase = r.phase || (r.recording ? 'recording' : 'idle');
    state.status = r;
    if (!state.settingsLoaded && r.settings) applySettingsFrom(r.settings);
    if (r.dir) state.dir = r.dir;
    if (r.lastResult && r.lastResult.path) state.lastResult = r.lastResult;
    else if (phase === 'recording' || phase === 'paused') state.lastResult = null;
    /* 后端在「已保存但有告警」时会把告警同时写进 error 与 lastResult.warning：
       这里不把同一条告警再显示成红色错误横幅（保存卡片里已有黄色告警）。 */
    var lw = (r.lastResult && r.lastResult.warning) || '';
    state.serverError = r.error && r.error !== lw ? String(r.error) : '';
    if (!state.serverError) state.dismissedError = '';
    updateScreens(r);
    if (ACTIVE_PHASES[prev] && phase === 'idle') {
      refreshHistory(false);
      var lr = r.lastResult;
      if (lr && lr.path && lr.at && lr.at !== state.toastShownResultAt) {
        state.toastShownResultAt = lr.at;
        state.api.toast(lr.warning ? (t('savedToast') + ' — ' + lr.warning) : t('savedToast'), !!lr.warning);
      }
    }
    state.prevPhase = phase;
    renderAll();
  }

  // 返回 {ok,msg}：调用方（重新检测按钮）据此区分成功/失败，不能把失败报成功。
  async function refreshStatus() {
    try {
      var r = await state.api.call('recorder.status', {});
      if (r && r.ok !== false) { applyStatus(r); return { ok: true }; }
      return { ok: false, msg: (r && (r.msg || r.error)) || '' };
    } catch (e) {
      return { ok: false, msg: (e && (e.msg || e.error || e.message)) || '' };
    }
  }

  var recPermTimer = 0;
  function scheduleRecPermRecheck() {
    if (!state.root || !document.body.contains(state.root)) return;
    if (recPermTimer) clearTimeout(recPermTimer);
    recPermTimer = setTimeout(function () {
      recPermTimer = 0;
      if (!state.root || !document.body.contains(state.root)) return;
      refreshStatus();
      refreshHistory(false);
    }, 250);
  }

  async function refreshHistory(applySettings) {
    // REC-02：首次读取完成前不闪「还没有录屏记录」；>400ms 才显示「正在读取录屏记录…」；
    // 读取完成（成功或失败）后显示列表或真正空态。后续刷新不显示 loading、不隐藏已有列表。
    var firstLoad = !state.historyLoaded;
    var seq = ++state.historyLoadSeq;
    if (firstLoad) {
      state.historyLoading = true;
      if (state.historyDelayTimer) { window.clearTimeout(state.historyDelayTimer); state.historyDelayTimer = null; }
      if (!state.historyShowLoading) {
        state.historyDelayTimer = window.setTimeout(function () {
          state.historyDelayTimer = null;
          if (state.historyLoading && !state.historyLoaded && state.historyLoadSeq === seq) {
            state.historyShowLoading = true;
            renderAll();
          }
        }, 400);
      }
      renderAll();
    }
    var r;
    try {
      r = await state.api.call('recorder.history', {});
    } catch (e) {
      r = failOf(e);
    }
    if (seq !== state.historyLoadSeq) return;  // 过期读取不覆盖新状态
    if (state.historyDelayTimer) { window.clearTimeout(state.historyDelayTimer); state.historyDelayTimer = null; }
    state.historyLoading = false;
    state.historyShowLoading = false;
    state.historyLoaded = true;
    if (!r || r.ok === false) {
      state.historyError = true;
      if (r && r.msg) showError(r.msg, '');
      state.historySig = '';
      renderAll();
      return;
    }
    state.historyError = false;
    state.entries = Array.isArray(r.entries) ? r.entries : [];
    if (r.dir) state.dir = r.dir;
    if (applySettings && r.settings) applySettingsFrom(r.settings);
    state.historySig = '';
    renderAll();
  }

  function applySettingsFrom(s) {
    if (!s || typeof s !== 'object') return;
    state.settingsLoaded = true;
    if (s.mode === 'area' || s.mode === 'full') state.options.mode = s.mode;
    if (s.quality === 'standard' || s.quality === 'high') state.options.quality = s.quality;
    state.options.systemAudio = !!s.systemAudio;
    state.options.microphone = !!s.microphone;
    state.options.showCursor = s.showCursor !== false;
    state.options.countdown = normCountdown(s.countdown != null ? s.countdown : 3);
    var st = state.status || {};
    if (st.systemAudioSupported === false) state.options.systemAudio = false;
    state.savedOptions = optionsSnapshot();
    renderAll();
  }

  function updateScreens(r) {
    var sel = state.nodes.screenSelect;
    if (!sel) return;
    var screens = Array.isArray(r.screens) ? r.screens : [];
    var sig = '';
    for (var i = 0; i < screens.length; i++) {
      sig += screens[i].id + ':' + (screens[i].name || '') + ':' + screens[i].width + 'x' + screens[i].height + ':' + (screens[i].main ? '1' : '0') + '|';
    }
    if (state.screensSig !== sig) {
      state.screensSig = sig;
      while (sel.firstChild) sel.removeChild(sel.firstChild);
      for (var j = 0; j < screens.length; j++) {
        var s = screens[j];
        var o = document.createElement('option');
        o.value = String(s.id);
        var label = s.name || ('Display ' + s.id);
        if (s.main) label += t('mainScreenSuffix');
        label += ' · ' + s.width + '×' + s.height;
        if (s.scale && s.scale > 1.01) label += ' @' + s.scale + 'x';
        o.textContent = label;
        sel.appendChild(o);
      }
      var found = false;
      for (var k = 0; k < screens.length; k++) {
        if (Number(screens[k].id) === Number(state.screenId)) { found = true; break; }
      }
      if (!found) {
        var m = null;
        for (var q = 0; q < screens.length; q++) { if (screens[q].main) { m = screens[q]; break; } }
        if (!m) m = screens[0] || null;
        state.screenId = m ? m.id : null;
      }
    }
    if (state.screenId != null) sel.value = String(state.screenId);
    sel.disabled = isLocked();
  }

  // ---------- 渲染 ----------

  function stateKey(phase) {
    switch (phase) {
      case 'selecting': return 'stateSelecting';
      case 'preparing': return 'statePreparing';
      case 'countdown': return 'stateCountdown';
      case 'recording': return 'stateRecording';
      case 'paused': return 'statePaused';
      case 'finishing': return 'stateFinishing';
      case 'idle': return 'stateIdle';
      default: return 'stateUnknown';
    }
  }

  function syncControls() {
    var n = state.nodes;
    if (!n.startBtn) return;
    var o = state.options;
    var st = state.status || {};
    var phase = phaseOf();
    var locked = isLocked();

    // 分段按钮
    var modeBtns = n.modeSeg ? n.modeSeg.querySelectorAll('button[data-val]') : [];
    for (var i = 0; i < modeBtns.length; i++) {
      var on = modeBtns[i].getAttribute('data-val') === o.mode;
      modeBtns[i].classList.toggle('on', on);
      modeBtns[i].setAttribute('aria-pressed', on ? 'true' : 'false');
      modeBtns[i].disabled = locked;
    }
    var qBtns = n.qualitySeg ? n.qualitySeg.querySelectorAll('button[data-val]') : [];
    for (var j = 0; j < qBtns.length; j++) {
      var qon = qBtns[j].getAttribute('data-val') === o.quality;
      qBtns[j].classList.toggle('on', qon);
      qBtns[j].setAttribute('aria-pressed', qon ? 'true' : 'false');
      qBtns[j].disabled = locked;
    }

    // 开关
    var toggles = state.root.querySelectorAll('[data-toggle]');
    for (var k = 0; k < toggles.length; k++) {
      var key = toggles[k].getAttribute('data-toggle');
      var val = !!o[key];
      var dis = locked;
      if (key === 'systemAudio' && st.systemAudioSupported === false) { val = false; dis = true; }
      toggles[k].setAttribute('aria-checked', val ? 'true' : 'false');
      toggles[k].classList.toggle('on', val);
      toggles[k].disabled = dis;
    }

    // 屏显 / 区域
    if (n.screenField) n.screenField.hidden = o.mode === 'area';
    if (n.areaField) n.areaField.hidden = o.mode !== 'area';
    if (n.screenSelect) n.screenSelect.disabled = locked;
    if (n.modeHint) n.modeHint.textContent = o.mode === 'area' ? t('modeAreaHint') : t('modeFullHint');
    if (n.qualityHint) n.qualityHint.textContent = o.quality === 'standard' ? t('qualityStandardDesc') : t('qualityHighDesc');
    if (n.audioDesc) n.audioDesc.textContent = st.systemAudioSupported === false ? t('optAudioUnsupported') : t('optAudioOn');
    if (n.micDesc) {
      var ms = st.microphoneStatus;
      if (ms === 'denied' || ms === 'restricted') n.micDesc.textContent = t('optMicDenied');
      else if (ms === 'notDetermined') n.micDesc.textContent = t('optMicUndetermined');
      else n.micDesc.textContent = t('optMicDesc');
    }
    if (n.cursorDesc) n.cursorDesc.textContent = t('optCursorOn');
    if (n.countdownSelect) {
      n.countdownSelect.value = String(normCountdown(o.countdown));
      n.countdownSelect.disabled = locked;
    }
    if (n.areaText) {
      if (state.area) {
        n.areaText.textContent = t('areaSelectedPrefix') + (state.area.screen || '') + ' · ' + Math.round(state.area.width) + ' × ' + Math.round(state.area.height) + ' ' + t('pointsUnit');
        n.areaText.classList.add('is-set');
      } else {
        n.areaText.textContent = t('areaUnset');
        n.areaText.classList.remove('is-set');
      }
    }
    if (n.selectAreaBtn) {
      n.selectAreaBtn.textContent = state.area ? t('areaReselectBtn') : t('areaSelectBtn');
      n.selectAreaBtn.disabled = locked;
    }

    // 开始 / 取消 / 暂停 / 停止
    var canRecord = st.canRecord !== false;
    var startDisabled = locked || !canRecord;
    n.startBtn.disabled = startDisabled;
    n.startBtn.textContent = state.pendingOp === 'start' ? t('startPreparing') : state.pendingOp === 'select' ? t('startAreaPicking') : t('start');

    var pauseVisible = phase === 'recording' || phase === 'paused';
    if (n.pauseBtn) {
      n.pauseBtn.hidden = !pauseVisible;
      n.pauseBtn.textContent = phase === 'paused' ? t('resume') : t('pause');
      n.pauseBtn.disabled = state.pendingOp === 'stop' || state.pendingOp === 'cancel' || state.pendingOp === 'pause';
    }
    var stopVisible = phase === 'recording' || phase === 'paused' || phase === 'preparing' || phase === 'finishing';
    if (n.stopBtn) {
      n.stopBtn.hidden = !stopVisible;
      n.stopBtn.textContent = state.pendingOp === 'stop' ? t('stopping') : t('stop');
      n.stopBtn.disabled = !(phase === 'recording' || phase === 'paused') || !!state.pendingOp;
    }
    var cancelVisible = state.pendingOp === 'start' || state.pendingOp === 'select' || phase === 'selecting' || phase === 'preparing' || phase === 'countdown';
    if (n.cancelBtn) {
      n.cancelBtn.hidden = !cancelVisible;
      n.cancelBtn.disabled = state.pendingOp === 'cancel' || state.pendingOp === 'stop';
    }
  }

  function renderAll() {
    if (!state.root) return;
    var n = state.nodes;
    var st = state.status || {};
    var phase = phaseOf();
    var phaseKey = stateKey(phase);

    // 顶部状态
    if (n.stateText) n.stateText.textContent = t(phaseKey);
    if (n.stateChip) {
      n.stateChip.classList.remove('is-idle', 'is-live', 'is-paused', 'is-warn', 'is-busy');
      var cls = 'is-idle';
      if (phase === 'recording') cls = 'is-live';
      else if (phase === 'paused') cls = 'is-paused';
      else if (phase === 'finishing') cls = 'is-busy';
      else if (phase === 'countdown' || phase === 'preparing' || phase === 'selecting') cls = 'is-warn';
      n.stateChip.classList.add(cls);
    }

    // 错误横幅
    var serverMsg = state.serverError && state.serverError !== state.dismissedError ? state.serverError : '';
    var msg = state.errorMsg || serverMsg;
    if (n.errorBox) {
      n.errorBox.hidden = !msg;
      if (n.errorText) n.errorText.textContent = msg || '';
      if (n.errorSettings) {
        var showPerm = !!state.errorPerm;
        n.errorSettings.hidden = !showPerm;
        n.errorSettings.textContent = t('openSettings');
      }
    }

    // 计时
    if (n.timer) {
      if (phase === 'countdown') {
        n.timer.textContent = String(Math.max(0, Number(st.countdown) || 0)) + t('secondsUnit');
      } else {
        n.timer.textContent = fmtDur(st.elapsed);
      }
      n.timer.classList.remove('is-live', 'is-paused', 'is-warn');
      if (phase === 'recording') n.timer.classList.add('is-live');
      else if (phase === 'paused') n.timer.classList.add('is-paused');
      else if (phase === 'countdown' || phase === 'preparing' || phase === 'selecting') n.timer.classList.add('is-warn');
    }
    if (n.timerState) n.timerState.textContent = t(phaseKey);

    // 状态说明
    if (n.statusNote) {
      var note = '';
      if (phase === 'selecting') note = t('statusSelectingNote');
      else if (phase === 'preparing') note = t('statusPreparingNote');
      else if (phase === 'countdown') note = t('statusCountdownBefore') + Math.max(0, Number(st.countdown) || 0) + t('statusCountdownAfter');
      else if (phase === 'paused') note = t('statusPausedNote');
      else if (phase === 'finishing') note = t('statusSavingNote');
      n.statusNote.hidden = !note;
      n.statusNote.textContent = note;
      n.statusNote.classList.toggle('is-warn', phase === 'paused' || phase === 'finishing' || phase === 'countdown');
    }

    // 本次录制信息
    var activeNow = phase === 'recording' || phase === 'paused' || phase === 'finishing';
    var cur = st.current;
    if (n.currentBox) {
      var showCur = activeNow && !!(cur || st.path);
      n.currentBox.hidden = !showCur;
      if (showCur) {
        var info = cur || {};
        var parts = [modeShort(info.mode || state.options.mode), qualityShort(info.quality || state.options.quality)];
        if (info.width && info.height) parts.push(info.width + '×' + info.height);
        if (info.screen) parts.push(String(info.screen));
        if (info.systemAudio) parts.push(t('optAudio'));
        if (info.microphone) parts.push(t('optMic'));
        if (n.currentInfo) n.currentInfo.textContent = parts.join(t('savedMetaJoin'));
        if (n.currentPath) n.currentPath.textContent = String(st.path || info.path || '');
      }
    }

    // 最近保存
    if (n.savedBox) {
      var lr = state.lastResult;
      if (!lr && state.entries.length) lr = state.entries[0];
      var showSaved = !activeNow && phase === 'idle' && !!(lr && lr.path);
      n.savedBox.hidden = !showSaved;
      if (showSaved) {
        if (n.savedName) n.savedName.textContent = lr.name || String(lr.path).split('/').pop() || '';
        var when = lr.at || lr.createdAt;
        var meta = fmtDur(lr.duration) + t('savedMetaJoin') + fmtSize(lr.size) + (when ? (t('savedMetaJoin') + fmtDate(when)) : '');
        if (n.savedMeta) n.savedMeta.textContent = meta;
        var warn = lr.warning || '';
        if (n.savedWarn) {
          n.savedWarn.hidden = !warn;
          n.savedWarn.textContent = warn ? (t('savedWarnPrefix') + warn) : '';
        }
        if (n.savedPlay) n.savedPlay.setAttribute('data-path', lr.path);
        if (n.savedReveal) n.savedReveal.setAttribute('data-path', lr.path);
      }
    }

    // 权限
    if (n.permScreenPill) {
      var ok = st.screenAuthorized === true;
      n.permScreenPill.textContent = ok ? t('permOn') : t('permOff');
      n.permScreenPill.className = 'rec-pill ' + (ok ? 'is-ok' : 'is-off');
    }
    if (n.permMicPill) {
      var ms = String(st.microphoneStatus || 'notDetermined');
      var txt = t('permUndetermined');
      var pcls = 'is-off';
      if (ms === 'authorized') { txt = t('permOn'); pcls = 'is-ok'; }
      else if (ms === 'denied') { txt = t('permDenied'); pcls = 'is-warn'; }
      else if (ms === 'restricted') { txt = t('permRestricted'); pcls = 'is-warn'; }
      n.permMicPill.textContent = txt;
      n.permMicPill.className = 'rec-pill ' + pcls;
    }
    // 权限卡收敛（P0-4）：缺屏幕录制→主按钮开屏幕设置；屏幕已授权但麦克风被拒→主按钮开麦克风设置；
    // 其余情况不显示主按钮（卡片本来也会收起）。另配「重新检测」。
    if (n.permMain) {
      var micNow = String(st.microphoneStatus || 'notDetermined');
      var goKind = st.screenAuthorized !== true ? 'screen'
        : ((micNow === 'denied' || micNow === 'restricted') ? 'microphone' : '');
      n.permMain.hidden = !goKind;
      if (goKind) n.permMain.setAttribute('data-open-perm', goKind);
    }
    // 屏幕录制已授权、且麦克风没有明确被拒时，权限卡收起来（状态看上方胶囊）；否则保留整卡
    var recRootEl = state.root ? state.root.querySelector('.rec-root') : null;
    if (recRootEl) {
      var micSt = String(st.microphoneStatus || 'notDetermined');
      recRootEl.classList.toggle('rec-perm-ok', st.screenAuthorized === true && micSt !== 'denied' && micSt !== 'restricted');
    }

    // 目录
    if (n.dir) n.dir.textContent = state.dir || '~/Movies/流光拾账录屏/';

    renderHistory();
    syncControls();
  }

  function renderHistory() {
    var n = state.nodes;
    var box = n.history;
    var empty = n.historyEmpty;
    var loading = n.historyLoading;
    if (!box) return;
    // 首次读取未完成：列表与空态都隐藏；只有超过 400ms 仍未完成才显示加载文案（避免闪一下空态/闪一下 loading）
    if (!state.historyLoaded) {
      box.hidden = true;
      if (empty) empty.hidden = true;
      if (loading) loading.hidden = !state.historyShowLoading;
      return;
    }
    if (loading) loading.hidden = true;
    var entries = state.entries || [];
    var sig = state.lang + '|' + entries.map(function (e) { return (e.id || '') + ':' + (e.path || '') + ':' + (e.size || '') + ':' + (e.duration || ''); }).join(';');
    if (sig === state.historySig) return;
    state.historySig = sig;
    while (box.firstChild) box.removeChild(box.firstChild);
    if (!entries.length) {
      box.hidden = true;
      // 读取失败时保留错误横幅，不把“还没有录屏记录”当真实空态显示
      if (empty) empty.hidden = !!state.historyError;
      return;
    }
    box.hidden = false;
    if (empty) empty.hidden = true;
    for (var i = 0; i < entries.length; i++) {
      var e = entries[i] || {};
      var row = el('div', 'rec-hist-row');
      row.setAttribute('data-idx', String(i));
      var main = el('div', 'rec-hist-main');
      var name = el('div', 'rec-hist-name', e.name || String(e.path || '').split('/').pop() || '—');
      name.title = e.path || '';
      main.appendChild(name);
      var meta = el('div', 'rec-hist-meta');
      var parts = [];
      if (e.createdAt) parts.push(fmtDate(e.createdAt));
      parts.push(fmtDur(e.duration));
      parts.push(fmtSize(e.size));
      if (e.width && e.height) parts.push(e.width + '×' + e.height);
      parts.push(qualityShort(e.quality));
      parts.push(modeShort(e.mode));
      if (e.systemAudio) parts.push(t('optAudio'));
      if (e.microphone) parts.push(t('optMic'));
      meta.textContent = parts.join(t('savedMetaJoin'));
      main.appendChild(meta);
      row.appendChild(main);
      var actions = el('div', 'rec-hist-actions');
      var bPlay = el('button', 'rec-btn rec-btn-soft rec-btn-sm', t('play'));
      bPlay.type = 'button';
      bPlay.setAttribute('data-act', 'open');
      var bReveal = el('button', 'rec-btn rec-btn-ghost rec-btn-sm', t('reveal'));
      bReveal.type = 'button';
      bReveal.setAttribute('data-act', 'reveal');
      var bDel = el('button', 'rec-btn rec-btn-danger-ghost rec-btn-sm', t('delete'));
      bDel.type = 'button';
      bDel.setAttribute('data-act', 'delete');
      actions.appendChild(bPlay);
      actions.appendChild(bReveal);
      actions.appendChild(bDel);
      row.appendChild(actions);
      box.appendChild(row);
    }
  }

  function showError(msg, perm) {
    state.errorMsg = msg || '';
    state.errorPerm = perm || '';
    renderAll();
  }

  function clearError() {
    state.errorMsg = '';
    state.errorPerm = '';
    renderAll();
  }

  function permFromCode(code) {
    if (code === 'permission.screen') return 'screen';
    if (code === 'permission.microphone') return 'microphone';
    return '';
  }

  // ---------- 设置同步 ----------

  function optionsSnapshot() {
    return {
      mode: state.options.mode,
      systemAudio: !!state.options.systemAudio,
      microphone: !!state.options.microphone,
      quality: state.options.quality,
      countdown: state.options.countdown,
      showCursor: !!state.options.showCursor
    };
  }

  function rollbackOptions() {
    var s = state.savedOptions;
    if (!s) return;
    state.options.mode = s.mode;
    state.options.systemAudio = !!s.systemAudio;
    state.options.microphone = !!s.microphone;
    state.options.quality = s.quality;
    state.options.showCursor = s.showCursor !== false;
    state.options.countdown = normCountdown(s.countdown);
    renderAll();
  }

  function persistSettings() {
    if (!state.api) return;
    var p = optionsSnapshot();
    // 保存失败要有提示并回滚界面（以前 fire-and-forget 丢弃结果，界面显示"已记住"但下次启动回旧值）。
    function onFail(r) {
      rollbackOptions();
      if (state.api && typeof state.api.toast === 'function') {
        state.api.toast((r && r.msg) || t('settingsSaveFail'), true);
      }
    }
    try {
      var pr = state.api.call('recorder.updateSettings', p);
      if (pr && typeof pr.then === 'function') {
        pr.then(function (r) {
          if (r && r.ok !== false) state.savedOptions = optionsSnapshot();
          else onFail(r);
        }, function (e) {
          onFail({ msg: (e && e.msg) || t('settingsSaveFail') });
        });
      }
    } catch (e) { /* ignore */ }
  }

  // ---------- 动作 ----------

  function buildStartParams() {
    var st = state.status || {};
    var p = {
      mode: state.options.mode,
      systemAudio: !!state.options.systemAudio && st.systemAudioSupported !== false,
      microphone: !!state.options.microphone,
      quality: state.options.quality,
      countdown: state.options.countdown,
      showCursor: !!state.options.showCursor
    };
    if (state.options.mode === 'full') {
      if (state.screenId != null) p.screen = state.screenId;
    } else if (state.area) {
      p.rect = { x: state.area.x, y: state.area.y, width: state.area.width, height: state.area.height, displayID: state.area.displayID };
    }
    return p;
  }

  async function onStart() {
    if (state.pendingOp) return;
    var st = state.status || {};
    if (st.canRecord === false) {
      showError(t('unsupportedOs'), '');
      return;
    }
    if (phaseOf() !== 'idle') {
      await refreshStatus();
      if (phaseOf() !== 'idle') return;
    }
    state.errorMsg = '';
    state.errorPerm = '';
    state.dismissedError = '';
    renderAll();

    if (state.options.mode === 'area' && !state.area) {
      state.pendingOp = 'select';
      renderAll();
      var sel = null;
      try { sel = await state.api.call('recorder.selectArea', {}); } catch (e) { sel = failOf(e); }
      state.pendingOp = '';
      if (!sel || sel.ok === false) {
        if (!sel || sel.code !== 'canceled') showError((sel && (sel.msg || sel.error)) || t('openFailed'), '');
        renderAll();
        return;
      }
      if (sel.rect) {
        state.area = {
          x: Number(sel.rect.x) || 0,
          y: Number(sel.rect.y) || 0,
          width: Number(sel.rect.width) || 0,
          height: Number(sel.rect.height) || 0,
          displayID: sel.rect.displayID,
          screen: sel.screen || ''
        };
      }
    }

    state.pendingOp = 'start';
    renderAll();
    var r = null;
    try {
      r = await state.api.call('recorder.start', buildStartParams());
    } catch (e) {
      r = failOf(e);
    }
    state.pendingOp = '';
    if (!r || r.ok === false) {
      if (!r || r.code !== 'canceled') {
        showError((r && (r.msg || r.error)) || t('openFailed'), permFromCode(r && r.code));
      }
      await refreshStatus();
      renderAll();
      return;
    }
    if (r.msg) state.api.toast(r.msg, false);
    await refreshStatus();
    renderAll();
  }

  async function onStop() {
    if (state.pendingOp) return;
    state.pendingOp = 'stop';
    renderAll();
    var r = null;
    try { r = await state.api.call('recorder.stop', {}); } catch (e) { r = failOf(e); }
    state.pendingOp = '';
    if (!r || r.ok === false) {
      showError((r && (r.msg || r.error)) || t('openFailed'), '');
    }
    await refreshStatus();
    await refreshHistory(false);
    renderAll();
  }

  async function onCancel() {
    if (state.pendingOp === 'cancel' || state.pendingOp === 'stop') return;
    state.pendingOp = 'cancel';
    renderAll();
    try { await state.api.call('recorder.stop', {}); } catch (e) { /* ignore */ }
    state.pendingOp = '';
    await refreshStatus();
    renderAll();
  }

  async function onPauseToggle() {
    if (state.pendingOp) return;
    var ph = phaseOf();
    if (ph !== 'recording' && ph !== 'paused') return;
    var act = ph === 'paused' ? 'recorder.resume' : 'recorder.pause';
    state.pendingOp = 'pause';
    renderAll();
    var r = null;
    try { r = await state.api.call(act, {}); } catch (e) { r = failOf(e); }
    state.pendingOp = '';
    if (!r || r.ok === false) showError((r && (r.msg || r.error)) || t('openFailed'), '');
    else if (r.msg) state.api.toast(r.msg, false);
    await refreshStatus();
    renderAll();
  }

  async function onSelectArea() {
    if (state.pendingOp || isLocked()) return;
    state.pendingOp = 'select';
    renderAll();
    var r = null;
    try { r = await state.api.call('recorder.selectArea', {}); } catch (e) { r = failOf(e); }
    state.pendingOp = '';
    if (!r || r.ok === false) {
      if (!r || r.code !== 'canceled') showError((r && (r.msg || r.error)) || t('openFailed'), '');
      renderAll();
      return;
    }
    if (r.rect) {
      state.area = {
        x: Number(r.rect.x) || 0,
        y: Number(r.rect.y) || 0,
        width: Number(r.rect.width) || 0,
        height: Number(r.rect.height) || 0,
        displayID: r.rect.displayID,
        screen: r.screen || ''
      };
    }
    renderAll();
  }

  async function openSettings(kind) {
    var r = null;
    try { r = await state.api.call('recorder.openSettings', { kind: kind || 'screen' }); } catch (e) { r = failOf(e); }
    if (!r || r.ok === false) state.api.toast((r && (r.msg || r.error)) || t('openFailed'), true);
  }

  async function doOpen(path) {
    if (!path) return;
    var r = null;
    try { r = await state.api.call('recorder.open', { path: path }); } catch (e) { r = failOf(e); }
    if (!r || r.ok === false) {
      showError((r && (r.msg || r.error)) || t('openFailed'), '');
      return;
    }
    if (r.msg) state.api.toast(r.msg, false);
  }

  async function doReveal(path) {
    var params = path ? { path: path } : {};
    var r = null;
    try { r = await state.api.call('recorder.reveal', params); } catch (e) { r = failOf(e); }
    if (!r || r.ok === false) {
      showError((r && (r.msg || r.error)) || t('openFailed'), '');
      return;
    }
    if (r.msg) state.api.toast(r.msg, false);
  }

  async function doDelete(entry) {
    if (!entry || !entry.path) return;
    var ok = false;
    try {
      ok = await state.api.confirm(t('deleteMsgPrefix') + (entry.name || entry.path), {
        title: t('deleteTitle'),
        okText: t('deleteOk'),
        danger: true,
        focusCancel: true
      });
    } catch (e) { ok = false; }
    if (!ok) return;
    var r = null;
    try { r = await state.api.call('recorder.delete', { path: entry.path, id: entry.id }); } catch (e) { r = failOf(e); }
    if (!r || r.ok === false) {
      showError((r && (r.msg || r.error)) || t('openFailed'), '');
      return;
    }
    if (r.msg) state.api.toast(r.msg, false);
    if (state.lastResult && state.lastResult.path === entry.path) state.lastResult = null;
    await refreshHistory(false);
    await refreshStatus();
    renderAll();
  }

  // ---------- 事件绑定 ----------

  function bindEvents() {
    if (state.bound) return;
    state.bound = true;
    var r = state.root;
    var n = state.nodes;

    if (n.permRefresh) n.permRefresh.addEventListener('click', async function () {
      var r = await refreshStatus();
      await refreshHistory(false);
      if (r && r.ok) state.api.toast(t('permChecked'), false);
      else state.api.toast(t('permCheckFail') + ((r && r.msg) ? ((state.lang === 'en' ? ': ' : '：') + r.msg) : ''), true);
    });
    // 应用回前台 / 窗口聚焦 / 页面重新可见：自动复检权限与状态（授权后切回即刷新）
    window.addEventListener('focus', scheduleRecPermRecheck);
    window.addEventListener('tb-app-active', scheduleRecPermRecheck);
    document.addEventListener('visibilitychange', function () { if (!document.hidden) scheduleRecPermRecheck(); });

    n.startBtn.addEventListener('click', function () { onStart(); });

    if (n.pauseBtn) n.pauseBtn.addEventListener('click', function () { onPauseToggle(); });
    if (n.stopBtn) n.stopBtn.addEventListener('click', function () { onStop(); });
    if (n.cancelBtn) n.cancelBtn.addEventListener('click', function () { onCancel(); });
    if (n.selectAreaBtn) n.selectAreaBtn.addEventListener('click', function () { onSelectArea(); });

    // 分段按钮
    r.addEventListener('click', function (ev) {
      var target = ev.target;
      if (!target || !target.closest) return;
      var segBtn = target.closest('[data-seg] button[data-val]');
      if (segBtn && r.contains(segBtn)) {
        if (isLocked()) return;
        var seg = segBtn.closest('[data-seg]').getAttribute('data-seg');
        var val = segBtn.getAttribute('data-val');
        if (seg === 'mode' && (val === 'full' || val === 'area')) state.options.mode = val;
        if (seg === 'quality' && (val === 'high' || val === 'standard')) state.options.quality = val;
        renderAll();
        persistSettings();
        return;
      }
      var toggle = target.closest('[data-toggle]');
      if (toggle && r.contains(toggle)) {
        if (toggle.disabled) return;
        if (isLocked()) return;
        var key = toggle.getAttribute('data-toggle');
        if (key === 'systemAudio' || key === 'microphone' || key === 'showCursor') {
          state.options[key] = !state.options[key];
          renderAll();
          persistSettings();
        }
        return;
      }
      var openPerm = target.closest('[data-open-perm]');
      if (openPerm && r.contains(openPerm)) { openSettings(openPerm.getAttribute('data-open-perm')); return; }
      var actBtn = target.closest('[data-act]');
      if (actBtn && r.contains(actBtn)) {
        var row = actBtn.closest('[data-idx]');
        if (!row) return;
        var idx = parseInt(row.getAttribute('data-idx'), 10);
        var entry = state.entries[idx];
        if (!entry) return;
        var act = actBtn.getAttribute('data-act');
        if (act === 'open') doOpen(entry.path);
        else if (act === 'reveal') doReveal(entry.path);
        else if (act === 'delete') doDelete(entry);
        return;
      }
    });

    if (n.screenSelect) n.screenSelect.addEventListener('change', function () {
      if (isLocked()) return;
      var v = parseInt(n.screenSelect.value, 10);
      if (isFinite(v)) state.screenId = v;
    });
    if (n.countdownSelect) n.countdownSelect.addEventListener('change', function () {
      if (isLocked()) return;
      state.options.countdown = normCountdown(n.countdownSelect.value);
      state.countdownSelect.value = String(state.options.countdown);
      renderAll();
      persistSettings();
    });

    r.addEventListener('click', function (ev) {
      var target = ev.target;
      if (!target || !target.closest) return;
      if (target.closest('[data-error-dismiss]')) {
        state.dismissedError = state.serverError;
        state.errorMsg = '';
        state.errorPerm = '';
        renderAll();
        return;
      }
      if (target.closest('[data-error-settings]')) {
        openSettings(state.errorPerm || 'screen');
        return;
      }
      if (target.closest('[data-open-folder]')) {
        doReveal('');
        return;
      }
      if (target.closest('[data-refresh-history]')) {
        state.historySig = '';
        refreshHistory(false);
        refreshStatus();
        return;
      }
      var savedPlay = target.closest('[data-saved-play]');
      if (savedPlay) { doOpen(savedPlay.getAttribute('data-path')); return; }
      var savedReveal = target.closest('[data-saved-reveal]');
      if (savedReveal) { doReveal(savedReveal.getAttribute('data-path')); return; }
    });
  }

  // ---------- 生命周期 ----------

  async function initialLoad() {
    await refreshHistory(true);
    await refreshStatus();
    state.prevPhase = phaseOf();
    renderAll();
  }

  window.TBFeatures.register({
    id: 'recorder',
    label: { zh: '屏幕录制', en: 'Screen Recording' },

    async mount(root, api) {
      state.root = root;
      state.api = api;
      state.lang = langOf(api);
      root.innerHTML = TEMPLATE;
      cacheNodes();
      bindEvents();
      applyLang();
      renderAll();
      loadHotkeys();
      await initialLoad();
    },

    async onShow() {
      state.visible = true;
      state.screensSig = '';
      await refreshStatus();
      await refreshHistory(false);
      startPolling();
      poll();
    },

    onHide() {
      state.visible = false;
      stopPolling();
    },

    onLanguage(lang) {
      state.lang = String(lang || '').toLowerCase().indexOf('en') === 0 ? 'en' : 'zh';
      if (state.root) applyLang();
    },

    settings: []
  });
})();
