import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoma_timetable/database/db_helper.dart';
import 'package:xiaoma_timetable/models/school_entry.dart';
import 'package:xiaoma_timetable/models/time_slot.dart';
import 'package:xiaoma_timetable/utils/time_slots_checker.dart';

/// WB_SPEC_266 §5 S4/S5：45 分钟通用默认作息与选校预设解析。
void main() {
  group('generic45MinSlots', () {
    test('12 节，每节 45 分钟，08:00 起、20:30 止', () {
      final slots = TimeSlotsChecker.generic45MinSlots;
      expect(slots.length, 12);
      expect([for (final s in slots) s.section], [for (var i = 1; i <= 12; i++) i]);
      expect(slots.first.startTime, '08:00');
      expect(slots.first.endTime, '08:45');
      expect(slots.last.startTime, '19:45');
      expect(slots.last.endTime, '20:30');
      for (final s in slots) {
        final start = _toMinutes(s.startTime);
        final end = _toMinutes(s.endTime);
        expect(end - start, 45, reason: '第 ${s.section} 节不是 45 分钟');
      }
    });

    test('午间与晚间空档在合理位置', () {
      final slots = TimeSlotsChecker.generic45MinSlots;
      // 午间：第 5 节 12:15 下课 → 第 6 节 13:30 上课
      expect(slots[4].endTime, '12:15');
      expect(slots[5].startTime, '13:30');
      // 晚间：第 9 节 16:55 下课 → 第 10 节 18:00 上课
      expect(slots[8].endTime, '16:55');
      expect(slots[9].startTime, '18:00');
    });
  });

  group('resolvePickedSchoolSlots', () {
    test('有预设用预设', () {
      const preset = [
        TimeSlot(section: 1, startTime: '08:00', endTime: '08:40'),
      ];
      const school = SchoolEntry(
        name: '测试大学',
        url: 'https://example.edu.cn/',
        timeSlots: preset,
      );
      final resolved = TimeSlotsChecker.resolvePickedSchoolSlots(school);
      expect(resolved.hadPreset, isTrue);
      expect(resolved.slots, preset);
    });

    test('无预设用浙师大默认作息（WB_SPEC_276 §2）', () {
      const school = SchoolEntry(
        name: '测试大学',
        url: 'https://example.edu.cn/',
      );
      final resolved = TimeSlotsChecker.resolvePickedSchoolSlots(school);
      expect(resolved.hadPreset, isFalse);
      expect(resolved.slots, defaultTimeSlots);
      expect(resolved.slots.length, 14);
      expect(resolved.slots.first.startTime, '08:00');
      expect(resolved.slots.last.endTime, '22:00');
    });

    test('预设为空列表也算无预设', () {
      const school = SchoolEntry(
        name: '测试大学',
        url: 'https://example.edu.cn/',
        timeSlots: [],
      );
      final resolved = TimeSlotsChecker.resolvePickedSchoolSlots(school);
      expect(resolved.hadPreset, isFalse);
      expect(resolved.slots, defaultTimeSlots);
    });

    test('无预设返回的是拷贝，改它不污染默认作息', () {
      const school = SchoolEntry(
        name: '测试大学',
        url: 'https://example.edu.cn/',
      );
      final resolved = TimeSlotsChecker.resolvePickedSchoolSlots(school);
      expect(identical(resolved.slots, defaultTimeSlots), isFalse);
      resolved.slots.removeAt(0);
      expect(defaultTimeSlots.length, 14);
    });
  });
}

int _toMinutes(String hhmm) {
  final parts = hhmm.split(':');
  return int.parse(parts[0]) * 60 + int.parse(parts[1]);
}
