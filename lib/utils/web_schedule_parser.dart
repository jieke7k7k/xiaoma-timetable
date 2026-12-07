import '../models/course.dart';
import '../models/time_slot.dart';
import 'morandi_palette.dart';
import 'schedule_detail_parser.dart';
import 'term_start_date_helper.dart';
import 'time_slots_checker.dart';
import 'week_parser.dart';

/// 网页课表解析结果（教务导入 1.3.0）
class WebScheduleResult {
  final List<Course> courses;
  final List<String> errors;

  /// 页面里找到的表格数与扫描过的非空单元格数（失败时给用户定位用）
  final int tablesFound;
  final int cellsScanned;

  /// §8：从教务课表页节次栏直接抽取到的每节起止时间（读不到为空）；
  /// 主表节次栏优先，独立节次时间表与页面全文作兜底（§10）
  final List<TimeSlot> extractedTimeSlots;

  /// §9：从教务课表页读到的当前第 X 周（读不到为 null）
  final int? detectedCurrentWeek;

  const WebScheduleResult(
    this.courses,
    this.errors, {
    this.tablesFound = 0,
    this.cellsScanned = 0,
    this.extractedTimeSlots = const [],
    this.detectedCurrentWeek,
  });
}

/// 教务网页课表解析器
///
/// 输入是 WebView 注入脚本回传的页面表格结构（见 web_import_page 的抓取脚本）：
/// `{tables: [{rows: [[{t, rs, cs}, ...], ...]}]}`。
/// 思路与 WakeUp 等主流课表软件一致：定位含「星期一…星期日」表头的表格，
/// 列→星期、行→节次，结合单元格文本里的「(3-4节)1-16周 地点 教师」解析课程。
/// 单元格文本按行状态机切分多门课；解析不准的条目交给核对页人工修正，
/// 这里只保证「认得出的尽量认对，认不出的明确计数」。
class WebScheduleParser {
  WebScheduleParser._();

  /// 「共 M 个排课节次」里的 M（WB_SPEC_231 第 5.4 节）：
  /// 各门课每周排课节数之和 —— Σ(endSection - startSection + 1)。
  ///
  /// 口径：按课程在目标学期的每周排课算，不按周次展开（14 门课、每门每周 2 节
  /// → M = 28）。与核对页 AppBar 的「N 门」同一个数据源，两处数字不会打架。
  static int countWeeklySections(List<Course> courses) {
    var total = 0;
    for (final c in courses) {
      final span = c.endSection - c.startSection + 1;
      if (span > 0) total += span;
    }
    return total;
  }

  /// 合并两份作息：主表节次栏优先，松散来源只补主表没有的节次。
  /// 取舍规则：主表 > 松散；松散来源内部，显式行同一节次以后出现的为准，
  /// 裸行按出现顺序填最低空闲节次；松散来源顺序为先无表头表、后页面全文。
  static List<TimeSlot> _mergeSlots(
    List<TimeSlot> main,
    List<TimeSlot> loose,
  ) {
    final bySection = {for (final s in main) s.section: s};
    for (final s in loose) {
      bySection.putIfAbsent(s.section, () => s);
    }
    final result = bySection.values.toList()
      ..sort((a, b) => a.section.compareTo(b.section));
    return result;
  }

  static final _weekdayNames = <String, int>{
    '星期一': 1,
    '周一': 1,
    '星期二': 2,
    '周二': 2,
    '星期三': 3,
    '周三': 3,
    '星期四': 4,
    '周四': 4,
    '星期五': 5,
    '周五': 5,
    '星期六': 6,
    '周六': 6,
    '星期日': 7,
    '周日': 7,
    '星期天': 7,
    '周天': 7,
  };

