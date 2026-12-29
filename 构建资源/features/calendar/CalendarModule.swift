import Foundation
import CoreFoundation

/// 日历 / 农历 / 二十四节气 / 中国法定节假日与调休 / 个人日程。
/// 只处理 `calendar.` 前缀动作；数据目录走 featureDataDir("calendar")，节假日数据随模块资源分发，
/// 不依赖任何外部 App 安装。
final class CalendarModule: FeatureModule {
    static let shared = CalendarModule()
    let id = "calendar"

    private let workQueue = DispatchQueue(label: "com.liuguang.feature.calendar", qos: .userInitiated)
    private var holidayCache: HolidayDataset?

    // MARK: - 动作入口

    func handle(action: String, params: [String: Any], reply: @escaping ([String: Any]) -> Void) -> Bool {
        guard action.hasPrefix("calendar.") else { return false }
        let handler: (() -> [String: Any])?
        switch action {
        case "calendar.month":              handler = { self.monthAction(params) }
        case "calendar.yearHolidays":       handler = { self.yearHolidaysAction(params) }
        case "calendar.events.get":         handler = { self.eventsGet(params) }
        case "calendar.events.save":        handler = { self.eventsSave(params) }
        case "calendar.events.delete":      handler = { self.eventsDelete(params) }
        case "calendar.settings.get":       handler = { self.settingsGet() }
        case "calendar.settings.save":      handler = { self.settingsSave(params) }
        case "calendar.meta":               handler = { self.metaAction() }
        default:                            handler = nil
        }
        guard let work = handler else { return false }
        workQueue.async {
            let out = work()
            DispatchQueue.main.async { reply(out) }
        }
        return true
    }

    // MARK: - 静态文本表

    private static let lunarMonthNames = ["正月", "二月", "三月", "四月", "五月", "六月", "七月", "八月", "九月", "十月", "冬月", "腊月"]
    private static let lunarDayNames = [
        "初一", "初二", "初三", "初四", "初五", "初六", "初七", "初八", "初九", "初十",
        "十一", "十二", "十三", "十四", "十五", "十六", "十七", "十八", "十九", "二十",
        "廿一", "廿二", "廿三", "廿四", "廿五", "廿六", "廿七", "廿八", "廿九", "三十"
    ]
    private static let heavenlyStems = ["甲", "乙", "丙", "丁", "戊", "己", "庚", "辛", "壬", "癸"]
    private static let earthlyBranches = ["子", "丑", "寅", "卯", "辰", "巳", "午", "未", "申", "酉", "戌", "亥"]
    private static let stemPinyin = ["Jia", "Yi", "Bing", "Ding", "Wu", "Ji", "Geng", "Xin", "Ren", "Gui"]
    private static let branchPinyin = ["Zi", "Chou", "Yin", "Mao", "Chen", "Si", "Wu", "Wei", "Shen", "You", "Xu", "Hai"]
    private static let zodiacZh = ["鼠", "牛", "虎", "兔", "龙", "蛇", "马", "羊", "猴", "鸡", "狗", "猪"]
    private static let zodiacEn = ["Rat", "Ox", "Tiger", "Rabbit", "Dragon", "Snake", "Horse", "Goat", "Monkey", "Rooster", "Dog", "Pig"]

    /// 公历固定日期节日（月-日）
    private static let solarFestivals: [String: (zh: String, en: String)] = [
        "1-1": ("元旦", "New Year's Day"),
        "2-14": ("情人节", "Valentine's Day"),
        "3-8": ("妇女节", "Women's Day"),
        "3-12": ("植树节", "Arbor Day"),
        "5-1": ("劳动节", "Labor Day"),
        "5-4": ("青年节", "Youth Day"),
        "6-1": ("儿童节", "Children's Day"),
        "7-1": ("建党节", "CPC Founding Day"),
        "8-1": ("建军节", "Army Day"),
        "9-10": ("教师节", "Teachers' Day"),
        "10-1": ("国庆节", "National Day"),
        "12-25": ("圣诞节", "Christmas")
    ]

    /// 农历节日（月-日）。只在非闰月生效；除夕单独按「腊月最后一天」判定。
    private static let lunarFestivals: [String: (zh: String, en: String)] = [
        "1-1": ("春节", "Spring Festival"),
        "1-15": ("元宵节", "Lantern Festival"),
        "2-2": ("龙抬头", "Dragon Head Raising Day"),
        "3-3": ("上巳节", "Shangsi Festival"),
        "5-5": ("端午节", "Dragon Boat Festival"),
        "7-7": ("七夕节", "Qixi Festival"),
        "7-15": ("中元节", "Ghost Festival"),
        "8-15": ("中秋节", "Mid-Autumn Festival"),
        "9-9": ("重阳节", "Double Ninth Festival"),
        "10-1": ("寒衣节", "Winter Clothing Festival"),
        "12-8": ("腊八节", "Laba Festival"),
        "12-23": ("小年（北方）", "Little New Year (North)"),
        "12-24": ("小年（南方）", "Little New Year (South)")
    ]

