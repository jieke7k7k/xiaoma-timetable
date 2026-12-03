import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoma_timetable/pages/import_review_page.dart';

void main() {
  group('formatInconsistentWeeks（WB_SPEC_270 §2.2）', () {
    test('空列表返回空串', () {
      expect(formatInconsistentWeeks([]), '');
    });

    test('单周返回单个数', () {
      expect(formatInconsistentWeeks([1]), '1');
    });

    test('有缺口的周次按真实分段显示', () {
      expect(
        formatInconsistentWeeks([1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 14, 15]),
        '1-3, 5-12, 14-15',
      );
    });

    test('连续周次显示为一段', () {
      expect(
        formatInconsistentWeeks(
            [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]),
        '1-15',
      );
    });

    test('乱序输入先排序再分段', () {
      expect(formatInconsistentWeeks([15, 1, 3, 2]), '1-3, 15');
    });

    test('不连续单周逐个列出', () {
      expect(formatInconsistentWeeks([1, 3, 5]), '1, 3, 5');
    });
  });
}
