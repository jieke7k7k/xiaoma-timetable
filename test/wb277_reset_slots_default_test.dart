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
import 'package:xiaoma_timetable/utils/slot_reset.dart';

/// WB_SPEC_277：TimeSlotsNotifier 恢复浙师大默认作息（FFI 内存库 + ProviderContainer）。
///
/// 关键：重置不是只清作息、课程节次不动——课程按当前作息里的钟点对应回
/// 默认作息（见 [planSlotReset]，g 设计评审 2026-12-08 强调不用节次号
/// +1/-1 硬编码偏移）。截图现场：晚上第一节 18:00–18:40 被删后，晚上的课
/// 在 10–11 节（18:45–19:25），重置后必须映回 10–11 节（默认作息里
/// 10–11 节正是 18:00–19:25）；而 18:50–19:30 的旧第 10 节对不上
/// 新默认作息任一节，按规格保持原节次（2026-12-09 用户现场实测）。
///
/// 覆盖：
/// 1. resetSlotsToDefault 当前学期：清库 + state 回 14 节默认 + 分段点恢复 5/9，
///    课程按钟点映回，调课目标同口径顺位，时间对不上的课保持原节次，
///    大连学期不动；
/// 2. resetSlotsToDefault 非当前学期：只清目标学期库并按钟点映射该学期课程，
///    当前学期 state 与分段点不动；
/// 3. 截图现场（13 节晚上从 18:50 起）：课 10 / 10–11 保持原节次、
///    11–12 → 12–13；
/// 4. 事务回滚：写课程中途抛错，作息与课程一行不动；
/// 5. 纯函数 [remapSectionRange] / [planSlotReset]：恒等、移位、对不上、脏数据。
/// 不做「全部恢复」：会连大连《Whm》一起重置，与「大连不动」冲突（见规格 §1.3）。
void main() {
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
    Dao.debugBeforeUpdateCourse = null;
    Dao.debugBeforeUpdateOverride = null;
    await db.close();
  });

  /// 浙师大默认作息删第 9 节后的 13 节（时间跟着节次走）：
  /// 新 9 节 = 原 10 节 18:00–18:40，以此类推。
  List<TimeSlot> postDeleteSlots() {
    final out = <TimeSlot>[];
    for (final s in defaultTimeSlots) {
      if (s.section < 9) {
        out.add(s);
      } else if (s.section > 9) {
        out.add(s.copyWith(section: s.section - 1));
      }
    }
    return out;
  }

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

  /// 给某学期写入给定的作息（先清后写）。
  Future<void> writeSlotsList(int semesterId, List<TimeSlot> slots) async {
    await Dao.instance.deleteAllTimeSlots(semesterId: semesterId);
    for (final s in slots) {
      await Dao.instance.updateTimeSlot(s, semesterId: semesterId);
    }
  }

  /// 给某学期写入 N 节作息（每节起止各不相同，便于断言）。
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

  /// 用户现场：学期 1（当前，浙师大）删了第 9 节剩 13 节、晚间点剩 8，
  /// 其中第 1 节被手动改过时间（08:30–09:10，对不上默认作息）；
  /// 学期 2《Whm》（大连）14 节，含一门 13–14 节的课。
  Future<int> seedUserState() async {
    final slots12 = postDeleteSlots();
    // 第 1 节改成自定义时间：占它的课重置后对不上默认作息，保持原节次。
    slots12[0] = slots12[0].copyWith(startTime: '08:30', endTime: '09:10');
    await writeSlotsList(1, slots12);
    await Dao.instance.setSetting('dinner_after_section', '8');
    await Dao.instance.insertCourse(
      course(semesterId: 1, name: '晚上第一节', start: 9, end: 10),
    );
    await Dao.instance.insertCourse(
      course(semesterId: 1, name: '上午第二节', start: 2, end: 3),
    );
    await Dao.instance.insertCourse(
      course(semesterId: 1, name: '上午第一节', start: 1, end: 2),
    );
    final evening =
        (await Dao.instance.getCoursesBySemester(1))
            .singleWhere((c) => c.name == '晚上第一节');
    await Dao.instance.upsertOverride(
      CourseOverride(
        courseId: evening.id!,
        originalWeek: 3,
        targetWeek: 4,
        targetStartSection: 9,
        targetEndSection: 10,
      ),
    );
    final whmId = await Dao.instance.insertSemester(
      const Semester(name: '《Whm》', startDate: '2026-09-07'),
    );
    await writeSlots(whmId, 14);
    await Dao.instance.insertCourse(
      course(semesterId: whmId, name: '深夜课', start: 13, end: 14),
    );
    await Dao.instance.insertCourse(
      course(semesterId: whmId, name: '早课', start: 1, end: 1),
    );
    return whmId;
  }

  group('resetSlotsToDefault', () {
    test('当前学期：清库 + state 回默认 + 分段点恢复 5/9，课程按钟点映回', () async {
      final whmId = await seedUserState();
      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect((await container.read(timeSlotsProvider.future)).length, 13);
      final segBefore = await container.read(segmentSettingsProvider.future);
      expect(
        (segBefore.lunchAfterSection, segBefore.dinnerAfterSection),
        (5, 8),
      );

      await container
          .read(timeSlotsProvider.notifier)
          .resetSlotsToDefault(semesterId: 1);

      // 库里已无已存作息，读回落到默认 14 节。
      expect(await Dao.instance.getTimeSlots(semesterId: 1), isEmpty);
      final fallback =
          await Dao.instance.getTimeSlotsOrDefault(semesterId: 1);
      expect(fallback.length, 14);
      expect(fallback.first.startTime, '08:00');
      expect(fallback.last.endTime, '22:00');
      // state 同步回默认 14 节。
      final state = container.read(timeSlotsProvider).value!;
      expect(state.length, 14);
      expect(state.first.startTime, '08:00');
      // 分段点恢复默认 5/9（删节后剩的 8 不再残留）。
      final seg = await container.read(segmentSettingsProvider.future);
      expect((seg.lunchAfterSection, seg.dinnerAfterSection), (5, 9));
      // 课程按钟点映回：晚上第一节 9–10（18:00–19:25）→ 10–11；
      // 上午第二节 2–3 恒等不动；上午第一节时间对不上，保持 1–2。
      final ownCourses = await Dao.instance.getCoursesBySemester(1);
      expect(
        (
          ownCourses.singleWhere((c) => c.name == '晚上第一节').startSection,
          ownCourses.singleWhere((c) => c.name == '晚上第一节').endSection,
        ),
        (10, 11),
      );
      expect(
        (
          ownCourses.singleWhere((c) => c.name == '上午第二节').startSection,
          ownCourses.singleWhere((c) => c.name == '上午第二节').endSection,
        ),
        (2, 3),
      );
      expect(
        (
          ownCourses.singleWhere((c) => c.name == '上午第一节').startSection,
          ownCourses.singleWhere((c) => c.name == '上午第一节').endSection,
        ),
        (1, 2),
      );
      // 调课目标同口径：9–10 → 10–11。
      final overrides = await Dao.instance.getOverridesBySemester(1);
      expect(overrides.single.targetStartSection, 10);
      expect(overrides.single.targetEndSection, 11);
      // 大连学期与课程一律不动。
      expect((await Dao.instance.getTimeSlots(semesterId: whmId)).length, 14);
      final whmCourses = await Dao.instance.getCoursesBySemester(whmId);
      expect(
        (
          whmCourses.singleWhere((c) => c.name == '深夜课').startSection,
          whmCourses.singleWhere((c) => c.name == '深夜课').endSection,
        ),
        (13, 14),
      );
    });

    test('非当前学期：只清目标学期库并映射该学期课程，当前不动', () async {
      final whmId = await seedUserState();
      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect((await container.read(timeSlotsProvider.future)).length, 13);
      await container.read(segmentSettingsProvider.future);

      await container
          .read(timeSlotsProvider.notifier)
          .resetSlotsToDefault(semesterId: whmId);

      // 目标学期库已清，读回落到默认。
      expect(await Dao.instance.getTimeSlots(semesterId: whmId), isEmpty);
      expect(
        (await Dao.instance.getTimeSlotsOrDefault(semesterId: whmId)).length,
        14,
      );
      // 大连课程按钟点映射：早课 1–1（08:00–08:40）恒等不动；
      // 深夜课 13–14 时间对不上，保持原节次。
      final whmCourses = await Dao.instance.getCoursesBySemester(whmId);
      expect(
        (
          whmCourses.singleWhere((c) => c.name == '早课').startSection,
          whmCourses.singleWhere((c) => c.name == '早课').endSection,
        ),
        (1, 1),
      );
      expect(
        (
          whmCourses.singleWhere((c) => c.name == '深夜课').startSection,
          whmCourses.singleWhere((c) => c.name == '深夜课').endSection,
        ),
        (13, 14),
      );
      // 当前学期 state 仍是 13 节，分段点仍是删节后的 5/8，
      // 当前学期课程不动。
      expect(container.read(timeSlotsProvider).value!.length, 13);
      final seg = await container.read(segmentSettingsProvider.future);
      expect((seg.lunchAfterSection, seg.dinnerAfterSection), (5, 8));
      expect((await Dao.instance.getTimeSlots(semesterId: 1)).length, 13);
      final ownCourses = await Dao.instance.getCoursesBySemester(1);
      expect(
        ownCourses.singleWhere((c) => c.name == '晚上第一节').startSection,
        9,
      );
    });

    test('截图现场：13 节晚上从 18:50 起，课 10 / 10–11 保持原节次、11–12 → 12–13', () async {
      await writeSlotsList(1, screenshotSlots());
      await Dao.instance.insertCourse(
        course(semesterId: 1, name: '药物波谱分析', start: 10, end: 10),
      );
      await Dao.instance.insertCourse(
        course(semesterId: 1, name: '职业生涯规划', start: 10, end: 11),
      );
      await Dao.instance.insertCourse(
        course(semesterId: 1, name: '大学体育', start: 11, end: 12),
      );
      await Dao.instance.insertCourse(
        course(semesterId: 1, name: '下午课', start: 9, end: 9),
      );
      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect((await container.read(timeSlotsProvider.future)).length, 13);

      await container
          .read(timeSlotsProvider.notifier)
          .resetSlotsToDefault(semesterId: 1);

      expect(await Dao.instance.getTimeSlots(semesterId: 1), isEmpty);
      final courses = await Dao.instance.getCoursesBySemester(1);
      // WB_SPEC_279：旧第 10 节 18:50–19:30 在新默认作息里没有整节钟点
      // 完全相同的节次（新 11 节是 18:45–19:25），按规格保持原节次——
      // 这正是 2026-12-09 用户点恢复默认后药物波谱分析仍留在第 10 节的原因。
      expect(
        (
          courses.singleWhere((c) => c.name == '药物波谱分析').startSection,
          courses.singleWhere((c) => c.name == '药物波谱分析').endSection,
        ),
        (10, 10),
      );
      expect(
        (
          courses.singleWhere((c) => c.name == '职业生涯规划').startSection,
          courses.singleWhere((c) => c.name == '职业生涯规划').endSection,
        ),
        (10, 11),
      );
      expect(
        (
          courses.singleWhere((c) => c.name == '大学体育').startSection,
          courses.singleWhere((c) => c.name == '大学体育').endSection,
        ),
        (12, 13),
      );
      expect(
        (
          courses.singleWhere((c) => c.name == '下午课').startSection,
          courses.singleWhere((c) => c.name == '下午课').endSection,
        ),
        (9, 9),
      );
    });

    test('事务回滚：写课程中途抛错，作息与课程一行不动，内存 state 未污染', () async {
      await seedUserState();
      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect((await container.read(timeSlotsProvider.future)).length, 13);
      Dao.debugBeforeUpdateCourse = (_) async {
        throw StateError('测试注入失败');
      };

      await expectLater(
        () => container
            .read(timeSlotsProvider.notifier)
            .resetSlotsToDefault(semesterId: 1),
        throwsA(isA<StateError>()),
      );

      expect((await Dao.instance.getTimeSlots(semesterId: 1)).length, 13);
      final courses = await Dao.instance.getCoursesBySemester(1);
      expect(
        courses.singleWhere((c) => c.name == '晚上第一节').startSection,
        9,
      );
      final seg = await container.read(segmentSettingsProvider.future);
      expect((seg.lunchAfterSection, seg.dinnerAfterSection), (5, 8));
      // 事务抛错时内存 state 不要被提前污染：仍为删节后的 13 节。
      expect(container.read(timeSlotsProvider).value!.length, 13);
    });

    test('事务回滚：写调课中途抛错，作息、课程与调课一行不动', () async {
      await seedUserState();
      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect((await container.read(timeSlotsProvider.future)).length, 13);
      Dao.debugBeforeUpdateOverride = (_) async {
        throw StateError('测试注入失败');
      };

      await expectLater(
        () => container
            .read(timeSlotsProvider.notifier)
            .resetSlotsToDefault(semesterId: 1),
        throwsA(isA<StateError>()),
      );

      // 调课写库在课程之后抛错：删作息与改课程必须一起回滚。
      expect((await Dao.instance.getTimeSlots(semesterId: 1)).length, 13);
      final courses = await Dao.instance.getCoursesBySemester(1);
      expect(
        courses.singleWhere((c) => c.name == '晚上第一节').startSection,
        9,
      );
      final overrides = await Dao.instance.getOverridesBySemester(1);
      expect(overrides.single.targetStartSection, 9);
      expect(overrides.single.targetEndSection, 10);
      expect(container.read(timeSlotsProvider).value!.length, 13);
    });

    test('无落库作息：已是默认，恢复不改课', () async {
      // 新学期不写任何作息：getTimeSlots 为空，读回落到默认。
      final emptyId = await Dao.instance.insertSemester(
        const Semester(name: '空课表', startDate: '2026-09-07'),
      );
      await Dao.instance.insertCourse(
        course(semesterId: emptyId, name: '晚上第一节', start: 10, end: 11),
      );
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final plan = await container
          .read(timeSlotsProvider.notifier)
          .previewSlotsReset(semesterId: emptyId);
      expect(plan.alreadyDefault, isTrue);
      expect(plan.hasChanges, isFalse);

      await container
          .read(timeSlotsProvider.notifier)
          .resetSlotsToDefault(semesterId: emptyId);

      expect(await Dao.instance.getTimeSlots(semesterId: emptyId), isEmpty);
      final courses = await Dao.instance.getCoursesBySemester(emptyId);
      expect(
        (
          courses.singleWhere((c) => c.name == '晚上第一节').startSection,
          courses.singleWhere((c) => c.name == '晚上第一节').endSection,
        ),
        (10, 11),
      );
    });

    test('停课记录（target 为 null）不动，也不列入方案', () async {
      await seedUserState();
      final evening = (await Dao.instance.getCoursesBySemester(1))
          .singleWhere((c) => c.name == '晚上第一节');
      await Dao.instance.upsertOverride(
        CourseOverride(
          courseId: evening.id!,
          originalWeek: 5,
          targetWeek: -1,
          targetStartSection: null,
          targetEndSection: null,
        ),
      );
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final plan = await container
          .read(timeSlotsProvider.notifier)
          .previewSlotsReset(semesterId: 1);
      // 停课记录既不在 changed 也不在 unmapped 里。
      expect(plan.changedOverrides.length, 1);
      expect(plan.unmappedOverrides, isEmpty);

      await container
          .read(timeSlotsProvider.notifier)
          .resetSlotsToDefault(semesterId: 1);

      final overrides = await Dao.instance.getOverridesBySemester(1);
      final stopped = overrides.singleWhere((o) => o.targetWeek == -1);
      expect(stopped.targetStartSection, isNull);
      expect(stopped.targetEndSection, isNull);
      // 正常调课仍按钟点映回 10–11。
      expect(
        overrides.singleWhere((o) => o.targetWeek == 4).targetStartSection,
        10,
      );
    });
  });

  group('remapSectionRange / planSlotReset 纯函数', () {
    test('恒等、移位、对不上、脏数据', () {
      final current = postDeleteSlots();
      // 恒等：2–3 节在删后作息与默认作息里钟点相同。
      expect(
        remapSectionRange(
          startSection: 2,
          endSection: 3,
          currentSlots: current,
          defaultSlots: defaultTimeSlots,
        ),
        (start: 2, end: 3),
      );
      // 移位：删后 9–10 节（18:00–19:25）→ 默认 10–11 节。
      expect(
        remapSectionRange(
          startSection: 9,
          endSection: 10,
          currentSlots: current,
          defaultSlots: defaultTimeSlots,
        ),
        (start: 10, end: 11),
      );
      // 对不上：第 1 节改过时间（08:30–09:10），找不到默认节次。
      final custom = postDeleteSlots();
      custom[0] = custom[0].copyWith(startTime: '08:30', endTime: '09:10');
      expect(
        remapSectionRange(
          startSection: 1,
          endSection: 2,
          currentSlots: custom,
          defaultSlots: defaultTimeSlots,
        ),
        isNull,
      );
      // 起点匹配、终点不匹配：第 2 节改过时间（09:00–09:40），找不到默认节次。
      final endCustom = postDeleteSlots();
      endCustom[1] =
          endCustom[1].copyWith(startTime: '09:00', endTime: '09:40');
      expect(
        remapSectionRange(
          startSection: 1,
          endSection: 2,
          currentSlots: endCustom,
          defaultSlots: defaultTimeSlots,
        ),
        isNull,
      );
      // X' > Y'：当前作息里第 1 节是晚上时间（默认 11 节）、第 2 节是
      // 早上时间（默认 1 节），映射后起点晚于终点，视为无法安全映射。
      final swapped = postDeleteSlots();
      swapped[0] =
          swapped[0].copyWith(startTime: '18:45', endTime: '19:25');
      swapped[1] =
          swapped[1].copyWith(startTime: '08:00', endTime: '08:40');
      expect(
        remapSectionRange(
          startSection: 1,
          endSection: 2,
          currentSlots: swapped,
          defaultSlots: defaultTimeSlots,
        ),
        isNull,
      );
      final swappedPlan = planSlotReset(
        currentSlots: swapped,
        courses: [
          course(semesterId: 1, name: '倒置课', start: 1, end: 2),
        ],
        overrides: const [],
        defaultSlots: defaultTimeSlots,
      );
      expect(swappedPlan.unmappedCourses.single.name, '倒置课');
      // 脏数据：起止非法、超出节数。
      expect(
        remapSectionRange(
          startSection: 0,
          endSection: 2,
          currentSlots: current,
          defaultSlots: defaultTimeSlots,
        ),
        isNull,
      );
      expect(
        remapSectionRange(
          startSection: 3,
          endSection: 2,
          currentSlots: current,
          defaultSlots: defaultTimeSlots,
        ),
        isNull,
      );
      // 超出节数：删后作息只有 13 节，第 14 节不存在。
      // （11–13 节都能整节对上默认 12–14 节，不再是「对不上」用例。）
      expect(
        remapSectionRange(
          startSection: 12,
          endSection: 14,
          currentSlots: current,
          defaultSlots: defaultTimeSlots,
        ),
        isNull,
      );
    });

    test('alreadyDefault：重复 section 时不误判', () {
      // 当前作息 14 节，但第 1 节重复、缺第 2 节：逐项 every 会误判为已是默认。
      final dup = [...defaultTimeSlots];
      dup[1] = dup[0];
      final plan = planSlotReset(
        currentSlots: dup,
        courses: const [],
        overrides: const [],
        defaultSlots: defaultTimeSlots,
      );
      expect(plan.alreadyDefault, isFalse);
    });

    test('planSlotReset：alreadyDefault 与 changed/unmapped 分流', () {
      final current = postDeleteSlots();
      final plan = planSlotReset(
        currentSlots: current,
        courses: [
          course(semesterId: 1, name: '晚上第一节', start: 9, end: 10),
          course(semesterId: 1, name: '上午第二节', start: 2, end: 3),
        ],
        overrides: const [],
        defaultSlots: defaultTimeSlots,
      );
      expect(plan.alreadyDefault, isFalse);
      expect(plan.changedCourses.length, 1);
      expect(plan.changedCourses.single.course.name, '晚上第一节');
      expect(
        (
          plan.changedCourses.single.newStartSection,
          plan.changedCourses.single.newEndSection,
        ),
        (10, 11),
      );
      expect(plan.unmappedCourses, isEmpty);

      final same = planSlotReset(
        currentSlots: [...defaultTimeSlots],
        courses: [
          course(semesterId: 1, name: '晚上第一节', start: 10, end: 11),
        ],
        overrides: const [],
        defaultSlots: defaultTimeSlots,
      );
      expect(same.alreadyDefault, isTrue);
      expect(same.hasChanges, isFalse);
    });
  });
}