    private static let holidayEnNames: [String: String] = [
        "元旦": "New Year's Day",
        "春节": "Spring Festival",
        "清明节": "Qingming Festival",
        "劳动节": "Labor Day",
        "端午节": "Dragon Boat Festival",
        "中秋节": "Mid-Autumn Festival",
        "国庆节": "National Day",
        "国庆节·中秋节": "National Day & Mid-Autumn Festival",
        "中秋节·国庆节": "Mid-Autumn & National Day",
        "抗战胜利纪念日": "Victory Day of the War of Resistance"
    ]

    /// 二十四节气：太阳视黄经（度）。春分 0°，每 15° 一个节气。
    private static let solarTermDefs: [(zh: String, en: String, lon: Double)] = [
        ("小寒", "Minor Cold", 285), ("大寒", "Major Cold", 300),
        ("立春", "Start of Spring", 315), ("雨水", "Rain Water", 330),
        ("惊蛰", "Awakening of Insects", 345), ("春分", "Spring Equinox", 0),
        ("清明", "Pure Brightness", 15), ("谷雨", "Grain Rain", 30),
        ("立夏", "Start of Summer", 45), ("小满", "Grain Buds", 60),
        ("芒种", "Grain in Ear", 75), ("夏至", "Summer Solstice", 90),
        ("小暑", "Minor Heat", 105), ("大暑", "Major Heat", 120),
        ("立秋", "Start of Autumn", 135), ("处暑", "End of Heat", 150),
        ("白露", "White Dew", 165), ("秋分", "Autumn Equinox", 180),
        ("寒露", "Cold Dew", 195), ("霜降", "Frost's Descent", 210),
        ("立冬", "Start of Winter", 225), ("小雪", "Minor Snow", 240),
        ("大雪", "Major Snow", 255), ("冬至", "Winter Solstice", 270)
    ]

    // MARK: - 日历基础（始终按本机时区，避免 UTC 错一天）

