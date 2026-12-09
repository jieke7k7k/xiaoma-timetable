import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:xiaoma_timetable/database/dao.dart';
import 'package:xiaoma_timetable/database/db_helper.dart';
import 'package:xiaoma_timetable/models/course.dart';
import 'package:xiaoma_timetable/models/course_override.dart';
import 'package:xiaoma_timetable/models/semester.dart';
import 'package:xiaoma_timetable/models/time_slot.dart';
import 'package:xiaoma_timetable/providers/providers.dart';
import 'package:xiaoma_timetable/utils/slot_cascade.dart';

/// WB_SPEC_278：作息页「改一节时间，后面的节自动顺延」。
///
/// 覆盖（规格 §2 + g 设计评审补充）：
/// 纯函数 planSlotCascade：晚上改第 10 节 Δ=-40、只改开始 Δ=0、
/// 段内最后一节、段边界（改 5 不动 6-9、改 9 不动 10-13）、
/// 非默认分段点（午间 4、晚间 8）、改第 11 节仅 12-13 动、
/// 23:59 闭区间边界（=1439 通过、>1439 拦截）、开始 < 0 拦截、
/// 起止颠倒、与下一段首节重叠（含跳过空段）、脏数据时间串走单节原路、
/// 跨午夜回绕不换算；
/// provider：当前学期级联落库 + state 刷新、单节保存原路、
/// 非当前学期只写库、空学期拦截不写一行、空学期级联成功先物化再顺延、
/// 事务回滚、课程/调课/带子一行不动。
void main() {
  group('planSlotCascade 纯函数', () {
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

    test('晚上改第 10 节结束 19:30 → 18:50，11-13 各平移 -40，时长间隔不变', () {
      final plan = planSlotCascade(
        slots: screenshotSlots(),
        section: 10,
        updated: const TimeSlot(section: 10, startTime: '18:00', endTime: '18:50'),
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(plan.blockedReason, isNull);
      expect(plan.fallbackSingle, isFalse);
      expect(plan.needsConfirm, isTrue);
      expect(
        [for (final s in plan.shifts) s.newSlot.section],
        [11, 12, 13],
      );
      expect(plan.shiftedSlots[0].startTime, '19:00');
      expect(plan.shiftedSlots[0].endTime, '19:40');
      expect(plan.shiftedSlots[1].startTime, '19:50');
      expect(plan.shiftedSlots[1].endTime, '20:30');
      expect(plan.shiftedSlots[2].startTime, '20:40');
      expect(plan.shiftedSlots[2].endTime, '21:20');
      // 旧时间逐行展示用。
      expect(plan.shifts[0].oldSlot.startTime, '19:40');
      expect(plan.shifts[0].oldSlot.endTime, '20:20');
      // 每节仍 40 分钟、间隔仍 10 分钟。
      for (final s in plan.shiftedSlots) {
        final start = int.parse(s.startTime.split(':')[0]) * 60 +
            int.parse(s.startTime.split(':')[1]);
        final end = int.parse(s.endTime.split(':')[0]) * 60 +
            int.parse(s.endTime.split(':')[1]);
        expect(end - start, 40);
      }
      expect(plan.shiftedSlots[1].startTime, '19:50');
    });

    test('只改开始时间（Δ = 0）时后面不动、不弹窗', () {
      final plan = planSlotCascade(
        slots: screenshotSlots(),
        section: 10,
        updated: const TimeSlot(section: 10, startTime: '18:00', endTime: '19:30'),
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(plan.blockedReason, isNull);
      expect(plan.shifts, isEmpty);
      expect(plan.isSingleSave, isTrue);
      expect(plan.needsConfirm, isFalse);
    });

    test('改第 5 节结束时 6-9 节不动；改第 9 节结束时 10-14 节不动', () {
      final plan5 = planSlotCascade(
        slots: defaultTimeSlots,
        section: 5,
        updated: const TimeSlot(section: 5, startTime: '11:20', endTime: '12:10'),
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(plan5.shifts, isEmpty);
      expect(plan5.isSingleSave, isTrue);
      final plan9 = planSlotCascade(
        slots: defaultTimeSlots,
        section: 9,
        updated: const TimeSlot(section: 9, startTime: '16:30', endTime: '17:20'),
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(plan9.shifts, isEmpty);
      expect(plan9.isSingleSave, isTrue);
    });

    test('改段内最后一节（第 14 / 5 / 9 节）时直接保存不弹窗', () {
      final plan14 = planSlotCascade(
        slots: defaultTimeSlots,
        section: 14,
        updated: const TimeSlot(section: 14, startTime: '21:20', endTime: '22:10'),
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(plan14.shifts, isEmpty);
      expect(plan14.isSingleSave, isTrue);
      expect(plan14.blockedReason, isNull);
    });

    test('非默认分段点（午间 4、晚间 8）：改第 5 节只动 6-8 节', () {
      final plan = planSlotCascade(
        slots: defaultTimeSlots,
        section: 5,
        updated: const TimeSlot(section: 5, startTime: '11:20', endTime: '12:10'),
        lunchAfterSection: 4,
        dinnerAfterSection: 8,
      );
      expect(
        [for (final s in plan.shifts) s.newSlot.section],
        [6, 7, 8],
      );
      expect(plan.shiftedSlots[0].startTime, '14:10');
      expect(plan.shiftedSlots[0].endTime, '14:50');
      expect(plan.shiftedSlots[2].startTime, '15:50');
      expect(plan.shiftedSlots[2].endTime, '16:30');
    });

    test('改第 11 节仅 12-13 节顺延，10 节不动', () {
      final plan = planSlotCascade(
        slots: screenshotSlots(),
        section: 11,
        updated: const TimeSlot(section: 11, startTime: '19:40', endTime: '20:00'),
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(
        [for (final s in plan.shifts) s.newSlot.section],
        [12, 13],
      );
      expect(plan.shiftedSlots[0].startTime, '20:10');
      expect(plan.shiftedSlots[0].endTime, '20:50');
      expect(plan.shiftedSlots[1].startTime, '21:00');
      expect(plan.shiftedSlots[1].endTime, '21:40');
    });

    test('23:59 闭区间边界：平移后结束恰好等于 23:59 通过，> 1439 拦截', () {
      // WB_SPEC_279：默认 14 节，改第 12 节时 13、14 两节都顺延；
      // Δ=+119 时第 14 节结束恰好 23:59（22:00 + 119 分）。
      final ok = planSlotCascade(
        slots: defaultTimeSlots,
        section: 12,
        updated: const TimeSlot(section: 12, startTime: '19:40', endTime: '22:19'),
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(ok.blockedReason, isNull);
      expect(ok.shiftedSlots.length, 2);
      expect(ok.shiftedSlots[0].startTime, '22:29');
      expect(ok.shiftedSlots[0].endTime, '23:09');
      expect(ok.shiftedSlots[1].startTime, '23:19');
      expect(ok.shiftedSlots[1].endTime, '23:59');
      final over = planSlotCascade(
        slots: defaultTimeSlots,
        section: 12,
        updated: const TimeSlot(section: 12, startTime: '19:40', endTime: '23:10'),
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(over.blockedReason, contains('第 13 节'));
      expect(over.blockedReason, contains('23:59'));
    });

    test('平移后开始早于 00:00 拦截', () {
      // 11 节时间错乱在凌晨：顺延后开始 < 0。
      final slots = [...defaultTimeSlots];
      slots[10] = const TimeSlot(section: 11, startTime: '00:30', endTime: '01:10');
      final plan = planSlotCascade(
        slots: slots,
        section: 10,
        updated: const TimeSlot(section: 10, startTime: '18:00', endTime: '18:00'),
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      // 新开始 18:00 < 新结束 18:00 不成立（相等）→ 起止颠倒先拦截。
      expect(plan.blockedReason, contains('开始时间须早于结束时间'));
      final plan2 = planSlotCascade(
        slots: slots,
        section: 10,
        updated: const TimeSlot(section: 10, startTime: '18:00', endTime: '18:01'),
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(plan2.blockedReason, contains('早于 00:00'));
    });

    test('起止颠倒拦截', () {
      final plan = planSlotCascade(
        slots: defaultTimeSlots,
        section: 10,
        updated: const TimeSlot(section: 10, startTime: '19:00', endTime: '18:00'),
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(plan.blockedReason, '开始时间须早于结束时间');
      expect(plan.shifts, isEmpty);
    });

    test('与下一段首节重叠拦截；段内末节改动也拦', () {
      // 改第 9 节（下午段末节）结束 17:10 → 18:30，与第 10 节 18:00 重叠。
      final plan = planSlotCascade(
        slots: defaultTimeSlots,
        section: 9,
        updated: const TimeSlot(section: 9, startTime: '16:30', endTime: '18:30'),
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(plan.blockedReason, '改后与第 10 节时间重叠');
      // 改第 8 节：顺延第 9 节到 17:30-18:10，与第 10 节 18:00 重叠。
      final plan2 = planSlotCascade(
        slots: defaultTimeSlots,
        section: 8,
        updated: const TimeSlot(section: 8, startTime: '15:40', endTime: '17:20'),
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(plan2.blockedReason, '改后与第 10 节时间重叠');
      // 改第 9 节结束 17:10 → 17:50，未碰到第 10 节 18:00，不拦。
      final ok = planSlotCascade(
        slots: defaultTimeSlots,
        section: 9,
        updated: const TimeSlot(section: 9, startTime: '16:30', endTime: '17:50'),
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(ok.blockedReason, isNull);
      expect(ok.isSingleSave, isTrue);
    });

    test('下一段首节跳过空段：下午无节时与晚上首节比对', () {
      final slots = <TimeSlot>[
        for (final s in defaultTimeSlots)
          if (s.section <= 5 || s.section >= 10) s,
      ];
      final plan = planSlotCascade(
        slots: slots,
        section: 5,
        updated: const TimeSlot(section: 5, startTime: '11:20', endTime: '18:30'),
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(plan.blockedReason, '改后与第 10 节时间重叠');
    });

    test('脏数据时间串走单节原路：顺延节起止颠倒或非法时只存被改节', () {
      final dirty = [...defaultTimeSlots];
      dirty[10] = const TimeSlot(section: 11, startTime: '20:20', endTime: '19:40');
      final plan = planSlotCascade(
        slots: dirty,
        section: 10,
        updated: const TimeSlot(section: 10, startTime: '18:00', endTime: '18:50'),
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(plan.blockedReason, isNull);
      expect(plan.fallbackSingle, isTrue);
      expect(plan.shifts, isEmpty);
      expect(plan.isSingleSave, isTrue);
      final illegal = [...defaultTimeSlots];
      illegal[10] = const TimeSlot(section: 11, startTime: 'xx', endTime: '19:40');
      final plan2 = planSlotCascade(
        slots: illegal,
        section: 10,
        updated: const TimeSlot(section: 10, startTime: '18:00', endTime: '18:50'),
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(plan2.fallbackSingle, isTrue);
      // 被改节原结束非法：Δ 算不出，同样走单节原路。
      final dirtyOrig = [...defaultTimeSlots];
      dirtyOrig[9] = const TimeSlot(section: 10, startTime: '18:00', endTime: 'ab');
      final plan3 = planSlotCascade(
        slots: dirtyOrig,
        section: 10,
        updated: const TimeSlot(section: 10, startTime: '18:00', endTime: '18:50'),
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(plan3.fallbackSingle, isTrue);
    });

    test('不支持跨午夜回绕：23:50 改到 00:10 按当天分钟数算，不换算', () {
      final plan = planSlotCascade(
        slots: defaultTimeSlots,
        section: 10,
        updated: const TimeSlot(section: 10, startTime: '23:50', endTime: '00:10'),
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      // 新开始 23:50 ≥ 新结束 00:10 → 起止颠倒拦截（不是 +20 分钟顺延）。
      expect(plan.blockedReason, '开始时间须早于结束时间');
    });

    test('被改节不存在时拦截', () {
      final plan = planSlotCascade(
        slots: defaultTimeSlots,
        section: 99,
        updated: const TimeSlot(section: 99, startTime: '08:00', endTime: '08:40'),
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(plan.blockedReason, contains('不存在'));
    });
  });

  group('previewSlotCascade / applySlotCascade', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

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
      Dao.debugBeforeUpdateTimeSlot = null;
      await db.close();
    });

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

    test('当前学期：改第 10 节结束，11-13 顺延落库 + state 刷新，课程不动', () async {
      await writeSlotsList(1, screenshotSlots());
      await Dao.instance.insertCourse(
        course(semesterId: 1, name: '药物波谱分析', start: 10, end: 10),
      );
      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect((await container.read(timeSlotsProvider.future)).length, 13);

      final plan = await container.read(timeSlotsProvider.notifier).applySlotCascade(
            section: 10,
            updated: const TimeSlot(section: 10, startTime: '18:00', endTime: '18:50'),
          );
      expect(plan?.blockedReason, isNull);
      expect(plan?.needsConfirm, isTrue);

      final stored = await Dao.instance.getTimeSlots(semesterId: 1);
      final bySection = {for (final s in stored) s.section: s};
      expect(bySection[10]!.startTime, '18:00');
      expect(bySection[10]!.endTime, '18:50');
      expect(bySection[11]!.startTime, '19:00');
      expect(bySection[11]!.endTime, '19:40');
      expect(bySection[12]!.startTime, '19:50');
      expect(bySection[12]!.endTime, '20:30');
      expect(bySection[13]!.startTime, '20:40');
      expect(bySection[13]!.endTime, '21:20');
      // state 同步刷新。
      final state = container.read(timeSlotsProvider).value!;
      expect(state.singleWhere((s) => s.section == 11).startTime, '19:00');
      // 课程节次不动。
      final courses = await Dao.instance.getCoursesBySemester(1);
      expect(
        (courses.single.startSection, courses.single.endSection),
        (10, 10),
      );
    });

    test('只改开始时间（Δ = 0）时后面不动、走单节原路', () async {
      await writeSlotsList(1, screenshotSlots());
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(timeSlotsProvider.future);

      await container.read(timeSlotsProvider.notifier).applySlotCascade(
            section: 10,
            updated: const TimeSlot(section: 10, startTime: '18:00', endTime: '19:30'),
          );
      final stored = await Dao.instance.getTimeSlots(semesterId: 1);
      final bySection = {for (final s in stored) s.section: s};
      expect(bySection[10]!.startTime, '18:00');
      expect(bySection[10]!.endTime, '19:30');
      expect(bySection[11]!.startTime, '19:40');
      expect(bySection[12]!.startTime, '20:30');
      expect(bySection[13]!.startTime, '21:20');
    });

    test('改第 5 节结束时 6-9 节不动', () async {
      await writeSlotsList(1, defaultTimeSlots);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(timeSlotsProvider.future);

      await container.read(timeSlotsProvider.notifier).applySlotCascade(
            section: 5,
            updated: const TimeSlot(section: 5, startTime: '11:20', endTime: '12:10'),
          );
      final stored = await Dao.instance.getTimeSlots(semesterId: 1);
      final bySection = {for (final s in stored) s.section: s};
      expect(bySection[5]!.endTime, '12:10');
      expect(bySection[6]!.startTime, '14:00');
      expect(bySection[9]!.startTime, '16:30');
    });

    test('非当前学期：只写库、不动当前 state', () async {
      await writeSlotsList(1, defaultTimeSlots);
      final otherId = await Dao.instance.insertSemester(
        const Semester(name: '大连', startDate: '2026-09-01'),
      );
      await writeSlotsList(otherId, screenshotSlots());
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final before = await container.read(timeSlotsProvider.future);
      expect(before.singleWhere((s) => s.section == 10).endTime, '18:40');

      final plan = await container.read(timeSlotsProvider.notifier).applySlotCascade(
            section: 10,
            updated: const TimeSlot(section: 10, startTime: '18:00', endTime: '18:50'),
            semesterId: otherId,
          );
      expect(plan?.blockedReason, isNull);
      final otherStored = await Dao.instance.getTimeSlots(semesterId: otherId);
      expect(
        otherStored.singleWhere((s) => s.section == 11).startTime,
        '19:00',
      );
      // 当前学期 state 一行不动。
      final after = container.read(timeSlotsProvider).value!;
      expect(after.singleWhere((s) => s.section == 10).endTime, '18:40');
      expect(after.singleWhere((s) => s.section == 11).startTime, '18:45');
    });

    test('先校验再物化：空学期被拦截时 time_slots 表仍无记录', () async {
      final otherId = await Dao.instance.insertSemester(
        const Semester(name: '空学期', startDate: '2026-09-01'),
      );
      expect(await Dao.instance.getTimeSlots(semesterId: otherId), isEmpty);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(timeSlotsProvider.future);

      // 默认作息下改第 12 节结束 20:20 → 23:30（Δ=+190），第 13 节超 23:59。
      final preview = await container
          .read(timeSlotsProvider.notifier)
          .previewSlotCascade(
            section: 12,
            updated: const TimeSlot(section: 12, startTime: '19:40', endTime: '23:30'),
            semesterId: otherId,
          );
      expect(preview?.blockedReason, contains('第 13 节'));
      final applied = await container
          .read(timeSlotsProvider.notifier)
          .applySlotCascade(
            section: 12,
            updated: const TimeSlot(section: 12, startTime: '19:40', endTime: '23:30'),
            semesterId: otherId,
          );
      expect(applied?.blockedReason, contains('第 13 节'));
      // 拦截后目标学期仍无记录：没有被提前写入整份默认作息。
      expect(await Dao.instance.getTimeSlots(semesterId: otherId), isEmpty);
    });

    test('空学期级联成功：先整份物化默认作息再顺延', () async {
      final otherId = await Dao.instance.insertSemester(
        const Semester(name: '空学期', startDate: '2026-09-01'),
      );
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(timeSlotsProvider.future);

      final plan = await container
          .read(timeSlotsProvider.notifier)
          .applySlotCascade(
            section: 10,
            updated: const TimeSlot(section: 10, startTime: '18:00', endTime: '18:30'),
            semesterId: otherId,
          );
      expect(plan?.blockedReason, isNull);
      final stored = await Dao.instance.getTimeSlots(semesterId: otherId);
      expect(stored.length, 14);
      final bySection = {for (final s in stored) s.section: s};
      expect(bySection[10]!.endTime, '18:30');
      expect(bySection[11]!.startTime, '18:35');
      expect(bySection[11]!.endTime, '19:15');
      expect(bySection[12]!.startTime, '19:30');
      expect(bySection[13]!.endTime, '21:00');
      expect(bySection[14]!.startTime, '21:10');
      expect(bySection[14]!.endTime, '21:50');
      // 其余节次是物化进来的默认作息。
      expect(bySection[1]!.startTime, '08:00');
      expect(bySection[9]!.endTime, '17:10');
    });

    test('事务回滚：写中途抛错，被改节与顺延节一行不动', () async {
      await writeSlotsList(1, screenshotSlots());
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(timeSlotsProvider.future);
      Dao.debugBeforeUpdateTimeSlot = (slot) async {
        if (slot.section == 12) throw StateError('模拟写库失败');
      };

      await expectLater(
        container.read(timeSlotsProvider.notifier).applySlotCascade(
              section: 10,
              updated: const TimeSlot(section: 10, startTime: '18:00', endTime: '18:50'),
            ),
        throwsStateError,
      );
      final stored = await Dao.instance.getTimeSlots(semesterId: 1);
      final bySection = {for (final s in stored) s.section: s};
      expect(bySection[10]!.startTime, '18:50');
      expect(bySection[10]!.endTime, '19:30');
      expect(bySection[11]!.startTime, '19:40');
      expect(bySection[12]!.startTime, '20:30');
      expect(bySection[13]!.startTime, '21:20');
      // state 仍是旧作息。
      final state = container.read(timeSlotsProvider).value!;
      expect(state.singleWhere((s) => s.section == 10).endTime, '19:30');
    });

    test('课程与调课记录一行不动；带子时间不联动', () async {
      await writeSlotsList(1, screenshotSlots());
      await Dao.instance.insertCourse(
        course(semesterId: 1, name: '晚课', start: 10, end: 11),
      );
      final evening =
          (await Dao.instance.getCoursesBySemester(1)).single;
      await Dao.instance.upsertOverride(
        CourseOverride(
          courseId: evening.id!,
          originalWeek: 3,
          targetWeek: 4,
          targetStartSection: 10,
          targetEndSection: 11,
        ),
      );
      await Dao.instance.setSetting('band_dinner_start', '17:10');
      await Dao.instance.setSetting('band_dinner_end', '18:00');
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(timeSlotsProvider.future);

      await container.read(timeSlotsProvider.notifier).applySlotCascade(
            section: 10,
            updated: const TimeSlot(section: 10, startTime: '18:00', endTime: '18:50'),
          );
      final courses = await Dao.instance.getCoursesBySemester(1);
      expect(
        (courses.single.startSection, courses.single.endSection),
        (10, 11),
      );
      final overrides = await Dao.instance.getOverridesBySemester(1);
      expect(overrides.single.targetStartSection, 10);
      expect(overrides.single.targetEndSection, 11);
      expect(
        await Dao.instance.getSetting('band_dinner_start'),
        '17:10',
      );
      expect(
        await Dao.instance.getSetting('band_dinner_end'),
        '18:00',
      );
    });
  });
}
