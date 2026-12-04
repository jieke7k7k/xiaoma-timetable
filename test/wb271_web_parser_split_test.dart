import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoma_timetable/utils/web_schedule_parser.dart';

Map<String, dynamic> cell(String t, {int rs = 1, int cs = 1}) => {
  't': t,
  'rs': rs,
  'cs': cs,
};

/// 课表头 + 若干行（行首为节次范围）+ 底部备注行的 payload
Map<String, dynamic> payloadWithRows(List<List<Map<String, dynamic>>> rows) =>
    <String, dynamic>{
      'tables': [
        {'rows': rows},
      ],
    };

List<Map<String, dynamic>> headerRow() => [
  cell('时间'),
  cell('星期一'),
  cell('星期二'),
  cell('星期三'),
  cell('星期四'),
  cell('星期五'),
  cell('星期六'),
  cell('星期日'),
];

List<Map<String, dynamic>> row(
  String label,
  List<String> cells,
) => [
  cell(label),
  ...cells.map(cell),
];

void main() {
  group('WB_SPEC_271 SS2 一格多课拆分', () {
    test('巨名格：周四 3-4 节三门课按 ⊙ 锚点拆开，老师教室都抓到', () {
      const giant =
          '(3-4节)水处理生物学⊙6周黑石礁校区獐211宛立'
          '【调】水文学与水文地质学⊙9周黑石礁校区獐204朱永英'
          '【调】流体力学基础与水力学A⊙13周黑石礁校区獐106刘晶茹';
      final res = WebScheduleParser.parse(
        payloadWithRows([
          headerRow(),
          row('1-2', ['', '', '', '', '', '', '']),
          row('3-4', ['', '', '', giant, '', '', '']),
          row('5-6', ['', '', '', '', '', '', '']),
        ]),
        semesterId: 6,
        totalWeeks: 20,
      );
      expect(res.courses.length, 3);
      final byName = {for (final c in res.courses) c.name: c};
      final c1 = byName['水处理生物学']!;
      expect(c1.dayOfWeek, 4);
      expect(c1.startSection, 3);
      expect(c1.endSection, 4);
      expect(c1.weeks, [6]);
      expect(c1.classroom, '獐211');
      expect(c1.teacher, '宛立');
      final c2 = byName['水文学与水文地质学']!;
      expect(c2.weeks, [9]);
      expect(c2.classroom, '獐204');
      expect(c2.teacher, '朱永英');
      final c3 = byName['流体力学基础与水力学A']!;
      expect(c3.weeks, [13]);
      expect(c3.classroom, '獐106');
      expect(c3.teacher, '刘晶茹');
    });

    test('单 ⊙ 课：课名不再带详情，教室老师抓到', () {
      final res = WebScheduleParser.parse(
        payloadWithRows([
          headerRow(),
          row('1-2', ['', '', '', '', '', '', '']),
          row('3-4', ['', '', '', '', '', '', '']),
          row('5-6', ['', '', '', '', '', '', '']),
          row('7-8', ['', '', '', '', '', '', '']),
          row(
            '8-9',
            ['', '', '泵与泵站⊙12周黑石礁校区给排水室1王晶', '', '', '', ''],
          ),
          row(
            '8-9',
            ['', '', '', '', '水处理生物学⊙6周黑石礁校区獐219宛立', '', ''],
          ),
        ]),
        semesterId: 6,
        totalWeeks: 20,
      );
      expect(res.courses.length, 2);
      final byName = {for (final c in res.courses) c.name: c};
      final c1 = byName['泵与泵站']!;
      expect(c1.weeks, [12]);
      expect(c1.classroom, '给排水室1');
      expect(c1.teacher, '王晶');
      // g 271 第一轮建议 4：文本无 (N-M节)，节次靠 end ??= rowEnd 补齐，直接断言锁定
      expect(c1.startSection, 8);
      expect(c1.endSection, 9);
      final c2 = byName['水处理生物学']!;
      expect(c2.weeks, [6]);
      expect(c2.classroom, '獐219');
      expect(c2.teacher, '宛立');
      expect(c2.startSection, 8);
      expect(c2.endSection, 9);
    });

    test('无 ⊙ 的密集格：渔业简史课名/教室/老师都抓到', () {
      final res = WebScheduleParser.parse(
        payloadWithRows([
          headerRow(),
          row('1-2', ['', '', '', '', '', '', '']),
          row('3-4', ['', '', '', '', '', '', '']),
          row('5-6', ['', '', '', '', '', '', '']),
          row('7-8', ['', '', '', '', '', '', '']),
          row('9-10', ['', '', '', '', '', '', '']),
          row(
            '11-12',
            [
              '',
              '',
              '渔业简史16周黑石礁校区獐126顾知之渔业简史\n6-15周',
              '',
              '',
              '',
              '',
            ],
          ),
        ]),
        semesterId: 6,
        totalWeeks: 20,
      );
      expect(res.courses.length, 1);
      final c = res.courses.single;
      expect(c.name, '渔业简史');
      expect(c.weeks, [6, 7, 8, 9, 10, 11, 12, 13, 14, 15]);
      expect(c.classroom, '獐126');
      expect(c.teacher, '顾知之');
      expect(c.startSection, 11);
      expect(c.endSection, 12);
    });
  });

  group('WB_SPEC_271 SS1(A) 实践课程备注行过滤', () {
    test('底部备注行不生成幽灵课', () {
      final res = WebScheduleParser.parse(
        payloadWithRows([
          headerRow(),
          row('1-2', ['', '', '', '', '', '', '']),
          row('3-4', ['', '', '', '', '', '', '']),
          row('5-6', ['', '', '', '', '', '', '']),
          row('7-8', ['', '', '', '', '', '', '']),
          row('9-10', ['', '', '', '', '', '', '']),
          row('11-12', ['', '', '', '', '', '', '']),
          row('13-14', ['', '', '', '', '', '', '']),
          [
            cell(''),
            cell('实践课程：泵与泵站课程设计王晶(共1周)/16周;', cs: 7),
          ],
        ]),
        semesterId: 6,
        totalWeeks: 20,
      );
      expect(res.courses, isEmpty);
    });
  });
}