    private var gregorian: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone.current
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }
    private var chinese: Calendar {
        var c = Calendar(identifier: .chinese)
        c.timeZone = TimeZone.current
        c.locale = Locale(identifier: "zh_CN")
        return c
    }

    private func pad(_ n: Int, _ width: Int) -> String {
        let s = String(n)
        return s.count >= width ? s : String(repeating: "0", count: width - s.count) + s
    }
    private func ymd(_ y: Int, _ m: Int, _ d: Int) -> String {
        return "\(pad(y, 4))-\(pad(m, 2))-\(pad(d, 2))"
    }
    private func ymd(_ date: Date) -> String {
        let c = gregorian.dateComponents([.year, .month, .day], from: date)
        return ymd(c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }
    private func todayString() -> String { ymd(Date()) }

    /// 当地正午，避免夏令时/时区切换把日期推前一天。
    private func dateAtNoon(_ y: Int, _ m: Int, _ d: Int) -> Date? {
        var c = DateComponents()
        c.year = y; c.month = m; c.day = d; c.hour = 12; c.minute = 0; c.second = 0
        return gregorian.date(from: c)
    }

    /// 严格校验 YYYY-MM-DD（真实存在的日期）。
    private func parseDayString(_ s: String) -> (year: Int, month: Int, day: Int)? {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (1900...2100).contains(y), (1...12).contains(m), (1...31).contains(d),
              let date = dateAtNoon(y, m, d) else { return nil }
        let c = gregorian.dateComponents([.year, .month, .day], from: date)
        guard c.year == y, c.month == m, c.day == d else { return nil }
        return (y, m, d)
    }

    /// 两个日期字符串之间相差的天数（to - from，按本机日历日）。
    private func daysBetween(from: String, to: String) -> Int? {
        guard let a = parseDayString(from), let b = parseDayString(to),
              let da = dateAtNoon(a.year, a.month, a.day), let db = dateAtNoon(b.year, b.month, b.day) else { return nil }
        let sa = gregorian.startOfDay(for: da)
        let sb = gregorian.startOfDay(for: db)
        return gregorian.dateComponents([.day], from: sa, to: sb).day
    }

    // MARK: - 二十四节气（Meeus 太阳视黄经低精度算法，误差约数分钟，足够判定日期）

    private static func sunApparentLongitude(jd: Double) -> Double {
        let t = (jd - 2451545.0) / 36525.0
        let t2 = t * t
        let l0 = 280.46646 + 36000.76983 * t + 0.0003032 * t2
        let m = (357.52911 + 35999.05029 * t - 0.0001537 * t2) * Double.pi / 180.0
        let c = (1.914602 - 0.004817 * t - 0.000014 * t2) * sin(m)
            + (0.019993 - 0.000101 * t) * sin(2 * m)
            + 0.000289 * sin(3 * m)
        let omega = (125.04 - 1934.136 * t) * Double.pi / 180.0
        let app = l0 + c - 0.00569 - 0.00478 * sin(omega)
        var r = app.truncatingRemainder(dividingBy: 360.0)
        if r < 0 { r += 360.0 }
        return r
    }

    private static func solarTermJD(year: Int, longitude: Double) -> Double {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0)!
        var comps = DateComponents()
        comps.year = year; comps.month = 1; comps.day = 1; comps.hour = 0; comps.minute = 0; comps.second = 0
        let start = utc.date(from: comps)?.timeIntervalSince1970 ?? 0
        let jdStart = start / 86400.0 + 2440587.5
        var offset = (longitude - 280.0)
        offset = offset.truncatingRemainder(dividingBy: 360.0)
        if offset < 0 { offset += 360.0 }
        var jd = jdStart + offset / 0.9856473
        for _ in 0..<24 {
            let lon = sunApparentLongitude(jd: jd)
            var diff = (lon - longitude + 180.0).truncatingRemainder(dividingBy: 360.0)
            if diff < 0 { diff += 360.0 }
            diff -= 180.0
            jd -= diff / 0.9856473
            if abs(diff) < 1e-7 { break }
        }
        return jd
    }

    /// 返回该年每个节气所在的「本机日期」-> (中文名, 英文名)。
    private func solarTerms(for year: Int) -> [String: (zh: String, en: String)] {
        var map: [String: (zh: String, en: String)] = [:]
        for def in Self.solarTermDefs {
            let jd = Self.solarTermJD(year: year, longitude: def.lon)
            let date = Date(timeIntervalSince1970: (jd - 2440587.5) * 86400.0)
            let key = ymd(date)
            map[key] = (def.zh, def.en)
        }
        return map
    }

    // MARK: - 农历

    private struct LunarInfo {
        let year: Int
        let month: Int
        let day: Int
        let isLeap: Bool
        let monthName: String
        let dayName: String
        let ganZhi: String
        let ganZhiPinyin: String
        let zodiac: String
        let zodiacEn: String
    }

    private func lunarInfo(for date: Date) -> LunarInfo {
        // 注意：不请求 .isLeapMonth 组件（macOS 14 才可选）；中国历 dateComponents 会自动带出 isLeapMonth 属性
        let c = chinese.dateComponents([.year, .month, .day], from: date)
        // Calendar(identifier: .chinese) 的 year 是 60 甲子序号（1984 甲子年 = 1），换算为农历年份
        let cycle = c.year ?? 1
        let lunarYear = cycle + 1983
        let month = max(1, min(12, c.month ?? 1))
        let day = max(1, min(30, c.day ?? 1))
        let isLeap = c.isLeapMonth ?? false
        var monthName = Self.lunarMonthNames[month - 1]
        if isLeap { monthName = "闰" + monthName }
        let dayName = Self.lunarDayNames[day - 1]
        let stemIdx = ((lunarYear - 4) % 10 + 10) % 10
        let branchIdx = ((lunarYear - 4) % 12 + 12) % 12
        let ganZhi = Self.heavenlyStems[stemIdx] + Self.earthlyBranches[branchIdx]
        let ganZhiPinyin = Self.stemPinyin[stemIdx] + "-" + Self.branchPinyin[branchIdx]
        return LunarInfo(year: lunarYear, month: month, day: day, isLeap: isLeap,
                         monthName: monthName, dayName: dayName,
                         ganZhi: ganZhi, ganZhiPinyin: ganZhiPinyin,
                         zodiac: Self.zodiacZh[branchIdx], zodiacEn: Self.zodiacEn[branchIdx])
    }

    // MARK: - 节假日数据加载

    private struct HolidayItem: Codable {
        let name: String
        let date: String
        let isOffDay: Bool
    }
    private struct HolidayFile: Codable {
        let schemaVersion: Int?
        let version: String?
        let updatedAt: String?
        let source: String?
        let years: [Int]?
        let items: [HolidayItem]
    }
    private struct HolidayDataset {
        let itemsByDate: [String: HolidayItem]
        let items: [HolidayItem]
        let years: [Int]
        let declaredYears: [Int]
        let yearSet: Set<Int>
        let version: String
        let updatedAt: String
        let source: String
        let minDate: String
        let maxDate: String
        let sourcePath: String
        let invalidCount: Int
    }

    private func holidayCandidates() -> [String] {
        var out: [String] = []
        if let custom = ProcessInfo.processInfo.environment["LIUGUANG_CALENDAR_HOLIDAY_JSON"], !custom.isEmpty {
            out.append(custom)
        }
        out.append(featureResourceDir("calendar") + "/china-holidays.json")
        if !kResDir.isEmpty {
            out.append(kResDir + "/features/calendar/china-holidays.json")
        }
        if let rp = Bundle.main.resourcePath, !rp.isEmpty {
            out.append(rp + "/features/calendar/china-holidays.json")
            out.append(rp + "/china-holidays.json")
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        out.append(home + "/Library/Application Support/流量看板/构建资源/features/calendar/china-holidays.json")
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    private func loadHolidayDataset() -> (dataset: HolidayDataset?, error: String?) {
        if let cached = holidayCache { return (cached, nil) }
        let fm = FileManager.default
        var tried: [String] = []
        for path in holidayCandidates() {
            tried.append(path)
            guard fm.fileExists(atPath: path) else { continue }
            guard let data = fm.contents(atPath: path) else {
                return (nil, "节假日数据不可读：\(path)")
            }
            do {
                let file = try JSONDecoder().decode(HolidayFile.self, from: data)
                if file.items.isEmpty {
                    return (nil, "节假日数据为空（items 为空）：\(path)")
                }
                var map: [String: HolidayItem] = [:]
                var validItems: [HolidayItem] = []
                var invalid = 0
                for it in file.items {
                    guard self.parseDayString(it.date) != nil else { invalid += 1; continue }
                    if map[it.date] != nil { invalid += 1; continue } // 重复日期：保留首条
                    map[it.date] = it
                    validItems.append(it)
                }
                if validItems.isEmpty {
                    return (nil, "节假日数据没有合法条目：\(path)")
                }
                let sorted = validItems.sorted { $0.date < $1.date }
                var declared: Set<Int> = []
                for y in (file.years ?? []) where y >= 1900 && y <= 2100 { declared.insert(y) }
                var years = declared
                for it in validItems {
                    if let p = it.date.split(separator: "-").first, let y = Int(p) { years.insert(y) }
                }
                let ds = HolidayDataset(
                    itemsByDate: map,
                    items: sorted,
                    years: declared.isEmpty ? years.sorted() : declared.sorted(),
                    declaredYears: declared.sorted(),
                    yearSet: years,
                    version: file.version ?? "",
                    updatedAt: file.updatedAt ?? "",
                    source: file.source ?? "",
                    minDate: sorted.first?.date ?? "",
                    maxDate: sorted.last?.date ?? "",
                    sourcePath: path,
                    invalidCount: invalid
                )
                holidayCache = ds
                return (ds, nil)
            } catch {
                return (nil, "节假日数据解析失败（\(path)）：\(error.localizedDescription)")
            }
        }
        return (nil, "未找到节假日数据文件 china-holidays.json（已检查 \(tried.count) 个位置）")
    }

    private func holidayMeta(_ ds: HolidayDataset?, covered: Bool, error: String?) -> [String: Any] {
        guard let ds = ds else {
            return ["available": false, "covered": false, "error": error ?? "节假日数据不可用"]
        }
        return [
            "available": true,
            "covered": covered,
            "version": ds.version,
            "updatedAt": ds.updatedAt,
            "source": ds.source,
            "years": ds.years,
            "minDate": ds.minDate,
            "maxDate": ds.maxDate,
            "itemCount": ds.items.count,
            "invalidCount": ds.invalidCount
        ]
    }

    private func holidayEnName(_ name: String) -> String {
        return Self.holidayEnNames[name] ?? name
    }

    // MARK: - calendar.month

    private func monthAction(_ params: [String: Any]) -> [String: Any] {
        guard let year = intParam(params, "year"), let month = intParam(params, "month") else {
            return failure("bad_params", "缺少或无效的 year / month 参数")
        }
        guard (1900...2100).contains(year), (1...12).contains(month) else {
            return failure("bad_params", "年份或月份超出范围")
        }
        return monthPayload(year: year, month: month)
    }

    private func intParam(_ params: [String: Any], _ key: String) -> Int? {
        guard let value = params[key] else { return nil }
        // 注意：NSNumber 的 0/1 在 Swift 里 `is Bool` 会误判为 true（曾导致 month=1 被判无效），
        // 这里用 CoreFoundation 类型 ID 精确区分 JSON 布尔与数字。
        if type(of: value) == Bool.self { return nil }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.intValue
        }
        if let s = value as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private func monthPayload(year: Int, month: Int) -> [String: Any] {
        let greg = gregorian
        let today = todayString()
        let (dataset, loadError) = loadHolidayDataset()
        let covered = dataset?.yearSet.contains(year) ?? false
        let terms = solarTerms(for: year)

        guard let firstDate = dateAtNoon(year, month, 1),
              let dayRange = greg.range(of: .day, in: .month, for: firstDate) else {
            return failure("bad_params", "无法计算该月天数")
        }
        let daysInMonth = dayRange.count

        var days: [[String: Any]] = []
        var workdays = 0, restDays = 0, weekends = 0, holidayOffDays = 0, makeupDays = 0
        var holidayNames: [String] = []

        for day in 1...daysInMonth {
            guard let date = dateAtNoon(year, month, day) else { continue }
            let ds = ymd(year, month, day)
            let weekday = greg.component(.weekday, from: date) - 1 // 0 = 周日 ... 6 = 周六
            let isWeekend = weekday == 0 || weekday == 6
            let lunar = lunarInfo(for: date)

            // 农历节日（闰月不套用传统节日；除夕按「腊月最后一天」判定）
            var lunarFest: (zh: String, en: String)?
            if !lunar.isLeap {
                if lunar.month == 12, let nextDate = greg.date(byAdding: .day, value: 1, to: date) {
                    let nl = lunarInfo(for: nextDate)
                    if nl.month == 1 && nl.day == 1 && !nl.isLeap {
                        lunarFest = ("除夕", "Chinese New Year's Eve")
                    }
                }
                if lunarFest == nil, let f = Self.lunarFestivals["\(lunar.month)-\(lunar.day)"] {
                    lunarFest = f
                }
            }

            // 节气与公历节日
            let term = terms[ds]
            var solarFest: (zh: String, en: String)? = Self.solarFestivals["\(month)-\(day)"]
            if solarFest == nil, let t = term, t.zh == "清明" {
                solarFest = ("清明节", "Qingming Festival")
            }

            // 合并法定节假日/调休
            let h = dataset?.itemsByDate[ds]
            let isOff: Bool
            if let h = h {
                isOff = h.isOffDay
                if h.isOffDay { holidayOffDays += 1 } else { makeupDays += 1 }
                if !holidayNames.contains(h.name) { holidayNames.append(h.name) }
            } else {
                isOff = isWeekend
            }
            if isWeekend { weekends += 1 }
            if isOff { restDays += 1 } else { workdays += 1 }

            var lunarOut: [String: Any] = [
                "year": lunar.year,
                "month": lunar.month,
                "day": lunar.day,
                "monthName": lunar.monthName,
                "dayName": lunar.dayName,
                "isLeap": lunar.isLeap,
                "ganZhi": lunar.ganZhi,
                "ganZhiPinyin": lunar.ganZhiPinyin,
                "zodiac": lunar.zodiac,
                "zodiacEn": lunar.zodiacEn
            ]
            lunarOut["yearGanZhi"] = lunar.ganZhi
            lunarOut["yearGanZhiPinyin"] = lunar.ganZhiPinyin

            var d: [String: Any] = [
                "date": ds,
                "day": day,
                "weekday": weekday,
                "isWeekend": isWeekend,
                "lunar": lunarOut
            ]
            if let f = lunarFest {
                d["lunarFestival"] = f.zh
                d["lunarFestivalEn"] = f.en
            }
            if let t = term {
                d["solarTerm"] = t.zh
                d["solarTermEn"] = t.en
            }
            if let f = solarFest {
                d["festival"] = f.zh
                d["festivalEn"] = f.en
            }
            if let h = h {
                d["holiday"] = [
                    "name": h.name,
                    "nameEn": holidayEnName(h.name),
                    "isOffDay": h.isOffDay
                ]
            }
            days.append(d)
        }

        let prevY = month == 1 ? year - 1 : year
        let prevM = month == 1 ? 12 : month - 1
        let nextY = month == 12 ? year + 1 : year
        let nextM = month == 12 ? 1 : month + 1

        let stats: [String: Any] = [
            "total": daysInMonth,
            "workdays": workdays,
            "restDays": restDays,
            "weekends": weekends,
            "holidays": holidayOffDays,
            "holidayOffDays": holidayOffDays,
            "makeupDays": makeupDays,
            "holidayNames": holidayNames,
            "dataAvailable": dataset != nil,
            "covered": covered
        ]

        return [
            "ok": true,
            "year": year,
            "month": month,
            "today": today,
            "days": days,
            "stats": stats,
            "adjacentPrev": ["year": prevY, "month": prevM],
            "adjacentNext": ["year": nextY, "month": nextM],
            "data": holidayMeta(dataset, covered: covered, error: loadError)
        ]
    }

    // MARK: - calendar.yearHolidays

    private func yearHolidaysAction(_ params: [String: Any]) -> [String: Any] {
        guard let year = intParam(params, "year"), (1900...2100).contains(year) else {
            return failure("bad_params", "无效的 year 参数")
        }
        return yearHolidaysPayload(year: year)
    }

    private struct HolidayGroup {
        let name: String
        let offDates: [String]
        let makeupDates: [String]
        let start: String
        let end: String
        let firstOff: String?
        let year: Int
        let dateYears: Set<Int>
    }

    private func yearOf(_ date: String) -> Int {
        return Int(date.prefix(4)) ?? 0
    }

    /// 把条目按节日名称 + 连续日期聚合成独立假期。
    /// 同名但相隔超过 14 天视为不同年份的假期（如 2007 元旦与 2008 元旦），
    /// 跨年假期（如 2006-12-30 至 2007-01-03）仍归为一组。
    private func groupHolidays(_ items: [HolidayItem]) -> [HolidayGroup] {
        var nameOrder: [String] = []
        var byName: [String: [HolidayItem]] = [:]
        for it in items.sorted(by: { $0.date < $1.date }) {
            if byName[it.name] == nil { nameOrder.append(it.name); byName[it.name] = [] }
            byName[it.name]?.append(it)
        }
        var groups: [HolidayGroup] = []
        for name in nameOrder {
            guard let list = byName[name] else { continue }
            var clusters: [[HolidayItem]] = []
            var current: [HolidayItem] = []
            for it in list {
                if let last = current.last, let gap = daysBetween(from: last.date, to: it.date), gap > 14 {
                    clusters.append(current)
                    current = []
                }
                current.append(it)
            }
            if !current.isEmpty { clusters.append(current) }
            for cluster in clusters {
                let sorted = cluster.sorted { $0.date < $1.date }
                guard let first = sorted.first, let last = sorted.last else { continue }
                let offs = sorted.filter { $0.isOffDay }.map { $0.date }
                let makes = sorted.filter { !$0.isOffDay }.map { $0.date }
                var years = Set<Int>()
                for it in sorted { years.insert(yearOf(it.date)) }
                // 假期归属年份：以最后一个休假日所在年份为准（跨年假期归入下一年）
                let canonical = offs.last.map { yearOf($0) } ?? yearOf(first.date)
                groups.append(HolidayGroup(name: name, offDates: offs, makeupDates: makes,
                                           start: first.date, end: last.date,
                                           firstOff: offs.first, year: canonical, dateYears: years))
            }
        }
        groups.sort { ($0.firstOff ?? $0.start) < ($1.firstOff ?? $1.start) }
        return groups
    }

    private func groupDict(_ g: HolidayGroup) -> [String: Any] {
        var d: [String: Any] = [
            "name": g.name,
            "nameEn": holidayEnName(g.name),
            "year": g.year,
            "start": g.start,
            "end": g.end,
            "offDays": g.offDates,
            "makeupDays": g.makeupDates,
            "offCount": g.offDates.count,
            "makeupCount": g.makeupDates.count
        ]
        if let f = g.firstOff { d["firstOffDay"] = f }
        if let l = g.offDates.last { d["lastOffDay"] = l }
        return d
    }

    private func yearHolidaysPayload(year: Int) -> [String: Any] {
        let today = todayString()
        let (dataset, loadError) = loadHolidayDataset()
        let covered = dataset?.yearSet.contains(year) ?? false
        var out: [String: Any] = [
            "ok": true,
            "year": year,
            "today": today,
            "covered": covered,
            "items": [],
            "holidays": [],
            "upcoming": [],
            "beyondData": false,
            "data": holidayMeta(dataset, covered: covered, error: loadError)
        ]
        guard let ds = dataset else { return out }

        let yearItems = ds.items.filter { $0.date.hasPrefix("\(pad(year, 4))-") }
        out["items"] = yearItems.map { it -> [String: Any] in
            let wd: Int
            if let p = parseDayString(it.date), let d = dateAtNoon(p.year, p.month, p.day) {
                wd = gregorian.component(.weekday, from: d) - 1
            } else { wd = 0 }
            return ["date": it.date, "name": it.name, "nameEn": holidayEnName(it.name),
                    "isOffDay": it.isOffDay, "weekday": wd]
        }
        // 即将到来的节假日：基于全部数据（跨年），按独立假期分组，取首个不早于今天的休假日
        let allGroups = groupHolidays(ds.items)
        out["holidays"] = allGroups.filter { $0.dateYears.contains(year) }.map { groupDict($0) }
        var upcoming: [[String: Any]] = []
        for g in allGroups {
            let remaining = g.offDates.filter { $0 >= today }
            guard let firstOff = remaining.first else { continue }
            let until = daysBetween(from: today, to: firstOff) ?? 0
            var d: [String: Any] = [
                "name": g.name,
                "nameEn": holidayEnName(g.name),
                "startDate": firstOff,
                "endDate": g.offDates.last ?? firstOff,
                "daysUntil": until,
                "totalOffDays": g.offDates.count,
                "remainingOffDays": remaining.count,
                "makeupDays": g.makeupDates,
                "isToday": until == 0
            ]
            d["year"] = g.year
            upcoming.append(d)
        }
        upcoming.sort { a, b in
            let da = a["startDate"] as? String ?? ""
            let db = b["startDate"] as? String ?? ""
            if da != db { return da < db }
            return (a["name"] as? String ?? "") < (b["name"] as? String ?? "")
        }
        out["upcoming"] = upcoming
        if let first = upcoming.first { out["next"] = first }
        if let maxDate = ds.items.last?.date, today > maxDate { out["beyondData"] = true }
        return out
    }

    // MARK: - 日程 events.json

    private struct CalendarEvent: Codable {
        var id: String
        var date: String
        var time: String?
        var text: String
        var createdAt: String?
        var updatedAt: String?
    }
    private struct EventFile: Codable {
        var version: Int?
        var events: [CalendarEvent]
    }

    private struct CalendarFailure: Error {
        let code: String
        let msg: String
    }

    private func eventsURL() -> URL {
        return URL(fileURLWithPath: featureDataDir("calendar")).appendingPathComponent("events.json")
    }

    private func loadEvents() throws -> [CalendarEvent] {
        let url = eventsURL()
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        guard let data = try? Data(contentsOf: url) else {
            throw CalendarFailure(code: "events_io", msg: "无法读取日程数据文件")
        }
        do {
            let file = try JSONDecoder().decode(EventFile.self, from: data)
            return file.events
        } catch {
            throw CalendarFailure(code: "events_corrupt", msg: "日程数据文件 events.json 无法解析；已保留原文件，请检查或备份后修复")
        }
    }

    private func saveEvents(_ events: [CalendarEvent]) throws {
        let file = EventFile(version: 1, events: events)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(file) else {
            throw CalendarFailure(code: "events_io", msg: "日程数据编码失败")
        }
        do {
            try data.write(to: eventsURL(), options: .atomic)
        } catch {
            throw CalendarFailure(code: "events_io", msg: "日程保存失败：\(error.localizedDescription)")
        }
    }

    private func sortedEvents(_ events: [CalendarEvent]) -> [CalendarEvent] {
        return events.sorted { a, b in
            if a.date != b.date { return a.date < b.date }
            let ta = a.time ?? ""
            let tb = b.time ?? ""
            if ta != tb { return ta < tb }
            let ca = a.createdAt ?? ""
            let cb = b.createdAt ?? ""
            if ca != cb { return ca < cb }
            return a.id < b.id
        }
    }

    private func eventDict(_ e: CalendarEvent) -> [String: Any] {
        return [
            "id": e.id,
            "date": e.date,
            "time": e.time ?? "",
            "text": e.text,
            "createdAt": e.createdAt ?? "",
            "updatedAt": e.updatedAt ?? ""
        ]
    }

    private func eventsGet(_ params: [String: Any]) -> [String: Any] {
        let dateFilter = (params["date"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fromFilter = (params["from"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let toFilter = (params["to"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !dateFilter.isEmpty && parseDayString(dateFilter) == nil {
            return failure("date_invalid", "日期格式无效（应为 YYYY-MM-DD）")
        }
        if !fromFilter.isEmpty && parseDayString(fromFilter) == nil {
            return failure("date_invalid", "起始日期格式无效（应为 YYYY-MM-DD）")
        }
        if !toFilter.isEmpty && parseDayString(toFilter) == nil {
            return failure("date_invalid", "结束日期格式无效（应为 YYYY-MM-DD）")
        }
        do {
            let all = try loadEvents()
            let filtered = all.filter { e in
                if !dateFilter.isEmpty && e.date != dateFilter { return false }
                if !fromFilter.isEmpty && e.date < fromFilter { return false }
                if !toFilter.isEmpty && e.date > toFilter { return false }
                return true
            }
            let sorted = sortedEvents(filtered)
            return ["ok": true, "events": sorted.map { eventDict($0) }, "total": sorted.count]
        } catch let f as CalendarFailure {
            return failure(f.code, f.msg)
        } catch {
            return failure("events_io", "读取日程失败")
        }
    }

    private func normalizeTime(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return "" }
        let parts = t.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1].count == 2,
              let h = Int(parts[0]), let m = Int(parts[1]),
              (0...23).contains(h), (0...59).contains(m) else { return nil }
        return "\(pad(h, 2)):\(pad(m, 2))"
    }

    private func eventsSave(_ params: [String: Any]) -> [String: Any] {
        let dateRaw = (params["date"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let parsed = parseDayString(dateRaw) else {
            return failure("date_invalid", "日期格式无效（应为 YYYY-MM-DD）")
        }
        let date = ymd(parsed.year, parsed.month, parsed.day)
        let textRaw = (params["text"] as? String) ?? ""
        let text = textRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            return failure("text_empty", "请输入日程内容")
        }
        if text.count > 200 {
            return failure("text_too_long", "日程内容过长（最多 200 字）")
        }
        let timeRaw = (params["time"] as? String) ?? ""
        guard let time = normalizeTime(timeRaw) else {
            return failure("time_invalid", "时间格式无效（应为 HH:mm）")
        }
        let idRaw = (params["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let stamp = ISO8601DateFormatter().string(from: Date())
        do {
            var events = try loadEvents()
            var result: CalendarEvent
            if idRaw.isEmpty {
                result = CalendarEvent(id: UUID().uuidString.lowercased(), date: date, time: time,
                                       text: text, createdAt: stamp, updatedAt: stamp)
                events.append(result)
            } else {
                guard let idx = events.firstIndex(where: { $0.id == idRaw }) else {
                    return failure("event_not_found", "日程不存在或已被删除")
                }
                events[idx].date = date
                events[idx].time = time
                events[idx].text = text
                events[idx].updatedAt = stamp
                result = events[idx]
            }
            let sorted = sortedEvents(events)
            try saveEvents(sorted)
            return ["ok": true, "event": eventDict(result), "events": sorted.map { eventDict($0) }, "total": sorted.count]
        } catch let f as CalendarFailure {
            return failure(f.code, f.msg)
        } catch {
            return failure("events_io", "日程保存失败")
        }
    }

    private func eventsDelete(_ params: [String: Any]) -> [String: Any] {
        let id = (params["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !id.isEmpty else { return failure("bad_params", "缺少日程 id") }
        do {
            var events = try loadEvents()
            guard let idx = events.firstIndex(where: { $0.id == id }) else {
                return failure("event_not_found", "日程不存在或已被删除")
            }
            events.remove(at: idx)
            let sorted = sortedEvents(events)
            try saveEvents(sorted)
            return ["ok": true, "events": sorted.map { eventDict($0) }, "total": sorted.count]
        } catch let f as CalendarFailure {
            return failure(f.code, f.msg)
        } catch {
            return failure("events_io", "删除日程失败")
        }
    }

    // MARK: - 设置（周起始日）

    private struct CalendarSettings: Codable {
        var weekStart: String?
    }

    private func settingsURL() -> URL {
        return URL(fileURLWithPath: featureDataDir("calendar")).appendingPathComponent("settings.json")
    }

    private func settingsGet() -> [String: Any] {
        var weekStart = "sunday"
        if let data = try? Data(contentsOf: settingsURL()),
           let s = try? JSONDecoder().decode(CalendarSettings.self, from: data),
           let w = s.weekStart, w == "sunday" || w == "monday" {
            weekStart = w
        }
        return ["ok": true, "settings": ["weekStart": weekStart]]
    }

    private func settingsSave(_ params: [String: Any]) -> [String: Any] {
        let weekStart = (params["weekStart"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "sunday"
        guard weekStart == "sunday" || weekStart == "monday" else {
            return failure("settings_invalid", "weekStart 只能是 sunday 或 monday")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(CalendarSettings(weekStart: weekStart)) else {
            return failure("settings_invalid", "设置编码失败")
        }
        do {
            try data.write(to: settingsURL(), options: .atomic)
        } catch {
            return failure("settings_io", "设置保存失败：\(error.localizedDescription)")
        }
        return ["ok": true, "settings": ["weekStart": weekStart]]
    }

    // MARK: - 数据概况

    private func metaAction() -> [String: Any] {
        let today = todayString()
        let (dataset, loadError) = loadHolidayDataset()
        var out: [String: Any] = [
            "ok": true,
            "today": today,
            "language": currentLanguage()
        ]
        out["data"] = holidayMeta(dataset, covered: dataset != nil, error: loadError)
        if let ds = dataset {
            let nextItems = ds.items.filter { $0.date >= today && $0.isOffDay }
            out["nextOffDay"] = nextItems.first?.date ?? ""
        }
        return out
    }

    // MARK: - 错误响应

    private func failure(_ code: String, _ msg: String) -> [String: Any] {
        return ["ok": false, "code": code, "msg": msg]
    }
}

/// 模块入口工厂（契约要求）
func makeCalendarModule() -> FeatureModule { CalendarModule.shared }
