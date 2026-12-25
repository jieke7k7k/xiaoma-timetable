/// 通用课表详情串解析器（WB_SPEC_266 §1）
///
/// 目标：把「键:值/键:值/…」结构的详情串（各校教务常见写法）拆成
/// 结构化字段——地点、教师；其余字段（教学班、学时、学分、考核方式…）
/// 一律丢掉，**绝不整坨塞进地点栏**。
///
/// 两个解析器共用（网页 `WebScheduleParser`、启发式 `HeuristicParser`），
/// 不允许各写一份。
///
/// 注意：本文件含全角括号转义（`\u3010` / `\u3011`），不要改回字面
/// 全角方括号——写入链路会吞掉它们。
class ScheduleDetailParser {
  ScheduleDetailParser._();

  /// 地点键：值是地点本身；`校区`段直接丢掉（地点栏只留教室本身，
  /// 与 course_display_formatter「隐藏地点里的校区」口径一致）。
  static const _roomKeys = {
    '场地',
    '教室',
    '地点',
    '课室',
    '上课地点',
  };

  /// 教师键：值是教师名。
  static const _teacherKeys = {
    '教师',
    '老师',
    '讲师',
    '任课教师',
    '授课教师',
    '主讲教师',
  };

  /// 丢弃键：整段丢掉，不进任何字段。
  static const _dropKeys = {
    '校区',
    '教学班',
    '教学班组成',
    '班级',
    '行政班',
    '课程性质',
    '课程性质简称',
    '考核方式',
    '课程学时组成',
    '周学时',
    '总学时',
    '学分',
    '重修标记',
    '课程代码',
    '课程号',
  };

  /// 地点类词尾：以这些字结尾的裸值是场地、不是人名
  /// （复用旧 WebScheduleParser 的 placeTails：教室/实验室/机房/操场/
  /// 体育馆/报告厅；再补场/馆/厅/堂/楼/室/中心，如田径场/大礼堂/实验楼）。
  static const _placeTails = {
    '教室', '实验室', '机房', '操场', '体育馆', '报告厅',
    '场', '馆', '厅', '堂', '楼', '室', '中心',
  };

  /// 裸值里绝不当教师的词（考核方式/课程性质的常见值）。
  static const _notTeacherWords = {
    '考试',
    '考查',
    '必修',
    '选修',
    '任选',
    '专基',
    '特色',
    '学科',
    '理论',
    '实验',
    '实践',
  };

  /// 节次标记：`(1-2节)` / `（1-2节）` / `第1-2节` / `1-2节`。
  static final _sectionRe = RegExp(
    r'[（(]?\s*\d{1,2}\s*[-~–—]\s*\d{1,2}\s*节\s*[)）]?'
    r'|第\s*\d{1,2}\s*节');

  /// 周次区间：`1-3周` / `1-3周(单)` / `1-3单周` 等。
  static final _weekRangeRe = RegExp(
    r'(?:[1-9]|[12]\d|30)\s*[-~–—]\s*(?:[1-9]|[12]\d|30)\s*'
    r'(?:[([（]?\s*[单双]\s*[)）\]]?\s*)?周'
    r'(?:\s*[([（]\s*[单双]周?\s*[)）\]]|\s*[单双](?:周|(?![\u4e00-\u9fa5])))?',
  );

  /// 单个周次：`9周`（前面不是区间的一部分）。
  static final _weekSingleRe =
      RegExp(r'(?<![-\d])(?:[1-9]|[12]\d|30)\s*周');

  /// 教室号口径（裸值用，全锚定，不匹配长串的子串）：
  /// - `16-222` / `3-305`（数字-数字，两侧不能再接数字，避免 `2026-2027` 被抠）；
  /// - `A301` / `AB12`（字母+数字）；
  /// - `獐210` / `文101`（汉字+数字，后面不能紧跟 `-数字`，避免 `给排水2024-1` 被抠）。
  static final _roomDashRe = RegExp(r'^\d{1,3}\s*[-—]\s*\d{2,4}$');
  static final _roomLetterRe = RegExp(r'^[A-Za-z]{1,2}\d{2,4}$');
  static final _roomChineseRe =
      RegExp(r'^[\u4e00-\u9fa5]{1,3}\d{2,4}$');
  static final _roomBuildingRe = RegExp(
    r'^[\u4e00-\u9fa5]{1,4}[A-Za-z]?\d{1,3}\s*[-—]\s*\d{2,4}$',
  );

  /// 楼名+字母+数字（无横杠）：`综合楼A301` / `实验楼B201`。
  static final _roomBuildingLetterRe =
      RegExp(r'^[\u4e00-\u9fa5]{1,4}[A-Za-z]\d{2,4}$');

