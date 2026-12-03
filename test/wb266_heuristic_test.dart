import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoma_timetable/utils/heuristic_parser.dart';

void main() {
  group('HeuristicParser H1 表头过滤', () {
    test('学年学期行、学号行、星期头行都不成课', () {
      final courses = HeuristicParser.parse([
        '2026-2027学年第1学期',
        '李明课表',
        '学号：2024000001',
        '时间段 节次 星期一 星期二 星期三 星期四 星期五 星期六 星期日',
        '高等数学',
      ]);
      expect(courses.length, 1);
      expect(courses.single.name, '高等数学');
    });

    test('裸数字与时段词行不成课', () {
      final courses = HeuristicParser.parse(['上午', '1', '高等数学']);
      expect(courses.length, 1);
      expect(courses.single.name, '高等数学');
    });

    test('带节次标记的行不跳过（仍更新节次）', () {
      final courses = HeuristicParser.parse(['第3-4节', '高等数学']);
      expect(courses.length, 1);
      expect(courses.single.startSection, 3);
      expect(courses.single.endSection, 4);
    });
  });

  group('HeuristicParser H2/H3 详情行配对', () {
    test('大连海洋式：课名行+详情行合成一门，地点教师周次都对', () {
      final courses = HeuristicParser.parse([
        '水分析化学⊙',
        '(1-2节)1-3周,5-7周/校区:黑石礁校区/场地:獐210/教师:周月/'
            '教学班:(2026-2027-1)-0D43030-01/教学班组成:给排水2024-1;给排水2024-2/'
            '课程性质简称:专基/考核方式:考试/课程学时组成:理论:24/'
            '周学时:2.5/总学时:24/学分:1.5/重修标记:',
      ]);
      expect(courses.length, 1);
      final c = courses.single;
      expect(c.name, '水分析化学');
      expect(c.dayOfWeek, 1);
      expect(c.startSection, 1);
      expect(c.endSection, 2);
      expect(c.weeks, [1, 2, 3, 5, 6, 7]);
      expect(c.classroom, '獐210');
      expect(c.teacher, '周月');
    });

    test('详情行的教室不串到下一门无教室课程', () {
      final courses = HeuristicParser.parse([
        '水分析化学⊙',
        '(1-2节)1-3周,5-7周/场地:獐210/教师:周月',
        '水资源利用与保护',
      ]);
      expect(courses.length, 2);
      expect(courses[0].classroom, '獐210');
      expect(courses[0].teacher, '周月');
      expect(courses[1].classroom, isNull);
      expect(courses[1].teacher, isNull);
    });
  });

  group('HeuristicParser H4 教室口径', () {
    test('汉字+数字教室', () {
      final courses = HeuristicParser.parse(['水分析化学 獐210']);
      expect(courses.single.classroom, '獐210');
      expect(courses.single.name, '水分析化学');
    });

    test('年份区间不当教室', () {
      final courses = HeuristicParser.parse(['高等数学 2026-2027']);
      expect(courses.single.classroom, isNull);
    });

    test('教学班号不当教室', () {
      final courses = HeuristicParser.parse(['高等数学 给排水2024-1']);
      expect(courses.single.classroom, isNull);
    });
  });

  group('HeuristicParser H5 课名清理', () {
    test('【调】与 ⊙ 都去掉', () {
      final courses = HeuristicParser.parse(['【调】水文学与水文地质学⊙']);
      expect(courses.single.name, '水文学与水文地质学');
    });
  });

  group('HeuristicParser 实践课周次', () {
    test('「(共1周)/16周」是第 16 周，不是第 1 周', () {
      final courses = HeuristicParser.parse([
        '实践课程：泵与泵站课程设计王晶(共1周)/16周;',
      ]);
      expect(courses.length, 1);
      expect(courses.single.weeks, [16]);
    });
  });

  group('HeuristicParser P5 坐标星期', () {
    test('坐标星期优先于默认', () {
      final courses = HeuristicParser.parse(
        ['水分析化学⊙', '(1-2节)1-3周,5-7周/场地:獐210/教师:周月'],
        lineWeekdays: [4, 4],
      );
      expect(courses.length, 1);
      expect(courses.single.dayOfWeek, 4);
    });

    test('坐标全空时回落默认', () {
      final courses = HeuristicParser.parse(
        ['水分析化学⊙'],
        lineWeekdays: [null],
      );
      expect(courses.single.dayOfWeek, 1);
    });
  });
  group('HeuristicParser H3 详情行回补（g 审查 BLOCK #4）', () {
    test('一课名跟两条详情：周次并集，不覆盖丢失第一条', () {
      final courses = HeuristicParser.parse([
        '水分析化学⊙',
        '(1-2节)1-3周/场地:獐210/教师:周月',
        '(1-2节)5-7周/场地:獐210/教师:周月',
      ]);
      expect(courses.length, 1);
      expect(courses.single.weeks, [1, 2, 3, 5, 6, 7]);
      expect(courses.single.classroom, '獐210');
      expect(courses.single.teacher, '周月');
    });

    test('未识别的课名后跟详情行：不许篡改上一门无关课程', () {
      // WB_SPEC_269：'游泳' 已是 269 新增关键词（会认出成课），不再是「未识别」
      // 的例子；改用当前仍无关键词命中的「色彩搭配」。以后若给「色彩」加关键词，
      // 本例要再换一个未识别的名字。
      final courses = HeuristicParser.parse([
        '高等数学',
        '色彩搭配',
        '(1-2节)1-3周/场地:獐210',
      ]);
      expect(courses.length, 1);
      expect(courses.single.name, '高等数学');
      expect(courses.single.classroom, isNull);
      expect(courses.single.weeks, [for (var w = 1; w <= 16; w++) w]);
    });
  });

}
