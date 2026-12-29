import Foundation

/// 汇总各功能模块；模块自身只改 features/<id>/ 目录。
func allFeatureModules() -> [FeatureModule] {
    return [
        makeLauncherModule(),
        makeCaptureModule(),
        makeRecorderModule(),
        makeClipboardModule(),
        makeCalendarModule(),
        makeTranslateModule(),
        makeNetSpeedModule(),
        makeCleanerModule(),
        makeHotkeyModule()
    ]
}
