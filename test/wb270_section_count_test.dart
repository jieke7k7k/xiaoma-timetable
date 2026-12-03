import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoma_timetable/models/course.dart';
import 'package:xiaoma_timetable/models/time_slot.dart';
import 'package:xiaoma_timetable/utils/time_slots_checker.dart';
import 'package:xiaoma_timetable/pages/import_page.dart';

Course _course(int endSection) => Course(
      semesterId: 1,
      name: '课',
      colorValue: 0xFF000000,
      dayOfWeek: 1,
      startSection: 1,
      endSection: endSection,
      weeks: const [1],
    );

List<TimeSlot> _slots(int n) => [
      for (var i = 1; i <= n; i++)
        TimeSlot(section: i, startTime: '08:00', endTime: '08:45'),
    ];

void main() {
  group('effectiveSectionCount（WB_SPEC_270 §2.1）', () {
    test('无课程时沿用全部作息', () {
      expect(
        TimeSlotsChecker.effectiveSectionCount(
          slots: _slots(13),
          courses: const [],
        ),
        13,
      );
    });

    test('有课程时取最晚结束节次', () {
      expect(
        TimeSlotsChecker.effectiveSectionCount(
          slots: _slots(14),
          courses: [_course(9), _course(12), _course(6)],
        ),
        12,
      );
    });

    test('课程末节超出作息时钳到作息节数', () {
      expect(
        TimeSlotsChecker.effectiveSectionCount(
          slots: _slots(13),
          courses: [_course(14)],
        ),
        13,
      );
    });

    test('作息为空时返回 0', () {
      expect(
        TimeSlotsChecker.effectiveSectionCount(
          slots: const [],
          courses: [_course(9)],
        ),
        0,
      );
    });

    test('末节为 0 的脏数据时沿用全部作息', () {
      expect(
        TimeSlotsChecker.effectiveSectionCount(
          slots: _slots(13),
          courses: [_course(0)],
        ),
        13,
      );
    });
  });
  group('detectedTotalWeeks（WB_SPEC_270 §2.4）', () {
    test('取所有课程的最大周次', () {
      expect(
        detectedTotalWeeks([
          _course(9).copyWith(weeks: [1, 2, 3]),
          _course(12).copyWith(weeks: [1, 2, 3, 5, 6, 7, 8, 20]),
        ]),
        20,
      );
    });

    test('无课程返回 0', () {
      expect(detectedTotalWeeks([]), 0);
    });

    test('课程周次为空返回 0', () {
      expect(detectedTotalWeeks([_course(9).copyWith(weeks: [])]), 0);
    });
  });

}