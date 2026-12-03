/// §9 导入时开学日期默认锚点与当前周数核对工具（纯函数）
class TermStartDateHelper {
  /// 匹配教务页常见当前周文案：「第8周」「第 12 周」「当前周：第5周」「当前第3周」
  static final RegExp _currentWeekReg = RegExp(r'第\s*(\d{1,2})\s*周');

  /// 把日期钳制到 [firstDate, lastDate] 闭区间内（合并 (d2)：F27/F42/F44/F48 共用；
  /// 只共享写法、不统一范围，各调用方自带范围常量）
  static DateTime clampDate(DateTime date, DateTime firstDate, DateTime lastDate) {
    if (date.isBefore(firstDate)) return firstDate;
    if (date.isAfter(lastDate)) return lastDate;
    return date;
  }

  /// 计算指定日期所在周的周一（归零到 00:00:00）
  static DateTime mondayOfWeek(DateTime date) {
    final normalized = DateTime(date.year, date.month, date.day);
    // DateTime.monday == 1；按日历天减法，避免夏令时跨日漂移
    return DateTime(
      normalized.year,
      normalized.month,
      normalized.day - (normalized.weekday - 1),
    );
  }

  /// §9 默认开学日期锚点（WB_SPEC_270 补：存名义开学日本身）：
  /// - 秋季学期（8月~次年1月）：取该学年 9 月 1 日
  /// - 春季学期（2月~7月）：取当年 3 月 1 日
  /// 返回值不再对齐周一：周数计算（WeekCalc.currentWeek / weekDatesOf /
  /// TermStartDateHelper.calculateWeekNumber）内部先取当周周一，存 9.1（周二）
  /// 与存 8.31（周一）算出的周次完全一致。
  static DateTime defaultStartDateFor(DateTime now) {
    if (now.month >= 8) {
      return DateTime(now.year, 9, 1);
    } else if (now.month == 1) {
      return DateTime(now.year - 1, 9, 1);
    } else {
      return DateTime(now.year, 3, 1);
    }
  }

  /// 本季默认开学日 + 另一季默认开学日（WB_SPEC_270 §2.3：新建学期表单快捷日期）。
  ///
  /// 本季 = [defaultStartDateFor]；另一季 = 相邻季节的默认开学日：
  /// 本季是秋季（9 月）→ 次年 3 月 1 日；本季是春季（3 月）→
  /// 当年 9 月 1 日；1 月（本季取上年 9 月）→ 当年 3 月。
  /// 两值均为名义开学日（9.1 / 3.1 本身，不对齐周一）。
  static ({DateTime season, DateTime other}) seasonDefaultPair(DateTime now) {
    final season = defaultStartDateFor(now);
    final DateTime other;
    if (season.month >= 8) {
      other = DateTime(season.year + 1, 3, 1);
    } else {
      other = DateTime(season.year, 9, 1);
    }
    return (season: season, other: other);
  }

  /// 根据第 1 周周一 [startDate] 与参考日期 [today] 计算当前是第几周（1-based）
  /// 若 [today] 早于开学日期，返回 0 或负数
  static int calculateWeekNumber({
    required DateTime startDate,
    required DateTime today,
  }) {
    final startMonday = mondayOfWeek(startDate);
    // 先转 UTC 日历日期再作差，消除夏令时切换日 23/25 小时导致的截断误差
    final startUtc =
        DateTime.utc(startMonday.year, startMonday.month, startMonday.day);
    final todayUtc = DateTime.utc(today.year, today.month, today.day);
    final diffDays = todayUtc.difference(startUtc).inDays;
    if (diffDays < 0) return 0;
    return (diffDays ~/ 7) + 1;
  }

  /// 根据教务页读到的「当前第 X 周」反推建议的开学日期（第 1 周周一）
  static DateTime suggestStartDateFromCurrentWeek({
    required int detectedCurrentWeek,
    required DateTime today,
  }) {
    final thisMonday = mondayOfWeek(today);
    return DateTime(
      thisMonday.year,
      thisMonday.month,
      thisMonday.day - (detectedCurrentWeek - 1) * 7,
    );
  }

  /// 从教务页文本中抽取当前第 X 周（1~30 合理范围内）；读不到返回 null
  static int? extractCurrentWeekFromText(String? text) {
    if (text == null || text.trim().isEmpty) return null;
    final match = _currentWeekReg.firstMatch(text);
    if (match == null) return null;
    final week = int.tryParse(match.group(1)!);
    if (week == null || week < 1 || week > 30) return null;
    return week;
  }
}
