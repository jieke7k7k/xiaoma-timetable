import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoma_timetable/utils/web_schedule_parser.dart';

Map<String, dynamic> cell(String t, {int rs = 1, int cs = 1}) => {
  't': t,
  'rs': rs,
  'cs': cs,
};

Map<String, dynamic> payloadWithCell(String cellText) => <String, dynamic>{
  'tables': [
    {
      'rows': [
        [
          cell('时间'),
          cell('星期一'),
          cell('星期二'),
          cell('星期三'),
          cell('星期四'),
          cell('星期五'),
          cell('星期六'),
          cell('星期日'),
        ],
        [
          cell('1'),
          cell(cellText),
          cell(''),
          cell(''),
          cell(''),
          cell(''),
          cell(''),
          cell(''),
        ],
        [
          cell('2'),
          cell(''),
          cell(''),
          cell(''),
          cell(''),
          cell(''),
          cell(''),
          cell(''),
        ],
      ],
    },
  ],
};

void main() {
  group('WebScheduleParser W1 键值详情串', () {
    test('大连海洋式：地点教师各归各，教学班学时学分不进地点栏', () {
      final res = WebScheduleParser.parse(
        payloadWithCell(
          '水分析化学⊙\n'
          '(1-2节)1-3周,5-7周/校区:黑石礁校区/场地:獐210/教师:周月/'
          '教学班:(2026-2027-1)-0D43030-01/教学班组成:给排水2024-1;给排水2024-2/'
          '课程性质简称:专基/考核方式:考试/课程学时组成:理论:24/'
          '周学时:2.5/总学时:24/学分:1.5/重修标记:',
        ),
        semesterId: 1,
        totalWeeks: 20,
      );
      expect(res.courses.length, 1);
      final c = res.courses.single;
      expect(c.name, '水分析化学');
      expect(c.dayOfWeek, 1);
      expect(c.startSection, 1);
      expect(c.endSection, 2);
      expect(c.weeks, [1, 2, 3, 5, 6, 7]);
      expect(c.classroom, '獐210');
      expect(c.teacher, '周月');
    });
  });

  group('WebScheduleParser W2 一格多详情拆块', () {
    test('同一门课两条详情（换教师换周次）拆成两门', () {
      final res = WebScheduleParser.parse(
        payloadWithCell(
          '水文学与水文地质学\n'
          '(1-2节)8-10周/校区:黑石礁校区/场地:獐210/教师:朱永英/'
          '教学班:(2026-2027-1)-0D43030-01\n'
          '(1-2节)11-13周/校区:黑石礁校区/场地:獐210/教师:张翠雅/'
          '教学班:(2026-2027-1)-0D43030-01',
        ),
        semesterId: 1,
        totalWeeks: 20,
      );
      expect(res.courses.length, 2);
      expect(res.courses[0].name, '水文学与水文地质学');
      expect(res.courses[0].weeks, [8, 9, 10]);
      expect(res.courses[0].teacher, '朱永英');
      expect(res.courses[0].classroom, '獐210');
      expect(res.courses[1].name, '水文学与水文地质学');
      expect(res.courses[1].weeks, [11, 12, 13]);
      expect(res.courses[1].teacher, '张翠雅');
      expect(res.courses[1].classroom, '獐210');
    });

    test('裸周次延续行不拆块', () {
      final res = WebScheduleParser.parse(
        payloadWithCell(
          '高等数学\n(1-2节)1-8周\n9-16周\n实验楼101\n张三',
        ),
        semesterId: 1,
        totalWeeks: 20,
      );
      expect(res.courses.length, 1);
      expect(res.courses.single.weeks, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]);
      expect(res.courses.single.classroom, '实验楼101');
      expect(res.courses.single.teacher, '张三');
    });
  });

  group('WebScheduleParser W3 课名清理', () {
    test('【调】与 ⊙ 都去掉', () {
      final res = WebScheduleParser.parse(
        payloadWithCell('【调】水文学与水文地质学⊙\n(1-2节)1-8周\n獐210\n周月'),
        semesterId: 1,
        totalWeeks: 20,
      );
      expect(res.courses.length, 1);
      expect(res.courses.single.name, '水文学与水文地质学');
      expect(res.courses.single.classroom, '獐210');
      expect(res.courses.single.teacher, '周月');
    });
  });
  group('WebScheduleParser W1 多行字段（g 审查 BLOCK #3）', () {
    test('校区/场地/教师分行写：场地不许被校区段吞掉', () {
      final res = WebScheduleParser.parse(
        payloadWithCell(
          '水分析化学⊙\n'
          '(1-2节)1-3周,5-7周\n'
          '校区:黑石礁校区\n'
          '场地:獐210\n'
          '教师:周月',
        ),
        semesterId: 1,
        totalWeeks: 20,
      );
      expect(res.courses.length, 1);
      expect(res.courses.single.classroom, '獐210');
      expect(res.courses.single.teacher, '周月');
    });

    test('纯中文场地是地点、不是教师', () {
      final res = WebScheduleParser.parse(
        payloadWithCell('高等数学\n(1-2节)1-8周\n音乐教室\n张三'),
        semesterId: 1,
        totalWeeks: 20,
      );
      expect(res.courses.length, 1);
      expect(res.courses.single.classroom, '音乐教室');
      expect(res.courses.single.teacher, '张三');
    });
  });

}
