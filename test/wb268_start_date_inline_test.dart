import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:xiaoma_timetable/database/dao.dart';
import 'package:xiaoma_timetable/database/db_helper.dart';
import 'package:xiaoma_timetable/models/course.dart';
import 'package:xiaoma_timetable/models/semester.dart';
import 'package:xiaoma_timetable/models/time_slot.dart';
import 'package:xiaoma_timetable/pages/import_review_page.dart';
import 'package:xiaoma_timetable/utils/ics_parser.dart';
import 'package:xiaoma_timetable/utils/term_start_date_helper.dart';

/// WB_SPEC_268：开学日期收口到核对页内联展示。
/// 纯函数用固定日期断言数学；widget 用动态今天断言接线与行为。
void main() {
  group('evaluateStartDateWeek（纯函数，固定今天 2026-12-03 周四）', () {
    final today = DateTime(2026, 12, 3);

    test('周数一致：不提示', () {
      final r = evaluateStartDateWeek(
        startDate: DateTime(2026, 8, 31),
        detectedCurrentWeek: 14,
        today: today,
      );
      expect(r.mismatch, isFalse);
      expect(r.suggestedDate, isNull);
    });

    test('教务没读到周数：不提示', () {
      final r = evaluateStartDateWeek(
        startDate: DateTime(2026, 8, 31),
        detectedCurrentWeek: null,
        today: today,
      );
      expect(r.mismatch, isFalse);
      expect(r.suggestedDate, isNull);
    });

    test('周数不一致：提示 + 建议日期按教务周数反推', () {
      final r = evaluateStartDateWeek(
        startDate: DateTime(2026, 8, 31),
        detectedCurrentWeek: 12,
        today: today,
      );
      expect(r.mismatch, isTrue);
      expect(r.suggestedDate, DateTime(2026, 9, 14));
      // 建议日期本身算出的周数就是教务那一周（自洽）
      expect(
        TermStartDateHelper.calculateWeekNumber(
          startDate: r.suggestedDate!,
          today: today,
        ),
        12,
      );
    });
  });

  group('核对页开学日期内联区', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    late Database db;
    late Semester target;

    /// 库里现有的作息（与 webTimeSlots 传的一致 → 走「作息时间一致」弹窗）
    const baseSlots = <TimeSlot>[
      TimeSlot(section: 1, startTime: '08:00', endTime: '08:40'),
      TimeSlot(section: 2, startTime: '08:50', endTime: '09:30'),
    ];

    setUp(() async {
      db = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (d, v) => DbHelper.instance.createSchema(d),
        ),
      );
      DbHelper.instance.useDatabaseForTest(db);
      await db.delete('semesters');
      await db.delete('time_slots');
      final id = await Dao.instance.insertSemester(const Semester(
        name: '测试学期',
        startDate: '2026-08-31',
        totalWeeks: 20,
      ));
      await Dao.instance.setCurrentSemester(id);
      target = (await Dao.instance.getCurrentSemester())!;
      for (final s in baseSlots) {
        await Dao.instance.updateTimeSlot(s, semesterId: id);
      }
    });

    tearDown(() async {
      await TestWidgetsFlutterBinding.ensureInitialized().runAsync(
        () => db.close(),
      );
    });

    /// 按今天算 2026-08-31 开学对应的周数（widget 断言用动态值）
    int calcWeekNow() => TermStartDateHelper.calculateWeekNumber(
          startDate: DateTime(2026, 8, 31),
          today: DateTime.now(),
        );

    String iso(DateTime d) =>
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

    Future<void> pumpReview(
      WidgetTester tester, {
      DateTime? confirmedStartDate,
      int? detectedCurrentWeek,
      bool isFreshSemesterWithoutPickedDate = false,
      List<IcsTimeBlock> timeBlocks = const [],
    }) async {
      await tester.runAsync(() async {
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              locale: const Locale('zh', 'CN'),
              supportedLocales: const [Locale('zh', 'CN')],
              localizationsDelegates: const [
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              home: ImportReviewPage(
                timeBlocks: timeBlocks,
                drafts: [
                  Course(
                    semesterId: target.id!,
                    name: '导入课程A',
                    colorValue: 0xFF8FA3B0,
                    dayOfWeek: 1,
                    startSection: 1,
                    endSection: 2,
                    weeks: const [1, 2, 3],
                  ),
                ],
                targetSemester: target,
                webTimeSlots: baseSlots,
                confirmedStartDate: confirmedStartDate,
                detectedCurrentWeek: detectedCurrentWeek,
                isFreshSemesterWithoutPickedDate:
                    isFreshSemesterWithoutPickedDate,
              ),
            ),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 1500));
      });
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    /// 等某个文案出现（弹窗/跳转都靠 runAsync 推进真实异步）
    Future<void> waitForText(WidgetTester tester, String text) async {
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (find.text(text).evaluate().isNotEmpty) return;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
      }
      fail('等不到文案：$text');
    }

    /// 点「确认导入」→ 等「导入完成」→ 点「好的」→ 等「作息时间一致」→ 点「确认无误」
    Future<void> confirmImportThroughDialogs(WidgetTester tester) async {
      await tester.tap(find.text('确认导入'));
      await waitForText(tester, '导入完成');
      await tester.tap(find.text('好的'));
      await waitForText(tester, '作息时间一致');
      await tester.tap(find.text('确认无误'));
      await tester.pump(const Duration(milliseconds: 300));
      // sqflite 10 秒锁警告定时器：泵过去再结束用例
      await tester.pump(const Duration(seconds: 11));
    }

    testWidgets('周数一致：只展示开学日期，无提示条、无轻提醒', (tester) async {
      await pumpReview(
        tester,
        confirmedStartDate: DateTime(2026, 8, 31),
        detectedCurrentWeek: calcWeekNow(),
      );

      expect(find.text('开学日期：2026-08-31（周一）'), findsOneWidget);
      expect(find.textContaining('开学 2026-08-31'), findsOneWidget);
      expect(
        find.byKey(const Key('import-start-date-hint')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('import-start-date-prompt')),
        findsNothing,
      );
      await tester.pump(const Duration(seconds: 11));
    });

    testWidgets('周数不一致：提示条出现，点采纳后日期更新、提示消失，确认导入后写库',
        (tester) async {
      final detected = calcWeekNow() + 2;
      final suggested = TermStartDateHelper.suggestStartDateFromCurrentWeek(
        detectedCurrentWeek: detected,
        today: DateTime.now(),
      );
      await pumpReview(
        tester,
        confirmedStartDate: DateTime(2026, 8, 31),
        detectedCurrentWeek: detected,
      );

      expect(
        find.byKey(const Key('import-start-date-hint')),
        findsOneWidget,
      );
      expect(find.textContaining('教务显示当前第 $detected 周'), findsOneWidget);
      expect(find.textContaining(iso(suggested)), findsOneWidget);

      await tester.tap(find.text('采纳'));
      await tester.pump();
      expect(find.text('开学日期：${iso(suggested)}（周一）'), findsOneWidget);
      expect(
        find.byKey(const Key('import-start-date-hint')),
        findsNothing,
      );

      await confirmImportThroughDialogs(tester);
      final current = await tester.runAsync(
        () => Dao.instance.getCurrentSemester(),
      );
      expect(current?.startDate, iso(suggested));
    });

    testWidgets('周数不一致：点保持不变后提示消失、日期不动，确认导入后不改库',
        (tester) async {
      final detected = calcWeekNow() + 2;
      await pumpReview(
        tester,
        confirmedStartDate: DateTime(2026, 8, 31),
        detectedCurrentWeek: detected,
      );

      expect(
        find.byKey(const Key('import-start-date-hint')),
        findsOneWidget,
      );
      await tester.tap(find.text('保持不变'));
      await tester.pump();
      expect(
        find.byKey(const Key('import-start-date-hint')),
        findsNothing,
      );
      expect(find.text('开学日期：2026-08-31（周一）'), findsOneWidget);

      await confirmImportThroughDialogs(tester);
      final current = await tester.runAsync(
        () => Dao.instance.getCurrentSemester(),
      );
      expect(current?.startDate, '2026-08-31');
    });

    testWidgets('教务没读到周数 + 刚新建未选日期：轻提醒出现，无提示条',
        (tester) async {
      await pumpReview(
        tester,
        confirmedStartDate: DateTime(2026, 8, 31),
        detectedCurrentWeek: null,
        isFreshSemesterWithoutPickedDate: true,
      );

      expect(find.text('开学日期：2026-08-31（周一）'), findsOneWidget);
      expect(
        find.byKey(const Key('import-start-date-prompt')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('import-start-date-hint')),
        findsNothing,
      );
      await tester.pump(const Duration(seconds: 11));
    });

    testWidgets('教务没读到周数 + 已有学期：静默展示，无轻提醒', (tester) async {
      await pumpReview(
        tester,
        confirmedStartDate: DateTime(2026, 8, 31),
        detectedCurrentWeek: null,
        isFreshSemesterWithoutPickedDate: false,
      );

      expect(find.text('开学日期：2026-08-31（周一）'), findsOneWidget);
      expect(
        find.byKey(const Key('import-start-date-prompt')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('import-start-date-hint')),
        findsNothing,
      );
      await tester.pump(const Duration(seconds: 11));
    });

    testWidgets('点修改：选周三按所选保存，确认导入后写库（270 补：不再对齐周一）',
        (tester) async {
      await pumpReview(
        tester,
        confirmedStartDate: DateTime(2026, 8, 31),
        detectedCurrentWeek: calcWeekNow(),
      );

      await tester.tap(find.byKey(const Key('import-start-date-row')));
      await waitForText(tester, '选择第 1 周开学日期');
      // 日历停在 2026 年 8 月；19 号是周三，按所选原样存（第 1 周仍从当周周一算）
      expect(find.text('19'), findsOneWidget);
      await tester.tap(find.text('19'));
      await tester.pump();
      await tester.tap(find.text('确定'));
      await tester.pump();

      expect(find.text('开学日期：2026-08-19（周三）'), findsOneWidget);

      await confirmImportThroughDialogs(tester);
      final current = await tester.runAsync(
        () => Dao.instance.getCurrentSemester(),
      );
      expect(current?.startDate, '2026-08-19');
    });

    testWidgets('confirmedStartDate 为空：回落到目标学期已存日期（复审 T-1）',
        (tester) async {
      await pumpReview(
        tester,
        detectedCurrentWeek: calcWeekNow(),
      );

      expect(find.text('开学日期：2026-08-31（周一）'), findsOneWidget);
      await tester.pump(const Duration(seconds: 11));
    });

    testWidgets('教务没读到周数 + 刚新建未选日期：手动改日期后轻提醒消失（复审 D-2）',
        (tester) async {
      await pumpReview(
        tester,
        confirmedStartDate: DateTime(2026, 8, 31),
        detectedCurrentWeek: null,
        isFreshSemesterWithoutPickedDate: true,
      );

      expect(
        find.byKey(const Key('import-start-date-prompt')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('import-start-date-row')));
      await waitForText(tester, '选择第 1 周开学日期');
      await tester.tap(find.text('19'));
      await tester.pump();
      await tester.tap(find.text('确定'));
      await tester.pump();

      expect(find.text('开学日期：2026-08-19（周三）'), findsOneWidget);
      expect(
        find.byKey(const Key('import-start-date-prompt')),
        findsNothing,
      );
      await tester.pump(const Duration(seconds: 11));
    });

    testWidgets('ICS：内联日期只读展示，不提供「修改」（复审 R-1）',
        (tester) async {
      await pumpReview(
        tester,
        confirmedStartDate: DateTime(2026, 8, 31),
        detectedCurrentWeek: null,
        timeBlocks: const [
          IcsTimeBlock(
            startSection: 1,
            endSection: 2,
            startTime: '08:00',
            endTime: '09:30',
          ),
        ],
      );

      expect(find.text('开学日期：2026-08-31（周一）'), findsOneWidget);
      expect(find.text('修改'), findsNothing);
      // 点行也不开日历
      await tester.tap(find.byKey(const Key('import-start-date-row')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('选择第 1 周开学日期'), findsNothing);
      await tester.pump(const Duration(seconds: 11));
    });
  });
}