  // B25②：每个周次区间独立捕获紧邻的单/双周局部后缀（兼容「1-7单周」「1-7周(单)」「1-7周单」），
  // 并用负向前瞻避免误吞紧跟其后的中文教室名（如「1-16周 双创中心」里的「双」）。
  static final _weekRangeRe = RegExp(
    r'(\d+)\s*[-~–—]\s*(\d+)\s*(?:[([（]?\s*([单双])\s*[)）\]]?\s*)?周'
    r'(?:\s*[([（]\s*([单双])周?\s*[)）\]]|\s*([单双])(?:周|(?![\u4e00-\u9fa5])))?',
  );
  static final _weekSingleRe = RegExp(r'(?<![-\d])(\d+)\s*周');
  // WB_SPEC_271 SS2：密集格式里的「课名+⊙N周」锚点（如「水处理生物学⊙6周」）
  static final _soloWeekRe =
      RegExp(r'⊙\s*(\d+)\s*(?:[-~–—]\s*(\d+))?\s*周');
  // WB_SPEC_271 SS1(A)：教务页底部的「实践课程：…」备注行，不是课
  static final _noteLabelRe =
      RegExp(r'^(实践课程|实习|毕业设计|毕业论文)[：:]');
  // 全角方括号（写文件链路会吞字面方括号，一律用转义）
  static const _lBracket = '\u3010';
  static const _rBracket = '\u3011';
  static final _sectionRe = RegExp(
    r'[（(]?\s*(\d+)\s*[-~–—]\s*(\d+)\s*节\s*[)）]?',
  );
  static final _sectionSingleRe = RegExp(r'第\s*(\d+)\s*节');
  // WB_SPEC_274：课程详情里的时间段（HH:mm-HH:mm），用于按时间推算节次。
  static final _courseTimeRangeRe = RegExp(
    r'(\d{1,2})\s*[:：]\s*(\d{2})\s*[-~～–—]\s*(\d{1,2})\s*[:：]\s*(\d{2})',
  );
  static WebScheduleResult parse(
    Map<String, dynamic> payload, {
    required int semesterId,
    int totalWeeks = 30,
  }) {
    final tables = (payload['tables'] as List?) ?? const [];
    final courses = <Course>[];
    final errors = <String>[];
    var cellsScanned = 0;
    final seen = <String>{};
    // WB_SPEC_274：与 courses 一一对应的来源详情文本（供时间推算后处理用）。
    final courseDetailTexts = <String>[];
    // §8：逐行行首标签文本（节次栏），解析完统一抽每节起止时间
    final sectionColumnTexts = <String>[];
    // §10：松散来源（独立节次时间表、页面全文），主表没读到时间时兜底
    final looseTexts = <String>[];

    for (final t in tables) {
      final rowsRaw = (t as Map)['rows'] as List?;
      if (rowsRaw == null || rowsRaw.length < 3) continue;
      final grid = _expand(rowsRaw);
      if (grid.isEmpty) continue;

      // 定位表头行：含 ≥4 个星期名的行
      var headerRow = -1;
      var colWeekday = <int, int>{};
      for (var r = 0; r < grid.length && r < 4; r++) {
        final map = <int, int>{};
        for (var c = 0; c < grid[r].length; c++) {
          final wd = _weekdayNames[grid[r][c].trim()];
          if (wd != null) map[c] = wd;
        }
        if (map.length >= 4) {
          headerRow = r;
          colWeekday = map;
          break;
        }
      }
      if (headerRow < 0) {
        // §10：没有星期表头的表也可能是独立的节次时间栏（正方新版等系统
        // 的节次时间栏常是单独的表或在表格之外），把每行单元格拼成一行
        // 收进松散来源再筛（整行拼起来筛，才能把「办公时间 08:00-12:00」
        // 这类行挡在外面）；课程仍不从这类表里认。
        // 2.14.2：先验——只有整表能读出 ≥2 节作息时才收；单行「编号 时间」
        // （如通知表里的一行）不收，避免把任意无表头表的编号+时间误认成作息。
        final rowTexts = [for (final row in grid) row.join(' ')];
        if (TimeSlotsChecker.extractFromLooseTexts(rowTexts).length >= 2) {
          looseTexts.addAll(rowTexts);
        }
        continue;
      }

      // 逐行推进节次：行首标签给出显式节次时优先，否则顺序递增
      var nextSection = 1;
      for (var r = headerRow + 1; r < grid.length; r++) {
        final row = grid[r];
        var rowStart = nextSection;
        // 行首（星期列之前）的标签：如「1」「1-2」「第3节」「08:00-08:40」
        final labelText = <String>[
          for (var c = 0; c < row.length; c++)
            if (!colWeekday.containsKey(c)) row[c],
        ].join(' ');
        // §8：行首标签就是节次栏文本，留待解析完抽时间
        sectionColumnTexts.add(labelText);
        final lm = RegExp(r'(\d+)\s*[-~–—]\s*(\d+)').firstMatch(labelText);
        final ls = RegExp(r'^\s*(\d+)\s*$').firstMatch(labelText.trim());
        if (lm != null &&
            !labelText.contains(':') &&
            !labelText.contains('：')) {
          rowStart = int.parse(lm.group(1)!);
          nextSection = int.parse(lm.group(2)!) + 1;
        } else if (ls != null) {
          rowStart = int.parse(ls.group(1)!);
          nextSection = rowStart + 1;
        } else {
          nextSection = rowStart + 1;
        }

        // WB_SPEC_271 SS2：行尾节次（行标签「3-4」即该行占 3-4 两节）
        final rowEnd = nextSection - 1;
        colWeekday.forEach((col, weekday) {
          if (col >= row.length) return;
          final cell = row[col];
          if (cell.trim().isEmpty) return;
          cellsScanned++;
          final blocks = _splitBlocks(cell);
          for (final b in blocks) {
            final course = _blockToCourse(
              b,
              weekday: weekday,
              rowStart: rowStart,
              rowEnd: rowEnd,
              semesterId: semesterId,
              totalWeeks: totalWeeks,
              colorIndex: courses.length,
            );
            if (course == null) {
              // g 271 第一轮建议 3：多行备注行（首行成名、次行含周次）被过滤后
              // 不应再进 errors 弹窗误报。
              if (b.name.isNotEmpty && !_noteLabelRe.hasMatch(b.name)) {
                errors.add('「${b.name}」缺少周次信息，已跳过');
              }
              continue;
            }
            final key =
                '${course.name}|${course.dayOfWeek}|${course.startSection}|${course.endSection}|${course.weeks}';
            if (seen.add(key)) {
              courses.add(course);
              courseDetailTexts.add(b.details.join(' '));
            }
          }
        });
      }
    }
    // §8：从行首节次栏文本抽每节起止时间；§9：从页面标题抽当前第 X 周。
    // §10：主表行首只有节次号、没带时间时，用独立节次时间表与页面全文兜底。
    // 标题里没有「第 X 周」时 detectedCurrentWeek 为 null，导入后不弹窗核对周数。
    final allText = payload['allText'] as String?;
    if (allText != null && allText.isNotEmpty) {
      looseTexts.addAll(allText.split('\n'));
    }
    final extractedTimeSlots = _mergeSlots(
      TimeSlotsChecker.extractFromSectionTexts(sectionColumnTexts),
      TimeSlotsChecker.extractFromLooseTexts(looseTexts),
    );
    // WB_SPEC_274：按时间推算节次（后处理）。
    // 详情文本里有时间段、且没有显式节次 "(N-M节)" 的课，用时间段对照作息表
    // 重算起止节次（覆盖行标签兜底的结果）；显式节次优先，不动。
    if (extractedTimeSlots.isNotEmpty) {
      for (var i = 0; i < courses.length; i++) {
        final detailText = courseDetailTexts[i];
        // g 第一轮建议：单节显式标记（如"第11节"）也是显式节次，同样跳过推算。
        if ((_sectionRe.hasMatch(detailText.replaceAll('周', '')) &&
                detailText.contains('节')) ||
            _sectionSingleRe.hasMatch(detailText)) {
          continue;
        }
        final tm = _courseTimeRangeRe.firstMatch(detailText);
        if (tm == null) continue;
        final startTime =
            '${tm.group(1)!.padLeft(2, '0')}:${tm.group(2)!}';
        final endTime =
            '${tm.group(3)!.padLeft(2, '0')}:${tm.group(4)!}';
        final inferred = inferSectionsFromTimeRange(
          startTime,
          endTime,
          extractedTimeSlots,
        );
        if (inferred == null) continue;
        final course = courses[i];
        if (course.startSection == inferred.startSection &&
            course.endSection == inferred.endSection) {
          continue;
        }
        courses[i] = course.copyWith(
          startSection: inferred.startSection,
          endSection: inferred.endSection,
        );
      }
    }
    // B25①：title 抽不到当前周时回退扫描页面全文 allText
    final detectedCurrentWeek =
        TermStartDateHelper.extractCurrentWeekFromText(
              payload['title'] as String?,
            ) ??
            TermStartDateHelper.extractCurrentWeekFromText(allText);
    return WebScheduleResult(
      courses,
      errors,
      tablesFound: tables.length,
      cellsScanned: cellsScanned,
      extractedTimeSlots: extractedTimeSlots,
      detectedCurrentWeek: detectedCurrentWeek,
    );
  }

