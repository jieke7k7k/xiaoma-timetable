import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:xiaoma_timetable/database/dao.dart';
import 'package:xiaoma_timetable/database/db_helper.dart';
import 'package:xiaoma_timetable/models/course.dart';
import 'package:xiaoma_timetable/models/semester.dart';
import 'package:xiaoma_timetable/models/time_slot.dart';
import 'package:xiaoma_timetable/pages/all_time_slots_page.dart';

import 'helpers/pump_helpers.dart';

/// WB_SPEC_277 §2：管理页「恢复默认」widget 测试。
///
/// 覆盖：
/// 1. 点「浙师大」行「恢复默认」→ 弹窗列出对不上默认作息的课（药物波谱分析
///    10–10、职业生涯规划 10–11，旧第 10 节 18:50–19:30 在新默认作息里
///    没有整节相同的节次，按规格保持原节次）→ 确认后列表刷新、该行变
///    「默认作息」，大连行与课程不动；
/// 2. 取消则不动（作息与课程一行不改）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Database db;
  late int dalianId;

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

  /// 截图现场（2026-12-08）：13 节，晚上第一节 18:00–18:40 被删，
  /// 末尾多一节 21:20–22:00；晚上从第 10 节 18:50 起。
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

  Future<void> writeSlots(int semesterId, int count) async {
    for (var i = 1; i <= count; i++) {
      await Dao.instance.updateTimeSlot(
        TimeSlot(
          section: i,
          startTime:
              '${(8 + i - 1).toString().padLeft(2, '0')}:00',
          endTime: '${(8 + i - 1).toString().padLeft(2, '0')}:40',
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
      course(semesterId: dalianId, name: '晚课', start: 13, end: 14),
    );
    await writeSlotsList(1, screenshotSlots());
    await Dao.instance.insertCourse(
      course(semesterId: 1, name: '药物波谱分析', start: 10, end: 10),
    );
    await Dao.instance.insertCourse(
      course(semesterId: 1, name: '职业生涯规划', start: 10, end: 11),
    );
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(home: AllTimeSlotsPage()),
      ),
    );
  }

  group('管理页「恢复默认」', () {
    testWidgets('弹窗列出对不上默认的课，确认后该行变「默认作息」，大连不动',
        (tester) async {
      await pumpPage(tester);
      await pumpUntil(tester, find.text('浙师大'));
      final zhejiangTile = find.ancestor(
        of: find.text('浙师大'),
        matching: find.byType(ListTile),
      );
      await tester.tap(
        find.descendant(of: zhejiangTile, matching: find.text('恢复默认')),
      );
      await tester.pump();
      await pumpUntil(tester, find.text('恢复默认作息'));
      // 弹窗：没有可调整节次的课，两门课都因钟点对不上默认作息而保持原节次。
      expect(find.textContaining('没有课程或调课需要调整节次'), findsOneWidget);
      expect(find.textContaining('时间对不上默认作息，保持原节次'), findsOneWidget);
      expect(find.textContaining('药物波谱分析（第 10–10 节）'), findsOneWidget);
      expect(find.textContaining('职业生涯规划（第 10–11 节）'), findsOneWidget);
      await tester.tap(find.text('确定恢复'));
      await pumpUntil(
        tester,
        find.textContaining('已把「浙师大」的作息恢复为浙师大默认'),
      );
      // 列表刷新：浙师大行变「默认作息」，大连行仍「已设置」。
      expect(find.textContaining('默认作息'), findsOneWidget);
      expect(find.textContaining('已设置'), findsOneWidget);
      // 库：浙师大作息已清，课保持原节次；大连一行不动。
      final ownSlots = (await tester.runAsync<List<TimeSlot>>(
        () => Dao.instance.getTimeSlots(semesterId: 1),
      ))!;
      expect(ownSlots, isEmpty);
      final ownCourses = (await tester.runAsync<List<Course>>(
        () => Dao.instance.getCoursesBySemester(1),
      ))!;
      expect(
        (
          ownCourses
              .singleWhere((c) => c.name == '药物波谱分析')
              .startSection,
          ownCourses
              .singleWhere((c) => c.name == '药物波谱分析')
              .endSection,
        ),
        (10, 10),
      );
      final dalianSlots = (await tester.runAsync<List<TimeSlot>>(
        () => Dao.instance.getTimeSlots(semesterId: dalianId),
      ))!;
      expect(dalianSlots.length, 14);
      final dalianCourses = (await tester.runAsync<List<Course>>(
        () => Dao.instance.getCoursesBySemester(dalianId),
      ))!;
      expect(
        (
          dalianCourses.singleWhere((c) => c.name == '晚课').startSection,
          dalianCourses.singleWhere((c) => c.name == '晚课').endSection,
        ),
        (13, 14),
      );
    });

    testWidgets('取消则不动', (tester) async {      await pumpPage(tester);
      await pumpUntil(tester, find.text('浙师大'));
      final zhejiangTile = find.ancestor(
        of: find.text('浙师大'),
        matching: find.byType(ListTile),
      );
      await tester.tap(
        find.descendant(of: zhejiangTile, matching: find.text('恢复默认')),
      );
      await tester.pump();
      await pumpUntil(tester, find.text('恢复默认作息'));
      await tester.tap(find.text('取消'));
      await tester.pump();
      await pumpUntil(tester, find.text('浙师大'));
      // 作息与课程一行不改。
      final ownSlots = (await tester.runAsync<List<TimeSlot>>(
        () => Dao.instance.getTimeSlots(semesterId: 1),
      ))!;
      expect(ownSlots.length, 13);
      final ownCourses = (await tester.runAsync<List<Course>>(
        () => Dao.instance.getCoursesBySemester(1),
      ))!;
      expect(
        ownCourses
            .singleWhere((c) => c.name == '药物波谱分析')
            .startSection,
        10,
      );
      expect(find.textContaining('默认作息'), findsNothing);
    });

    testWidgets('预览期间连点只弹一个确认框', (tester) async {
      await pumpPage(tester);
      await pumpUntil(tester, find.text('浙师大'));
      final zhejiangTile = find.ancestor(
        of: find.text('浙师大'),
        matching: find.byType(ListTile),
      );
      final button = find.descendant(
        of: zhejiangTile,
        matching: find.text('恢复默认'),
      );
      await tester.tap(button);
      // 预览读库还没回来时再点一次：入口已锁住，不应再弹框。
      await tester.tap(button);
      await tester.pump();
      await pumpUntil(tester, find.text('恢复默认作息'));
      expect(find.text('恢复默认作息'), findsOneWidget);
    });
  });
}
