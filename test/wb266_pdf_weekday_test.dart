import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import 'package:xiaoma_timetable/services/pdf_import.dart';

/// 合成一张网格课表 PDF（合成数据，不含任何真实学生信息）。
/// 每条 draw = (文本, x, y, 字号, 框高)，每条一个 drawString。
Future<String> _makePdf(
  List<({String text, double x, double y, double size, double h})> draws,
) async {
  final doc = PdfDocument();
  // 页宽加大到 1000pt（默认 A4 只有 595pt，星期日列与长详情行会被裁掉）。
  doc.pageSettings.size = const Size(1000, 700);
  final page = doc.pages.add();
  // 中文字体：仓库内裁剪过的 Noto Sans CJK 子集（标准 14 字体没有汉字字形，
  // 画不出中文；原 .ttc 是 CFF 轮廓，Syncfusion 只读 TrueType 轮廓，
  // 故用 fontTools 裁剪 + cu2qu 转成 glyf 轮廓的单体 .ttf）。
  final fontBytes = await File(
    'test/fixtures/wb266-cjk-subset-tt.ttf',
  ).readAsBytes();
  final brush = PdfSolidBrush(PdfColor(0, 0, 0));
  for (final d in draws) {
    final font = PdfTrueTypeFont(fontBytes, d.size);
    page.graphics.drawString(
      d.text,
      font,
      brush: brush,
      bounds: Rect.fromLTWH(d.x, d.y, 800, d.h),
    );
  }
  final bytes = await doc.save();
  doc.dispose();
  final path =
      '${Directory.systemTemp.path}/wb266_${DateTime.now().millisecondsSinceEpoch}_${draws.length}.pdf';
  await File(path).writeAsBytes(bytes);
  return path;
}

Future<void> _deletePdf(String path) async {
  final f = File(path);
  if (await f.exists()) await f.delete();
}

const _weekdays = ['星期一', '星期二', '星期三', '星期四', '星期五', '星期六', '星期日'];

/// 横版网格：表头「星期一…星期日」横向排布；周一 1-2 节一门课、周四 3-4 节一门课。
Future<String> _makeGridPdf() async {
  return _makePdf([
    for (var i = 0; i < _weekdays.length; i++)
      (text: _weekdays[i], x: 100.0 + i * 100, y: 20, size: 12, h: 20),
    (text: '水分析化学', x: 100, y: 60, size: 12, h: 20),
    (
      text: '(1-2节)1-3周,5-7周/场地:獐210/教师:周月',
      x: 100,
      y: 80,
      size: 12,
      h: 20
    ),
    (text: '水资源利用与保护', x: 400, y: 120, size: 12, h: 20),
    (
      text: '(3-4节)1-16周/场地:獐210/教师:周月',
      x: 400,
      y: 140,
      size: 12,
      h: 20
    ),
  ]);
}

void main() {
  group('PdfImport 坐标定星期（合成网格 PDF）', () {
    test('周一与周四的课星期都对，地点教师周次都对', () async {
      final path = await _makeGridPdf();
      addTearDown(() => _deletePdf(path));
      final res = await PdfImport.extractAndParseWithSlots(path);
      expect(res.courses.length, 2);
      final mon = res.courses.firstWhere((c) => c.name == '水分析化学');
      expect(mon.dayOfWeek, 1);
      expect(mon.startSection, 1);
      expect(mon.endSection, 2);
      expect(mon.weeks, [1, 2, 3, 5, 6, 7]);
      expect(mon.classroom, '獐210');
      expect(mon.teacher, '周月');
      final thu = res.courses.firstWhere((c) => c.name == '水资源利用与保护');
      expect(thu.dayOfWeek, 4);
      expect(thu.startSection, 3);
      expect(thu.endSection, 4);
      expect(thu.weeks, [for (var w = 1; w <= 16; w++) w]);
      expect(thu.classroom, '獐210');
      expect(thu.teacher, '周月');
    });

    test('无星期头时回落旧路径：课照样解析，星期走默认', () async {
      final path = await _makePdf([
        (text: '水分析化学', x: 100, y: 60, size: 12, h: 20),
        (
          text: '(1-2节)1-3周,5-7周/场地:獐210/教师:周月',
          x: 100,
          y: 80,
          size: 12,
          h: 20
        ),
        (text: '水资源利用与保护', x: 400, y: 120, size: 12, h: 20),
        (
          text: '(3-4节)1-16周/场地:獐210/教师:周月',
          x: 400,
          y: 140,
          size: 12,
          h: 20
        ),
      ]);
      addTearDown(() => _deletePdf(path));
      final res = await PdfImport.extractAndParseWithSlots(path);
      expect(res.courses.length, 2);
      expect(res.courses.map((c) => c.dayOfWeek), [1, 1]);
      expect(
        res.courses.firstWhere((c) => c.name == '水分析化学').classroom,
        '獐210',
      );
    });

    test('正文偶现 2 个星期词不进网格路径：星期走默认（重审 #2）', () async {
      final path = await _makePdf([
        (text: '星期一', x: 100, y: 20, size: 12, h: 20),
        (text: '水分析化学', x: 100, y: 560, size: 12, h: 20),
        (
          text: '(1-2节)1-3周,5-7周/场地:獐210/教师:周月',
          x: 100,
          y: 580,
          size: 12,
          h: 20
        ),
        (text: '星期三', x: 100, y: 620, size: 12, h: 20),
      ]);
      addTearDown(() => _deletePdf(path));
      final res = await PdfImport.extractAndParseWithSlots(path);
      expect(res.courses.length, 1);
      expect(res.courses.single.name, '水分析化学');
      // 旧阈值 <2 时 2 个星期词会进网格路径，课会被定到星期三；<4 后回落默认星期 1。
      expect(res.courses.single.dayOfWeek, 1);
      expect(res.courses.single.classroom, '獐210');
    });

    test('纵向列轴（90° 旋转的 PDF）：星期词沿 Y 排，列轴是 Y', () async {
      final path = await _makePdf([
        for (var i = 0; i < _weekdays.length; i++)
          (text: _weekdays[i], x: 100, y: 20.0 + i * 100, size: 12, h: 20),
        (text: '水分析化学', x: 100, y: 60, size: 12, h: 20),
        (
          text: '(1-2节)1-3周,5-7周/场地:獐210/教师:周月',
          x: 100,
          y: 80,
          size: 12,
          h: 20
        ),
        (text: '水资源利用与保护', x: 100, y: 360, size: 12, h: 20),
        (
          text: '(3-4节)1-16周/场地:獐210/教师:周月',
          x: 100,
          y: 380,
          size: 12,
          h: 20
        ),
      ]);
      addTearDown(() => _deletePdf(path));
      final res = await PdfImport.extractAndParseWithSlots(path);
      expect(res.courses.length, 2);
      expect(
        res.courses.firstWhere((c) => c.name == '水分析化学').dayOfWeek,
        1,
      );
      expect(
        res.courses.firstWhere((c) => c.name == '水资源利用与保护').dayOfWeek,
        4,
      );
    });
  });
}
