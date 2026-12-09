import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:xiaoma_timetable/database/dao.dart';
import 'package:xiaoma_timetable/database/db_helper.dart';
import 'package:xiaoma_timetable/models/course.dart';
import 'package:xiaoma_timetable/models/school_entry.dart';
import 'package:xiaoma_timetable/models/semester.dart';
import 'package:xiaoma_timetable/models/time_slot.dart';
import 'package:xiaoma_timetable/models/ui_settings.dart';
import 'package:xiaoma_timetable/pages/all_time_slots_page.dart';
import 'package:xiaoma_timetable/pages/import_review_page.dart';
import 'package:xiaoma_timetable/pages/share_image_page.dart';
import 'package:xiaoma_timetable/pages/week_view_page.dart';
import 'package:xiaoma_timetable/providers/providers.dart';
import 'package:xiaoma_timetable/ui/app_select_field.dart';
import 'package:xiaoma_timetable/utils/slot_cascade.dart';
import 'package:xiaoma_timetable/utils/slot_reset.dart';
import 'package:xiaoma_timetable/utils/sunday_dialog.dart';
import 'package:xiaoma_timetable/utils/time_slots_checker.dart';
import 'package:xiaoma_timetable/widgets/draft_edit_dialog.dart';

import 'helpers/pump_helpers.dart';

