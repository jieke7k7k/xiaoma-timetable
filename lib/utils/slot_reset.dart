import '../models/course.dart';
import '../models/course_override.dart';
import '../models/time_slot.dart';

/// WB_SPEC_277：按钟点把课程/调课对应回默认作息的纯逻辑。
///
/// 恢复默认作息时，课程节次按「当前作息里的钟点」查表映射到默认作息，
/// 绝不用节次号 +1/-1 硬编码偏移（g 设计评审 2026-12-08 强调）。

/// 在默认作息里找与 [slot] 起止钟点完全相同的节次号；找不到返回 null。
int? findDefaultSection(TimeSlot slot, List<TimeSlot> defaultSlots) {
  for (final d in defaultSlots) {
    if (d.startTime == slot.startTime && d.endTime == slot.endTime) {
      return d.section;
    }
  }
  return null;
}

/// 把 [startSection]–[endSection] 按当前作息钟点映射到默认作息。
///
/// 按端点各自查钟点：startSection 的起止钟点找对应默认节次 X'，
/// endSection 的起止钟点找对应默认节次 Y'；两端都找到且 X' <= Y'
/// 才返回映射后的 (start, end)。
/// 脏数据（起止非法、超出当前节数）、任一端找不到、或 X' > Y' 时
/// 返回 null（调用方保持原节次不变）。
({int start, int end})? remapSectionRange({
  required int startSection,
  required int endSection,
  required List<TimeSlot> currentSlots,
  required List<TimeSlot> defaultSlots,
}) {
  if (startSection < 1 || endSection < startSection) return null;
  final bySection = {for (final s in currentSlots) s.section: s};
  final startSlot = bySection[startSection];
  final endSlot = bySection[endSection];
  if (startSlot == null || endSlot == null) return null;
  final newStart = findDefaultSection(startSlot, defaultSlots);
  final newEnd = findDefaultSection(endSlot, defaultSlots);
  if (newStart == null || newEnd == null || newStart > newEnd) return null;
  return (start: newStart, end: newEnd);
}

/// 恢复后节次确实变化的一门课。
class ResetCourseChange {
  final Course course;
  final int newStartSection;
  final int newEndSection;

  const ResetCourseChange({
    required this.course,
    required this.newStartSection,
    required this.newEndSection,
  });
}

/// 恢复后目标节次确实变化的一条调课记录。
class ResetOverrideChange {
  final CourseOverride override;

  /// 所属课程名（弹窗展示用；查不到时为「调课记录」）。
  final String courseName;
  final int newTargetStartSection;
  final int newTargetEndSection;

  const ResetOverrideChange({
    required this.override,
    required this.courseName,
    required this.newTargetStartSection,
    required this.newTargetEndSection,
  });
}

/// 时间对不上默认作息、保持原节次的一条调课记录。
class ResetOverrideKept {
  final CourseOverride override;

  /// 所属课程名（弹窗展示用；查不到时为「调课记录」）。
  final String courseName;

  const ResetOverrideKept({
    required this.override,
    required this.courseName,
  });
}

/// 恢复默认作息的方案：给确认弹窗与落库用（纯数据，不写库）。
class SlotResetPlan {
  /// 该学期当前作息（无落库记录时为默认作息展示值）。
  final List<TimeSlot> currentSlots;

  /// 恢复目标作息（即默认作息）。
  final List<TimeSlot> defaultSlots;

  /// 当前作息与默认作息逐节钟点相同。
  final bool alreadyDefault;

  /// 节次确实会变化的课。
  final List<ResetCourseChange> changedCourses;

  /// 时间对不上默认作息、保持原节次的课。
  final List<Course> unmappedCourses;

  /// 目标节次确实会变化的调课记录。
  final List<ResetOverrideChange> changedOverrides;

  /// 时间对不上默认作息、保持原节次的调课记录。
  final List<ResetOverrideKept> unmappedOverrides;

  const SlotResetPlan({
    required this.currentSlots,
    required this.defaultSlots,
    required this.alreadyDefault,
    required this.changedCourses,
    required this.unmappedCourses,
    required this.changedOverrides,
    required this.unmappedOverrides,
  });

  bool get hasChanges =>
      changedCourses.isNotEmpty || changedOverrides.isNotEmpty;
}

/// 按钟点把课程/调课对应回默认作息的方案（纯函数，不写库）。
SlotResetPlan planSlotReset({
  required List<TimeSlot> currentSlots,
  required List<Course> courses,
  required List<CourseOverride> overrides,
  required List<TimeSlot> defaultSlots,
}) {
  // g 代码审查 2026-12-08：按 section 键值一一对应校验——逐项 every
  // 会在 currentSlots 含重复 section、缺另一节时误判为已是默认。
  final currentBySection = {for (final s in currentSlots) s.section: s};
  final alreadyDefault =
      currentBySection.length == defaultSlots.length &&
      defaultSlots.every((d) {
        final s = currentBySection[d.section];
        return s != null &&
            s.startTime == d.startTime &&
            s.endTime == d.endTime;
      });
  final changedCourses = <ResetCourseChange>[];
  final unmappedCourses = <Course>[];
  for (final c in courses) {
    final mapped = remapSectionRange(
      startSection: c.startSection,
      endSection: c.endSection,
      currentSlots: currentSlots,
      defaultSlots: defaultSlots,
    );
    if (mapped == null) {
      unmappedCourses.add(c);
    } else if (mapped.start != c.startSection ||
        mapped.end != c.endSection) {
      changedCourses.add(
        ResetCourseChange(
          course: c,
          newStartSection: mapped.start,
          newEndSection: mapped.end,
        ),
      );
    }
  }
  final names = <int, String>{
    for (final c in courses)
      if (c.id != null) c.id!: c.name,
  };
  final changedOverrides = <ResetOverrideChange>[];
  final unmappedOverrides = <ResetOverrideKept>[];
  for (final o in overrides) {
    // 停课记录没有目标节次，不动。
    if (o.targetStartSection == null || o.targetEndSection == null) {
      continue;
    }
    final mapped = remapSectionRange(
      startSection: o.targetStartSection!,
      endSection: o.targetEndSection!,
      currentSlots: currentSlots,
      defaultSlots: defaultSlots,
    );
    if (mapped == null) {
      unmappedOverrides.add(
        ResetOverrideKept(
          override: o,
          courseName: names[o.courseId] ?? '调课记录',
        ),
      );
    } else if (mapped.start != o.targetStartSection ||
        mapped.end != o.targetEndSection) {
      changedOverrides.add(
        ResetOverrideChange(
          override: o,
          courseName: names[o.courseId] ?? '调课记录',
          newTargetStartSection: mapped.start,
          newTargetEndSection: mapped.end,
        ),
      );
    }
  }
  return SlotResetPlan(
    currentSlots: currentSlots,
    defaultSlots: defaultSlots,
    alreadyDefault: alreadyDefault,
    changedCourses: changedCourses,
    unmappedCourses: unmappedCourses,
    changedOverrides: changedOverrides,
    unmappedOverrides: unmappedOverrides,
  );
}
