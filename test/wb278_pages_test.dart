import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:xiaoma_timetable/database/dao.dart';
import 'package:xiaoma_timetable/database/db_helper.dart';
import 'package:xiaoma_timetable/models/semester.dart';
import 'package:xiaoma_timetable/models/time_slot.dart';
import 'package:xiaoma_timetable/pages/time_settings_page.dart';

import 'helpers/pump_helpers.dart';

/// WB_SPEC_278 §2：作息页「改一节时间，后面的节自动顺延」widget 测试。
///
/// 覆盖（规格 §2 + g 设计评审补充）：
/// 1. 点第 10 节结束时间改值 → 弹窗逐行列出 11-13 节旧时间 → 新时间 →
///    确认后时间更新，取消后含被改节在内一行不动；
/// 2. 只改开始时间时不弹窗直接保存；
/// 3. 起止颠倒/越界时不弹确认窗而是 SnackBar 提示；
/// 4. 事务失败页面报错且状态不写乱；
/// 5. 目标模式下确认后重读显示新时间；
/// 6. 取消后锁释放，可再次编辑。
///
/// 时间选择器用中文 24 小时制（MaterialApp 配 zh_CN + flutter_localizations），
/// 键盘输入模式填小时/分钟（拨盘点按在测试里不稳定）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Database db;
  late int otherId;

  /// 用户现场（2026-12-09 截图）：13 节，晚上从第 10 节 18:50 起。
  /// WB_SPEC_279：显式 13 节字面表——旧默认只有 13 节，279 后默认改 14 节，
  /// 再由 defaultTimeSlots 推导会产出重复的第 13 节，故写死字面值。
  List<TimeSlot> screenshotSlots() => const [
        TimeSlot(section: 1, startTime: '08:00', endTime: '08:40'),
        TimeSlot(section: 2, startTime: '08:50', endTime: '09:30'),
        TimeSlot(section: 3, startTime: '09:40', endTime: '10:20'),
        TimeSlot(section: 4, startTime: '10:30', endTime: '11:10'),
        TimeSlot(section: 5, startTime: '11:20', endTime: '12:00'),
        TimeSlot(section: 6, startTime: '14:00', endTime: '14:40'),
        TimeSlot(section: 7, startTime: '14:50', endTime: '15:30'),
        TimeSlot(section: 8, startTime: '15:40', endTime: '16:20'),
        TimeSlot(section: 9, startTime: '16:30', endTime: '17:10'),
        TimeSlot(section: 10, startTime: '18:50', endTime: '19:30'),
        TimeSlot(section: 11, startTime: '19:40', endTime: '20:20'),
        TimeSlot(section: 12, startTime: '20:30', endTime: '21:10'),
        TimeSlot(section: 13, startTime: '21:20', endTime: '22:00'),
      ];

  Future<void> writeSlotsList(int semesterId, List<TimeSlot> slots) async {
    await Dao.instance.deleteAllTimeSlots(semesterId: semesterId);
    for (final s in slots) {
      await Dao.instance.updateTimeSlot(s, semesterId: semesterId);
    }
  }

  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (d, v) => DbHelper.instance.createSchema(d),
      ),
    );
    DbHelper.instance.useDatabaseForTest(db);
    await writeSlotsList(1, screenshotSlots());
    // 目标模式用学期也在 setUp 里建好：测试体里直接 await FFI 写库
    // （首个 pumpWidget 之前）会挂住，须走 setUp 的真实异步。
    otherId = await Dao.instance.insertSemester(
      const Semester(name: '大连', startDate: '2026-09-01'),
    );
    await writeSlotsList(otherId, screenshotSlots());
  });

  tearDown(() async {
    Dao.debugBeforeUpdateTimeSlot = null;
    await db.close();
  });

  Future<void> pumpTimePage(WidgetTester tester, {int? semesterId}) async {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            locale: const Locale('zh', 'CN'),
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: const [Locale('zh', 'CN')],
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(alwaysUse24HourFormat: true),
              child: child!,
            ),
            home: TimeSettingsPage(semesterId: semesterId),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await drainAsync(tester, rounds: 8);
  }

  /// 晚上段默认不一定展开：看不到第 10 节就点段头「晚上」展开。
  /// 目标模式下每次保存后 _loadTarget() 会短暂全屏转圈（_targetLoading），
  /// 期间段头也不在树里：先等「晚上」出现再判断，避免撞上转圈窗口。
  Future<void> ensureEveningExpanded(WidgetTester tester) async {
    await pumpUntil(tester, find.text('晚上'));
    if (find.text('第 10 节').evaluate().isNotEmpty) return;
    await tester.tap(find.text('晚上'));
    await drainAsync(tester, rounds: 5);
    expect(find.text('第 10 节'), findsOneWidget);
  }

  /// 在时间选择器里用键盘输入模式填入时:分，点「确定」。
  Future<void> pickTimeByInput(
    WidgetTester tester, {
    required String hour,
    required String minute,
  }) async {
    await tester.tap(find.byIcon(Icons.keyboard_outlined));
    await tester.pump();
    final fields = find.descendant(
      of: find.byType(TimePickerDialog),
      matching: find.byType(TextFormField),
    );
    expect(fields, findsNWidgets(2));
    await tester.enterText(fields.first, hour);
    await tester.enterText(fields.last, minute);
    await tester.pump();
    await tester.tap(
      find.descendant(
        of: find.byType(TimePickerDialog),
        matching: find.text('确定'),
      ),
    );
    await drainAsync(tester, rounds: 5);
  }

  /// 点第 10 节结束时间块，选出新结束时间（打开选择器并输入）。
  Future<void> editSection10End(
    WidgetTester tester, {
    required String hour,
    required String minute,
  }) async {
    await ensureEveningExpanded(tester);
    await tester.tap(find.byKey(const ValueKey('slot_time_10_end')));
    await tester.pump();
    await pumpUntil(tester, find.text('第 10 节下课时间'));
    await pickTimeByInput(tester, hour: hour, minute: minute);
  }

  /// 点第 10 节开始时间块，选出新开始时间（打开选择器并输入）。
  Future<void> editSection10Start(
    WidgetTester tester, {
    required String hour,
    required String minute,
  }) async {
    await ensureEveningExpanded(tester);
    await tester.tap(find.byKey(const ValueKey('slot_time_10_start')));
    await tester.pump();
    await pumpUntil(tester, find.text('第 10 节上课时间'));
    await pickTimeByInput(tester, hour: hour, minute: minute);
  }

  /// 复现用户现场：先把第 10 节开始 18:50 → 18:00（Δ = 0 单节保存），
  /// 再把结束 19:30 → 18:50（Δ = -40，触发顺延弹窗）。
  /// 一次 _pickTime 只改起止其一，两次保存缺一不可——只改结束会撞上
  /// 起止颠倒（18:50–18:50）。
  Future<void> editSection10ToCascade(WidgetTester tester) async {
    await editSection10Start(tester, hour: '18', minute: '00');
    expect(find.text('确认顺延'), findsNothing);
    await editSection10End(tester, hour: '18', minute: '50');
    await pumpUntil(tester, find.text('第 10 节改为 18:00–18:50'));
  }

  Future<List<TimeSlot>> readSlots(WidgetTester tester, int semesterId) async =>
      (await tester.runAsync<List<TimeSlot>>(
        () => Dao.instance.getTimeSlots(semesterId: semesterId),
      ))!;

  group('作息页顺延', () {
    testWidgets('点第 10 节结束改 19:30 → 18:50：弹窗列出 11-13 节新时间，确认后更新',
        (tester) async {
      await pumpTimePage(tester);
      await editSection10ToCascade(tester);
      // 确认弹窗：标题 + 逐行旧时间 → 新时间 + 说明。
      expect(
        find.textContaining('第 11 节：19:40–20:20 → 19:00–19:40'),
        findsOneWidget,
      );
      expect(
        find.textContaining('第 12 节：20:30–21:10 → 19:50–20:30'),
        findsOneWidget,
      );
      expect(
        find.textContaining('第 13 节：21:20–22:00 → 20:40–21:20'),
        findsOneWidget,
      );
      expect(find.textContaining('只改时间，不改课程节次'), findsOneWidget);
      await tester.tap(find.text('确认顺延'));
      await drainAsync(tester, rounds: 8);
      // 库：10-13 节全部更新。
      final stored = await readSlots(tester, 1);
      final bySection = {for (final s in stored) s.section: s};
      expect(bySection[10]!.startTime, '18:00');
      expect(bySection[10]!.endTime, '18:50');
      expect(bySection[11]!.startTime, '19:00');
      expect(bySection[11]!.endTime, '19:40');
      expect(bySection[12]!.startTime, '19:50');
      expect(bySection[13]!.startTime, '20:40');
      expect(bySection[13]!.endTime, '21:20');
      // 页面显示新时间。
      expect(find.text('19:00'), findsOneWidget);
    });

    testWidgets('取消则含被改节在内一行不动，且锁释放后可再次编辑', (tester) async {
      await pumpTimePage(tester);
      await editSection10ToCascade(tester);
      await tester.tap(find.text('取消'));
      await drainAsync(tester, rounds: 5);
      var stored = await readSlots(tester, 1);
      var bySection = {for (final s in stored) s.section: s};
      // 取消只取消第二步（改结束）：第一步改开始已单独保存。
      expect(bySection[10]!.startTime, '18:00');
      expect(bySection[10]!.endTime, '19:30');
      expect(bySection[11]!.startTime, '19:40');
      expect(bySection[13]!.startTime, '21:20');
      // 锁已释放：再改一次并确认，这次能成功。
      await editSection10ToCascade(tester);
      await tester.tap(find.text('确认顺延'));
      await drainAsync(tester, rounds: 8);
      stored = await readSlots(tester, 1);
      bySection = {for (final s in stored) s.section: s};
      expect(bySection[10]!.endTime, '18:50');
      expect(bySection[11]!.startTime, '19:00');
    });

    testWidgets('只改开始时间时不弹窗直接保存', (tester) async {
      await pumpTimePage(tester);
      await ensureEveningExpanded(tester);
      await tester.tap(find.byKey(const ValueKey('slot_time_10_start')));
      await tester.pump();
      await pumpUntil(tester, find.text('第 10 节上课时间'));
      await pickTimeByInput(tester, hour: '18', minute: '00');
      // 不弹确认窗，直接保存。
      expect(find.text('确认顺延'), findsNothing);
      final stored = await readSlots(tester, 1);
      final bySection = {for (final s in stored) s.section: s};
      expect(bySection[10]!.startTime, '18:00');
      expect(bySection[10]!.endTime, '19:30');
      expect(bySection[11]!.startTime, '19:40');
      expect(bySection[12]!.startTime, '20:30');
      expect(bySection[13]!.startTime, '21:20');
    });

    testWidgets('起止颠倒时不弹确认窗而是 SnackBar 提示，一行不写', (tester) async {
      await pumpTimePage(tester);
      // 第 10 节结束 19:30 → 18:00：新结束早于开始 18:50。
      await editSection10End(tester, hour: '18', minute: '00');
      expect(find.text('确认顺延'), findsNothing);
      expect(find.text('开始时间须早于结束时间'), findsOneWidget);
      final stored = await readSlots(tester, 1);
      final bySection = {for (final s in stored) s.section: s};
      expect(bySection[10]!.endTime, '19:30');
      expect(bySection[11]!.startTime, '19:40');
    });

    testWidgets('越界时不弹确认窗而是 SnackBar 提示', (tester) async {
      await pumpTimePage(tester);
      // 第 12 节结束 21:10 → 23:30：顺延后第 13 节超 23:59。
      await ensureEveningExpanded(tester);
      await tester.tap(find.byKey(const ValueKey('slot_time_12_end')));
      await tester.pump();
      await pumpUntil(tester, find.text('第 12 节下课时间'));
      await pickTimeByInput(tester, hour: '23', minute: '30');
      expect(find.text('确认顺延'), findsNothing);
      expect(find.textContaining('顺延后第 13 节超过当天 23:59'), findsOneWidget);
      final stored = await readSlots(tester, 1);
      final bySection = {for (final s in stored) s.section: s};
      expect(bySection[12]!.endTime, '21:10');
      expect(bySection[13]!.startTime, '21:20');
    });

    testWidgets('事务失败页面报错且状态不写乱', (tester) async {
      Dao.debugBeforeUpdateTimeSlot = (slot) async {
        if (slot.section == 12) throw StateError('模拟写库失败');
      };
      await pumpTimePage(tester);
      await editSection10ToCascade(tester);
      await tester.tap(find.text('确认顺延'));
      await drainAsync(tester, rounds: 8);
      // 页面报保存失败。
      expect(find.textContaining('保存失败'), findsOneWidget);
      // 库与页面仍是旧作息（第一步改开始已单独保存，不受回滚影响）。
      final stored = await readSlots(tester, 1);
      final bySection = {for (final s in stored) s.section: s};
      expect(bySection[10]!.startTime, '18:00');
      expect(bySection[10]!.endTime, '19:30');
      expect(bySection[11]!.startTime, '19:40');
      expect(bySection[13]!.startTime, '21:20');
      expect(find.text('19:40'), findsOneWidget);
    });

    testWidgets('目标模式：确认后重读显示新时间', (tester) async {
      await pumpTimePage(tester, semesterId: otherId);
      await pumpUntil(tester, find.text('大连 · 作息时间'));
      await editSection10ToCascade(tester);
      await tester.tap(find.text('确认顺延'));
      await drainAsync(tester, rounds: 10);
      // 重读后显示新时间（重读期间短暂全屏转圈，等新时间出现再断言），
      // 且没有误报保存失败。
      // WB_SPEC_279：目标模式重读会把 ListView 换成转圈再重建，
      // 晚上段的展开态随 _BandTileState 一起丢掉（白天默认只展开当前段），
      // 须重新点开晚上段，第 11 节 19:00 的时间片才挂载。
      await ensureEveningExpanded(tester);
      await pumpUntil(tester, find.text('19:00'));
      expect(find.textContaining('保存失败'), findsNothing);
      final stored = await readSlots(tester, otherId);
      final bySection = {for (final s in stored) s.section: s};
      expect(bySection[10]!.endTime, '18:50');
      expect(bySection[11]!.startTime, '19:00');
    });
  });
}