/// WB_SPEC_279：浙师大默认作息 13 节改 14 节。
///
/// 覆盖：
/// - 默认表恰为 §2 的 14 行（逐节起止、每节 40 分钟、间隔表）；
/// - 无已存作息的学期读作息得 14 节；
/// - 课程编辑/调课/草稿/选时回退节次数跟默认；
/// - 恢复弹窗文案相对断言（不写死 14 / 08:00–22:00）与分类上限 14；
/// - 导入兜底文案 14 节；
/// - 大连《Whm》已存 14 节作息不受默认改动影响；
/// - 278 顺延在 14 节下的边界：13 节顺延受 23:59 拦截、不造第 15 节、
///   第 9 节不动第 10 节。
/// - 分享图与周视图 14 节自适应：第 14 节起止完整显示、无溢出。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  int _toMinutes(String hhmm) {
    final parts = hhmm.split(':');
    return int.parse(parts[0]) * 60 + int.parse(parts[1]);
  }

  group('默认表（§2）', () {
    test('恰为 14 行，逐节起止一字不差', () {
      const expected = [
        ('08:00', '08:40'),
        ('08:50', '09:30'),
        ('09:40', '10:20'),
        ('10:30', '11:10'),
        ('11:20', '12:00'),
        ('14:00', '14:40'),
        ('14:50', '15:30'),
        ('15:40', '16:20'),
        ('16:30', '17:10'),
        ('18:00', '18:40'),
        ('18:45', '19:25'),
        ('19:40', '20:20'),
        ('20:30', '21:10'),
        ('21:20', '22:00'),
      ];
      expect(defaultTimeSlots.length, 14);
      for (var i = 0; i < expected.length; i++) {
        final slot = defaultTimeSlots[i];
        expect(slot.section, i + 1, reason: '第 ${i + 1} 节节次号');
        expect(slot.startTime, expected[i].$1, reason: '第 ${i + 1} 节开始');
        expect(slot.endTime, expected[i].$2, reason: '第 ${i + 1} 节结束');
      }
    });

    test('每节 40 分钟', () {
      for (final s in defaultTimeSlots) {
        expect(
          _toMinutes(s.endTime) - _toMinutes(s.startTime),
          40,
          reason: '第 ${s.section} 节不是 40 分钟',
        );
      }
    });

    test('相邻节次间隔为 §2 表推导出的 13 个数', () {
      // 第 9 节 17:10 下课至第 10 节 18:00 上课间隔为 50 分钟，是晚饭空档，
      // 与 expectedGaps 第 9 项一致。
      const expectedGaps = [10, 10, 10, 10, 120, 10, 10, 10, 50, 5, 15, 10, 10];
      final gaps = <int>[];
      for (var i = 0; i + 1 < defaultTimeSlots.length; i++) {
        gaps.add(
          _toMinutes(defaultTimeSlots[i + 1].startTime) -
              _toMinutes(defaultTimeSlots[i].endTime),
        );
      }
      expect(gaps, expectedGaps);
    });

    test('午间 120 分钟、晚饭 50 分钟空档位置正确', () {
      // 第 5 节 12:00 下课 → 第 6 节 14:00 上课；第 9 节 17:10 下课 → 第 10 节 18:00 上课
      expect(defaultTimeSlots[4].endTime, '12:00');
      expect(defaultTimeSlots[5].startTime, '14:00');
      expect(defaultTimeSlots[8].endTime, '17:10');
      expect(defaultTimeSlots[9].startTime, '18:00');
    });

    test('带子推算仍得午间 5 / 晚间 9', () {
      final bands = TimeSlotsChecker.inferBreakBands(defaultTimeSlots);
      expect(bands.lunchAfterSection, 5);
      expect(bands.lunchStart, '12:00');
      expect(bands.lunchEnd, '14:00');
      expect(bands.dinnerAfterSection, 9);
      expect(bands.dinnerStart, '17:10');
      expect(bands.dinnerEnd, '18:00');
    });
  });

  group('无已存作息读默认', () {
    late Database db;

    setUp(() async {
      db = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (d, v) => DbHelper.instance.createSchema(d),
        ),
      );
      DbHelper.instance.useDatabaseForTest(db);
    });

    tearDown(() async {
      await db.close();
    });

    test('新建学期无作息行，getTimeSlotsOrDefault 得 14 节', () async {
      final id = await Dao.instance.insertSemester(
        const Semester(name: '空学期', startDate: '2026-09-01'),
      );
      expect((await Dao.instance.getTimeSlots(semesterId: id)), isEmpty);
      final slots =
          await Dao.instance.getTimeSlotsOrDefault(semesterId: id);
      expect(slots.length, 14);
      expect(slots, defaultTimeSlots);
    });

    test('种子学期（createSchema 已播种）读作息得 14 节', () async {
      final stored = await Dao.instance.getTimeSlots(semesterId: 1);
      expect(stored.length, 14);
      expect(stored.last.section, 14);
      expect(stored.last.endTime, '22:00');
    });

    test('provider 当前学期读作息得 14 节', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final slots = await container.read(timeSlotsProvider.future);
      expect(slots.length, 14);
    });
  });

  group('导入兜底', () {
    test('无预设学校用浙师大默认作息 14 节', () {
      const school = SchoolEntry(
        name: '测试大学',
        url: 'https://example.edu.cn/',
      );
      final resolved = TimeSlotsChecker.resolvePickedSchoolSlots(school);
      expect(resolved.hadPreset, isFalse);
      expect(resolved.slots, defaultTimeSlots);
      expect(resolved.slots.length, 14);
      expect(resolved.slots.last.endTime, '22:00');
    });
  });

  group('278 顺延在 14 节下的边界（纯函数）', () {
    test('第 13 节结束改大：顺延第 14 节超 23:59 被拦截', () {
      final plan = planSlotCascade(
        slots: defaultTimeSlots,
        section: 13,
        updated:
            const TimeSlot(section: 13, startTime: '20:30', endTime: '23:30'),
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      // Δ=+140：第 14 节 21:20–22:00 → 23:40–24:20，超出 23:59
      expect(plan.blockedReason, contains('第 14 节'));
      expect(plan.shifts, isEmpty);
    });

    test('改第 14 节（段内最后一节）直接单节保存，不造第 15 节', () {
      final plan = planSlotCascade(
        slots: defaultTimeSlots,
        section: 14,
        updated:
            const TimeSlot(section: 14, startTime: '21:20', endTime: '22:10'),
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(plan.blockedReason, isNull);
      expect(plan.shifts, isEmpty);
      expect(plan.isSingleSave, isTrue);
      expect(
        plan.shiftedSlots.where((s) => s.section == 15),
        isEmpty,
      );
    });

    test('改第 9 节结束时间：第 10 节不动（50 分钟晚饭间隔保留）', () {
      final plan = planSlotCascade(
        slots: defaultTimeSlots,
        section: 9,
        updated:
            const TimeSlot(section: 9, startTime: '16:30', endTime: '17:20'),
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(plan.blockedReason, isNull);
      expect(plan.shifts, isEmpty);
      expect(plan.isSingleSave, isTrue);
    });

    test('改第 11 节仅 12–14 节顺延，10 节不动', () {
      final plan = planSlotCascade(
        slots: defaultTimeSlots,
        section: 11,
        updated:
            const TimeSlot(section: 11, startTime: '18:45', endTime: '19:35'),
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(plan.blockedReason, isNull);
      expect(
        [for (final s in plan.shifts) s.newSlot.section],
        [12, 13, 14],
      );
      // Δ=+10：12 节 19:50–20:30、13 节 20:40–21:20、14 节 21:30–22:10
      expect(plan.shiftedSlots[0].startTime, '19:50');
      expect(plan.shiftedSlots[2].endTime, '22:10');
    });
  });

  group('恢复分类上限 14（纯函数 planSlotReset）', () {
    test('15 节作息里的课按钟点对不上默认时保持原节次，不误判进默认', () {
      final current = [
        ...defaultTimeSlots,
        const TimeSlot(section: 15, startTime: '22:10', endTime: '22:50'),
      ];
      final plan = planSlotReset(
        currentSlots: current,
        courses: [
          Course(
            semesterId: 1,
            name: '深夜课',
            colorValue: 0xFF000000,
            dayOfWeek: 1,
            startSection: 15,
            endSection: 15,
            weeks: const [1],
          ),
        ],
        overrides: const [],
        defaultSlots: defaultTimeSlots,
      );
      expect(plan.alreadyDefault, isFalse);
      expect(plan.changedCourses, isEmpty);
      expect(plan.unmappedCourses.single.name, '深夜课');
    });

    test('第 14 节的课按钟点精确对应回默认第 14 节，不动', () {
      final plan = planSlotReset(
        currentSlots: defaultTimeSlots,
        courses: [
          Course(
            semesterId: 1,
            name: '晚课',
            colorValue: 0xFF000000,
            dayOfWeek: 1,
            startSection: 14,
            endSection: 14,
            weeks: const [1],
          ),
        ],
        overrides: const [],
        defaultSlots: defaultTimeSlots,
      );
      expect(plan.changedCourses, isEmpty);
      expect(plan.unmappedCourses, isEmpty);
    });
  });

  group('widget：回退节次数与恢复弹窗', () {
    late Database db;

    setUp(() async {
      db = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (d, v) => DbHelper.instance.createSchema(d),
        ),
      );
      DbHelper.instance.useDatabaseForTest(db);
      await db.update(
        'semesters',
        {'name': '浙师大'},
        where: 'id = ?',
        whereArgs: [1],
      );
    });

    tearDown(() async {
      await db.close();
    });

    Course course({
      required int semesterId,
      required String name,
      required int start,
      required int end,
    }) =>
        Course(
          semesterId: semesterId,
          name: name,
          colorValue: 0xFF000000,
          dayOfWeek: 1,
          startSection: start,
          endSection: end,
          weeks: const [1],
        );

    Future<void> tapSelect(WidgetTester tester, String label) async {
      await tester.tap(find.widgetWithText(AppSelectField<int>, label));
      await tester.pumpAndSettle();
    }

    testWidgets('草稿弹窗回退时节次上限为默认节数（第 14 节可选）',
        (tester) async {
      // 作息 provider 强制返回空列表，触发回退分支
      final navKey = GlobalKey<NavigatorState>();
      await tester.runAsync(() async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              timeSlotsProvider.overrideWith(_EmptySlotsNotifier.new),
            ],
            child: MaterialApp(
              navigatorKey: navKey,
              home: Builder(
                builder: (context) => Scaffold(
                  body: ElevatedButton(
                    onPressed: () => showDraftEditDialog(
                      context,
                      course(
                          semesterId: 1, name: '药理学', start: 1, end: 2),
                    ),
                    child: const Text('OPEN'),
                  ),
                ),
              ),
            ),
          ),
        );
      });
      await drainAsync(tester, rounds: 2);
      await tester.tap(find.text('OPEN'));
      await drainAsync(tester);
      expect(find.text('编辑导入课程'), findsOneWidget);

      await tapSelect(tester, '开始节次');
      expect(find.text('第 14 节'), findsOneWidget);
      expect(find.text('第 15 节'), findsNothing);
    });

    testWidgets('恢复弹窗文案按默认现算（相对断言，不写死 14）',
        (tester) async {
      // 当前作息 13 节（旧默认表）：恢复应列出默认节数与首末时间
      final oldDefault = [
        for (final s in defaultTimeSlots)
          if (s.section <= 13)
            s.copyWith(
              startTime: s.section == 11 ? '18:50' : s.startTime,
              endTime: s.section == 11 ? '19:30' : s.endTime,
            ),
      ];
      await tester.runAsync(() async {
        await Dao.instance.deleteAllTimeSlots(semesterId: 1);
        for (final s in oldDefault) {
          await Dao.instance.updateTimeSlot(s, semesterId: 1);
        }
      });
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(home: AllTimeSlotsPage()),
        ),
      );
      await pumpUntil(tester, find.text('浙师大'));
      final tile = find.ancestor(
        of: find.text('浙师大'),
        matching: find.byType(ListTile),
      );
      await tester.tap(find.descendant(of: tile, matching: find.text('恢复默认')));
      await pumpUntil(tester, find.text('恢复默认作息'));
      // 相对断言：节数与首末时间一律取 defaultTimeSlots
      expect(
        find.textContaining(
          '（${defaultTimeSlots.length} 节，每节 40 分钟，'
          '${defaultTimeSlots.first.startTime}–${defaultTimeSlots.last.endTime}）',
        ),
        findsOneWidget,
      );
    });

    testWidgets('恢复分类以上限 14 切分：15 节的课进「超出 14 节」组',
        (tester) async {
      final longSlots = [
        ...defaultTimeSlots,
        const TimeSlot(section: 15, startTime: '22:10', endTime: '22:50'),
      ];
      final longId = (await tester.runAsync(
        () async => Dao.instance.insertSemester(
          const Semester(name: '超长学期', startDate: '2026-09-01'),
        ),
      ))!;
      await tester.runAsync(() async {
        for (final s in longSlots) {
          await Dao.instance.updateTimeSlot(s, semesterId: longId);
        }
        await Dao.instance.insertCourse(
          course(semesterId: longId, name: '深夜课', start: 15, end: 15),
        );
      });
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(home: AllTimeSlotsPage()),
        ),
      );
      await pumpUntil(tester, find.text('超长学期'));
      final tile = find.ancestor(
        of: find.text('超长学期'),
        matching: find.byType(ListTile),
      );
      await tester.tap(find.descendant(of: tile, matching: find.text('恢复默认')));
      await pumpUntil(tester, find.text('恢复默认作息'));
      expect(
        find.textContaining('超出 ${defaultTimeSlots.length} 节'),
        findsOneWidget,
      );
      expect(find.textContaining('深夜课'), findsOneWidget);
    });

    testWidgets('大连《Whm》已存 14 节作息不受默认改动影响', (tester) async {
      final dalianSlots = [
        for (var i = 1; i <= 14; i++)
          TimeSlot(
            section: i,
            startTime:
                '${(7 + i).toString().padLeft(2, '0')}:00',
            endTime: '${(7 + i).toString().padLeft(2, '0')}:45',
          ),
      ];
      final whmId = (await tester.runAsync(
        () async => Dao.instance.insertSemester(
          const Semester(name: 'Whm', startDate: '2026-09-01'),
        ),
      ))!;
      await tester.runAsync(() async {
        for (final s in dalianSlots) {
          await Dao.instance.updateTimeSlot(s, semesterId: whmId);
        }
        await Dao.instance.insertCourse(
          course(semesterId: whmId, name: '渔业简史', start: 11, end: 13),
        );
      });
      // 对浙师大学期做一次恢复默认（先读 future 建好 state，再调重置）。
      // 容器 + DAO 调用一律走 runAsync：testWidgets 是 FakeAsync 区，
      // 直接 await FFI 驱动的 provider future 会死等。
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final currentSlots = (await tester.runAsync(
        () => container.read(timeSlotsProvider.future),
      ))!;
      expect(currentSlots.length, 14);
      await tester.runAsync(
        () => container.read(timeSlotsProvider.notifier).resetSlotsToDefault(
              semesterId: 1,
            ),
      );
      // reset 触发 fire-and-forget 的常驻通知刷新：先给真实异步窗口让它
      // 跑完、再推进假时钟放行 sqflite 锁定时器，最后才读库断言——
      // 否则随后的 DAO 读在 FakeAsync 里死等、整条用例挂起。
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 400)),
      );
      await tester.pump(const Duration(seconds: 15));
      // 《Whm》已存作息一行未动
      final whmSlots = (await tester.runAsync(
        () => Dao.instance.getTimeSlots(semesterId: whmId),
      ))!;
      expect(whmSlots.length, 14);
      expect(whmSlots.first.startTime, '08:00');
      expect(whmSlots.last.endTime, '21:45');
      final whmCourses = (await tester.runAsync(
        () => Dao.instance.getCoursesBySemester(whmId),
      ))!;
      expect(whmCourses.single.startSection, 11);
      expect(whmCourses.single.endSection, 13);
    });
  });

  group('widget：导入兜底文案', () {
    late Database db;
    late Semester target;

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
        startDate: '2026-09-07',
        totalWeeks: 20,
      ));
      await Dao.instance.setCurrentSemester(id);
      target = (await Dao.instance.getCurrentSemester())!;
    });

    tearDown(() async {
      await TestWidgetsFlutterBinding.ensureInitialized().runAsync(
        () => db.close(),
      );
    });

    testWidgets('三个来源都没读到时间：S5 弹窗写 14 节', (tester) async {
      await tester.runAsync(() async {
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: ImportReviewPage(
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
                timeBlocks: const [],
              ),
            ),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 1500));
      });
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      // 与 wb266_no_time_slots_test 同款时序：先点「确认导入」等「导入完成」，
      // 点「好的」后才出现 S5 弹窗。
      await tester.tap(find.text('确认导入'));
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (find.text('导入完成').evaluate().isNotEmpty) break;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
      }
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('导入完成'), findsOneWidget);
      await tester.tap(find.text('好的'));
      await pumpUntil(tester, find.text('未读到该校作息时间'));
      expect(
        find.textContaining('（${defaultTimeSlots.length} 节，每节 40 分钟）'),
        findsOneWidget,
      );

      // 收尾（与 wb266_no_time_slots_test 同款）：导入会触发 fire-and-forget
      // 的常驻通知刷新，sqflite 事务锁挂着 10 秒定时器；先让它在真实时间
      // 里跑完、再走完假时钟，否则 tearDown 关库时死等、测试挂起。
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 400)),
      );
      await tester.pump(const Duration(seconds: 60));
    });
  });

  group('widget：14 节分享图与周视图自适应', () {
    late Database db;

    setUp(() async {
      db = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (d, v) => DbHelper.instance.createSchema(d),
        ),
      );
      DbHelper.instance.useDatabaseForTest(db);
      PackageInfo.setMockInitialValues(
        appName: '小马课表',
        packageName: 'com.example.simple_timetable',
        version: '2.22.1',
        buildNumber: '66',
        buildSignature: '',
      );
      // 锁周一时钟，避免周日跑测试时周日弹窗遮挡页面（与 wb240 同款）。
      sundayDialogNow = () => DateTime(2026, 11, 16);
    });

    tearDown(() async {
      sundayDialogNow = DateTime.now;
      await db.close();
    });

    // 第 3 周排一门 13-14 节的晚课：周视图按学期所有课程的最晚结束节次
    // 收起尾部空行（effectiveSectionCount），只有末节有课时 14 行才全渲染。
    Future<void> seedWeek3Course(WidgetTester tester) async {
      await tester.runAsync(
        () => Dao.instance.insertCourse(
          Course(
            semesterId: 1,
            name: '晚间课程',
            colorValue: 0xFF8FA3B0,
            dayOfWeek: 1,
            startSection: 13,
            endSection: 14,
            weeks: const [3],
          ),
        ),
      );
    }

    /// 周视图收尾：30 秒状态条周期表在 dispose 里取消，先卸树再排空假时钟，
    /// 避免 teardown 报「A Timer is still pending」（wb240 finishWeekView 同款）。
    Future<void> finishWeekView(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 200));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(seconds: 11));
    }

    testWidgets('分享图 14 节：第 14 节起止完整显示、无溢出', (tester) async {
      tester.view.physicalSize = const Size(400, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [displayWeekProvider.overrideWith(_FixedWeek.new)],
          child: const MaterialApp(home: ShareImagePage()),
        ),
      );
      await pumpUntil(tester, find.text('21:20'));
      await drainAsync(tester, rounds: 6);

      // 第 14 节与第 11 节（不规则间隔）起止都在树里：行数没少、没被裁切。
      expect(find.text('21:20'), findsWidgets);
      expect(find.text('22:00'), findsWidgets);
      expect(find.text('18:45'), findsWidgets);
      expect(find.text('19:25'), findsWidgets);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await drainAsync(tester, rounds: 2);
    });

    testWidgets('周视图 14 节：第 14 节起止完整显示、无溢出', (tester) async {
      await seedWeek3Course(tester);
      tester.view.physicalSize = const Size(1170, 2532);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            displayWeekProvider.overrideWith(_FixedWeek.new),
            uiSettingsProvider.overrideWith(_FixedUiNotifier.new),
          ],
          child: const MaterialApp(home: WeekViewPage()),
        ),
      );
      await pumpUntil(tester, find.text('21:20'));
      await drainAsync(tester, rounds: 6);

      // 时间轴三行全显（行高 46dp，起止阈值 25/34.2dp）：首节、11 节、末节都在。
      expect(find.text('21:20'), findsOneWidget);
      expect(find.text('22:00'), findsOneWidget);
      expect(find.text('08:00'), findsOneWidget);
      expect(find.text('18:45'), findsOneWidget);
      expect(find.text('19:25'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await finishWeekView(tester);
    });
  });
}

/// 作息 provider 强制返回空列表（触发 UI 回退分支用）。
class _EmptySlotsNotifier extends TimeSlotsNotifier {
  @override
  Future<List<TimeSlot>> build() async => [];
}

/// 固定浏览周次，避免依赖真实时钟算出来的「本周」（wb232 同款）。
class _FixedWeek extends DisplayWeekNotifier {
  @override
  int build() => 3;
}

/// 界面设置固定：行高定死 46dp，不随视口均分（wb240 同款），
/// 时间轴起止阈值 25/34.2dp 下起止时间全显。
class _FixedUiNotifier extends UiSettingsNotifier {
  @override
  Future<UiSettings> build() async =>
      const UiSettings(autoFitHeight: false, cellHeight: 46);
}
