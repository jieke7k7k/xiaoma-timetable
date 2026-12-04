import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoma_timetable/services/school_catalog_service.dart';
import 'package:xiaoma_timetable/utils/time_slots_checker.dart';

/// WB_SPEC_272：大连海洋大学作息预设纠错（9–12 节）。
/// 来源：吴浩铭（大连海洋在校生）2026-12-04 微信原话——
/// 「下午第二节课的时间 16.05-16.50」「晚自习是到晚上九点」「6.30-9.00」。
/// 10–12 节按 45 分钟 + 5 分钟课间拆分（18:30–19:15 / 19:20–20:05 / 20:10–20:55），
/// 20:55 收尾，与「到晚上九点」吻合。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('大连海洋大学预设（WB_SPEC_272）', () {
    test('9–12 节是吴浩铭纠正后的真实时间', () async {
      final service = SchoolCatalogService();
      final schools = await service.loadSchools();
      final dlou = schools.firstWhere(
        (s) => s.url.contains('portal.dlou.edu.cn'),
      );
      final slots = dlou.timeSlots!;
      expect(slots.length, 12);
      expect(slots[8].section, 9);
      expect(slots[8].startTime, '16:05');
      expect(slots[8].endTime, '16:50');
      expect(slots[9].section, 10);
      expect(slots[9].startTime, '18:30');
      expect(slots[9].endTime, '19:15');
      expect(slots[10].section, 11);
      expect(slots[10].startTime, '19:20');
      expect(slots[10].endTime, '20:05');
      expect(slots[11].section, 12);
      expect(slots[11].startTime, '20:10');
      expect(slots[11].endTime, '20:55');
    });

    test('1–8 节不动', () async {
      final service = SchoolCatalogService();
      final schools = await service.loadSchools();
      final dlou = schools.firstWhere(
        (s) => s.url.contains('portal.dlou.edu.cn'),
      );
      final slots = dlou.timeSlots!;
      expect(slots[0].startTime, '08:00');
      expect(slots[0].endTime, '08:45');
      expect(slots[4].startTime, '11:30');
      expect(slots[4].endTime, '12:15');
      expect(slots[7].startTime, '15:15');
      expect(slots[7].endTime, '16:00');
    });

    test('按新预设推断带子：午间 12:15–13:30、晚间 16:50–18:30', () async {
      final service = SchoolCatalogService();
      final schools = await service.loadSchools();
      final dlou = schools.firstWhere(
        (s) => s.url.contains('portal.dlou.edu.cn'),
      );
      final bands = TimeSlotsChecker.inferBreakBands(dlou.timeSlots!);
      expect(bands.hasLunch, isTrue);
      expect(bands.lunchAfterSection, 5);
      expect(bands.lunchStart, '12:15');
      expect(bands.lunchEnd, '13:30');
      expect(bands.hasDinner, isTrue);
      expect(bands.dinnerAfterSection, 9);
      expect(bands.dinnerStart, '16:50');
      expect(bands.dinnerEnd, '18:30');
    });
  });
}
