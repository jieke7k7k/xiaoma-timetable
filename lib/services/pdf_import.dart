import 'dart:io';
import 'dart:ui';

import 'package:syncfusion_flutter_pdf/pdf.dart';

import '../models/course.dart';
import '../models/school_entry.dart';
import '../models/time_slot.dart';
import '../utils/heuristic_parser.dart';
import '../utils/time_slots_checker.dart';

/// PDF 课表导入：提取文本并启发式解析
///
/// 两条路径：
/// - `extractLines`：纯文本行（旧行为，兼容用）。
/// - `extractLinesWithWeekday`（WB_SPEC_266 §4）：纯文本行 + 每行一个
///   坐标定出的星期（可空）。Syncfusion 的 `extractText()` 只给线性文本、
///   丢了网格列信息；星期由 `extractTextLines` 的坐标 overlay 查表：
///   先找星期头行定出各列中心与列轴（横向/纵向自适应），再按每行文本
///   的坐标中心取最近列；取不到（无星期头、距离超半个列距）时回落 null，
///   解析器走旧的 lastSeen 行为。
class PdfImport {
  PdfImport._();

  /// 提取并解析：返回草稿课程、识别到的作息与原始文本行
  static Future<
      ({
        List<Course> courses,
        List<TimeSlot> timeSlots,
        List<String> lines,
      })> extractAndParseWithSlots(String filePath) async {
    final extracted = await extractLinesWithWeekday(filePath);
    final courses = HeuristicParser.parse(
      extracted.lines,
      lineWeekdays: extracted.weekdays,
    );
    final timeSlots =
        TimeSlotsChecker.extractFromSectionTexts(extracted.lines);
    return (
      courses: courses,
      timeSlots: timeSlots,
      lines: extracted.lines,
    );
  }

  /// 提取并解析：只返回草稿课程
  static Future<List<Course>> extractAndParse(String filePath) async {
    final res = await extractAndParseWithSlots(filePath);
    return res.courses;
  }

