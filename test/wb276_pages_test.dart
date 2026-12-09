import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:xiaoma_timetable/database/dao.dart';
import 'package:xiaoma_timetable/database/db_helper.dart';
import 'package:xiaoma_timetable/main.dart';
import 'package:xiaoma_timetable/models/course.dart';
import 'package:xiaoma_timetable/models/semester.dart';
import 'package:xiaoma_timetable/models/time_slot.dart';
import 'package:xiaoma_timetable/pages/all_time_slots_page.dart';
import 'package:xiaoma_timetable/providers/providers.dart';
import 'package:xiaoma_timetable/pages/time_settings_page.dart';
import 'package:xiaoma_timetable/utils/app_haptics.dart';

import 'helpers/pump_helpers.dart';

/// WB_SPEC_276 §1.1 / §3：作息页左滑删节与统一管理页 widget 测试。
///
/// 覆盖：
/// 1. 统一管理页：列表行数 = 学期数、「当前」标记在当前学期行、点行进目标
///    学期作息页且不切换当前学期；
/// 2. 作息页左滑删节：左滑出删除底衬、弹窗点名被删课程、确认后行消失且
///    课程顺位；
/// 3. 目标模式：删节只改目标学期、底部「增加一节」可用、4 节时无左滑删除；
/// 4. 套用：选目标 → 弹窗逐个列出超出课程 → 确认后覆盖；
/// 5. 超出提示条：目标学期作息页顶部提示，点进去看到课程名与节次；
/// 6. 设置页入口「管理各课表作息」可点进统一管理页。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Database db;
  late int dalianId;
  var fakeNow = DateTime(2026, 12, 8, 21);
  final hapticCalls = <String>[];

  Course course({
    int? id,
    required int semesterId,
    required String name,
    required int start,
    required int end,
  }) =>
      Course(
        id: id,
        semesterId: semesterId,
        name: name,
        colorValue: 0xFF000000,
        dayOfWeek: 1,
        startSection: start,
        endSection: end,
        weeks: const [1],
      );

  Future<void> writeSlots(
    int semesterId,
    int count, {
    int startHour = 8,
  }) async {
    for (var i = 1; i <= count; i++) {
      await Dao.instance.updateTimeSlot(
        TimeSlot(
          section: i,
          startTime:
              '${(startHour + i - 1).toString().padLeft(2, '0')}:00',
          endTime: '${(startHour + i - 1).toString().padLeft(2, '0')}:40',
        ),
        semesterId: semesterId,
      );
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
    // createSchema 已种入默认学期（id 1，isCurrent=1，默认 14 节）：
    // 改名「浙师大」，再加「大连」学期（14 节）与一门 13–14 节的课。
    await db.update(
      'semesters',
      {'name': '浙师大'},
      where: 'id = ?',
      whereArgs: [1],
    );
    dalianId = await Dao.instance.insertSemester(
      const Semester(name: '大连', startDate: '2026-09-01'),
    );
    await writeSlots(dalianId, 14);
    await Dao.instance.insertCourse(
      course(semesterId: dalianId, name: '渔业简史', start: 11, end: 13),
    );
    await Dao.instance.insertCourse(
      course(semesterId: dalianId, name: '晚课', start: 13, end: 14),
    );
    // 当前学期 1 加课：删第 7 节时弹窗点名用。
    await Dao.instance.insertCourse(
      course(semesterId: 1, name: '之后', start: 8, end: 9),
    );
    await Dao.instance.insertCourse(
      course(semesterId: 1, name: '单节', start: 7, end: 7),
    );
    // 下午 14:00：下午段默认展开，第 7 节可见。
    timeSettingsNow = () => DateTime(2026, 12, 8, 14, 0);
    fakeNow = DateTime(2026, 12, 8, 21);
    hapticCalls.clear();
    AppHaptics.resetForTest();
    AppHaptics.clock = () => fakeNow;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') {
        hapticCalls.add(call.arguments as String);
      }
      return null;
    });
  });

  tearDown(() async {
    timeSettingsNow = DateTime.now;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    AppHaptics.resetForTest();
    await db.close();
  });

  Future<void> pumpPage(WidgetTester tester, Widget page) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(home: page),
      ),
    );
  }

  /// 段头点按目标（wb236 同款）：段头是 GestureDetector，不是 ListTile。
  Finder bandHeader(WidgetTester tester, String name) => find.descendant(
        of: find.byKey(Key('time_band_$name')),
        matching: find.byType(GestureDetector),
      ).first;

  /// 把 [key] 对应的行滚到可点区域（中心 y 在 120~640 之间）。
  /// 注意：scrollUntilVisible / ensureVisible 在本页靠不住——
  /// ListView 全量构建子项，finder 永远非空，scrollUntilVisible 直接
  /// 返回不滚；ensureVisible 只滚到刚露头，行中心仍可能落在裁剪区外
  /// （r8 实测：dismiss_slot_10 中心 y=768，ListView 可见区只到 712）。
  /// 这里按 tester.getCenter 的真实位置循环拖动，直到滚到位。
  Future<void> scrollRowIntoView(WidgetTester tester, String key) async {
    final finder = find.byKey(ValueKey(key));
    for (var i = 0; i < 12; i++) {
      final dy = tester.getCenter(finder).dy;
      if (dy > 120 && dy < 640) return;
      await tester.drag(
        find.byType(ListView),
        Offset(0, dy > 640 ? -250 : 250),
      );
      await tester.pump();
    }
    fail('行 $key 未能滚入视野');
  }

  group('统一管理页', () {
    testWidgets('列表行数 = 学期数，「当前」标记在当前学期行', (tester) async {
      // 再加一个没有落库作息的学期，验「默认作息」标记。
      await tester.runAsync(() async {
        await Dao.instance.insertSemester(
          const Semester(name: '空课表', startDate: '2026-09-07'),
        );
      });
      await pumpPage(
        tester,
        const AllTimeSlotsPage(),
      );
      await pumpUntil(tester, find.text('浙师大'));
      expect(find.text('大连'), findsOneWidget);
      expect(find.text('空课表'), findsOneWidget);
      expect(find.text('当前'), findsOneWidget);
      // 三行都是 14 节（空课表显示默认作息）。
      expect(find.textContaining('共 14 节'), findsNWidgets(3));
      expect(find.textContaining('默认作息'), findsOneWidget);
      expect(find.textContaining('已设置'), findsNWidgets(2));
      // 当前学期置顶：浙师大在第一行。
      final firstTile = find.byType(ListTile).first;
      expect(
        find.descendant(of: firstTile, matching: find.text('浙师大')),
        findsOneWidget,
      );
    });

    testWidgets('点行进目标学期作息页，不切换当前学期', (tester) async {
      await pumpPage(
        tester,
        const AllTimeSlotsPage(),
      );
      await pumpUntil(tester, find.text('大连'));
      await tester.tap(find.text('大连'));
      await tester.pump();
      await pumpUntil(tester, find.text('增加一节'));
      expect(find.text('大连 · 作息时间'), findsOneWidget);
      final current = (await tester.runAsync<Semester?>(
        () => Dao.instance.getCurrentSemester(),
      ))!;
      expect(current.id, 1);
    });

    testWidgets('套用：弹窗逐个列出超出课程，确认后覆盖', (tester) async {
      // WB_SPEC_279：默认改 14 节后浙师大与大连都是 14 节，直接套用不再
      // 有超出课程；先删掉浙师大第 14 节，让源作息回到 13 节，保留
      // 「弹窗逐个列出超出课程」的覆盖（第 14 节没有课，不会误删）。
      await tester.runAsync(() async {
        final container = ProviderContainer();
        await container.read(timeSlotsProvider.future);
        await container
            .read(timeSlotsProvider.notifier)
            .removeSectionAt(14);
        container.dispose();
      });
      await pumpPage(
        tester,
        const AllTimeSlotsPage(),
      );
      await pumpUntil(tester, find.text('浙师大'));
      // 点「浙师大」行的「套用」：源 13 节 → 目标「大连」。
      final zhejiangTile = find.ancestor(
        of: find.text('浙师大'),
        matching: find.byType(ListTile),
      );
      await tester.tap(
        find.descendant(of: zhejiangTile, matching: find.text('套用')),
      );
      await tester.pump();
      await pumpUntil(tester, find.text('把「浙师大」的作息套用到：'));
      // 等底部弹层入场动画落定，否则选项可能还在屏幕外，点不到。
      await tester.pump(const Duration(milliseconds: 500));
      // 底部弹层里选目标「大连」。
      await tester.tap(find.text('大连').last);
      await tester.pump();
      await pumpUntil(tester, find.text('套用作息'));
      // 弹窗逐个列出超出课程：晚课占 13–14 节，超出新作息 13 节。
      expect(find.textContaining('晚课'), findsOneWidget);
      expect(find.textContaining('第 13–14 节'), findsOneWidget);
      await tester.tap(find.text('确认套用'));
      // 等成功提示条出现——只有 apply 事务落库完成、页面重读后才有；
      // 不能数「共 13 节」：确认弹窗的消息里本身就含「共 13 节」，
      // 弹窗关闭动画未走完时它还在树里，会误命中（r4 实测）。
      await pumpUntil(
        tester,
        find.textContaining('已把「浙师大」的作息套用到「大连」'),
      );
      final target = (await tester.runAsync<List<TimeSlot>>(
        () => Dao.instance.getTimeSlots(semesterId: dalianId),
      ))!;
      expect(target.length, 13);
      expect(target.first.startTime, '08:00');
      expect(target.last.endTime, '21:10');
      // 超出课程保留记录。
      final courses = (await tester.runAsync<List<Course>>(
        () => Dao.instance.getCoursesBySemester(dalianId),
      ))!;
      expect(courses.map((c) => c.name), contains('晚课'));
    });
  });

  group('作息页左滑删节', () {
    testWidgets('左滑第 7 节：弹窗点名被删课程，确认后行消失、课程顺位', (tester) async {
      await pumpPage(
        tester,
        const TimeSettingsPage(),
      );
      await pumpUntil(tester, find.text('共 14 节 · 上5 下4 晚5'));
      expect(find.text('（第 6–9 节）'), findsOneWidget);
      await scrollRowIntoView(tester, 'dismiss_slot_7');
      await tester.fling(
        find.byKey(const ValueKey('dismiss_slot_7')),
        const Offset(-500, 0),
        1000,
      );
      await tester.pump();
      await pumpUntil(tester, find.text('删除第 7 节'));
      // 弹窗点名将被删除的课。
      expect(find.textContaining('单节'), findsOneWidget);
      expect(find.textContaining('往前挪一节'), findsOneWidget);
      await tester.tap(find.text('确定删除'));
      await pumpUntil(tester, find.text('共 13 节 · 上5 下3 晚5'));
      expect(find.text('（第 6–8 节）'), findsOneWidget);
      // 库：13 节；单节课已删；之后的课 8–9 → 7–8。
      final slots = (await tester.runAsync<List<TimeSlot>>(
        () => Dao.instance.getTimeSlots(semesterId: 1),
      ))!;
      expect(slots.length, 13);
      expect(slots[6].startTime, '15:40');
      final courses = (await tester.runAsync<List<Course>>(
        () => Dao.instance.getCoursesBySemester(1),
      ))!;
      expect(courses.map((c) => c.name), ['之后']);
      expect(
        (courses.single.startSection, courses.single.endSection),
        (7, 8),
      );
      // 收尾：先给真实异步窗口，让删节联动（提醒重排在等 sqflite 事务锁，
      // sqflite 会给它挂 10 秒超时 Timer）彻底排空；再卸树推时钟。
      // 只 pump 不给 runAsync 窗口的话，FFI 查询完不成、Timer 一直挂着，
      // teardown 报「A Timer is still pending」。
      await drainAsync(tester, rounds: 10);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('没课的节：左滑直接删，不弹窗', (tester) async {
      await pumpPage(
        tester,
        const TimeSettingsPage(),
      );
      await pumpUntil(tester, find.text('共 14 节 · 上5 下4 晚5'));
      // 第 10 节之后没有任何课（最晚的课到第 9 节）：删第 10 节不弹窗。
      // 晚上段默认收起，先点段头展开。
      await tester.tap(bandHeader(tester, 'evening'));
      // 段头展开是 160ms 的 AnimatedSize：pump() 不推进假时钟，
      // 单次带时长 pump 也只走一帧、尺寸还没收敛（探针实测：第 1 帧
      // maxScrollExtent 还是 0，第 2 帧才到 238），必须多 pump 几轮。
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      await scrollRowIntoView(tester, 'dismiss_slot_10');
      await tester.fling(
        find.byKey(const ValueKey('dismiss_slot_10')),
        const Offset(-500, 0),
        1000,
      );
      // WB_SPEC_279：删节后列表还停在下方（第 10 节处），顶部「共 N 节」
      // 行因 ListView 惰性构建未挂载，pumpUntil 找不到——先滚回顶部再等。
      await tester.drag(find.byType(ListView), const Offset(0, 1000));
      await tester.pump();
      await pumpUntil(tester, find.text('共 13 节 · 上5 下4 晚4'));
      expect(find.text('删除第 10 节'), findsNothing);
      // 收尾：先给真实异步窗口，让删节联动（提醒重排在等 sqflite 事务锁，
      // sqflite 会给它挂 10 秒超时 Timer）彻底排空；再卸树推时钟。
      // 只 pump 不给 runAsync 窗口的话，FFI 查询完不成、Timer 一直挂着，
      // teardown 报「A Timer is still pending」。
      // WB_SPEC_279：删第 10 节（晚间首节）时，桌面小部件刷新在删节事务后
      // 抢锁、10 秒超时 Timer 在 drain 的 800ms 假时钟内等不到释放，
      // 卸树后须再推 60 秒假时钟让它超时落袋（wb266 同款收尾）。
      await drainAsync(tester, rounds: 10);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 60));
    });

    testWidgets('目标模式删节：只改目标学期，当前学期不动', (tester) async {
      await pumpPage(
        tester,
        TimeSettingsPage(semesterId: dalianId),
      );
      await pumpUntil(tester, find.text('增加一节'));
      expect(find.text('大连 · 作息时间'), findsOneWidget);
      await scrollRowIntoView(tester, 'dismiss_slot_7');
      await tester.fling(
        find.byKey(const ValueKey('dismiss_slot_7')),
        const Offset(-500, 0),
        1000,
      );
      await tester.pump();
      await pumpUntil(tester, find.text('删除第 7 节'));
      await tester.tap(find.text('确定删除'));
      await pumpUntilCondition(
        tester,
        () => find.text('（第 10–13 节）').evaluate().isNotEmpty,
        label: '目标学期晚上段变成 10–13 节',
      );
      // 下午段分段点不动：仍是 6–9 节（4 节）。
      final target = (await tester.runAsync<List<TimeSlot>>(
        () => Dao.instance.getTimeSlots(semesterId: dalianId),
      ))!;
      expect(target.length, 13);
      final current = (await tester.runAsync<List<TimeSlot>>(
        () => Dao.instance.getTimeSlots(semesterId: 1),
      ))!;
      expect(current.length, 14);
      final currentSemester = (await tester.runAsync<Semester?>(
        () => Dao.instance.getCurrentSemester(),
      ))!;
      expect(currentSemester.id, 1);
    });

    testWidgets('目标模式底部「增加一节」可用', (tester) async {
      await pumpPage(
        tester,
        TimeSettingsPage(semesterId: dalianId),
      );
      await pumpUntil(tester, find.text('增加一节'));
      await tester.tap(find.text('增加一节'));
      await pumpUntilCondition(
        tester,
        () => find.text('（第 10–15 节）').evaluate().isNotEmpty,
        label: '目标学期晚上段变成 10–15 节',
      );
      final target = (await tester.runAsync<List<TimeSlot>>(
        () => Dao.instance.getTimeSlots(semesterId: dalianId),
      ))!;
      expect(target.length, 15);
    });

    testWidgets('4 节时没有左滑删除', (tester) async {
      final smallId = (await tester.runAsync(() async {
        final id = await Dao.instance.insertSemester(
          const Semester(name: '小学期', startDate: '2026-09-07'),
        );
        for (var i = 1; i <= 4; i++) {
          await Dao.instance.updateTimeSlot(
            TimeSlot(
              section: i,
              startTime: '0${7 + i}:00',
              endTime: '0${7 + i}:40',
            ),
            semesterId: id,
          );
        }
        return id;
      }))!;
      // 4 节全在上午段：把时钟拨到上午，让上午段默认展开。
      timeSettingsNow = () => DateTime(2026, 12, 8, 9, 0);
      await pumpPage(
        tester,
        TimeSettingsPage(semesterId: smallId),
      );
      await pumpUntil(tester, find.text('增加一节'));
      expect(
        find.byKey(const ValueKey('dismiss_slot_1')),
        findsNothing,
      );
      expect(find.text('第 1 节'), findsOneWidget);
    });

    testWidgets('超出提示条：点进去看到课程名与节次', (tester) async {
      // 先把大连套成 13 节（源浙师大），晚课 13–14 节随之超出。
      // WB_SPEC_279：默认改 14 节后直接套用不再有超出课程，先删掉
      // 浙师大第 14 节（没有课），让源作息回到 13 节。
      await tester.runAsync(() async {
        final container = ProviderContainer();
        await container.read(timeSlotsProvider.future);
        await container
            .read(timeSlotsProvider.notifier)
            .removeSectionAt(14);
        await container
            .read(timeSlotsProvider.notifier)
            .applySlotsFromSemester(
              sourceSemesterId: 1,
              targetSemesterId: dalianId,
            );
        container.dispose();
      });
      await pumpPage(
        tester,
        TimeSettingsPage(semesterId: dalianId),
      );
      await pumpUntil(tester, find.textContaining('超出作息节数'));
      await tester.tap(find.textContaining('超出作息节数'));
      await tester.pump();
      await pumpUntil(tester, find.text('超出作息节数的课程'));
      expect(find.textContaining('晚课'), findsOneWidget);
      expect(find.textContaining('第 13–14 节'), findsOneWidget);
    });
  });

  group('设置页入口', () {
    testWidgets('「管理各课表作息」可点进统一管理页', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            routes: appRoutes,
            initialRoute: '/settings',
          ),
        ),
      );
      await pumpUntil(tester, find.text('管理各课表作息'));
      await tester.tap(find.text('管理各课表作息'));
      await tester.pump();
      await pumpUntil(tester, find.text('全部课表'));
      expect(find.text('浙师大'), findsOneWidget);
      expect(find.text('大连'), findsOneWidget);
    });
  });
}
