import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoma_timetable/models/time_slot.dart';
import 'package:xiaoma_timetable/utils/time_slots_checker.dart';
import 'package:xiaoma_timetable/utils/web_schedule_parser.dart';

/// 大连海洋 14 节作息（WB_SPEC_273 定稿）。
const dalianSlots = <TimeSlot>[
  TimeSlot(section: 1, startTime: '08:00', endTime: '08:45'),
  TimeSlot(section: 2, startTime: '08:50', endTime: '09:35'),
  TimeSlot(section: 3, startTime: '09:50', endTime: '10:35'),
  TimeSlot(section: 4, startTime: '10:40', endTime: '11:25'),
  TimeSlot(section: 5, startTime: '11:30', endTime: '12:15'),
  TimeSlot(section: 6, startTime: '13:30', endTime: '14:15'),
  TimeSlot(section: 7, startTime: '14:20', endTime: '15:05'),
  TimeSlot(section: 8, startTime: '15:15', endTime: '16:00'),
  TimeSlot(section: 9, startTime: '16:05', endTime: '16:50'),
  TimeSlot(section: 10, startTime: '16:55', endTime: '17:40'),
  TimeSlot(section: 11, startTime: '18:30', endTime: '19:15'),
  TimeSlot(section: 12, startTime: '19:20', endTime: '20:05'),
  TimeSlot(section: 13, startTime: '20:10', endTime: '20:55'),
  TimeSlot(section: 14, startTime: '21:00', endTime: '21:45'),
];

/// 大连节次时间表（供解析器从 allText 抽作息用）。
const dalianTimeText = '第1节 08:00-08:45\n'
    '第2节 08:50-09:35\n'
    '第3节 09:50-10:35\n'
    '第4节 10:40-11:25\n'
    '第5节 11:30-12:15\n'
    '第6节 13:30-14:15\n'
    '第7节 14:20-15:05\n'
    '第8节 15:15-16:00\n'
    '第9节 16:05-16:50\n'
    '第10节 16:55-17:40\n'
    '第11节 18:30-19:15\n'
    '第12节 19:20-20:05\n'
    '第13节 20:10-20:55\n'
    '第14节 21:00-21:45';

Map<String, dynamic> cell(String t, {int rs = 1, int cs = 1}) => {
  't': t,
  'rs': rs,
  'cs': cs,
};

