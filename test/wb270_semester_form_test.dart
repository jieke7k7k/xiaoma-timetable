import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:xiaoma_timetable/models/semester.dart';
import 'package:xiaoma_timetable/providers/providers.dart';
import 'package:xiaoma_timetable/utils/term_start_date_helper.dart';
import 'package:xiaoma_timetable/widgets/semester_form_dialog.dart';

/// WB_SPEC_270 §2.3 新建学期表单：季节默认预填、快捷日期芯片、总周数隐藏。
void main() {
  const current = Semester(
    id: 7,
    name: '大三上学期',
    startDate: '2026-09-07',
    totalWeeks: 16,
    isCurrent: true,
  );

  String iso(DateTime d) => DateFormat('yyyy-MM-dd').format(d);
  String weekdayCn(DateTime d) =>
      ['一', '二', '三', '四', '五', '六', '日'][d.weekday - 1];
  String seasonLabel(DateTime d) =>
      '${d.month >= 8 ? '秋季' : '春季'} ${iso(d)}';

  Future<void> pumpNewForm(
    WidgetTester tester, {
    required void Function(({Semester semester, bool startDatePicked})?)
        onResult,
    bool hideWeeksField = false,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentSemesterProvider.overrideWith(
            () => _FixedCurrent(current),
          ),
        ],
        child: MaterialApp(
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: _Harness(onResult: onResult, hideWeeksField: hideWeeksField),
        ),
      ),
    );
  }

  group('新建表单季节默认与快捷日期', () {
    testWidgets('打开即预填本季默认开学日期，两个快捷芯片都在', (tester) async {
      ({Semester semester, bool startDatePicked})? result;
      await pumpNewForm(tester, onResult: (r) => result = r);

      await tester.tap(find.text('打开表单'));
      await tester.pumpAndSettle();

      final pair = TermStartDateHelper.seasonDefaultPair(DateTime.now());
      expect(
        find.text('${iso(pair.season)}（周${weekdayCn(pair.season)}）'),
        findsOneWidget,
      );
      expect(find.text(seasonLabel(pair.season)), findsOneWidget);
      expect(find.text(seasonLabel(pair.other)), findsOneWidget);
      expect(result, isNull);
    });

    testWidgets('点另一季芯片切换日期，提交后记为已选', (tester) async {
      ({Semester semester, bool startDatePicked})? result;
      await pumpNewForm(tester, onResult: (r) => result = r);

      await tester.tap(find.text('打开表单'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '大三下学期');

      final pair = TermStartDateHelper.seasonDefaultPair(DateTime.now());
      await tester.tap(find.text(seasonLabel(pair.other)));
      await tester.pumpAndSettle();
      expect(
        find.text('${iso(pair.other)}（周${weekdayCn(pair.other)}）'),
        findsOneWidget,
      );

      await tester.tap(find.text('创建'));
      await tester.pumpAndSettle();

      expect(find.text('确认开学日期'), findsNothing);
      expect(result, isNotNull);
      expect(result!.startDatePicked, isTrue);
      expect(result!.semester.startDate, iso(pair.other));
    });
  });

  group('总周数隐藏（hideWeeksField）', () {
    testWidgets('导入新建时不显示总周数行，照常创建', (tester) async {
      ({Semester semester, bool startDatePicked})? result;
      await pumpNewForm(
        tester,
        onResult: (r) => result = r,
        hideWeeksField: true,
      );

      await tester.tap(find.text('打开表单'));
      await tester.pumpAndSettle();

      expect(find.text('总周数'), findsNothing);
      await tester.enterText(find.byType(TextField).first, 'Whm');
      await tester.tap(find.text('创建'));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.semester.name, 'Whm');
      // 占位值跟当前学期（16），导入后由检测值覆盖（270 §2.4）
      expect(result!.semester.totalWeeks, 16);
      expect(result!.startDatePicked, isFalse);
    });

    testWidgets('默认仍显示总周数行', (tester) async {
      await pumpNewForm(tester, onResult: (_) {});

      await tester.tap(find.text('打开表单'));
      await tester.pumpAndSettle();

      expect(find.text('总周数'), findsOneWidget);
    });
  });
}

/// 固定当前学期（不读库）
class _FixedCurrent extends CurrentSemesterNotifier {
  _FixedCurrent(this.semester);

  final Semester semester;

  @override
  Future<Semester> build() async => semester;
}

/// 只负责把对话框弹出来并把结果交回测试的壳
class _Harness extends StatelessWidget {
  const _Harness({required this.onResult, this.hideWeeksField = false});

  final void Function(({Semester semester, bool startDatePicked})?)
      onResult;
  final bool hideWeeksField;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: FilledButton(
          onPressed: () async {
            onResult(
              await showSemesterFormDialog(
                context,
                hideWeeksField: hideWeeksField,
              ),
            );
          },
          child: const Text('打开表单'),
        ),
      ),
    );
  }
}
