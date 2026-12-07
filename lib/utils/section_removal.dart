import '../models/course.dart';
import '../models/course_override.dart';
import '../models/time_slot.dart';

/// WB_SPEC_276 §1.2：删除第 N 节的顺位方案（纯函数，可单测）。
///
/// 顺位与删除分开算（规格边界 (b)）：
/// - 第 N+1 节及之后的课是「挪」到前一节（时间跟着走），不是被删；
/// - 只有整门课恰好只占第 N 节时才删课。
class SectionRemovalPlan {
  /// 删节后的完整作息（已重编号，N+1..M 节的时间前移一位）。
  final List<TimeSlot> newSlots;

  /// 节次被改动的课（copyWith 后的新值，调用方整行写回）。
  final List<Course> updatedCourses;

  /// 随删节一并删除的课（整门课只占第 N 节）。
  final List<Course> deletedCourses;

  /// 目标节次被改动的调课记录（copyWith 后的新值，调用方整行写回）。
  final List<CourseOverride> updatedOverrides;

  /// 随删节一并删除的调课记录（所属课程被删，或目标恰好只占第 N 节）。
  final List<CourseOverride> deletedOverrides;

  /// 删节后的午间分段点（见 [shiftSegmentsAfterRemoval]）。
  final int newLunchAfterSection;

  /// 删节后的晚间分段点（见 [shiftSegmentsAfterRemoval]）。
  final int newDinnerAfterSection;

  /// 往前挪一节的课数（startSection > N，时钟时间不变）。
  final int shiftedCourseCount;

  /// 跨被删节、少掉一节的课数（startSection <= N <= endSection 且非单节）。
  final int spanningCourseCount;

  const SectionRemovalPlan({
    required this.newSlots,
    required this.updatedCourses,
    required this.deletedCourses,
    required this.updatedOverrides,
    required this.deletedOverrides,
    required this.newLunchAfterSection,
    required this.newDinnerAfterSection,
    required this.shiftedCourseCount,
    required this.spanningCourseCount,
  });

  /// 是否有任何课程受影响（占 N 节或在其后）。
  bool get hasAffectedCourse =>
      updatedCourses.isNotEmpty || deletedCourses.isNotEmpty;
}

