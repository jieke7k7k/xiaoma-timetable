import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoma_timetable/models/time_slot.dart';
import 'package:xiaoma_timetable/utils/time_slots_checker.dart';

void main() {
  group('inferBreakBands（WB_SPEC_270 §2.5，带子按学校推算）', () {
    test('大连 12 节：午间 12:15–13:30（5 节后）、晚间 16:55–18:00（9 节后）', () {
      final bands =
          TimeSlotsChecker.inferBreakBands(TimeSlotsChecker.generic45MinSlots);
      expect(bands.hasLunch, isTrue);
      expect(bands.lunchAfterSection, 5);
      expect(bands.lunchStart, '12:15');
      expect(bands.lunchEnd, '13:30');
      expect(bands.hasDinner, isTrue);
      expect(bands.dinnerAfterSection, 9);
      expect(bands.dinnerStart, '16:55');
      expect(bands.dinnerEnd, '18:00');
    });

    test('无明显空档时两带子都为空（保持原样）', () {
      const slots = [
        TimeSlot(section: 1, startTime: '08:00', endTime: '08:45'),
        TimeSlot(section: 2, startTime: '08:50', endTime: '09:35'),
        TimeSlot(section: 3, startTime: '09:40', endTime: '10:25'),
        TimeSlot(section: 4, startTime: '10:30', endTime: '11:15'),
      ];
      final bands = TimeSlotsChecker.inferBreakBands(slots);
      expect(bands.hasLunch, isFalse);
      expect(bands.hasDinner, isFalse);
    });

    test('compare 合并后作息同样推算出带子', () {
      final current = [
        ...TimeSlotsChecker.generic45MinSlots,
        const TimeSlot(section: 13, startTime: '20:30', endTime: '21:10'),
      ];
      final compare = TimeSlotsChecker.compare(
        current: current,
        incoming: TimeSlotsChecker.generic45MinSlots,
      );
      expect(compare.breakBands.hasLunch, isTrue);
      expect(compare.breakBands.lunchAfterSection, 5);
      expect(compare.breakBands.hasDinner, isTrue);
      expect(compare.breakBands.dinnerAfterSection, 9);
      expect(compare.breakBands.dinnerStart, '16:55');
      expect(compare.breakBands.dinnerEnd, '18:00');
    });
  });
}