  /// 提取 PDF 文本行（旧行为）
  static Future<List<String>> extractLines(String filePath) async {
    final bytes = await File(filePath).readAsBytes();
    final doc = PdfDocument(inputBytes: bytes);
    try {
      final text = PdfTextExtractor(doc).extractText();
      return text
          .split(RegExp(r'\r?\n'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
    } finally {
      doc.dispose();
    }
  }

  /// 提取 PDF 文本行 + 每行的坐标星期（WB_SPEC_266 §4）。
  ///
  /// 解析仍用 `extractText()` 的逻辑行（行为不变）；星期由 TextLine
  /// 坐标查表。坐标路径失败时（无星期头、匹配不上）全部回落 null。
  static Future<({List<String> lines, List<int?> weekdays})>
      extractLinesWithWeekday(String filePath) async {
    final bytes = await File(filePath).readAsBytes();
    final doc = PdfDocument(inputBytes: bytes);
    try {
      final raw = PdfTextExtractor(doc).extractText();
      final lines = raw
          .split(RegExp(r'\r?\n'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();

      final textLines = <TextLine>[];
      final words = <TextWord>[];
      for (var p = 0; p < doc.pages.count; p++) {
        final pageLines = PdfTextExtractor(doc)
            .extractTextLines(startPageIndex: p, endPageIndex: p);
        for (final tl in pageLines) {
          if (tl.text.trim().isEmpty) continue;
          textLines.add(tl);
          for (final w in tl.wordCollection) {
            if (w.text.trim().isEmpty) continue;
            words.add(w);
          }
        }
      }

      final columns = _detectWeekdayColumns(textLines, words);
      final weekdays =
          columns == null ? List<int?>.filled(lines.length, null) : _assignWeekdays(lines, textLines, columns);
      return (lines: lines, weekdays: weekdays);
    } finally {
      doc.dispose();
    }
  }

  /// 从文本行里探测学校并取其预设作息（WB_SPEC_266 §5 S2，纯函数）。
  ///
  /// 匹配规则：行里含学校全名，或含去尾「大学/学院/学校」后 ≥4 字的短名。
  /// 探测不到返回 null（调用方走 S5 弹窗选校）。
  static List<TimeSlot>? detectSchoolTimeSlots(
    List<String> lines,
    List<SchoolEntry> schools,
  ) {
    for (final line in lines) {
      for (final school in schools) {
        final slots = school.timeSlots;
        if (slots == null || slots.isEmpty) continue;
        if (_matchesSchool(line, school.name)) return slots;
      }
    }
    return null;
  }

  static bool _matchesSchool(String line, String name) {
    if (line.contains(name)) return true;
    final short = name.replaceAll(RegExp(r'(大学|学院|学校)$'), '');
    if (short.length >= 4 && line.contains(short)) return true;
    return false;
  }

  /// 星期列：列轴（true=纵向，如旋转 90° 的 PDF；false=横向）与
  /// 每星期的列中心（沿列轴的坐标），以及半个列距。
  static _WeekdayColumns? _detectWeekdayColumns(
    List<TextLine> textLines,
    List<TextWord> words,
  ) {
    // 先找星期头行：wordCollection 里星期词最多的那行。
    TextLine? headerLine;
    var headerCount = 0;
    for (final tl in textLines) {
      var count = 0;
      for (final w in tl.wordCollection) {
        if (_weekdayOf(w.text.trim()) != null) count++;
      }
      if (count > headerCount) {
        headerCount = count;
        headerLine = tl;
      }
    }

    // 星期词中心（dx, dy 全量收集，定轴后再取轴向坐标）。
    final hits = <({int weekday, double x, double y})>[];
    if (headerLine != null && headerCount >= 4) {
      for (final w in headerLine.wordCollection) {
        final wd = _weekdayOf(w.text.trim());
        if (wd == null) continue;
        if (hits.any((h) => h.weekday == wd)) continue;
        hits.add((
          weekday: wd,
          x: w.bounds.center.dx,
          y: w.bounds.center.dy,
        ));
      }
    } else {
      // 兜底：星期词散在各行时，按出现顺序每个星期取第一个。
      for (final w in words) {
        final wd = _weekdayOf(w.text.trim());
        if (wd == null) continue;
        if (hits.any((h) => h.weekday == wd)) continue;
        hits.add((
          weekday: wd,
          x: w.bounds.center.dx,
          y: w.bounds.center.dy,
        ));
      }
    }
    if (hits.length < 4) return null;

    // 定轴：星期词中心在 X/Y 哪个方向跨度大，列轴就是哪个方向。
    final xs = hits.map((h) => h.x).toList();
    final ys = hits.map((h) => h.y).toList();
    final xRange = xs.reduce((a, b) => a > b ? a : b) -
        xs.reduce((a, b) => a < b ? a : b);
    final yRange = ys.reduce((a, b) => a > b ? a : b) -
        ys.reduce((a, b) => a < b ? a : b);
    final axisY = yRange > xRange;
    final span = axisY ? yRange : xRange;
    if (span < 1) return null;

    final centers = <int, double>{
      for (final h in hits) h.weekday: axisY ? h.y : h.x,
    };

    // 列间距：相邻列中心差的中位数；半个列距是「最近列」的判定半径。
    final sorted = centers.values.toList()..sort();
    final gaps = <double>[];
    for (var i = 1; i < sorted.length; i++) {
      gaps.add(sorted[i] - sorted[i - 1]);
    }
    gaps.sort();
    final spacing = gaps[gaps.length ~/ 2];
    if (spacing <= 0) return null;

    return _WeekdayColumns(
      axisY: axisY,
      centers: centers,
      halfSpacing: spacing / 2,
    );
  }

  /// 按行顺序把每行文本匹配到一个 TextLine（消耗式，防重名串位），
  /// 取其坐标中心定星期；匹配不上或超出半个列距时为 null。
  static List<int?> _assignWeekdays(
    List<String> lines,
    List<TextLine> textLines,
    _WeekdayColumns columns,
  ) {
    final used = List<bool>.filled(textLines.length, false);
    // 1b 命中的词（"$lineIdx:$wordIdx"）：只消耗词，不消耗整行。
    final usedWords = <String>{};
    final out = <int?>[];
    for (final line in lines) {
      var best = -1;
      // 1) 精确匹配（按顺序消耗，重名行依次取下一条）。
      for (var i = 0; i < textLines.length; i++) {
        if (used[i]) continue;
        if (textLines[i].text.trim() == line) {
          best = i;
          break;
        }
      }
      // 1b) 整词精确匹配：行文本恰好等于某个词（如单行「星期一」），
      // 取该词本身的坐标——整行星期头 TextLine 的中心会落在周中，
      // 不能代表单个星期词。
      if (best < 0) {
        Rect? bestWord;
        var bestWordKey = '';
        for (var i = 0; i < textLines.length; i++) {
          if (used[i]) continue;
          for (var wi = 0; wi < textLines[i].wordCollection.length; wi++) {
            if (usedWords.contains('$i:$wi')) continue;
            final w = textLines[i].wordCollection[wi];
            if (w.text.trim() == line) {
              bestWord = w.bounds;
              bestWordKey = '$i:$wi';
              break;
            }
          }
          if (bestWord != null) {
            best = i;
            break;
          }
        }
        if (bestWord != null) {
          usedWords.add(bestWordKey);
          final center = columns.axisY
              ? bestWord.center.dy
              : bestWord.center.dx;
          out.add(columns.nearest(center));
          continue;
        }
      }
      // 2) 片段匹配：行里包含的 TextLine（换行截断的详情行），取最长的。
      if (best < 0) {
        var bestLen = 0;
        for (var i = 0; i < textLines.length; i++) {
          if (used[i]) continue;
          final t = textLines[i].text.trim();
          if (t.isEmpty || !line.contains(t)) continue;
          if (t.length > bestLen) {
            bestLen = t.length;
            best = i;
          }
        }
      }
      // 3) 反向包含：TextLine 里包含整行，取最短的。
      if (best < 0) {
        var bestLen = 1 << 30;
        for (var i = 0; i < textLines.length; i++) {
          if (used[i]) continue;
          final t = textLines[i].text.trim();
          if (t.isEmpty || !t.contains(line)) continue;
          if (t.length < bestLen) {
            bestLen = t.length;
            best = i;
          }
        }
      }
      if (best < 0) {
        out.add(null);
        continue;
      }
      used[best] = true;
      final bounds = textLines[best].bounds;
      final center = columns.axisY
          ? bounds.center.dy
          : bounds.center.dx;
      out.add(columns.nearest(center));
    }
    return out;
  }

  /// 星期词 → 1~7（周一=1 … 周日=7）；不是星期词返回 null。
  static int? _weekdayOf(String text) {
    final m = RegExp(r'^(星期|周|礼拜)\s*([一二三四五六日天])$')
        .firstMatch(text);
    if (m == null) return null;
    return switch (m.group(2)) {
      '一' => 1,
      '二' => 2,
      '三' => 3,
      '四' => 4,
      '五' => 5,
      '六' => 6,
      '日' || '天' => 7,
      _ => null,
    };
  }

}

/// 星期列定义（_detectWeekdayColumns 的返回值）。
class _WeekdayColumns {
  /// true=列轴为纵向（Y），false=横向（X）。
  final bool axisY;

  /// 每星期的列中心——注意：这里存的是沿列轴的坐标值；
  /// _detectWeekdayColumns 在填入前已按轴换算。
  final Map<int, double> centers;

  /// 半个列距：中心到最近列的距离超过它时不定。
  final double halfSpacing;

  const _WeekdayColumns({
    required this.axisY,
    required this.centers,
    required this.halfSpacing,
  });

  /// 沿列轴的坐标 → 最近的星期；超出半个列距返回 null。
  int? nearest(double center) {
    int? bestWeekday;
    var bestDist = double.infinity;
    centers.forEach((weekday, c) {
      final d = (center - c).abs();
      if (d < bestDist) {
        bestDist = d;
        bestWeekday = weekday;
      }
    });
    if (bestDist > halfSpacing) return null;
    return bestWeekday;
  }
}