Map<String, dynamic> payloadWithRows(
  List<List<Map<String, dynamic>>> rows,
) => <String, dynamic>{
  'tables': [
    {'rows': rows},
  ],
  'allText': dalianTimeText,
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

List<Map<String, dynamic>> row(String label, List<String> cells) => [
  cell(label),
  ...cells.map(cell),
];

void main() {
  group('WB_SPEC_274 inferSectionsFromTimeRange', () {
    test('18:30-20:55 + 大连 14 节 -> 11-13', () {
      final r = inferSectionsFromTimeRange('18:30', '20:55', dalianSlots);
      expect(r, isNotNull);
      expect(r!.startSection, 11);
      expect(r.endSection, 13);
    });

    test('08:00-09:35 -> 1-2', () {
      final r = inferSectionsFromTimeRange('08:00', '09:35', dalianSlots);
      expect(r, isNotNull);
      expect(r!.startSection, 1);
      expect(r.endSection, 2);
    });

    test('21:00-21:45 -> 14-14', () {
      final r = inferSectionsFromTimeRange('21:00', '21:45', dalianSlots);
      expect(r, isNotNull);
      expect(r!.startSection, 14);
      expect(r.endSection, 14);
    });

    test('不与任何节交集 -> null', () {
      expect(inferSectionsFromTimeRange('23:00', '23:30', dalianSlots),
          isNull);
    });

    test('起止反了 -> null', () {
      expect(inferSectionsFromTimeRange('20:55', '18:30', dalianSlots),
          isNull);
    });

    test('空作息 -> null', () {
      expect(inferSectionsFromTimeRange('18:30', '20:55', const []), isNull);
    });

    test('非法时间 -> null', () {
      expect(inferSectionsFromTimeRange('25:00', '26:00', dalianSlots),
          isNull);
    });
  });

  group('WB_SPEC_274 解析器按时间推算节次', () {
    test('格子含 18:30-20:55 且无显式节次：渔业简史读成 11-13', () {
      const cellText = '渔业简史16周黑石礁校区獐126顾知之渔业简史\n6-15周 18:30-20:55';
      final res = WebScheduleParser.parse(
        payloadWithRows([
          headerRow(),
          row('1-2', ['', '', '', '', '', '', '']),
          row('3-4', ['', '', '', '', '', '', '']),
          row('5-6', ['', '', '', '', '', '', '']),
          row('7-8', ['', '', '', '', '', '', '']),
          row('9-10', ['', '', '', '', '', '', '']),
          row('11-12', ['', '', cellText, '', '', '', '']),
          row('13-14', ['', '', '', '', '', '', '']),
        ]),
        semesterId: 6,
        totalWeeks: 20,
      );
      expect(res.extractedTimeSlots.length, 14);
      final fish = res.courses.firstWhere(
        (c) => c.name.contains('渔业简史'),
      );
      expect(fish.dayOfWeek, 3);
      expect(fish.startSection, 11);
      expect(fish.endSection, 13);
      expect(fish.weeks, [6, 7, 8, 9, 10, 11, 12, 13, 14, 15]);
    });

    test('格子既有显式 (11-12节) 又有时间：显式优先，仍 11-12', () {
      const cellText =
          '(11-12节)渔业简史16周黑石礁校区獐126顾知之渔业简史\n6-15周 18:30-20:55';
      final res = WebScheduleParser.parse(
        payloadWithRows([
          headerRow(),
          row('1-2', ['', '', '', '', '', '', '']),
          row('3-4', ['', '', '', '', '', '', '']),
          row('5-6', ['', '', '', '', '', '', '']),
          row('7-8', ['', '', '', '', '', '', '']),
          row('9-10', ['', '', '', '', '', '', '']),
          row('11-12', ['', '', cellText, '', '', '', '']),
          row('13-14', ['', '', '', '', '', '', '']),
        ]),
        semesterId: 6,
        totalWeeks: 20,
      );
      final fish = res.courses.firstWhere(
        (c) => c.name.contains('渔业简史'),
      );
      expect(fish.startSection, 11);
      expect(fish.endSection, 12);
    });

    test('格子既无显式节次又无时间：行标签兜底不变，仍 11-12', () {
      const cellText = '渔业简史16周黑石礁校区獐126顾知之渔业简史\n6-15周';
      final res = WebScheduleParser.parse(
        payloadWithRows([
          headerRow(),
          row('1-2', ['', '', '', '', '', '', '']),
          row('3-4', ['', '', '', '', '', '', '']),
          row('5-6', ['', '', '', '', '', '', '']),
          row('7-8', ['', '', '', '', '', '', '']),
          row('9-10', ['', '', '', '', '', '', '']),
          row('11-12', ['', '', cellText, '', '', '', '']),
          row('13-14', ['', '', '', '', '', '', '']),
        ]),
        semesterId: 6,
        totalWeeks: 20,
      );
      final fish = res.courses.firstWhere(
        (c) => c.name.contains('渔业简史'),
      );
      expect(fish.startSection, 11);
      expect(fish.endSection, 12);
    });

    test('格子有单节显式标记"第11节"又有时间：显式优先，不推算', () {
      const cellText = '第11节渔业简史16周黑石礁校区獐126顾知之渔业简史\n6-15周 18:30-20:55';
      final res = WebScheduleParser.parse(
        payloadWithRows([
          headerRow(),
          row('1-2', ['', '', '', '', '', '', '']),
          row('3-4', ['', '', '', '', '', '', '']),
          row('5-6', ['', '', '', '', '', '', '']),
          row('7-8', ['', '', '', '', '', '', '']),
          row('9-10', ['', '', '', '', '', '', '']),
          row('11-12', ['', '', cellText, '', '', '', '']),
          row('13-14', ['', '', '', '', '', '', '']),
        ]),
        semesterId: 6,
        totalWeeks: 20,
      );
      final fish = res.courses.firstWhere(
        (c) => c.name.contains('渔业简史'),
      );
      expect(fish.startSection, 11);
      expect(fish.endSection, 11);
    });

    test('全角横线时间 18:30–20:55 也能推算', () {
      const cellText = '渔业简史16周黑石礁校区獐126顾知之渔业简史\n6-15周 18:30–20:55';
      final res = WebScheduleParser.parse(
        payloadWithRows([
          headerRow(),
          row('1-2', ['', '', '', '', '', '', '']),
          row('3-4', ['', '', '', '', '', '', '']),
          row('5-6', ['', '', '', '', '', '', '']),
          row('7-8', ['', '', '', '', '', '', '']),
          row('9-10', ['', '', '', '', '', '', '']),
          row('11-12', ['', '', cellText, '', '', '', '']),
          row('13-14', ['', '', '', '', '', '', '']),
        ]),
        semesterId: 6,
        totalWeeks: 20,
      );
      final fish = res.courses.firstWhere(
        (c) => c.name.contains('渔业简史'),
      );
      expect(fish.startSection, 11);
      expect(fish.endSection, 13);
    });
  });
}
