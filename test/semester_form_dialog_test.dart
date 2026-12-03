import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoma_timetable/models/semester.dart';
import 'package:xiaoma_timetable/providers/providers.dart';
import 'package:xiaoma_timetable/utils/week_calc.dart';
import 'package:xiaoma_timetable/widgets/semester_form_dialog.dart';

/// 学期表单测试
///
/// ① 校验抽成纯函数 `validateSemesterForm`（新建与编辑共用同一套），这里直接断言；
/// ② 编辑模式的回填与返回用 widget 测（不碰数据库，只验证 id / isCurrent 保留、
///    标题与按钮是编辑文案、日期没改时不弹确认框）。
void main() {
  group('validateSemesterForm', () {
    test('名称为空 / 纯空格都报错', () {
      expect(
        validateSemesterForm(name: '', weeks: '20'),
        '请填写学期名称',
      );
      expect(
        validateSemesterForm(name: '   ', weeks: '20'),
        '请填写学期名称',
      );
    });

    test('周数非数字 / 小于 1 / 大于 30 都报错', () {
      for (final w in ['', 'abc', '0', '-3', '31', '20周']) {
        expect(
          validateSemesterForm(name: '大三上', weeks: w),
          '请输入 1~30 之间的周数',
          reason: '周数 $w 应被拦下',
        );
      }
    });

    test('合法输入通过（含首尾空格）', () {
      expect(validateSemesterForm(name: '大三上', weeks: '1'), isNull);
      expect(validateSemesterForm(name: ' 大三上 ', weeks: ' 30 '), isNull);
    });
  });

  group('编辑模式', () {
    // 2026-09-07 是周一，回填后再归一化还是同一天 → 不应弹开学日期确认框
    final semester = const Semester(
      id: 7,
      name: '大三上学期',
      startDate: '2026-09-07',
      totalWeeks: 20,
      isCurrent: true,
    );

    testWidgets('回填名称 / 开学日期 / 总周数，标题与按钮为编辑文案', (tester) async {
      ({Semester semester, bool startDatePicked})? result;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: _Harness(initial: semester, onResult: (r) => result = r),
          ),
        ),
      );

      await tester.tap(find.text('打开表单'));
      await tester.pumpAndSettle();

      expect(find.text('编辑学期'), findsOneWidget);
      expect(find.text('保存'), findsOneWidget);
      expect(find.text('大三上学期'), findsOneWidget);
      expect(find.text('20'), findsOneWidget);
      expect(find.text('2026-09-07（周一）'), findsOneWidget);

      // 原样保存：返回带 id 与 isCurrent 的学期（落库时按 id 更新同一行），
      // 日期没改所以不弹开学日期确认框
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.semester.id, 7);
      expect(result!.semester.isCurrent, isTrue);
      expect(result!.semester.name, '大三上学期');
      expect(result!.semester.startDate, '2026-09-07');
      expect(result!.semester.totalWeeks, 20);
      // WB_SPEC_268：编辑模式日期由原学期回填，startDatePicked 恒为真
      expect(result!.startDatePicked, isTrue);
    });

    testWidgets('改了名称与周数后保存，返回的是同一学期的更新值', (tester) async {
      ({Semester semester, bool startDatePicked})? result;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: _Harness(initial: semester, onResult: (r) => result = r),
          ),
        ),
      );

      await tester.tap(find.text('打开表单'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).first, '大三下学期');
      await tester.enterText(find.byType(TextField).last, '16');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      expect(result!.semester.id, 7);
      expect(result!.semester.name, '大三下学期');
      expect(result!.semester.totalWeeks, 16);
      // 日期没动，仍是原值
      expect(result!.semester.startDate, '2026-09-07');
    });
  });

  group('新建模式 startDatePicked（WB_SPEC_268）', () {
    const current = Semester(
      id: 7,
      name: '大三上学期',
      startDate: '2026-09-07',
      totalWeeks: 16,
      isCurrent: true,
    );

    Future<void> pumpNewForm(
      WidgetTester tester, {
      required void Function(({Semester semester, bool startDatePicked})?)
          onResult,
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
            home: _Harness(onResult: onResult),
          ),
        ),
      );
    }

    testWidgets('不选日期提交：startDatePicked 为 false，日期按今天对齐周一',
        (tester) async {
      ({Semester semester, bool startDatePicked})? result;
      await pumpNewForm(tester, onResult: (r) => result = r);

      await tester.tap(find.text('打开表单'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '大三下学期');
      await tester.tap(find.text('创建'));
      await tester.pumpAndSettle();

      expect(find.text('确认开学日期'), findsOneWidget);
      await tester.tap(find.text('确认无误'));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.startDatePicked, isFalse);
      expect(
        result!.semester.startDateParsed,
        WeekCalc.alignToMonday(DateTime.now()),
      );
    });

    testWidgets('表单未选日期、提交确认弹窗里改了日期：startDatePicked 为真（复审 D-1）',
        (tester) async {
      ({Semester semester, bool startDatePicked})? result;
      await pumpNewForm(tester, onResult: (r) => result = r);

      await tester.tap(find.text('打开表单'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '大三下学期');
      await tester.tap(find.text('创建'));
      await tester.pumpAndSettle();

      expect(find.text('确认开学日期'), findsOneWidget);
      // 弹窗里改日期：日历停在今天所在周的周一那月。N-1：日期不能写死——
      // 跨周后日历翻月，写死的 2026-11-09 会挂；改按当天动态算。
      final base = WeekCalc.alignToMonday(DateTime.now());
      final pickedDay = base.day == 15 ? 10 : 15;
      final expected =
          WeekCalc.alignToMonday(DateTime(base.year, base.month, pickedDay));
      final expectedLabel =
          '${expected.year}年${expected.month}月${expected.day}日';
      final expectedIso =
          '${expected.year}-${expected.month.toString().padLeft(2, '0')}-${expected.day.toString().padLeft(2, '0')}';
      await tester.tap(find.text('改日期'));
      await tester.pumpAndSettle();
      expect(find.text('$pickedDay'), findsOneWidget);
      await tester.tap(find.text('$pickedDay'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      // 所点日期对齐到当周周一
      expect(find.text(expectedLabel), findsOneWidget);
      await tester.tap(find.text('确认无误'));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.startDatePicked, isTrue);
      expect(result!.semester.startDate, expectedIso);
    });

    testWidgets('点选一天提交：startDatePicked 为真，日期为所选那周的周一',
        (tester) async {
      ({Semester semester, bool startDatePicked})? result;
      await pumpNewForm(tester, onResult: (r) => result = r);

      await tester.tap(find.text('打开表单'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '大三下学期');

      // 日历停在推测月（当前学期秋季开学 → 2027 年 3 月），点 15 号（周一）
      await tester.tap(find.text('开学日期'));
      await tester.pumpAndSettle();
      expect(find.text('15'), findsOneWidget);
      await tester.tap(find.text('15'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(find.text('2027-03-15（周一）'), findsOneWidget);

      await tester.tap(find.text('创建'));
      await tester.pumpAndSettle();
      expect(find.text('确认开学日期'), findsOneWidget);
      await tester.tap(find.text('确认无误'));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.startDatePicked, isTrue);
      expect(result!.semester.startDate, '2027-03-15');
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
  const _Harness({required this.onResult, this.initial});

  final void Function(({Semester semester, bool startDatePicked})?)
      onResult;
  final Semester? initial;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: FilledButton(
          onPressed: () async {
            onResult(await showSemesterFormDialog(context, initial: initial));
          },
          child: const Text('打开表单'),
        ),
      ),
    );
  }
}