/// 删除第 N 节（N 从 1 计）时，算出作息、课程、调课、分段点的完整新值。
///
/// [slots] 须按 section 升序（M >= 5，调用方保证；M <= 4 时不删节）。
/// [courses] / [overrides] 为同一学期的全部记录。
/// 分段点按 [shiftSegmentsAfterRemoval] 同口径前移。
SectionRemovalPlan planSectionRemoval({
  required List<TimeSlot> slots,
  required List<Course> courses,
  required List<CourseOverride> overrides,
  required int section,
  required int lunchAfterSection,
  required int dinnerAfterSection,
}) {
  final sorted = [...slots]..sort((a, b) => a.section.compareTo(b.section));
  final n = section;
  // 作息：删掉第 N 节；N+1..M 节整体往前顺一位（时间跟着节次走）。
  final newSlots = <TimeSlot>[];
  for (final slot in sorted) {
    if (slot.section < n) {
      newSlots.add(slot);
    } else if (slot.section > n) {
      newSlots.add(slot.copyWith(section: slot.section - 1));
    }
    // slot.section == n：丢弃。
  }

  // 课程：顺位与删除分开算，先判「挪」、再判「删」、最后判「跨」。
  final updatedCourses = <Course>[];
  final deletedCourses = <Course>[];
  var shifted = 0;
  var spanning = 0;
  for (final c in courses) {
    if (c.endSection < n) continue; // 在被删节之前，不动。
    if (c.startSection > n) {
      // 在被删节之后：往前挪一节，时钟时间不变。
      updatedCourses.add(
        c.copyWith(startSection: c.startSection - 1, endSection: c.endSection - 1),
      );
      shifted++;
    } else if (c.startSection == n && c.endSection == n) {
      // 整门课只占被删节：无处可去，随删除一并删除。
      deletedCourses.add(c);
    } else {
      // 跨被删节：少掉 N 节那一节，其余保留；startSection == N 时仍从
      // 新第 N 节开始（时间是原第 N+1 节的时间），不是删课。
      updatedCourses.add(c.copyWith(endSection: c.endSection - 1));
      spanning++;
    }
  }

  // 调课：目标节次按同一四情形规则顺位；所属课程被删时一并删。
  final deletedCourseIds = {for (final c in deletedCourses) c.id};
  final updatedOverrides = <CourseOverride>[];
  final deletedOverrides = <CourseOverride>[];
  for (final o in overrides) {
    if (o.id != null && deletedCourseIds.contains(o.courseId)) {
      deletedOverrides.add(o);
      continue;
    }
    // 停课记录与无目标节次的记录没有节次可顺位，原样保留。
    final ts = o.targetStartSection;
    final te = o.targetEndSection;
    if (o.isCancellation || ts == null || te == null) continue;
    if (te < n) continue; // 目标在被删节之前，不动。
    if (ts > n) {
      updatedOverrides.add(
        o.copyWith(targetStartSection: ts - 1, targetEndSection: te - 1),
      );
    } else if (ts == n && te == n) {
      // 目标恰好只占被删节：调课无处可去，随删除一并删除。
      deletedOverrides.add(o);
    } else {
      updatedOverrides.add(o.copyWith(targetEndSection: te - 1));
    }
  }

  final segments = shiftSegmentsAfterRemoval(
    removedSection: n,
    lunchAfterSection: lunchAfterSection,
    dinnerAfterSection: dinnerAfterSection,
    newSectionCount: newSlots.length,
  );

  return SectionRemovalPlan(
    newSlots: newSlots,
    updatedCourses: updatedCourses,
    deletedCourses: deletedCourses,
    updatedOverrides: updatedOverrides,
    deletedOverrides: deletedOverrides,
    newLunchAfterSection: segments.lunch,
    newDinnerAfterSection: segments.dinner,
    shiftedCourseCount: shifted,
    spanningCourseCount: spanning,
  );
}

/// WB_SPEC_276 §1.4：分段点随删节自动前移。
///
/// - 删第 N 节时，若 N <= 分段点，分段点减 1（带子贴着同一条时间边界走）；
///   N > 分段点时分段点不动。
/// - 午间点下限 1；减完后分段点 >= 删后总节数时，钳到「删后总节数 - 1」。
/// - 钳完后若晚间点 <= 午间点（下午段被整段删空），晚间点抬到午间点 + 1；
///   若抬完越界（午间点已被钳到总节数 - 1），晚间点落回总节数 - 1、
///   午间点让一位，午间点 < 晚间点 <= 总节数 - 1 仍成立。
/// - 调用方保证删后至少剩 3 节（实际流程最少剩 4 节，见 planSectionRemoval）。
({int lunch, int dinner}) shiftSegmentsAfterRemoval({
  required int removedSection,
  required int lunchAfterSection,
  required int dinnerAfterSection,
  required int newSectionCount,
}) {
  assert(newSectionCount >= 3, '删节后至少剩 3 节（实际最少 4 节）');
  var lunch =
      removedSection <= lunchAfterSection ? lunchAfterSection - 1 : lunchAfterSection;
  var dinner = removedSection <= dinnerAfterSection
      ? dinnerAfterSection - 1
      : dinnerAfterSection;
  if (lunch < 1) lunch = 1;
  final maxPoint = newSectionCount - 1 < 1 ? 1 : newSectionCount - 1;
  if (lunch > maxPoint) lunch = maxPoint;
  if (dinner > maxPoint) dinner = maxPoint;
  if (dinner <= lunch) {
    dinner = lunch + 1;
    if (dinner > maxPoint) {
      // 午间点已被钳到 maxPoint，晚间点再抬就越界：晚间点落回
      // maxPoint、午间点让一位（最少 4 节，maxPoint >= 3，午间点 >= 2）。
      dinner = maxPoint;
      lunch = maxPoint - 1;
    }
  }
  return (lunch: lunch, dinner: dinner);
}
