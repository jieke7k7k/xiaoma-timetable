import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoma_timetable/utils/term_start_date_helper.dart';

void main() {
  group('defaultStartDateFor 锚点（WB_SPEC_270 §2.3）', () {
    test('8–12 月取当年 9 月 1 日本身', () {
      // 2026-09-01 是周二，存本身；周数计算内部对齐周一（见下组）
      expect(
        TermStartDateHelper.defaultStartDateFor(DateTime(2026, 12, 3)),
        DateTime(2026, 9, 1),
      );
      expect(
        TermStartDateHelper.defaultStartDateFor(DateTime(2026, 9, 1)),
        DateTime(2026, 9, 1),
      );
    });

    test('2–7 月取当年 3 月 1 日本身', () {
      // 2026-03-01 是周日，存本身
      expect(
        TermStartDateHelper.defaultStartDateFor(DateTime(2026, 4, 15)),
        DateTime(2026, 3, 1),
      );
      expect(
        TermStartDateHelper.defaultStartDateFor(DateTime(2026, 2, 10)),
        DateTime(2026, 3, 1),
      );
    });

    test('1 月取上年 9 月 1 日本身', () {
      expect(
        TermStartDateHelper.defaultStartDateFor(DateTime(2027, 1, 10)),
        DateTime(2026, 9, 1),
      );
    });
  });

  group('seasonDefaultPair（WB_SPEC_270 §2.3）', () {
    test('12 月：本季秋季 2026-09-01，另一季春季 2027-03-01', () {
      final pair =
          TermStartDateHelper.seasonDefaultPair(DateTime(2026, 12, 3));
      expect(pair.season, DateTime(2026, 9, 1));
      expect(pair.other, DateTime(2027, 3, 1));
    });

    test('4 月：本季春季 2026-03-01，另一季秋季 2026-09-01', () {
      final pair =
          TermStartDateHelper.seasonDefaultPair(DateTime(2026, 4, 15));
      expect(pair.season, DateTime(2026, 3, 1));
      expect(pair.other, DateTime(2026, 9, 1));
    });

    test('1 月：本季秋季 2026-09-01，另一季春季 2027-03-01', () {
      final pair =
          TermStartDateHelper.seasonDefaultPair(DateTime(2027, 1, 10));
      expect(pair.season, DateTime(2026, 9, 1));
      expect(pair.other, DateTime(2027, 3, 1));
    });

    test('名义开学日与当周周一算出同一周次（周数计算内部对齐）', () {
      // 2026-09-01（周二）与 2026-08-31（周一）都是第 1 周
      expect(
        TermStartDateHelper.calculateWeekNumber(
          startDate: DateTime(2026, 9, 1),
          today: DateTime(2026, 9, 1),
        ),
        1,
      );
      expect(
        TermStartDateHelper.calculateWeekNumber(
          startDate: DateTime(2026, 9, 1),
          today: DateTime(2026, 9, 7),
        ),
        2,
      );
      expect(
        TermStartDateHelper.calculateWeekNumber(
          startDate: DateTime(2026, 3, 1),
          today: DateTime(2026, 3, 1),
        ),
        1,
      );
    });
  });
}
