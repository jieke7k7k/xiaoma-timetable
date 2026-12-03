import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoma_timetable/utils/schedule_detail_parser.dart';

void main() {
  group('ScheduleDetailParser.parseDetail 通用键值串', () {
    test('大连海洋式整坨详情：地点+教师各归各，其余全丢', () {
      final d = ScheduleDetailParser.parseDetail(
        '(1-2节)1-3周,5-7周/校区:黑石礁校区/场地:獐210/教师:周月/'
        '教学班:(2026-2027-1)-0D43030-01/教学班组成:给排水2024-1;给排水2024-2/'
        '课程性质简称:专基/考核方式:考试/课程学时组成:理论:24/'
        '周学时:2.5/总学时:24/学分:1.5/重修标记:',
      );
      expect(d.classroom, '獐210');
      expect(d.teacher, '周月');
    });

    test('只有校区、没有教室时地点为空（不把校区当教室）', () {
      final d = ScheduleDetailParser.parseDetail(
        '(1-2节)1-8周/校区:黑石礁校区/教师:周月',
      );
      expect(d.classroom, isNull);
      expect(d.teacher, '周月');
    });

    test('未知键整段丢掉', () {
      final d = ScheduleDetailParser.parseDetail(
        '(1-2节)1-8周/场地:文101/实验分组:A组/教师:王五',
      );
      expect(d.classroom, '文101');
      expect(d.teacher, '王五');
    });

    test('浙师大式：周次后裸值地点+教师（带职称括号）', () {
      final d = ScheduleDetailParser.parseDetail(
        '药物化学 (3-4节)5-12周(双) 化工楼2-201 李四(副教授)',
      );
      expect(d.classroom, '化工楼2-201');
      expect(d.teacher, '李四');
    });

    test('无键裸值：汉字+数字教室与人名', () {
      final d = ScheduleDetailParser.parseDetail('(1-2节)1-8周 獐210 周月');
      expect(d.classroom, '獐210');
      expect(d.teacher, '周月');
    });

    test('裸值「考试」不当教师', () {
      final d = ScheduleDetailParser.parseDetail('(1-2节)1-8周 考试');
      expect(d.classroom, isNull);
      expect(d.teacher, isNull);
    });

    test('年份区间不当教室', () {
      final d = ScheduleDetailParser.parseDetail(
        '(1-2节)2026-2027学年第1学期',
      );
      expect(d.classroom, isNull);
    });
  });

  group('ScheduleDetailParser.cleanCourseName', () {
    test('去行首【调】与行尾 ⊙', () {
      expect(
        ScheduleDetailParser.cleanCourseName('【调】水文学与水文地质学⊙'),
        '水文学与水文地质学',
      );
    });
    test('去行尾 ☆ 与尾部课程代码', () {
      expect(ScheduleDetailParser.cleanCourseName('药理学☆'), '药理学');
      expect(
        ScheduleDetailParser.cleanCourseName('高等数学-1234'),
        '高等数学',
      );
    });
    test('去短括号（调）/（双语），长括号保留', () {
      expect(ScheduleDetailParser.cleanCourseName('(调)高等数学'), '高等数学');
      expect(
        ScheduleDetailParser.cleanCourseName('（双语）高等数学'),
        '高等数学',
      );
      expect(
        ScheduleDetailParser.cleanCourseName('(2026-2027)高等数学'),
        '(2026-2027)高等数学',
      );
    });
  });
  group('ScheduleDetailParser.parseDetail 裸值教室口径（g 审查 BLOCK #2）', () {
    test('三字教学楼：实验楼101 / 逸夫楼201', () {
      expect(
        ScheduleDetailParser.parseDetail('(1-2节)1-8周 实验楼101').classroom,
        '实验楼101',
      );
      expect(
        ScheduleDetailParser.parseDetail('(1-2节)1-8周 逸夫楼201').classroom,
        '逸夫楼201',
      );
    });

    test('楼名+字母+数字：综合楼A301', () {
      expect(
        ScheduleDetailParser.parseDetail('(1-2节)1-8周 综合楼A301').classroom,
        '综合楼A301',
      );
    });

    test('字母-数字：A-301；数字#数字：16#222', () {
      expect(
        ScheduleDetailParser.parseDetail('(1-2节)1-8周 A-301').classroom,
        'A-301',
      );
      expect(
        ScheduleDetailParser.parseDetail('(1-2节)1-8周 16#222').classroom,
        '16#222',
      );
    });

    test('纯中文场地是地点、不是教师', () {
      final d = ScheduleDetailParser.parseDetail('(1-2节)1-8周 音乐教室 周月');
      expect(d.classroom, '音乐教室');
      expect(d.teacher, '周月');
      expect(
        ScheduleDetailParser.parseDetail('(1-2节)1-8周 化学实验室').classroom,
        '化学实验室',
      );
      expect(
        ScheduleDetailParser.parseDetail('(1-2节)1-8周 田径场').classroom,
        '田径场',
      );
      expect(
        ScheduleDetailParser.parseDetail('(1-2节)1-8周 体育馆').classroom,
        '体育馆',
      );
      expect(
        ScheduleDetailParser.parseDetail('(1-2节)1-8周 报告厅').classroom,
        '报告厅',
      );
    });
  });

  group('ScheduleDetailParser.parseDetail 值内分号（g 审查 BLOCK #5）', () {
    test('丢弃键值里的分号后半段不许漏进裸值启发式', () {
      final d = ScheduleDetailParser.parseDetail(
        '(1-2节)1-8周/教学班组成:药学2401;药学2402/教师:周月',
      );
      expect(d.classroom, isNull);
      expect(d.teacher, '周月');
    });

    test('丢弃键 3 段分号值：第三段也不许漏进裸值启发式（重审 #1）', () {
      final d = ScheduleDetailParser.parseDetail(
        '教学班组成:药学2401;药学2402;药学2403',
      );
      expect(d.classroom, isNull);
      expect(d.teacher, isNull);
    });

    test('地点键后的分号残段仍当裸值解析', () {
      final d = ScheduleDetailParser.parseDetail('(1-2节)1-8周/场地:獐210;周月');
      expect(d.classroom, '獐210');
      expect(d.teacher, '周月');
    });
  });

}