  /// 展开 rowspan/colspan 为逻辑网格（每个逻辑格都是文本）
  static List<List<String>> _expand(List rowsRaw) {
    final grid = <List<String>>[];
    final carry = <int, Map<int, String>>{}; // row -> col -> text（跨行占用）
    for (var r = 0; r < rowsRaw.length; r++) {
      final row = <String>[];
      final cells = rowsRaw[r] as List;
      var c = 0;
      void fillCarried() {
        while (carry[r]?.containsKey(c) ?? false) {
          row.add(carry[r]![c]!);
          c++;
        }
      }

      for (final cellRaw in cells) {
        fillCarried();
        final m = cellRaw as Map;
        final text = (m['t'] as String?) ?? '';
        // B25③：限制 rowspan/colspan 上限，防止畸形 HTML 导致网格内存暴涨
        final rs = ((m['rs'] as num?)?.toInt() ?? 1).clamp(1, 50);
        final cs = ((m['cs'] as num?)?.toInt() ?? 1).clamp(1, 50);
        for (var k = 0; k < cs; k++) {
          row.add(text);
          if (rs > 1) {
            for (var dr = 1; dr < rs; dr++) {
              carry.putIfAbsent(r + dr, () => {})[c] = text;
            }
          }
          c++;
        }
      }
      fillCarried();
      grid.add(row);
    }
    // 对齐列数
    final width = grid.fold<int>(0, (a, r) => r.length > a ? r.length : a);
    for (final row in grid) {
      while (row.length < width) {
        row.add('');
      }
    }
    return grid;
  }

