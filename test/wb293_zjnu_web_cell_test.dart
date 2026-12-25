import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoma_timetable/utils/schedule_detail_parser.dart';
import 'package:xiaoma_timetable/utils/web_schedule_parser.dart';

void main() {
  group('WB293 浙师大教务网页版单元格（图标+无键裸值）', () {
    test('地点行主校区(金华)16-102、教师行带图标字形', () {
      final d = ScheduleDetailParser.parseDetail(
        '主校区(金华)16-102/\uE001蒲首丞',
      );
      expect(d.classroom, '16-102');
      expect(d.teacher, '蒲首丞');
    });

    test('实验场地 12-应用化学实验室（一）', () {
      final d = ScheduleDetailParser.parseDetail(
        '主校区(金华)12-应用化学实验室（一）/\uE001葛某某',
      );
      expect(d.classroom, '12-应用化学实验室（一）');
      expect(d.teacher, '葛某某');
    });

    test('整格网页抓取：课名+详情+地点+教师四行', () {
      final result = WebScheduleParser.parse(
        {
          'tables': [
            {
              'rows': [
                [
                  {'t': '节次', 'rs': 1, 'cs': 1},
                  {'t': '星期一', 'rs': 1, 'cs': 1},
                  {'t': '星期二', 'rs': 1, 'cs': 1},
                  {'t': '星期三', 'rs': 1, 'cs': 1},
                  {'t': '星期四', 'rs': 1, 'cs': 1},
                ],
                [
                  {'t': '1', 'rs': 1, 'cs': 1},
                  {'t': '', 'rs': 1, 'cs': 1},
                  {
                    't': '天然药物化学△\n(1-2节)1-16周\n'
                        '\uE002主校区(金华)16-102\n\uE001蒲首丞',
                    'rs': 1,
                    'cs': 1,
                  },
                  {'t': '', 'rs': 1, 'cs': 1},
                  {'t': '', 'rs': 1, 'cs': 1},
                ],
                [
                  {'t': '2', 'rs': 1, 'cs': 1},
                  {'t': '', 'rs': 1, 'cs': 1},
                  {'t': '', 'rs': 1, 'cs': 1},
                  {'t': '', 'rs': 1, 'cs': 1},
                  {'t': '', 'rs': 1, 'cs': 1},
                ],
              ],
            },
          ],
        },
        semesterId: 1,
      );
      expect(result.courses.length, 1);
      final c = result.courses.single;
      expect(c.name, '天然药物化学');
      expect(c.classroom, '16-102');
      expect(c.teacher, '蒲首丞');
      expect(c.dayOfWeek, 2);
    });

    test('负向：编号-课名不当教室，长课名不当教室', () {
      final d = ScheduleDetailParser.parseDetail('01-计算机导论');
      expect(d.classroom, isNull);
      final d2 = ScheduleDetailParser.parseDetail('天然药物化学与生药学综合实验');
      expect(d2.classroom, isNull);
    });

    test('负向：主校区教学楼整段保留不截断', () {
      final d = ScheduleDetailParser.parseDetail('主校区教学楼');
      expect(d.classroom, '主校区教学楼');
    });
  });
}
