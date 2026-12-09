import '../models/time_slot.dart';

/// WB_SPEC_278：改一节时间、同段后面的节自动顺延的纯规划逻辑。
///
/// 规划与落库分离：[planSlotCascade] 只算方案、不写库；校验不过时
/// [SlotCascadePlan.blockedReason] 非空（整单拦截，一行不写），
/// 脏数据时 [SlotCascadePlan.fallbackSingle] 为真（不级联、被改节
/// 走 updateSlot 单节原路）。

/// 当天分钟数上限 23:59（与 addSection 的 maxMinute 同口径）。
const int cascadeMaxMinute = 23 * 60 + 59; // 1439

/// "HH:mm" → 当天分钟数（非法返回 null），与 providers 的 _slotMin 同口径。
int? _cascadeMin(String s) {
  final m = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(s);
  if (m == null) return null;
  final h = int.parse(m.group(1)!);
  final min = int.parse(m.group(2)!);
  if (h > 23 || min > 59) return null;
  return h * 60 + min;
}

/// 当天分钟数 → "HH:mm"，与 providers 的 _slotHm 同口径。
String _cascadeHm(int minutes) =>
    '${(minutes ~/ 60).toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')}';

/// 一节顺延节的新旧时间（弹窗逐行展示用）。
class SlotCascadeShift {
  /// 顺延前的旧时间。
  final TimeSlot oldSlot;

  /// 顺延后的新时间（起止各加 Δ）。
  final TimeSlot newSlot;

  const SlotCascadeShift({required this.oldSlot, required this.newSlot});
}

/// 顺延方案：给确认弹窗与落库用（纯数据，不写库）。
class SlotCascadePlan {
  /// 被改节的新值（用户选出的起止）。
  final TimeSlot updatedSlot;

  /// 会动的顺延节（按 section 升序，旧时间 → 新时间）。
  final List<SlotCascadeShift> shifts;

  /// 非空 = 整单拦截（起止颠倒 / 越界 / 与下一段首节重叠），一行不写。
  final String? blockedReason;

  /// 为真 = 脏数据回退：不级联、不弹窗，被改节走 updateSlot 单节原路。
  final bool fallbackSingle;

  const SlotCascadePlan({
    required this.updatedSlot,
    required this.shifts,
    this.blockedReason,
    this.fallbackSingle = false,
  });

  /// 需要弹确认窗：未拦截、非回退、且有节要动。
  bool get needsConfirm =>
      blockedReason == null && !fallbackSingle && shifts.isNotEmpty;

  /// 单节保存：未拦截、且（回退、或无节可动）。
  bool get isSingleSave =>
      blockedReason == null && (fallbackSingle || shifts.isEmpty);

  /// 顺延节的新值（落库用，按 section 升序）。
  List<TimeSlot> get shiftedSlots =>
      [for (final s in shifts) s.newSlot];
}

