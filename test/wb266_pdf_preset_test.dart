import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoma_timetable/models/school_entry.dart';
import 'package:xiaoma_timetable/models/time_slot.dart';
import 'package:xiaoma_timetable/services/pdf_import.dart';

SchoolEntry _school(String name, List<TimeSlot>? slots) => SchoolEntry(
  name: name,
  url: 'https://example.invalid/',
  timeSlots: slots,
  system: null,
  note: null,
  initial: 'D',
);

void main() {
  group('PdfImport.detectSchoolTimeSlots', () {
    final dalian = _school('大连海洋大学', [
      TimeSlot(section: 1, startTime: '08:00', endTime: '08:45'),
      TimeSlot(section: 2, startTime: '08:50', endTime: '09:35'),
    ]);
    final zjnu = _school('浙江师范大学', [
      TimeSlot(section: 1, startTime: '08:00', endTime: '08:40'),
    ]);

    test('行里含学校全名时返回该校预设', () {
      final slots = PdfImport.detectSchoolTimeSlots(
        ['2026-2027学年第1学期', '大连海洋大学课表', '水分析化学'],
        [zjnu, dalian],
      );
      expect(slots, dalian.timeSlots);
    });

    test('行里只有短名（去尾大学，≥4 字）时也认得出', () {
      final slots = PdfImport.detectSchoolTimeSlots(
        ['大连海洋课表'],
        [dalian],
      );
      expect(slots, dalian.timeSlots);
    });

    test('文本里没有学校名时返回 null（行为不变）', () {
      expect(
        PdfImport.detectSchoolTimeSlots(
          ['2026-2027学年第1学期', '李明课表', '水分析化学'],
          [zjnu, dalian],
        ),
        isNull,
      );
    });

    test('学校没有预设时跳过', () {
      final noSlots = _school('大连海洋大学', null);
      expect(
        PdfImport.detectSchoolTimeSlots(['大连海洋大学课表'], [noSlots]),
        isNull,
      );
    });
  });
}
