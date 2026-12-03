import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoma_timetable/utils/heuristic_parser.dart';
import 'package:xiaoma_timetable/utils/schedule_detail_parser.dart';
import 'package:xiaoma_timetable/utils/web_schedule_parser.dart';

/// WB_SPEC_269 回归测试（合成行，不用真实 PDF）。
///
/// ① 关键词全覆盖：每个新增关键词至少被一个真实课名命中一次；
/// ② 图例行过滤；③ 教室尾部短括号保留；④ 不连续周次正则。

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
  group('269 关键词全覆盖', () {
    // 每个名字至少命中一个 269 新增关键词，且不含任何旧关键词
    // （否则测不出新词有没有生效）；详情行固定，只测课名识别。
    const names = [
      '中西经典歌剧鉴赏',
      '羽毛球',
      '乒乓球',
      '篮球',
      '足球',
      '排球',
      '网球',
      '游泳',
      '瑜伽',
      '太极拳',
      '思想道德与法治',
      '戏剧鉴赏',
      '舞蹈鉴赏',
      '书法鉴赏',
      '影视鉴赏',
      '戏曲鉴赏',
      '京剧',
      '茶艺',
      '围棋',
      '象棋',
      '桥牌',
      '插花',
      '摄影',
      '电影',
      '陶艺欣赏',
      '剪纸技艺',
      '话剧赏析',
      '舞剧',
      '中国舞基本功训练',
      '书画鉴赏与收藏',
      '绘画与美工',
      '国画',
      '油画',
      '雕塑鉴赏',
      '茶叶鉴评与欣赏',
      '经典影片',
      '咖啡品鉴',
      '健美操',
      '田径',
      '滑冰',
      '滑雪',
      '轮滑',
      '运动健身',
      '运动',
      '法律',
      '宗教问题透析',
      '中国古典诗词中的品格与修养',
      '《红楼梦》讲读',
      '名著选读',
      '人文素养',
      '财经变革与大国兴衰',
      '保险实务',
      '企业战略',
      '会计实务',
      '财务报表',
      '商务礼仪',
      '市场营销',
      '新闻采访',
      '广告创意',
      '出版实务',
      '广播电视',
      '知识产权',
      '税收实务',
      '人力资源',
      '社会调查',
      '社会研究方法',
      '建筑构造',
      '自动控制',
      '电子线路',
      '信息检索',
      '测绘',
      '遥感',
      '钢铁冶金',
      '材料成型',
      '新能源',
      '航空航天',
      '船舶',
      '海洋',
      '交通运输',
      '消防',
      '天文观测',
      '大气污染',
      '机器人',
      '智能控制',
      '应用统计',
      '针灸推拿',
      '康复治疗',
      '临床麻醉',
      '眼视光',
      '园艺',
      '花艺',
      '水产养殖',
      '田野考古',
      '批判性思维',
      '形式逻辑',
      '创新',
      '网络爬虫',
      '传播',
      '职业规划',
      '人际沟通',
      '演讲与口才',
      '烹饪工艺',
      '急救知识',
      '棋牌',
      '穿搭技巧',
      '旅行',
      '休闲旅游',
      '民法',
      '刑法',
      '宪法',
      '合同法',
      '婚姻法',
      '诉讼法',
      '商法',
      '税法',
      '国际法',
      '舞龙舞狮',
      '民族舞',
      '现代舞',
      '芭蕾舞',
      '文献检索',
    ];
    for (final name in names) {
      test('认出课名：$name', () {
        final courses = HeuristicParser.parse([
          '$name△',
          '(1-2节)2-17周/场地:16-222',
        ]);
        expect(courses.length, 1, reason: '课名未识别：$name');
        expect(courses.single.name, name);
        expect(courses.single.weeks, [for (var w = 2; w <= 17; w++) w]);
        expect(courses.single.classroom, '16-222');
      });
    }

    test('真实课名仍能认出：大学生职业生涯规划与就业指导（三）', () {
      // 该名命中旧关键词（生/就业），不能用来证明新词，单独立用例。
      final courses = HeuristicParser.parse([
        '大学生职业生涯规划与就业指导（三）△',
        '(1-2节)2-17周/场地:16-222',
      ]);
      expect(courses.length, 1);
      expect(courses.single.name, '大学生职业生涯规划与就业指导（三）');
    });

    test('单字关键词已去掉：方法/办法/舞弊/舞台/研究生课表/个人信息不成课', () {
      final courses = HeuristicParser.parse([
        '请按方法操作',
        '解决办法',
        '严禁舞弊',
        '舞台搭建',
        '研究生课表',
        '个人信息',
      ]);
      expect(courses, isEmpty);
    });

    test('杂行不成课', () {
      final courses = HeuristicParser.parse([
        '打印时间:2026-09-09',
        '曹健课表',
      ]);
      expect(courses, isEmpty);
    });
  });

  group('269 图例行过滤', () {
    test('图例行在末尾：不成课', () {
      final courses = HeuristicParser.parse([
        '大学体育—运动减重★',
        '(12-13节)2-17周/场地:体育馆-北侧门厅',
        '★: 术科 △: 理论 ▲: 实践 ☆: 实验',
      ]);
      expect(courses.length, 1);
      expect(courses.single.name, '大学体育—运动减重');
      expect(courses.single.classroom, '体育馆-北侧门厅');
    });

    test('无冒号图例行：不成课', () {
      final courses = HeuristicParser.parse([
        '大学体育—运动减重★',
        '(12-13节)2-17周/场地:体育馆-北侧门厅',
        '★ 术科 △ 理论 ▲ 实践 ☆ 实验',
      ]);
      expect(courses.length, 1);
      expect(courses.single.name, '大学体育—运动减重');
    });

    test('单条图例：不成课', () {
      final courses = HeuristicParser.parse([
        '大学体育—运动减重★',
        '(12-13节)2-17周/场地:体育馆-北侧门厅',
        '★: 术科',
      ]);
      expect(courses.length, 1);
      expect(courses.single.name, '大学体育—运动减重');
    });

    test('⊙ 式图例：不成课', () {
      final courses = HeuristicParser.parse([
        '大学体育—运动减重★',
        '(12-13节)2-17周/场地:体育馆-北侧门厅',
        '⊙: 必修 ○: 选修',
      ]);
      expect(courses.length, 1);
      expect(courses.single.name, '大学体育—运动减重');
    });

    test('图例行夹在课名与详情之间：配对不断', () {
      final courses = HeuristicParser.parse([
        '大学体育—运动减重★',
        '★: 术科 △: 理论 ▲: 实践 ☆: 实验',
        '(12-13节)2-17周/场地:体育馆-北侧门厅',
      ]);
      expect(courses.length, 1);
      expect(courses.single.startSection, 12);
      expect(courses.single.endSection, 13);
      expect(courses.single.classroom, '体育馆-北侧门厅');
    });
  });

  group('269 教室尾部短括号保留', () {
    test('parseDetail：短括号保留、长括号去掉、教师括号照去', () {
      expect(
        ScheduleDetailParser.parseDetail(
          '(6-9节)2-13周/场地:12-分析化学实验室（二）',
        ).classroom,
        '12-分析化学实验室（二）',
      );
      expect(
        ScheduleDetailParser.parseDetail(
          '(6-9节)2-13周/场地:12-有机化学实验室（一）',
        ).classroom,
        '12-有机化学实验室（一）',
      );
      expect(
        ScheduleDetailParser.parseDetail(
          '(1-2节)2-17周/场地:16-222（东）',
        ).classroom,
        '16-222（东）',
      );
      expect(
        ScheduleDetailParser.parseDetail(
          '(1-2节)2-17周/场地:12-分析化学实验室（第三实验室）',
        ).classroom,
        '12-分析化学实验室',
      );
      expect(
        ScheduleDetailParser.parseDetail(
          '(1-2节)2-17周/教师:周月（1234）',
        ).teacher,
        '周月',
      );
    });

    test('端到端：实验课教室带（二）', () {
      final courses = HeuristicParser.parse([
        '药物分析实验☆',
        '(6-9节)2-13周/校区:主校区（金华）/场地:12-分析化学实验室（二）',
      ]);
      expect(courses.length, 1);
      expect(courses.single.classroom, '12-分析化学实验室（二）');
    });
  });

  group('269 不连续周次正则', () {
    List<int> parseWeeks(String detail) {
      final courses = HeuristicParser.parse([
        '水分析化学⊙',
        detail,
      ]);
      return courses.isEmpty ? <int>[] : courses.single.weeks;
    }

    test('1-3周，5-7周（全角逗号）', () {
      expect(
        parseWeeks('(1-2节)1-3周，5-7周/场地:獐210/教师:周月'),
        [1, 2, 3, 5, 6, 7],
      );
    });
    test('1-3周,5-7周（半角逗号）', () {
      expect(
        parseWeeks('(1-2节)1-3周,5-7周/场地:獐210/教师:周月'),
        [1, 2, 3, 5, 6, 7],
      );
    });
    test('1-3，5-7周（逗号，周只在末尾）', () {
      expect(
        parseWeeks('(1-2节)1-3，5-7周/场地:獐210/教师:周月'),
        [1, 2, 3, 5, 6, 7],
      );
    });
    test('1-3周 5-7周（空格分隔）', () {
      expect(
        parseWeeks('(1-2节)1-3周 5-7周/场地:獐210/教师:周月'),
        [1, 2, 3, 5, 6, 7],
      );
    });
    test('三段 1-3周，5-7周，10-12周', () {
      expect(
        parseWeeks('(1-2节)1-3周，5-7周，10-12周/场地:獐210/教师:周月'),
        [1, 2, 3, 5, 6, 7, 10, 11, 12],
      );
    });
    test('3-5周(单),6-11周（单周后缀在第一段）', () {
      expect(
        parseWeeks('(1-2节)3-5周(单),6-11周/场地:獐207/教师:王晶'),
        [3, 5, 6, 7, 8, 9, 10, 11],
      );
    });
    test('1-3周,5周（第二段是单周）', () {
      expect(
        parseWeeks('(8-11节)1-3周,5周/场地:水质资源室/教师:宛立'),
        [1, 2, 3, 5],
      );
    });
    test('1-3周、5-7周（顿号分隔）', () {
      expect(
        parseWeeks('(1-2节)1-3周、5-7周/场地:獐210/教师:周月'),
        [1, 2, 3, 5, 6, 7],
      );
    });
    test('3-5周(单) 6-11周（空格分隔 + 单周后缀在第一段）', () {
      expect(
        parseWeeks('(1-2节)3-5周(单) 6-11周/场地:獐207/教师:王晶'),
        [3, 5, 6, 7, 8, 9, 10, 11],
      );
    });
    test('学分:2 5-8周：学分数字不进周次', () {
      expect(
        parseWeeks('(1-2节)学分:2 5-8周/场地:獐210'),
        [5, 6, 7, 8],
      );
    });
    test('1-3周 16-222：教室号不进周次', () {
      expect(
        parseWeeks('(1-2节)1-3周 16-222/场地:獐210'),
        [1, 2, 3],
      );
    });
    test('web 侧对照：3-5周(单),6-11周', () {
      final res = WebScheduleParser.parse(
        payloadWithCell(
          '水分析化学⊙\n'
          '(1-2节)3-5周(单),6-11周/场地:獐207/教师:王晶',
        ),
        semesterId: 1,
        totalWeeks: 20,
      );
      expect(res.courses.length, 1);
      expect(res.courses.single.weeks, [3, 5, 6, 7, 8, 9, 10, 11]);
    });
  });
}