/// 改一节时间、同段后面的节自动顺延的方案（纯函数，不写库）。
///
/// [slots] 为目标学期的当前作息（无落库记录时传默认作息展示值）；
/// [updated] 为被改节的新值；分段点按改动当时的 SegmentSettings 传。
/// 段划分：上午 1..午间点、下午 午间点+1..晚间点、晚上 晚间点+1..末节；
/// 顺延集合 = 同段内、section > 被改节的全部节次，各自加 Δ。
/// Δ = 新结束时间 − 原结束时间（分钟数）；Δ = 0 时不级联。
/// 分钟数按当天算，不支持跨午夜回绕（23:50 改到 00:10 算出 Δ = -1420，
/// 由起止颠倒或平移后开始 < 0 拦截）。
SlotCascadePlan planSlotCascade({
  required List<TimeSlot> slots,
  required int section,
  required TimeSlot updated,
  required int lunchAfterSection,
  required int dinnerAfterSection,
}) {
  final sorted = [...slots]..sort((a, b) => a.section.compareTo(b.section));
  final bySection = {for (final s in sorted) s.section: s};
  final original = bySection[section];
  if (original == null) {
    return SlotCascadePlan(
      updatedSlot: updated,
      shifts: const [],
      blockedReason: '第 $section 节不存在',
    );
  }
  final newStart = _cascadeMin(updated.startTime);
  final newEnd = _cascadeMin(updated.endTime);
  final oldEnd = _cascadeMin(original.endTime);
  // 被改节新起止或原结束非法：Δ 算不出，走单节原路。
  if (newStart == null || newEnd == null || oldEnd == null) {
    return SlotCascadePlan(
      updatedSlot: updated,
      shifts: const [],
      fallbackSingle: true,
    );
  }
  // 起止颠倒：整单拦截。
  if (newStart >= newEnd) {
    return SlotCascadePlan(
      updatedSlot: updated,
      shifts: const [],
      blockedReason: '开始时间须早于结束时间',
    );
  }
  final delta = newEnd - oldEnd;
  // Δ = 0：只改开始时间、结束不动，后面不动，不弹窗。
  if (delta == 0) {
    return SlotCascadePlan(updatedSlot: updated, shifts: const []);
  }
  // 段的起止：上午 1..午间点、下午 午间点+1..晚间点、晚上 晚间点+1..末节。
  final int segIndex;
  final int segStart;
  final int segEnd;
  if (section <= lunchAfterSection) {
    segIndex = 0;
    segStart = 1;
    segEnd = lunchAfterSection;
  } else if (section <= dinnerAfterSection) {
    segIndex = 1;
    segStart = lunchAfterSection + 1;
    segEnd = dinnerAfterSection;
  } else {
    segIndex = 2;
    segStart = dinnerAfterSection + 1;
    segEnd = sorted.isEmpty ? dinnerAfterSection : sorted.last.section;
  }
  // 顺延集合：同段内、被改节之后的所有节，按 section 升序。
  final candidates = sorted
      .where(
        (s) =>
            s.section > section &&
            s.section >= segStart &&
            s.section <= segEnd,
      )
      .toList();
  final shifts = <SlotCascadeShift>[];
  for (final s in candidates) {
    final start = _cascadeMin(s.startTime);
    final end = _cascadeMin(s.endTime);
    // 顺延节本身脏数据（非法或起止颠倒）：整条链不可信，走单节原路。
    if (start == null || end == null || start >= end) {
      return SlotCascadePlan(
        updatedSlot: updated,
        shifts: const [],
        fallbackSingle: true,
      );
    }
    final newS = start + delta;
    final newE = end + delta;
    // 23:59 闭区间边界：结束恰好等于 1439 允许通过；开始 < 0 或结束 > 1439 拦截。
    if (newS < 0 || newE > cascadeMaxMinute) {
      return SlotCascadePlan(
        updatedSlot: updated,
        shifts: const [],
        blockedReason:
            '顺延后第 ${s.section} 节超过当天 23:59（或早于 00:00），请改小一点',
      );
    }
    shifts.add(
      SlotCascadeShift(
        oldSlot: s,
        newSlot: s.copyWith(
          startTime: _cascadeHm(newS),
          endTime: _cascadeHm(newE),
        ),
      ),
    );
  }
  // 与下一段首节重叠：只拦与节次的重叠，不管带子时间。
  // 下一段首节 = 紧邻下一非空段的第一个节次（段顺序上午→下午→晚上）。
  if (segIndex < 2) {
    final nextFirst = _nextSegmentFirstSlot(
      sorted: sorted,
      segIndex: segIndex,
      lunchAfterSection: lunchAfterSection,
      dinnerAfterSection: dinnerAfterSection,
    );
    if (nextFirst != null) {
      final nextStart = _cascadeMin(nextFirst.startTime);
      if (nextStart != null) {
        // 段内末节平移后的新结束：有顺延节时取最后一条，否则取被改节新结束。
        final lastEnd = shifts.isNotEmpty
            ? _cascadeMin(shifts.last.newSlot.endTime)!
            : newEnd;
        if (lastEnd > nextStart) {
          return SlotCascadePlan(
            updatedSlot: updated,
            shifts: const [],
            blockedReason: '改后与第 ${nextFirst.section} 节时间重叠',
          );
        }
      }
      // 下一段首节开始时间本身非法时无法比对，跳过此项校验、不拦截。
    }
  }
  return SlotCascadePlan(updatedSlot: updated, shifts: shifts);
}

/// 紧邻下一非空段的第一个节次（按 section 最小）；其后无段含节次时返回 null。
TimeSlot? _nextSegmentFirstSlot({
  required List<TimeSlot> sorted,
  required int segIndex,
  required int lunchAfterSection,
  required int dinnerAfterSection,
}) {
  // 段顺序：0 上午 [1, 午间点]、1 下午 [午间点+1, 晚间点]、2 晚上 [晚间点+1, +∞)。
  final ranges = <(int, int)>[
    (1, lunchAfterSection),
    (lunchAfterSection + 1, dinnerAfterSection),
    (dinnerAfterSection + 1, 1 << 30),
  ];
  for (var i = segIndex + 1; i < ranges.length; i++) {
    final (start, end) = ranges[i];
    final inRange =
        sorted.where((s) => s.section >= start && s.section <= end).toList();
    if (inRange.isNotEmpty) return inRange.first;
  }
  return null;
}