  /// 字母-数字：`A-301` / `AB-12`。
  static final _roomLetterDashRe = RegExp(r'^[A-Za-z]{1,2}[-—]\d{2,4}$');

  /// 数字#数字：`16#222`。
  static final _roomHashRe = RegExp(r'^\d{1,3}\s*#\s*\d{2,4}$');

  /// 楼号-中文场地：`12-应用化学实验室（一）` / `12-分子生物学实验室`。
  /// 必须以场地词尾收尾，防「01-计算机导论」这类编号-课名被误认教室
  /// （g 293 审查 BLOCK #2）。
  static final _roomNumVenueRe = RegExp(
    r'^\d{1,3}[-—][\u4e00-\u9fa5]{0,8}'
    r'(实验室|教室|机房|操场|体育馆|报告厅|中心|场|馆|厅|堂|楼|室)'
    r'([（(].{1,2}[)）])?$',
  );

  /// 纯中文场地（无数字）：`音乐教室` / `化学实验室` / `田径场` /
  /// `体育馆` / `报告厅`——必须以地点词尾结尾才认，防人名误判。
  static final _roomVenueRe = RegExp(r'^[\u4e00-\u9fa5]{2,6}$');

  /// 人名口径（裸值用）：2–4 个汉字，去掉尾部括号（工号/职称）后判定。
  static final _personRe = RegExp(r'^[\u4e00-\u9fa5]{2,4}$');
  static final _trailingParenRe = RegExp(r'[（(][^）)]*[)）]\s*$');

  /// 行首括号标记：`【…】` / `[…]`（任意内容）与短括号 `（调）` / `(调)`。
  static final _leadingBracketRe = RegExp(
    r'^(\u3010[^\u3011]*\u3011|\[[^\]]*\]|[(（][^)）]{1,4}[)）])\s*',
  );

  /// 行尾标记与课程代码。
  static final _trailingMarkRe =
      RegExp(r'[▲△☆★⊙◎○●◆■□※\s]+$');
  static final _trailingCodeRe = RegExp(r'[-—]\d{4,}$');

  /// 解析详情串为地点与教师。
  ///
  /// 做法：先掐掉节次/周次（只取最后一段周次之后的部分，课名留在
  /// 周次之前，不进分类），再按 `/` `;` `；` 切段；每段按第一个
  /// `:` / `：` 切键值——认得的键各归各，不认得的键与无键裸值
  /// 按启发式认（像教室的进地点、像人名的进教师），其余丢掉。
  static ({String? classroom, String? teacher}) parseDetail(
    String detail,
  ) {
    var rest = _afterLastWeekOrSection(detail);
    String? classroom;
    String? teacher;

    // 先按 `/` 切段（段与段之间的分隔符）；段内再按 `;` `；` 切，
    // 但 `;` 也可能是值内分隔符（如教学班组成:药学2401;药学2402）：
    // `;` 后的残段只有含 `:`（新键值对）或跟在地点/教师键后时才独立成段，
    // 跟在丢弃键/未知键后的是上一值的延续，直接丢掉（不许漏进裸值启发式）。
    for (final part in rest.split('/')) {
      final fragments = part.split(RegExp(r'[;；]'));
      String? prevKey;
      for (var i = 0; i < fragments.length; i++) {
        final seg = fragments[i].trim();
        if (seg.isEmpty) continue;
        final colon = _firstColon(seg);
        if (colon >= 0) {
          final key = seg.substring(0, colon).trim().replaceAll(' ', '');
          final value = seg.substring(colon + 1).trim();
          prevKey = key;
          if (value.isEmpty) continue;
          if (_roomKeys.contains(key)) {
            classroom ??= _cleanRoomValue(value);
          } else if (_teacherKeys.contains(key)) {
            teacher ??= _cleanTeacherValue(value);
          } else if (_dropKeys.contains(key)) {
            // 丢弃键：整段丢掉，不进任何字段。
          }
          // 未知键：同样整段丢掉，不进任何字段。
        } else {
          final isValueContinuation = prevKey != null &&
              !_roomKeys.contains(prevKey) &&
              !_teacherKeys.contains(prevKey);
          if (isValueContinuation) continue;
          prevKey = null;
          // 无键裸值：按空白切 token 逐个认。
          for (final token in seg.split(RegExp(r'\s+'))) {
            // 浙师大教务网页版单元格：地点/教师行带图标字形前缀，
            // 地点行是「主校区(金华)16-102」无键裸值。先剥图标字形，
            // 再剥校区前缀，剩下的教室号/人名才认得出（2026-12-25 实测）。
            // 图标字形只剥私有区（PUA）码位，不动合法符号前缀
            // （g 293 审查 BLOCK #3）。
            var t = token.trim().replaceAll(
              RegExp(r'^[\uE000-\uF8FF\uFFFD]+'),
              '',
            );
            // 校区前缀只剥行首的「X校区(城市)」且剥完剩下的确实像教室
            // 才生效；「主校区教学楼」这类整段是场地名的不截断
            // （g 293 审查 BLOCK #1）。
            final campusHead = RegExp(
              r'^[\u4e00-\u9fa5]{1,4}校区([（(][^)）]{1,4}[)）])?',
            ).firstMatch(t);
            if (campusHead != null && campusHead.end < t.length) {
              final rest = t.substring(campusHead.end);
              if (RegExp(r'^[0-9A-Za-z]').hasMatch(rest) && _looksLikeRoom(rest)) {
                t = rest;
              }
            }
            if (t.isEmpty) continue;
            if (classroom == null && _looksLikeRoom(t)) {
              classroom = t.replaceAll(' ', '');
            } else if (teacher == null && _looksLikeTeacher(t)) {
              teacher = _cleanTeacherValue(t);
            }
            // 其余裸值丢掉。
          }
        }
      }
    }
    return (classroom: classroom, teacher: teacher);
  }

