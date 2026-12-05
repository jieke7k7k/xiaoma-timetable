import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoma_timetable/services/school_catalog_service.dart';
import 'package:xiaoma_timetable/utils/time_slots_checker.dart';

/// WB_SPEC_272 起：大连海洋大学作息预设纠错。
/// WB_SPEC_273 纠错：272 只凭吴浩铭两句话推断成 12 节，漏了第 10 节与第 14 节；
/// 他 2026-12-05 发两张截图亲口定图二正确，逐格核对后预设改为 14 节——
/// 第 10 节 16:55–17:40（下午），11–14 节 18:30–19:15 / 19:20–20:05 / 20:10–20:55 / 21:00–21:45（晚上）。
/// 晚间带子随之移到第 10 节后（17:40–18:30），推断逻辑本身不用改。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('大连海洋大学预设（WB_SPEC_272/273）', () {
    test('9–14 节是图二核对后的真实时间', () async {
      final service = SchoolCatalogService();
      final schools = await service.loadSchools();
      final dlou = schools.firstWhere(
        (s) => s.url.contains('portal.dlou.edu.cn'),
      );
      final slots = dlou.timeSlots!;
      expect(slots.length, 14);
      expect(slots[8].section, 9);
      expect(slots[8].startTime, '16:05');
      expect(slots[8].endTime, '16:50');
      expect(slots[9].section, 10);
      expect(slots[9].startTime, '16:55');
      expect(slots[9].endTime, '17:40');
      expect(slots[10].section, 11);
      expect(slots[10].startTime, '18:30');
      expect(slots[10].endTime, '19:15');
      expect(slots[11].section, 12);
      expect(slots[11].startTime, '19:20');
      expect(slots[11].endTime, '20:05');
      expect(slots[12].section, 13);
      expect(slots[12].startTime, '20:10');
      expect(slots[12].endTime, '20:55');
      expect(slots[13].section, 14);
      expect(slots[13].startTime, '21:00');
      expect(slots[13].endTime, '21:45');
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

    test('按新预设推断带子：午间 12:15–13:30、晚间 17:40–18:30', () async {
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
      expect(bands.dinnerAfterSection, 10);
      expect(bands.dinnerStart, '17:40');
      expect(bands.dinnerEnd, '18:30');
    });
  });
}
