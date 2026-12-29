# 节假日数据说明（china-holidays.json）

## 来源

- 复制自本机已安装的浮引 App 本地资源：`/Applications/浮引.app/Contents/Resources/china-holidays.json`（仅复制一次，运行时不依赖浮引安装）。
- 文件内自带的来源信息原样保留：
  - `source`: `github.com/NateScarlet/holiday-cn (State Council notices), synced daily by fuguang-calendar-data`
  - `version`: `holiday-cn-2007-2027`
  - `updatedAt`: `2026-11-05`
  - `schemaVersion`: `1`
- 原始数据来自国务院办公厅节假日安排公告（holiday-cn 项目整理），浮引按日同步。本模块只读复制品。

## 文件结构（已校验可完整解析）

```json
{
  "schemaVersion": 1,
  "version": "holiday-cn-2007-2027",
  "updatedAt": "2026-11-05",
  "source": "github.com/NateScarlet/holiday-cn (State Council notices), synced daily by fuguang-calendar-data",
  "years": [2007, 2008, ..., 2027],
  "items": [
    { "name": "元旦", "date": "2006-12-30", "isOffDay": false },
    { "name": "元旦", "date": "2007-01-01", "isOffDay": true }
  ]
}
```

- 顶层 6 个字段：`schemaVersion`、`version`、`updatedAt`、`source`、`years`、`items`；条目只有 `name`、`date`（`YYYY-MM-DD`）、`isOffDay` 三个字段。
- 校验结果（2026-12-28 用 Python 校验）：JSON 可解析；`items` 共 **712** 条，无缺字段、无非法日期、无重复日期；`isOffDay` 全为布尔；休（`true`）**574** 条、班/调休（`false`）**138** 条。
- 覆盖年份：声明 `years` 为 **2007–2027**（21 个年份）；`items` 日期范围 **2006-12-30 至 2027-10-09**。多出的 2006-12-30/31 是 2007 年元旦的调休上班日，后端用 `yearSet`（声明年份 ∪ 条目年份）判断覆盖，所以 2007-01 与 2006-12 都能拿到正确标记；`years` 字段对前端只输出声明年份 2007–2027。
- 2027 年条目：34 条（元旦、春节、清明、劳动、端午、中秋、国庆 7 组，休 7 天以上的假期由相邻周末/调休拼成；`maxDate` 为 2027-10-09，即 2027 国庆调休上班日）。
- 特殊名称（同一天跨两个节日）：`国庆节·中秋节`（2020）、`中秋节·国庆节`（2017）、`抗战胜利纪念日`（2015），模块英文名映射已覆盖。

## 后端如何合并（CalendarModule.swift）

- `calendar.month(year, month)`：按日期查 `itemsByDate`，命中则 `holiday: {name, nameEn, isOffDay}`，`isOffDay=true` 显示「休」角标、`false` 显示「班」角标；未命中时 `isOffDay` 仅用于统计（周末=休）。`stats`：`workdays` 上班天数、`restDays` 休息天数、`holidays`（= `holidayOffDays` 法定休假天数）、`makeupDays` 调休上班天数、`weekends`、`total`、`holidayNames`、`covered`、`dataAvailable`。
- `calendar.yearHolidays(year)`：按节日名 + 间隔 >14 天分组为独立假期（同名跨年如 2007/2008 元旦自动分开；2006-12-30 至 2007-01-03 的跨年假期归入下一年）。每组返回 `start`/`end`（含调休首尾的整体起止，供计算用）与 `firstOffDay`/`lastOffDay`（首个/最后一个休假日，前端展示假期区间用），`offDays`、`makeupDays` 为逐日列表。`upcoming`/`next` 基于全量数据计算下一个不早于今天的休假日与倒计时；超出数据范围（当前 today > 2027-10-09）时 `beyondData=true`。
- 数据加载顺序：环境变量 `LIUGUANG_CALENDAR_HOLIDAY_JSON` → `featureResourceDir("calendar") + "/china-holidays.json"`（运行时目录，主代理把 `features/calendar` 复制到支持目录即命中）→ `kResDir + "/features/calendar/..."` → `Bundle.main.resourcePath + "/features/calendar/..."` → `Bundle.main.resourcePath + "/china-holidays.json"` → 构建资源目录回退 `~/Library/Application Support/流量看板/构建资源/features/calendar/china-holidays.json`。
- 加载失败（缺失 / 空 items / 解析错误）不会让页面空白：`calendar.month` 与 `calendar.yearHolidays` 都返回 `data.available=false` + `data.error`，前端显示黄色横幅与年卡提示，统计退化为按周末推算，休/班标记暂缺。
- 缓存：`loadHolidayDataset()` 首次成功后在内存缓存（`holidayCache`）；前端按年份缓存 `yearHolidays`，`retryYear` 清缓存重取。

## 注意事项

1. **数据更新**：数据截至 2026-11-05，覆盖到 2027-10-09。之后年份的节假日安排需替换同名 JSON 文件（保持 schemaVersion 1、items 同结构）。替换后 `calendar.meta` / 年卡来源行会自动显示新版本与更新日期。
2. **时区**：所有日期由本机时区 `Calendar(identifier: .gregorian)`（`TimeZone.current`）正午 12:00 计算，避免 UTC 偏移错一天；前端 `localToday()` 用本地时间。
3. **农历**：使用 `Calendar(identifier: .chinese)`；闰月显示「闰X月」（已实测 2023 闰二月），初一显示月名（正月/腊月/闰二月等），其余显示「初二」等；闰月不套用传统节日；除夕按「腊月最后一天」判定（2024-02-09 腊月三十、2025-01-28 腊月廿九均正确）。
4. **二十四节气**：采用 Meeus 太阳视黄经低精度算法（求根到 1e-7 度，代码注释称误差约数分钟，足够判定日期），节气交节时刻换算成本机时区日期（与农历一致，按 `TimeZone.current`）。已与 2023–2026 年公开日历核对（如 2026 立春 2/4、雨水 2/18、冬至 12/22、大雪 12/7）一致。**已知限制**：交节时刻恰好在深夜/凌晨零点附近时，非中国时区用户的节气日期可能相差一天；1900–2100 全区间都会输出节气，未做逐年人工核对；如发现错标可关闭/调整 `solarTerms(for:)` 的年份范围。
5. **禁止运行时依赖浮引**：模块运行只读自己目录（或复制后的支持目录）里的 `china-holidays.json`，不读 `/Applications/浮引.app`。
6. **测试数据目录**：模块数据（events.json、settings.json）写入 `featureDataDir("calendar")`（由宿主 `kSupport` 决定），测试时用 `LIUGUANG_DATA_DIR` 指向临时目录隔离，不污染真实数据。