  /// 取详情串里最后一段周次/节次之后的部分（课名留在周次之前）。
  /// 没有周次/节次时返回原文。
  static String _afterLastWeekOrSection(String detail) {
    var end = -1;
    for (final m in _weekRangeRe.allMatches(detail)) {
      if (m.end > end) end = m.end;
    }
    for (final m in _weekSingleRe.allMatches(detail)) {
      if (m.end > end) end = m.end;
    }
    for (final m in _sectionRe.allMatches(detail)) {
      if (m.end > end) end = m.end;
    }
    if (end < 0) return detail;
    return detail.substring(end);
  }

  static int _firstColon(String seg) {
    final a = seg.indexOf(':');
    final b = seg.indexOf('：');
    if (a < 0) return b;
    if (b < 0) return a;
    return a < b ? a : b;
  }

  /// 地点值清理：尾部括号内容 ≤2 字时保留（是教室本身的一部分，如
  /// 「12-分析化学实验室（二）」里的「（二）」）；超过 2 字才去掉
  /// （长括号是备注类文字）。空值返回 null。
  static String? _cleanRoomValue(String value) {
    var v = value.replaceAll(' ', '').trim();
    final m = _trailingParenRe.firstMatch(v);
    if (m != null) {
      final matched = m.group(0)!;
      final inner = matched.substring(1, matched.length - 1).trim();
      if (inner.length > 2) v = v.substring(0, m.start);
    }
    return v.isEmpty ? null : v;
  }

  /// 教师值清理：去尾部括号（工号/职称）与空白；超长的值不要。
  static String? _cleanTeacherValue(String value) {
    final v =
        value.replaceAll(_trailingParenRe, '').replaceAll(' ', '').trim();
    if (v.isEmpty || v.length > 10) return null;
    return v;
  }

  static bool _looksLikeRoom(String token) {
    final t = token.replaceAll(' ', '');
    if (t.length < 2 || t.length > 16) return false;
    if (_roomDashRe.hasMatch(t) ||
        _roomLetterRe.hasMatch(t) ||
        _roomChineseRe.hasMatch(t) ||
        _roomBuildingRe.hasMatch(t) ||
        _roomBuildingLetterRe.hasMatch(t) ||
        _roomLetterDashRe.hasMatch(t) ||
        _roomHashRe.hasMatch(t) ||
        _roomNumVenueRe.hasMatch(t)) {
      return true;
    }
    // 纯中文场地：必须以地点词尾结尾（如音乐教室/田径场/体育馆）。
    return _roomVenueRe.hasMatch(t) &&
        _placeTails.any(t.endsWith);
  }

  static bool _looksLikeTeacher(String token) {
    final t = token
        .replaceAll(_trailingParenRe, '')
        .replaceAll(' ', '')
        .trim();
    if (_notTeacherWords.contains(t)) return false;
    // 地点类词尾不是人名（音乐教室/化学实验室/田径场等不许当教师）。
    if (_placeTails.any(t.endsWith)) return false;
    return _personRe.hasMatch(t);
  }

  /// 清理课名：去行首括号标记（任意内容）、行尾符号标记与尾部课程代码。
  static String cleanCourseName(String name) {
    var t = name.trim();
    while (true) {
      final m = _leadingBracketRe.firstMatch(t);
      if (m == null) break;
      t = t.substring(m.end).trim();
    }
    t = t.replaceAll(_trailingMarkRe, '');
    t = t.replaceAll(_trailingCodeRe, '');
    return t.trim();
  }
}
