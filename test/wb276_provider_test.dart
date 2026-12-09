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

/// WB_SPEC_276 §1 / §3.2：TimeSlotsNotifier 删节与套用（FFI 内存库 + ProviderContainer）。
///
/// 覆盖：
/// 1. removeSectionAt 当前学期：作息重编号 + provider state 同步 + 课程顺位/
///    删课 + 调课顺位 + 分段点前移落库；
/// 2. M <= 4 时 preview/remove 返回 null，不动库；
/// 3. 删非当前学期：只写目标学期库，当前学期 state 与 currentSemester 不动；
/// 4. 无落库作息的学期删节：按默认作息整份重写；
/// 5. 事务回滚：写课程中途抛错，作息与课程一行不动；
/// 6. applySlotsFromSemester：覆盖、源无落库时套默认、目标是当前学期时刷新 state。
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
    await db.close();
  });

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

  /// 给某学期写入 N 节作息（每节起止各不相同，便于断言「时间跟着节次走」）。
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

  group('removeSectionAt 当前学期', () {
    test('删第 7 节：作息、课程、调课、分段点一次到位', () async {
      // 当前学期 1（createSchema 已播种默认 14 节）：加 5 门课 + 2 条调课。
      await Dao.instance.insertCourse(
        course(semesterId: 1, name: '之前', start: 1, end: 2),
      );
      await Dao.instance.insertCourse(
        course(semesterId: 1, name: '之后', start: 8, end: 9),
      );
      await Dao.instance.insertCourse(
        course(semesterId: 1, name: '跨节', start: 5, end: 8),
      );
      await Dao.instance.insertCourse(
        course(semesterId: 1, name: '单节', start: 7, end: 7),
      );
      await Dao.instance.insertCourse(
        course(semesterId: 1, name: '起于N', start: 7, end: 8),
      );
      final courses = await Dao.instance.getCoursesBySemester(1);
      final afterId =
          courses.singleWhere((c) => c.name == '之后').id!;
      await Dao.instance.upsertOverride(
        CourseOverride(
          courseId: afterId,
          originalWeek: 3,
          targetWeek: 4,
          targetStartSection: 10,
          targetEndSection: 11,
        ),
      );

      final container = ProviderContainer();
      addTearDown(container.dispose);
      // 先读一次，让 timeSlotsProvider 与分段设置加载完成。
      expect((await container.read(timeSlotsProvider.future)).length, 14);
      final segBefore = await container.read(segmentSettingsProvider.future);
      expect((segBefore.lunchAfterSection, segBefore.dinnerAfterSection),
          (5, 9));

      final plan =
          await container.read(timeSlotsProvider.notifier).removeSectionAt(7);
      expect(plan, isNotNull);
      expect(plan!.deletedCourses.map((c) => c.name), ['单节']);

      // 作息：库里 13 节，state 同步 13 节，新第 7 节 = 原第 8 节时间。
      final stored = await Dao.instance.getTimeSlots(semesterId: 1);
      expect(stored.length, 13);
      expect(stored[6].startTime, '15:40');
      expect(stored[6].endTime, '16:20');
      final state = container.read(timeSlotsProvider).value!;
      expect(state.length, 13);
      expect(state[6].startTime, '15:40');

      // 课程：之后 8–9 → 7–8；跨节 5–8 → 5–7；起于 N 仍从 7 开始；
      // 单节已删。
      final after = await Dao.instance.getCoursesBySemester(1);
      expect(after.map((c) => c.name),
          ['之前', '之后', '跨节', '起于N']);
      expect(
        (after.singleWhere((c) => c.name == '之后').startSection,
            after.singleWhere((c) => c.name == '之后').endSection),
        (7, 8),
      );
      expect(
        (after.singleWhere((c) => c.name == '跨节').startSection,
            after.singleWhere((c) => c.name == '跨节').endSection),
        (5, 7),
      );
      expect(
        (after.singleWhere((c) => c.name == '起于N').startSection,
            after.singleWhere((c) => c.name == '起于N').endSection),
        (7, 7),
      );

      // 调课：目标 10–11 → 9–10。
      final overrides = await Dao.instance.getOverridesBySemester(1);
      expect(overrides.length, 1);
      expect(
        (overrides.single.targetStartSection,
            overrides.single.targetEndSection),
        (9, 10),
      );

      // 分段点：删第 7 节，午间 5 不动、晚间 9 → 8，落库。
      final segAfter = await container.read(segmentSettingsProvider.future);
      expect((segAfter.lunchAfterSection, segAfter.dinnerAfterSection),
          (5, 8));
    });

    test('M <= 4 时 preview/remove 返回 null，库不动', () async {
      // 新建学期 2（4 节），切为当前学期。
      final id2 = await Dao.instance.insertSemester(
        const Semester(name: '小学期', startDate: '2026-09-07'),
      );
      await writeSlots(id2, 4);
      await Dao.instance.setCurrentSemester(id2);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect((await container.read(timeSlotsProvider.future)).length, 4);

      final preview = await container
          .read(timeSlotsProvider.notifier)
          .previewRemoveSection(2);
      expect(preview, isNull);
      final plan = await container
          .read(timeSlotsProvider.notifier)
          .removeSectionAt(2);
      expect(plan, isNull);
      expect(
        (await Dao.instance.getTimeSlots(semesterId: id2)).length,
        4,
      );
    });

    test('写课程中途抛错：事务回滚，作息与课程一行不动', () async {
      await Dao.instance.insertCourse(
        course(semesterId: 1, name: '之后', start: 8, end: 9),
      );
      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect((await container.read(timeSlotsProvider.future)).length, 14);

      Dao.debugBeforeUpdateCourse = (_) async {
        throw Exception('模拟写库失败');
      };
      await expectLater(
        () => container.read(timeSlotsProvider.notifier).removeSectionAt(7),
        throwsA(isA<Exception>()),
      );
      // 回滚：作息仍是 14 节，课程仍是 8–9 节。
      expect((await Dao.instance.getTimeSlots(semesterId: 1)).length, 14);
      final courses = await Dao.instance.getCoursesBySemester(1);
      expect(courses.length, 1);
      expect(
        (courses.single.startSection, courses.single.endSection),
        (8, 9),
      );
    });
  });

  group('removeSectionAt 非当前学期', () {
    test('只写目标学期库，当前学期 state 与 currentSemester 不动', () async {
      final id2 = await Dao.instance.insertSemester(
        const Semester(name: '大连', startDate: '2026-09-01'),
      );
      await writeSlots(id2, 14, startHour: 8);
      await Dao.instance.insertCourse(
        course(semesterId: id2, name: '之后', start: 8, end: 9),
      );

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final before = await container.read(timeSlotsProvider.future);
      expect(before.length, 14);

      final plan = await container
          .read(timeSlotsProvider.notifier)
          .removeSectionAt(7, semesterId: id2);
      expect(plan, isNotNull);

      // 目标学期：13 节（14–1），新第 7 节 = 原第 8 节时间 15:00。
      final target = await Dao.instance.getTimeSlots(semesterId: id2);
      expect(target.length, 13);
      expect(target[6].startTime, '15:00');
      final targetCourses = await Dao.instance.getCoursesBySemester(id2);
      expect(
        (targetCourses.single.startSection, targetCourses.single.endSection),
        (7, 8),
      );

      // 当前学期：state 仍是 14 节原样（第 7 节仍是 14:50），
      // currentSemester 仍是学期 1。
      final state = container.read(timeSlotsProvider).value!;
      expect(state.length, 14);
      expect(state[6].startTime, '14:50');
      final current = await Dao.instance.getCurrentSemester();
      expect(current!.id, 1);
    });

    test('目标学期无落库作息：按默认作息整份重写', () async {
      final id2 = await Dao.instance.insertSemester(
        const Semester(name: '新学期', startDate: '2026-09-07'),
      );
      // 学期 2 不写任何作息：显示层是默认 14 节。
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final plan = await container
          .read(timeSlotsProvider.notifier)
          .removeSectionAt(7, semesterId: id2);
      expect(plan, isNotNull);
      final stored = await Dao.instance.getTimeSlots(semesterId: id2);
      expect(stored.length, 13);
      expect(stored[6].startTime, '15:40');
      expect(stored[6].endTime, '16:20');
    });

    test('目标学期无落库作息：updateSlot 改单节时间，先整份落库默认作息', () async {
      final id2 = await Dao.instance.insertSemester(
        const Semester(name: '新学期', startDate: '2026-09-07'),
      );
      // 学期 2 不写任何作息：显示层是默认 14 节。
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(timeSlotsProvider.notifier).updateSlot(
            const TimeSlot(
              section: 3,
              startTime: '10:00',
              endTime: '10:45',
            ),
            semesterId: id2,
          );
      final stored = await Dao.instance.getTimeSlots(semesterId: id2);
      // 整份默认 14 节都在，只有第 3 节时间变了。
      expect(stored.length, 14);
      expect(stored[2].startTime, '10:00');
      expect(stored[2].endTime, '10:45');
      expect(stored[0].startTime, '08:00');
      expect(stored[1].startTime, '08:50');
      expect(stored[3].startTime, '10:30');
      // 当前学期 state 不动（仍是默认 14 节）。
      expect((await container.read(timeSlotsProvider.future)).length, 14);
    });
  });

  group('applySlotsFromSemester 套用', () {
    test('整份覆盖：目标学期作息变成源学期的', () async {
      final idA = await Dao.instance.insertSemester(
        const Semester(name: '大连', startDate: '2026-09-01'),
      );
      await writeSlots(idA, 14, startHour: 8);
      final idB = await Dao.instance.insertSemester(
        const Semester(name: '浙师大', startDate: '2026-09-07'),
      );
      await writeSlots(idB, 10, startHour: 9);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container
          .read(timeSlotsProvider.notifier)
          .applySlotsFromSemester(
            sourceSemesterId: idA,
            targetSemesterId: idB,
          );
      final target = await Dao.instance.getTimeSlots(semesterId: idB);
      expect(target.length, 14);
      expect(target.first.startTime, '08:00');
      expect(target.last.startTime, '21:00');
      // 源学期作息保持不变（套用不能串写源学期）。
      final source = await Dao.instance.getTimeSlots(semesterId: idA);
      expect(source.length, 14);
      expect(source.first.startTime, '08:00');
      expect(source.last.startTime, '21:00');
    });

    test('源学期无落库作息：套用整份默认作息', () async {
      final idA = await Dao.instance.insertSemester(
        const Semester(name: '空作息', startDate: '2026-09-01'),
      );
      final idB = await Dao.instance.insertSemester(
        const Semester(name: '目标', startDate: '2026-09-07'),
      );
      await writeSlots(idB, 10, startHour: 9);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container
          .read(timeSlotsProvider.notifier)
          .applySlotsFromSemester(
            sourceSemesterId: idA,
            targetSemesterId: idB,
          );
      final target = await Dao.instance.getTimeSlots(semesterId: idB);
      expect(target.length, 14);
      expect(target.first.startTime, '08:00');
      expect(target.last.endTime, '22:00');
    });

    test('目标是当前学期：provider state 刷新；超出课程保留记录', () async {
      final idA = await Dao.instance.insertSemester(
        const Semester(name: '大连', startDate: '2026-09-01'),
      );
      await writeSlots(idA, 10, startHour: 8);
      // 当前学期 1 本来 14 节，放一门 12–13 节的课。
      await Dao.instance.insertCourse(
        course(semesterId: 1, name: '晚课', start: 12, end: 13),
      );

      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect((await container.read(timeSlotsProvider.future)).length, 14);
      await container
          .read(timeSlotsProvider.notifier)
          .applySlotsFromSemester(
            sourceSemesterId: idA,
            targetSemesterId: 1,
          );
      // state 刷新为 10 节。
      expect(container.read(timeSlotsProvider).value!.length, 10);
      // 超出课程保留记录（12–13 节），不自动删。
      final courses = await Dao.instance.getCoursesBySemester(1);
      expect(courses.length, 1);
      expect(
        (courses.single.startSection, courses.single.endSection),
        (12, 13),
      );
    });

    test('addSection 指定目标学期：只写该学期，不动当前学期 state', () async {
      final id2 = await Dao.instance.insertSemester(
        const Semester(name: '目标', startDate: '2026-09-07'),
      );
      await writeSlots(id2, 5, startHour: 8);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect((await container.read(timeSlotsProvider.future)).length, 14);
      await container
          .read(timeSlotsProvider.notifier)
          .addSection(semesterId: id2);
      expect((await Dao.instance.getTimeSlots(semesterId: id2)).length, 6);
      expect(container.read(timeSlotsProvider).value!.length, 14);
    });
  });
}
