import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoma_timetable/models/course.dart';
import 'package:xiaoma_timetable/models/course_override.dart';
import 'package:xiaoma_timetable/models/semester.dart';
import 'package:xiaoma_timetable/models/time_slot.dart';
import 'package:xiaoma_timetable/utils/reminder_plan.dart';
import 'package:xiaoma_timetable/utils/section_removal.dart';

/// WB_SPEC_276 §1.2 / §1.4：删节顺位纯逻辑。
///
/// 覆盖：作息重编号（时间跟着节次走）、课程四种情形、startSection == N 的
/// 边界、调课同口径顺位与随删课一并删、分段点前移与钳制。
void main() {
  /// 13 节作息，每节起止各不相同（删后按时间断言「时间跟着节次走」）。
  List<TimeSlot> slots13() => [
        for (var i = 1; i <= 13; i++)
          TimeSlot(
            section: i,
            startTime: '${(7 + i).toString().padLeft(2, '0')}:00',
            endTime: '${(7 + i).toString().padLeft(2, '0')}:40',
          ),
      ];

  Course course({
    int? id,
    required String name,
    required int start,
    required int end,
  }) =>
      Course(
        id: id,
        semesterId: 1,
        name: name,
        colorValue: 0xFF000000,
        dayOfWeek: 1,
        startSection: start,
        endSection: end,
        weeks: const [1],
      );

  group('planSectionRemoval 作息', () {
    test('删中间节：第 N+1..M 节往前顺一位，时间跟着节次走', () {
      final plan = planSectionRemoval(
        slots: slots13(),
        courses: const [],
        overrides: const [],
        section: 7,
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(plan.newSlots.length, 12);
      expect(
        [for (final s in plan.newSlots) s.section],
        [for (var i = 1; i <= 12; i++) i],
      );
      // 新第 7 节的时间 = 原第 8 节的时间（08:00+8h=15:00）。
      expect(plan.newSlots[6].startTime, '15:00');
      expect(plan.newSlots[6].endTime, '15:40');
      // 新第 12 节 = 原第 13 节。
      expect(plan.newSlots[11].startTime, '20:00');
      // 1–6 节原样不动。
      expect(plan.newSlots[0].startTime, '08:00');
      expect(plan.newSlots[5].startTime, '13:00');
    });

    test('删第 1 节：全部往前顺一位', () {
      final plan = planSectionRemoval(
        slots: slots13(),
        courses: const [],
        overrides: const [],
        section: 1,
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(plan.newSlots.length, 12);
      expect(plan.newSlots.first.startTime, '09:00');
    });

    test('删最后一节：只少最后一节，其余不动', () {
      final plan = planSectionRemoval(
        slots: slots13(),
        courses: const [],
        overrides: const [],
        section: 13,
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(plan.newSlots.length, 12);
      expect(plan.newSlots.last.section, 12);
      expect(plan.newSlots.last.startTime, '19:00');
    });
  });

  group('planSectionRemoval 课程四种情形', () {
    test('删第 7 节：之前不动、之后挪一节、跨节少一节、单节删课', () {
      final plan = planSectionRemoval(
        slots: slots13(),
        courses: [
          course(id: 1, name: '之前', start: 1, end: 2),
          course(id: 2, name: '之后', start: 8, end: 9),
          course(id: 3, name: '跨节', start: 5, end: 8),
          course(id: 4, name: '单节', start: 7, end: 7),
          course(id: 5, name: '紧贴后', start: 7, end: 8),
        ],
        overrides: const [],
        section: 7,
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      // 之前：不在 updated/deleted 里。
      expect(
        plan.updatedCourses.where((c) => c.id == 1),
        isEmpty,
      );
      // 之后：8–9 → 7–8。
      final after = plan.updatedCourses.singleWhere((c) => c.id == 2);
      expect((after.startSection, after.endSection), (7, 8));
      // 跨节：5–8 → 5–7。
      final spanning = plan.updatedCourses.singleWhere((c) => c.id == 3);
      expect((spanning.startSection, spanning.endSection), (5, 7));
      // 单节：删。
      expect(
        [for (final c in plan.deletedCourses) c.id],
        [4],
      );
      // 边界：startSection == N < endSection 的课，删后仍从 N 开始（不是删课）。
      final edge = plan.updatedCourses.singleWhere((c) => c.id == 5);
      expect((edge.startSection, edge.endSection), (7, 7));
      expect(plan.shiftedCourseCount, 1);
      expect(plan.spanningCourseCount, 2);
      expect(plan.hasAffectedCourse, isTrue);
    });

    test('删的节上没课：不弹窗（hasAffectedCourse 为 false）', () {
      final plan = planSectionRemoval(
        slots: slots13(),
        courses: [course(id: 1, name: '之前', start: 1, end: 2)],
        overrides: const [],
        section: 7,
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect(plan.hasAffectedCourse, isFalse);
      expect(plan.updatedCourses, isEmpty);
      expect(plan.deletedCourses, isEmpty);
    });

    test('删最后一节：占最后一节的整门课删，之前的课不动', () {
      final plan = planSectionRemoval(
        slots: slots13(),
        courses: [
          course(id: 1, name: '末节', start: 13, end: 13),
          course(id: 2, name: '跨末', start: 12, end: 13),
          course(id: 3, name: '之前', start: 10, end: 11),
        ],
        overrides: const [],
        section: 13,
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect([for (final c in plan.deletedCourses) c.id], [1]);
      final cross = plan.updatedCourses.singleWhere((c) => c.id == 2);
      expect((cross.startSection, cross.endSection), (12, 12));
      expect(plan.updatedCourses.where((c) => c.id == 3), isEmpty);
    });
  });

  group('planSectionRemoval 调课', () {
    test('目标节次同口径顺位；停课与无目标节次的不动', () {
      final plan = planSectionRemoval(
        slots: slots13(),
        courses: [
          course(id: 1, name: '甲', start: 1, end: 2),
          course(id: 2, name: '乙', start: 8, end: 9),
        ],
        overrides: [
          const CourseOverride(
            id: 11,
            courseId: 2,
            originalWeek: 3,
            targetWeek: 4,
            targetStartSection: 10,
            targetEndSection: 11,
          ),
          const CourseOverride(
            id: 12,
            courseId: 1,
            originalWeek: 3,
            targetWeek: CourseOverride.cancelFlag,
          ),
          const CourseOverride(
            id: 13,
            courseId: 1,
            originalWeek: 4,
            targetWeek: 5,
          ),
          const CourseOverride(
            id: 14,
            courseId: 2,
            originalWeek: 5,
            targetWeek: 6,
            targetStartSection: 7,
            targetEndSection: 7,
          ),
        ],
        section: 7,
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      // 目标 10–11 → 9–10。
      final moved = plan.updatedOverrides.singleWhere((o) => o.id == 11);
      expect((moved.targetStartSection, moved.targetEndSection), (9, 10));
      // 停课与无目标节次的不在 updated/deleted 里。
      expect(plan.updatedOverrides.where((o) => o.id == 12), isEmpty);
      expect(plan.updatedOverrides.where((o) => o.id == 13), isEmpty);
      expect(plan.deletedOverrides.where((o) => o.id == 12), isEmpty);
      expect(plan.deletedOverrides.where((o) => o.id == 13), isEmpty);
      // 目标恰好只占第 7 节的调课删。
      expect([for (final o in plan.deletedOverrides) o.id], [14]);
    });

    test('课程被删时其调课一并删', () {
      final plan = planSectionRemoval(
        slots: slots13(),
        courses: [course(id: 1, name: '单节', start: 7, end: 7)],
        overrides: [
          const CourseOverride(
            id: 21,
            courseId: 1,
            originalWeek: 2,
            targetWeek: 3,
            targetStartSection: 1,
            targetEndSection: 2,
          ),
        ],
        section: 7,
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      expect([for (final c in plan.deletedCourses) c.id], [1]);
      expect([for (final o in plan.deletedOverrides) o.id], [21]);
    });
  });

  group('shiftSegmentsAfterRemoval 分段点', () {
    test('删午间点之前：午间点与晚间点都前移', () {
      final r = shiftSegmentsAfterRemoval(
        removedSection: 3,
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
        newSectionCount: 12,
      );
      expect((r.lunch, r.dinner), (4, 8));
    });

    test('删午间点之后、晚间点之前：午间点不动，晚间点前移', () {
      final r = shiftSegmentsAfterRemoval(
        removedSection: 7,
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
        newSectionCount: 12,
      );
      expect((r.lunch, r.dinner), (5, 8));
    });

    test('删晚间点之后：两点都不动', () {
      final r = shiftSegmentsAfterRemoval(
        removedSection: 11,
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
        newSectionCount: 12,
      );
      expect((r.lunch, r.dinner), (5, 9));
    });

    test('删最后一节且晚间点越界：钳到总节数 - 1', () {
      final r = shiftSegmentsAfterRemoval(
        removedSection: 13,
        lunchAfterSection: 5,
        dinnerAfterSection: 12,
        newSectionCount: 12,
      );
      expect((r.lunch, r.dinner), (5, 11));
    });

    test('删第 1 节且午间点为 1：午间点不跌破 1', () {
      final r = shiftSegmentsAfterRemoval(
        removedSection: 1,
        lunchAfterSection: 1,
        dinnerAfterSection: 9,
        newSectionCount: 12,
      );
      expect((r.lunch, r.dinner), (1, 8));
    });

    test('下午段被整段删空：晚间点抬到午间点 + 1，不破坏午间 < 晚间', () {
      final r = shiftSegmentsAfterRemoval(
        removedSection: 6,
        lunchAfterSection: 5,
        dinnerAfterSection: 6,
        newSectionCount: 12,
      );
      expect((r.lunch, r.dinner), (5, 6));
    });

    test('删到只剩 4 节且午间点被钳住：晚间点不越界，午间点让一位', () {
      final r = shiftSegmentsAfterRemoval(
        removedSection: 5,
        lunchAfterSection: 4,
        dinnerAfterSection: 5,
        newSectionCount: 4,
      );
      expect((r.lunch, r.dinner), (2, 3));
    });

    test('删到只剩 5 节且午间点被钳住：晚间点不越界，午间点让一位', () {
      final r = shiftSegmentsAfterRemoval(
        removedSection: 6,
        lunchAfterSection: 5,
        dinnerAfterSection: 5,
        newSectionCount: 5,
      );
      expect((r.lunch, r.dinner), (3, 4));
    });
  });

  /// WB_SPEC_276 §4：删节后提醒时间跟上新节次（常驻通知与提醒都走同一份
  /// 作息读数——rescheduleAll 每次按最新作息重排，这里断言提醒计划本身：
  /// 删节方案的产物（新作息 + 顺位后的课）喂给 buildDailyReminderPlan，
  /// 提醒时刻必须按新节次时间算，而不是删节前的旧时间）。
  group('删节后提醒跟上新节次', () {
    test('顺位后的课按新节次时间提醒；被删的课不再提醒', () {
      final plan = planSectionRemoval(
        slots: slots13(),
        courses: [
          course(id: 1, name: '之后', start: 8, end: 9),
          course(id: 2, name: '单节', start: 7, end: 7),
        ],
        overrides: const [],
        section: 7,
        lunchAfterSection: 5,
        dinnerAfterSection: 9,
      );
      // 「之后」8–9 节 → 7–8 节；「单节」只占第 7 节，被删。
      expect(
        (plan.updatedCourses.single.startSection,
            plan.updatedCourses.single.endSection),
        (7, 8),
      );
      expect(plan.deletedCourses.map((c) => c.name), ['单节']);

      // 2026-09-07 是周一（开学第一周）：顺位后的「之后」在第 7 节上课，
      // 新第 7 节 = 原第 8 节 15:00–15:40；提前 10 分钟 → 14:50 提醒。
      const semester =
          Semester(name: '默认学期', startDate: '2026-09-07', totalWeeks: 20);
      final plans = buildDailyReminderPlan(
        date: DateTime(2026, 9, 7),
        semester: semester,
        courses: plan.updatedCourses,
        timeSlots: plan.newSlots,
        advanceMinutes: 10,
      );
      expect(plans.length, 1);
      expect(plans.single.course.name, '之后');
      expect(plans.single.courseStart, DateTime(2026, 9, 7, 15, 0));
      expect(plans.single.reminderTime, DateTime(2026, 9, 7, 14, 50));
      // 注意：时间 15:00 与删节前第 8 节碰巧相同，真正区分新旧作息的是
      // 节次口径——若错用旧作息，第 7 节是 14:00，提醒会变成 13:50；
      // 所以下面同时断言 courseStart 与 startSection。
      expect(plans.single.course.startSection, 7);
    });
  });
}