  /// 单元格文本 → 课程块：行状态机切分（一格多课时按「课名行+详情行」分组）
  static List<_Block> _splitBlocks(String cellText) {
    final lines = cellText
        .split(RegExp(r'[\n\r]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final blocks = <_Block>[];
    _Block? cur;
    final pendingFields = <String>[];

    void flush() {
      if (cur != null) {
        cur!.fields.addAll(pendingFields);
        pendingFields.clear();
        blocks.add(cur!);
        cur = null;
      }
    }

    for (final line in lines) {
      final isDetail =
          _weekRangeRe.hasMatch(line) || _weekSingleRe.hasMatch(line);
      final isSectionOnly = !isDetail && _sectionRe.hasMatch(line);
      if (isDetail || isSectionOnly) {
        if (cur != null && cur!.hasDetail && pendingFields.isNotEmpty) {
          // 上一门课已完整：pending 的最后一行是新课名，其余归上一门课
          final name = pendingFields.removeLast();
          cur!.fields.addAll(pendingFields);
          pendingFields.clear();
          blocks.add(cur!);
          cur = _Block(name)..details.add(line);
        } else if (cur != null &&
            cur!.hasDetail &&
            pendingFields.isEmpty &&
            _looksLikeNewEntry(line)) {
          // W2：一格多条详情（同一门课换教师/换周次）：新详情独立成块，
          // 课名继承；裸周次延续行（`9-16周`）仍并进当前块。
          blocks.add(cur!);
          cur = _Block(cur!.name)..details.add(line);
        } else {
          cur ??= _Block('');
          cur!.details.add(line);
        }
      } else {
        // 字段行：可能是课名、地点或教师
        if (cur == null) {
          cur = _Block(line);
        } else if (!cur!.hasDetail && cur!.name.isEmpty) {
          cur!.name = line;
        } else if (!cur!.hasDetail) {
          cur!.fields.add(line);
        } else {
          pendingFields.add(line);
        }
      }
    }
    flush();
    // WB_SPEC_271 SS2：一格多课挤在一行（「课名⊙N周…调标记课名⊙N周…」）时按 ⊙ 锚点拆块，
    // 否则整段成一门巨名课、周次全并在一起。
    return _splitDenseBlocks(blocks);
  }

  /// 一格多课密集文本拆分：块的详情里有 >=2 个「⊙N周」锚点时，按锚点拆成多块。
  /// 每门课的名字取锚点前最后一个分隔段（分隔符：斜杠、分号或方括号调标记）。
  static List<_Block> _splitDenseBlocks(List<_Block> blocks) {
    final out = <_Block>[];
    for (final b in blocks) {
      final text = b.details.join(' ');
      final anchors = _soloWeekRe.allMatches(text).toList();
      if (anchors.length < 2) {
        out.add(b);
        continue;
      }
      final starts = <int>[];
      for (var i = 0; i < anchors.length; i++) {
        final from = i == 0 ? 0 : anchors[i - 1].end;
        starts.add(_denseNameStart(text, from, anchors[i].start));
      }
      var splitOk = true;
      final subs = <_Block>[];
      for (var i = 0; i < anchors.length; i++) {
        final name =
            text.substring(starts[i], anchors[i].start).trim();
        if (name.isEmpty) {
          splitOk = false;
          break;
        }
        final segEnd =
            i + 1 < anchors.length ? starts[i + 1] : text.length;
        var seg = text.substring(starts[i], segEnd);
        seg = _trimTrailingSeparators(seg);
        if (seg.isEmpty) {
          splitOk = false;
          break;
        }
        final nb = _Block(name)..details.add(seg);
        nb.fields.addAll(b.fields);
        subs.add(nb);
      }
      // 任一子块名字/段为空就不拆，保留原块（宁可巨名也不丢课）
      out.addAll(splitOk ? subs : [b]);
    }
    return out;
  }

  /// 锚点前最后一个分隔段的起点：从锚点往回找最后一个分隔符
  ///（斜杠、分号或方括号调标记），起点在它之后；没有分隔符时从 from 起。
  static int _denseNameStart(String text, int from, int anchorStart) {
    var start = from;
    for (var i = anchorStart - 1; i >= from; i--) {
      final ch = text[i];
      if (ch == '／' || ch == '/' || ch == ';' || ch == '；') {
        start = i + 1;
        break;
      }
      if (ch == _rBracket) {
        start = i + 1;
        break;
      }
    }
    return start;
  }

  /// 去掉段尾残留的分隔符（方括号调标记、斜杠、分号与空白）
  static String _trimTrailingSeparators(String seg) {
    var s = seg.trim();
    while (true) {
      if (s.endsWith(_rBracket)) {
        final open = s.lastIndexOf(_lBracket);
        if (open < 0) break;
        s = s.substring(0, open).trim();
        continue;
      }
      if (s.isEmpty) break;
      final last = s[s.length - 1];
      if (last == '／' || last == '/' || last == ';' || last == '；') {
        s = s.substring(0, s.length - 1).trim();
        continue;
      }
      break;
    }
    return s;
  }

  /// 密集格式兜底：周次锚点之后是「校区 + 教室 + 老师 + (学期)-代码…」。
  /// 教室取锚点后第一个「汉字 + 数字」（如獐211、给排水室1）；老师取教室后紧跟的
  /// 2–4 个汉字（遇括号/横线/数字/行尾即停；末尾若重复课名先去掉）。
  static ({String? classroom, String? teacher}) _extractDenseRoomTeacher(
    String detailText,
    String courseName,
  ) {
    final weekAnchor = RegExp(
      r'⊙\s*\d+(?:\s*[-~–—]\s*\d+)?\s*周|\d+\s*周',
    ).firstMatch(detailText);
    if (weekAnchor == null) return (classroom: null, teacher: null);
    var rest = detailText.substring(weekAnchor.end);
    // 去掉开头的校区（如「黑石礁校区」）
    final campus = RegExp(r'^.*?校区').firstMatch(rest);
    if (campus != null) rest = rest.substring(campus.end);
    final room =
        RegExp(r'^[\u4e00-\u9fa5]{1,4}\d{1,4}').firstMatch(rest);
    if (room == null) return (classroom: null, teacher: null);
    final classroom = room.group(0);
    var after = rest.substring(room.end);
    // 课名在后面重复出现时先截掉（如「顾知之渔业简史 6-15周」里的「渔业简史」），
    // 否则老师名会被多抓几个字。
    if (courseName.isNotEmpty) {
      final nameIdx = after.indexOf(courseName);
      if (nameIdx >= 0) after = after.substring(0, nameIdx);
    }
    final teacherMatch =
        RegExp(r'^[\u4e00-\u9fa5]{2,4}').firstMatch(after);
    if (teacherMatch == null) return (classroom: classroom, teacher: null);
    final teacher = teacherMatch.group(0)!;
    // 老师名不能是场所词（误抓「教室/实验室」之类）
    const notTeacher = {'教室', '实验室', '校区', '教学楼', '实验楼', '图书馆'};
    if (notTeacher.contains(teacher)) {
      return (classroom: classroom, teacher: null);
    }
    return (classroom: classroom, teacher: teacher);
  }

  /// W2：一格里的后一条详情行是否像一条新排课（独立成块）。
  /// 新排课会重述节次，或带「/ 分隔的键:值」字段；裸周次延续行不是。
  static bool _looksLikeNewEntry(String line) {
    if (_sectionRe.hasMatch(line)) return true;
    final segments = line.split(RegExp(r'[/;；]'));
    return segments.length >= 2 &&
        segments.any((seg) => seg.contains(':') || seg.contains('：'));
  }

  static Course? _blockToCourse(
    _Block b, {
    required int weekday,
    required int rowStart,
    required int rowEnd,
    required int semesterId,
    required int totalWeeks,
    required int colorIndex,
  }) {
    final detailText = b.details.join(' ');
    if (detailText.isEmpty) return null;

    // 节次：文本里的 (N-M节) 优先，其次行位置推断
    int? start, end;
    final sm = _sectionRe.firstMatch(detailText.replaceAll('周', ''));
    if (sm != null && detailText.contains('节')) {
      start = int.parse(sm.group(1)!);
      end = int.parse(sm.group(2)!);
    } else {
      final ss = _sectionSingleRe.firstMatch(detailText);
      if (ss != null) {
        start = end = int.parse(ss.group(1)!);
      }
    }
    start ??= rowStart;
    // 文本里没写节次时默认占整行（rowStart..rowEnd），不只是首节
    end ??= rowEnd;

    // 周次：按每个「N-M周」匹配项的局部单/双后缀独立拼接，避免全局布尔串味（B25②）
    // 前缀式「单周 1-15周」无局部后缀：查本匹配项与上一项之间的空隙文本是否含单/双标记（B5）
    final weekParts = <String>[];
    var prevEnd = 0;
    for (final m in _weekRangeRe.allMatches(detailText)) {
      var p = '${m.group(1)}-${m.group(2)}';
      final localParity = m.group(3) ?? m.group(4) ?? m.group(5);
      if (localParity != null) {
        p += localParity;
      } else {
        final gap = detailText.substring(prevEnd, m.start);
        if (gap.contains('单周') || gap.contains('(单)') || gap.contains('（单）')) {
          p += '单';
        } else if (gap.contains('双周') || gap.contains('(双)') || gap.contains('（双）')) {
          p += '双';
        }
      }
      weekParts.add(p);
      prevEnd = m.end;
    }
    if (weekParts.isEmpty) {
      for (final m in _weekSingleRe.allMatches(detailText)) {
        weekParts.add(m.group(1)!);
      }
    }
    if (weekParts.isEmpty) return null;
    List<int> weeks;
    try {
      weeks = WeekParser.parse(weekParts.join(','), maxWeeks: totalWeeks).weeks;
    } catch (_) {
      return null;
    }
    if (weeks.isEmpty) return null;

    // W3：课名清理走 ScheduleDetailParser（去调标记等行首标记与行尾符号）。
    var name = ScheduleDetailParser.cleanCourseName(b.name);
    if (name.isEmpty) {
      // 课名可能和详情挤在同一行：取详情行里第一个周次标记之前的部分兜底
      //（⊙ 单周或「N周」都算；否则整段详情会变成巨名）。
      var head = detailText.split(_weekRangeRe).first;
      final solo = head.indexOf('⊙');
      if (solo >= 0) head = head.substring(0, solo);
      final singleWeek = RegExp(r'\d+\s*周').firstMatch(head);
      if (singleWeek != null) head = head.substring(0, singleWeek.start);
      name = ScheduleDetailParser.cleanCourseName(
        head.replaceAll(_sectionRe, ''),
      );
    }
    if (name.isEmpty) return null;
    // WB_SPEC_271 SS1(A)：「实践课程：…」这类备注行不是课，直接丢掉（否则会按
    // 每个星期列生成一门第 15 节幽灵课）。
    if (_noteLabelRe.hasMatch(name)) return null;

    // W1：地点/教师走 ScheduleDetailParser。详情行逐行解析再合并
    // （多行详情各有各的场地/教师，拼成一行会丢掉周次之后的部分）；
    // 字段行用 `/` 拼接（多行「校区:/场地:」各成一段，空格拼接会把
    // 后一行吞进校区段丢掉）；键值串里的教学班/学时/学分等整段丢掉，
    // 不进地点栏。
    String? classroom;
    String? teacher;
    for (final d in b.details) {
      final parsed = ScheduleDetailParser.parseDetail(d);
      classroom ??= parsed.classroom;
      teacher ??= parsed.teacher;
    }
    final fromFields = ScheduleDetailParser.parseDetail(b.fields.join('/'));
    classroom ??= fromFields.classroom;
    teacher ??= fromFields.teacher;
    // WB_SPEC_271 SS2：密集格式（「课名⊙N周校区教室老师」挤在一行）里 parseDetail
    // 认不出教室/老师时，用周次锚点后的「校区教室老师」结构兜底抓一次。
    if (classroom == null || teacher == null) {
      final dense = _extractDenseRoomTeacher(detailText, name);
      classroom ??= dense.classroom;
      teacher ??= dense.teacher;
    }

    return Course(
      semesterId: semesterId,
      name: name,
      teacher: teacher,
      classroom: classroom,
      colorValue:
          MorandiPalette.colors[colorIndex % MorandiPalette.colors.length],
      dayOfWeek: weekday,
      startSection: start,
      endSection: end,
      weeks: weeks,
    );
  }
}

class _Block {
  String name;
  final List<String> details = [];
  final List<String> fields = [];
  _Block(this.name);
  bool get hasDetail => details.isNotEmpty;
}
