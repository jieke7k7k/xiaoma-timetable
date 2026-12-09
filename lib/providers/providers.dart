import 'dart:async';

import 'package:flutter/material.dart' show ThemeMode, debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqflite/sqflite.dart';

import '../database/dao.dart';
import '../database/db_helper.dart';
import '../models/course.dart';
import '../models/course_override.dart';
import '../models/menu_config.dart';
import '../models/note.dart';
import '../models/semester.dart';
import '../models/time_slot.dart';
import '../models/ui_settings.dart';
import '../services/notification_service.dart';
import '../services/ongoing_notice_service.dart';
import '../services/widget_service.dart';
import '../ui/grid_metrics.dart';
import '../utils/app_haptics.dart';
import '../utils/section_removal.dart';
import '../utils/slot_cascade.dart';
import '../utils/slot_reset.dart';
import '../utils/week_calc.dart';

/// 当前激活学期
class CurrentSemesterNotifier extends AsyncNotifier<Semester> {
  @override
  Future<Semester> build() async {
    final s = await Dao.instance.getCurrentSemester();
    if (s == null) {
      throw StateError('未找到当前学期，请尝试重启应用');
    }
    return s;
  }

  /// 收口学期更新唯一入口至 [SemestersNotifier.updateSemester]（C15），
  /// 保证学期列表、当前学期状态、浏览周钳制与通知/小组件联动完全一致。
  Future<void> updateSemester(Semester updated) =>
      ref.read(semestersProvider.notifier).updateSemester(updated);

  Future<void> reload() async {
    // C18：仅从错误态重试时切加载态；已有数据时静默刷新，保留旧数据不闪全屏转圈
    if (state.hasError) {
      state = const AsyncLoading();
    }
    state = await AsyncValue.guard(build);
  }

  /// 直接写入学期对象（不触发 AsyncLoading）。
  /// 供切换激活学期时使用：保证 value 全程非空，下游 Provider 无闪烁地重建。
  void setDirectly(Semester s) => state = AsyncData(s);
}

final currentSemesterProvider =
    AsyncNotifierProvider<CurrentSemesterNotifier, Semester>(
      CurrentSemesterNotifier.new,
    );

/// 数据变更后的统一联动（提醒重排 → 今日课程常驻通知 + 排链 → 桌面小组件）。
///
/// 课程增删改、单次调课、切换学期、编辑当前学期都走这一份——散落各写一遍
/// 迟早会漏挂某一项。各服务内部都已捕获异常，fire-and-forget 不阻塞 UI。
bool _refreshingDataChange = false;
bool _needsRefreshAgain = false;
Future<void>? _refreshDataChangeFuture;

/// 数据变更后的统一联动（提醒重排 → 今日课程常驻通知 + 排链 → 桌面小组件）。
///
/// 课程增删改、单次调课、切换学期、编辑当前学期、导入课表（F43 / F45①）
/// 全部走这一份统一串行入口——散落各写一遍迟早会漏挂或交错。
void notifyDataChanged() => unawaited(_refreshAfterDataChange());

void _notifyDataChanged() => notifyDataChanged();

/// 顺序有讲究（WB_SPEC_229 第 6.3 节，228 的 C5 教训；B29 单飞合并队列）：
/// `rescheduleAll()` 第一步是 `_plugin.cancelAll()`，会把课程常驻通知（id 1001）
/// 一起清掉。不仅单次调用内必须先 rescheduleAll 再 refresh，跨调用也不能并发交错——
/// 运行中收到新请求仅置 [_needsRefreshAgain]，本轮结束后按最新数据补跑一轮。
/// 小组件与通知互不相关，仍可并行触发。
Future<void> _refreshAfterDataChange() {
  if (_refreshingDataChange) {
    _needsRefreshAgain = true;
    return _refreshDataChangeFuture ?? Future.value();
  }
  _refreshingDataChange = true;
  final future = _drainRefreshAfterDataChange();
  _refreshDataChangeFuture = future;
  return future;
}

Future<void> _drainRefreshAfterDataChange() async {
  try {
    do {
      _needsRefreshAgain = false;
      unawaited(WidgetService.instance.refreshWidgets());
      try {
        await NotificationService.instance.rescheduleAll();
        await OngoingNoticeService.instance.refresh();
      } catch (e) {
        debugPrint('数据变更联动刷新失败：$e');
      }
    } while (_needsRefreshAgain);
  } finally {
    _refreshingDataChange = false;
    _refreshDataChangeFuture = null;
  }
}

/// 全部学期列表（学期管理页使用）
///
/// 切换激活学期的统一入口在 [SemestersNotifier.switchTo]：
/// 事务保证 isCurrent 唯一后，直接把新学期写入 currentSemesterProvider 的 state
/// （不走 AsyncLoading，避免周视图闪烁），下游 coursesProvider / todayWeekProvider
/// watch 到变化后自动重建，周视图、设置页无需手动刷新。
/// 后续通知提醒 / 桌面小组件 / 常驻通知栏的重排也应挂在这个入口（见 ARCHITECTURE.md）。
class SemestersNotifier extends AsyncNotifier<List<Semester>> {
  @override
  Future<List<Semester>> build() => Dao.instance.getAllSemesters();

  Future<void> reload() async {
    // C18：仅从错误态重试时切加载态；已有数据时静默刷新，保留旧数据不闪全屏转圈
    if (state.hasError) {
      state = const AsyncLoading();
    }
    state = await AsyncValue.guard(build);
  }

  /// 新建学期（默认不激活，建好后由用户手动切换）
  Future<int> addSemester(Semester s) async {
    final id = await Dao.instance.insertSemester(s);
    await reload();
    return id;
  }

  /// 编辑学期（名称 / 开学日期 / 总周数）
  ///
  /// [updated] 由学期表单返回，编辑模式下带原 id 与 isCurrent，落库按 id 更新同一行。
  /// 被编辑的正是当前学期时，除了刷库与刷列表还要同步内存：
  /// `setDirectly`（免 AsyncLoading，与导入页改开学日期同一写法）让 todayWeekProvider /
  /// 周视图 / 提醒计划立刻按新的开学日期与总周数工作；随后走与其它数据变更完全
  /// 一致的联动（提醒重排 + 常驻通知 + 小部件）。
  /// 非当前学期只改库 + 刷列表——它的字段不参与任何当前数据的计算。
  Future<void> updateSemester(Semester updated) async {
    await Dao.instance.updateSemester(updated);
    final isCurrent =
        ref.read(currentSemesterProvider).valueOrNull?.id == updated.id ||
            updated.isCurrent;
    if (isCurrent) {
      ref.read(currentSemesterProvider.notifier).setDirectly(updated);
    }
    await reload();
    if (!isCurrent) return;
    // 总周数被改小时，浏览周可能越界（PageView 页码越界会崩），先钳回来
    ref.read(displayWeekProvider.notifier).clampToTotalWeeks();
    _notifyDataChanged();
  }

  /// 切换激活学期：刷新下游所有 watch 当前学期的 Provider
  Future<void> switchTo(int semesterId) async {
    await Dao.instance.setCurrentSemester(semesterId);
    // 直接写入新 state 而非 reload()：保证 currentSemesterProvider.value 全程非空，
    // todayWeekProvider / coursesProvider watch 到变化后无闪烁地自动重建
    final target = await Dao.instance.getCurrentSemester();
    if (target != null) {
      ref.read(currentSemesterProvider.notifier).setDirectly(target);
      // 学期列表本身也要刷新 isCurrent 标记（state 此时必然有值，兜底走 reload）
      final list = state.value;
      if (list != null) {
        state = AsyncData([
          for (final s in list) s.copyWith(isCurrent: s.id == semesterId),
        ]);
      } else {
        await reload();
      }
    }
    // 浏览周重置为新学期的「本周」
    ref.read(displayWeekProvider.notifier).goToday();

    // 学期切换后重排提醒 / 刷新常驻通知 / 刷新小组件（与其它数据变更同一份口径）
    _notifyDataChanged();
  }

  /// 删除学期（级联删除课程与调课记录）。
  /// 当前激活学期不允许删除，由调用方（UI）先行拦截，这里再兜底校验。
  Future<void> deleteSemester(int id) async {
    final current = await Dao.instance.getCurrentSemester();
    if (current?.id == id) {
      throw Exception('不能删除当前正在使用的学期');
    }
    await Dao.instance.deleteSemester(id);
    await reload();
  }
}

final semestersProvider =
    AsyncNotifierProvider<SemestersNotifier, List<Semester>>(
      SemestersNotifier.new,
    );

/// 节次时间表
///
/// 2.0.0 复审 C3：作息时间直接决定桌面小部件每行开头的「上课时间」，所以
/// [updateSlot] / [addSection] / [removeLastSection] / [applyPresetBigSections]
/// 四个改动作息的方法末尾统一挂一次联动刷新。放在 provider 层而不是每个页面
/// 各补一遍——改作息的入口有三个（作息设置页、导入校准、一键套用），漏一处就会
/// 出现「页面上是新时间、桌面还是旧时间」这类对不上的反馈。
/// 2.16.1（C8）：改为统一走 [_notifyDataChanged]，同步重排上课提醒、重建
/// 常驻通知与闹钟链，并并行刷新桌面小组件。
class TimeSlotsNotifier extends AsyncNotifier<List<TimeSlot>> {
  /// WB_SPEC_275：一个课表一个作息。build 依赖当前学期，切学期时自动重读。
  /// 该学期还没存过作息时返回默认作息展示（不静默写库）；第一次改动作息时
  /// 由改动方法先把整份默认作息落库（见 [_materializeIfEmpty]），避免只写
  /// 一节后其余节次丢失。
  @override
  Future<List<TimeSlot>> build() async {
    final semester = await ref.watch(currentSemesterProvider.future);
    final stored =
        await Dao.instance.getTimeSlots(semesterId: semester.id!);
    if (stored.isNotEmpty) return stored;
    return defaultTimeSlots;
  }

  /// 当前学期的 id（读不到时返回 null，调用方直接返回不写库）。
  int? _currentSemesterId() =>
      ref.read(currentSemesterProvider).valueOrNull?.id;

  /// 若该学期库里还没有作息，先把当前内存里的作息（默认兜底）整份落库，
  /// 再做单节修改；避免只写一节后该学期只剩一节、其余节次丢失。
  Future<void> _materializeIfEmpty(
    int semesterId,
    List<TimeSlot> list,
  ) async {
    final stored = await Dao.instance.getTimeSlots(semesterId: semesterId);
    if (stored.isNotEmpty) return;
    await Dao.instance.runInTransaction((txn) async {
      for (final slot in list) {
        await Dao.instance.updateTimeSlot(slot, semesterId: semesterId, txn: txn);
      }
    });
  }

  Future<void> updateSlot(TimeSlot slot, {int? semesterId}) async {
    // L3（DeepSeek 264 复审）：数据加载失败时 state.value 为空，await future 会
    // 把原始异常抛给 UI（未捕获）；此时直接返回，错误页/重试是恢复路径。
    if (state.hasError) return;

    final target = semesterId ?? _currentSemesterId();
    if (target == null) return;
    final isCurrent = target == _currentSemesterId();
    final list = state.value ?? await future;
    // g 274/275 第一轮 BLOCK：目标不是当前学期时，list 是当前学期的作息，
    // 不能把它写进空的目标学期；此时用默认作息当落库底本。
    await _materializeIfEmpty(target, isCurrent ? list : defaultTimeSlots);
    await Dao.instance.updateTimeSlot(slot, semesterId: target);
    // 目标不是当前学期时只写库，不动本 provider 的 state（它存的是当前学期的）。
    if (!isCurrent) return;
    // 已有节次替换、没有的新增（导入校准扩出的新节次靠这条进状态）
    state = AsyncData(
      [
        for (final s in list) s.section == slot.section ? slot : s,
        if (!list.any((s) => s.section == slot.section)) slot,
      ]..sort((a, b) => a.section.compareTo(b.section)),
    );
    // 作息变了 → 统一联动：重排提醒 + 重建常驻通知并排链 + 刷新小组件（见类注释）
    _notifyDataChanged();
  }

  /// 批量更新/新增节次（F43）：单个事务内写完并一次性更新内存状态，
  /// 避免导入校准时循环调 [updateSlot] 触发十余次并发通知重排。
  Future<void> updateSlotsBatch(
    List<TimeSlot> slots, {
    bool notify = true,
    int? semesterId,
  }) async {
    if (state.hasError || slots.isEmpty) return;

    final target = semesterId ?? _currentSemesterId();
    if (target == null) return;
    final isCurrent = target == _currentSemesterId();
    final list = state.value ?? await future;
    // 同上：非当前学期目标用默认作息当落库底本，不写当前学期的作息。
    await _materializeIfEmpty(target, isCurrent ? list : defaultTimeSlots);
    await Dao.instance.runInTransaction((txn) async {
      for (final slot in slots) {
        await Dao.instance.updateTimeSlot(slot, semesterId: target, txn: txn);
      }
    });
    // 目标不是当前学期时只写库，不动本 provider 的 state。
    if (!isCurrent) return;
    final bySection = <int, TimeSlot>{
      for (final s in list) s.section: s,
      for (final s in slots) s.section: s,
    };
    final nextList = bySection.values.toList()
      ..sort((a, b) => a.section.compareTo(b.section));
    state = AsyncData(nextList);
    if (notify) {
      // 作息变了 → 统一联动：重排提醒 + 重建常驻通知并排链 + 刷新小组件（见类注释）
      _notifyDataChanged();
    }
  }

  /// WB_SPEC_278 §1：改一节时间、同段后面的节自动顺延——改前预演（只读，不写库）。
  ///
  /// 校验与预演在写库之前：拦截时目标学期 time_slots 表一行不写。
  /// 返回 null 表示 provider 不可用（state.hasError / 无学期），调用方按现状单节保存。
  Future<SlotCascadePlan?> previewSlotCascade({
    required int section,
    required TimeSlot updated,
    int? semesterId,
  }) async {
    if (state.hasError) return null;
    final target = semesterId ?? _currentSemesterId();
    if (target == null) return null;
    final isCurrent = target == _currentSemesterId();
    final slots = isCurrent
        ? (state.value ?? await future)
        : await Dao.instance.getTimeSlotsOrDefault(semesterId: target);
    final seg = await ref.read(segmentSettingsProvider.future);
    return planSlotCascade(
      slots: slots,
      section: section,
      updated: updated,
      lunchAfterSection: seg.lunchAfterSection,
      dinnerAfterSection: seg.dinnerAfterSection,
    );
  }

  /// WB_SPEC_278 §1：执行顺延（确认后的落库）。
  ///
  /// 确认后、事务前重读最新作息与分段点再算一次方案并重校验，以重算结果
  /// 为准写库；重算后被拦截时同样一行不写，返回带 blockedReason 的方案。
  /// 单节保存（Δ = 0 / 段内最后一节 / 脏数据回退）走 updateSlot 原路。
  /// 级联时物化与写库在同一个事务里：目标学期无作息时先落库底本，再写
  /// 被改节 + 全部顺延节；任一步抛错整体回滚。目标不是当前学期时只写库、
  /// 不动本 provider 的 state（与 updateSlotsBatch 同口径）。
  Future<SlotCascadePlan?> applySlotCascade({
    required int section,
    required TimeSlot updated,
    int? semesterId,
  }) async {
    if (state.hasError) return null;
    final target = semesterId ?? _currentSemesterId();
    if (target == null) return null;
    final isCurrent = target == _currentSemesterId();
    final list = isCurrent
        ? (state.value ?? await future)
        : await Dao.instance.getTimeSlotsOrDefault(semesterId: target);
    final seg = await ref.read(segmentSettingsProvider.future);
    final plan = planSlotCascade(
      slots: list,
      section: section,
      updated: updated,
      lunchAfterSection: seg.lunchAfterSection,
      dinnerAfterSection: seg.dinnerAfterSection,
    );
    if (plan.blockedReason != null) return plan;
    if (plan.isSingleSave) {
      await updateSlot(updated, semesterId: target);
      return plan;
    }
    final stored = await Dao.instance.getTimeSlots(semesterId: target);
    final needsMaterialize = stored.isEmpty;
    final base = isCurrent ? list : defaultTimeSlots;
    await Dao.instance.runInTransaction((txn) async {
      if (needsMaterialize) {
        for (final s in base) {
          await Dao.instance.updateTimeSlot(s, semesterId: target, txn: txn);
        }
      }
      await Dao.instance.updateTimeSlot(updated, semesterId: target, txn: txn);
      for (final s in plan.shiftedSlots) {
        await Dao.instance.updateTimeSlot(s, semesterId: target, txn: txn);
      }
    });
    // 目标不是当前学期时只写库，不动本 provider 的 state。
    if (!isCurrent) return plan;
    final bySection = <int, TimeSlot>{
      for (final s in list) s.section: s,
      updated.section: updated,
      for (final s in plan.shiftedSlots) s.section: s,
    };
    final nextList = bySection.values.toList()
      ..sort((a, b) => a.section.compareTo(b.section));
    state = AsyncData(nextList);
    // 作息变了 → 统一联动（见类注释）
    _notifyDataChanged();
    return plan;
  }

  /// 增加一节（末尾追加）：开始 = 上一节结束 + 10 分钟课间，时长沿用上一节；
  /// 一节都没有时从第 1 节 08:00-08:40 起步。总节数上限 20，起止不超过 23:59。
  ///
  /// WB_SPEC_276 §3.1：[semesterId] 指定目标学期时（统一管理页编非当前
  /// 学期），只写该学期库、不动本 provider 的 state。
  Future<void> addSection({int? semesterId}) async {
    // L3（DeepSeek 264 复审）：数据加载失败时 state.value 为空，await future 会
    // 把原始异常抛给 UI（未捕获）；此时直接返回，错误页/重试是恢复路径。
    if (state.hasError) return;

    final target = semesterId ?? _currentSemesterId();
    if (target == null) return;
    final isCurrent = target == _currentSemesterId();
    final list = [
      ...(isCurrent
          ? (state.value ?? await future)
          : await Dao.instance.getTimeSlotsOrDefault(semesterId: target)),
    ]..sort((a, b) => a.section.compareTo(b.section));
    if (list.length >= 20) return;
    final TimeSlot next;
    if (list.isEmpty) {
      next = const TimeSlot(section: 1, startTime: '08:00', endTime: '08:40');
    } else {
      final last = list.last;
      final lastStart = _slotMin(last.startTime) ?? 8 * 60;
      final lastEnd = _slotMin(last.endTime) ?? lastStart + 40;
      final duration = lastEnd - lastStart > 0 ? lastEnd - lastStart : 40;
      const maxMinute = 23 * 60 + 59; // 1439（当天 23:59，不超过 24:00）
      final start = lastEnd + 10;
      // 已无法在当天 23:59 前继续追加有效节次时直接拦截
      if (start >= maxMinute) return;
      final end = (start + duration).clamp(start + 1, maxMinute);
      next = TimeSlot(
        section: last.section + 1,
        startTime: _slotHm(start),
        endTime: _slotHm(end),
      );
    }
    await _materializeIfEmpty(target, list);
    await Dao.instance.updateTimeSlot(next, semesterId: target);
    // 目标不是当前学期时只写库，不动本 provider 的 state。
    if (!isCurrent) return;
    state = AsyncData([...list, next]);
    // 作息变了 → 统一联动（见类注释）
    _notifyDataChanged();
  }

  /// 将午间/晚间分段点钳制回当前总节数范围内（B31 + B32 共用）。
  /// 走 .future 确保加载完成后再钳制，且外层 try/catch 不因分段读取异常中断主流程。
  Future<void> _clampSegmentsToSectionCount(int sectionCount) async {
    if (sectionCount <= 0) return;
    try {
      final seg = await ref.read(segmentSettingsProvider.future);
      final maxLunch = sectionCount - 2 < 1 ? 1 : sectionCount - 2;
      if (seg.lunchAfterSection > maxLunch) {
        await ref
            .read(segmentSettingsProvider.notifier)
            .setLunchAfterSection(maxLunch);
      }
      if (seg.dinnerAfterSection > sectionCount) {
        await ref
            .read(segmentSettingsProvider.notifier)
            .setDinnerAfterSection(sectionCount);
      }
    } catch (_) {
      // 分段设置加载失败时不阻断作息变更与后续通知联动
    }
  }

  /// 减少一节（删除最后一节），并把午间/晚间分段点钳回新范围。总节数下限 4。
  Future<void> removeLastSection() async {
    // L3（DeepSeek 264 复审）：数据加载失败时 state.value 为空，await future 会
    // 把原始异常抛给 UI（未捕获）；此时直接返回，错误页/重试是恢复路径。
    if (state.hasError) return;

    final list = [...(state.value ?? await future)]
      ..sort((a, b) => a.section.compareTo(b.section));
    if (list.length <= 4) return;
    final semesterId = _currentSemesterId();
    if (semesterId == null) return;
    await _materializeIfEmpty(semesterId, list);
    await Dao.instance.deleteTimeSlot(
      list.last.section,
      semesterId: semesterId,
    );
    final rest = list.sublist(0, list.length - 1);
    state = AsyncData(rest);
    await _clampSegmentsToSectionCount(rest.length);
    // 作息变了 → 统一联动（见类注释）
    _notifyDataChanged();
  }

  /// WB_SPEC_276 §1：删除第 N 节（任意一节），后面的节与课程自动往前顺一位。
  ///
  /// 删前预览（供 UI 弹窗点名用）：只读库、不写库；节次非法或总节数 <= 4
  /// 时返回 null（调用方直接不删）。
  Future<SectionRemovalPlan?> previewRemoveSection(
    int section, {
    int? semesterId,
  }) async {
    final target = semesterId ?? _currentSemesterId();
    if (target == null) return null;
    return _loadRemovalPlan(section, target);
  }

  Future<SectionRemovalPlan?> _loadRemovalPlan(
    int section,
    int semesterId,
  ) async {
    final slots =
        await Dao.instance.getTimeSlotsOrDefault(semesterId: semesterId);
    if (section < 1 || section > slots.length || slots.length <= 4) {
      return null;
    }
    final courses = await Dao.instance.getCoursesBySemester(semesterId);
    final overrides = await Dao.instance.getOverridesBySemester(semesterId);
    final seg = await ref.read(segmentSettingsProvider.future);
    return planSectionRemoval(
      slots: slots,
      courses: courses,
      overrides: overrides,
      section: section,
      lunchAfterSection: seg.lunchAfterSection,
      dinnerAfterSection: seg.dinnerAfterSection,
    );
  }

  /// WB_SPEC_276 §1：执行删第 N 节（[previewRemoveSection] 确认后的落库）。
  ///
  /// 作息 + 课程 + 调课包在同一个事务里（任一步失败整体回滚）；
  /// 作息整份重写（先删后写），无需先 materialize 默认作息——事务内
  /// 要么整份新作息落库、要么一行不动，不会出现「删完只剩被改过的几节」。
  /// 成功后走现有联动（提醒重排、常驻通知、小组件刷新）。
  /// 返回删除方案（供调用方提示），非法节次或总节数 <= 4 时返回 null。
  Future<SectionRemovalPlan?> removeSectionAt(
    int section, {
    int? semesterId,
  }) async {
    // L3（DeepSeek 264 复审）：数据加载失败时 state.value 为空，await future 会
    // 把原始异常抛给 UI（未捕获）；此时直接返回，错误页/重试是恢复路径。
    if (state.hasError) return null;

    final target = semesterId ?? _currentSemesterId();
    if (target == null) return null;
    final isCurrent = target == _currentSemesterId();
    final plan = await _loadRemovalPlan(section, target);
    if (plan == null) return null;

    await Dao.instance.runInTransaction((txn) async {
      await Dao.instance.deleteAllTimeSlots(semesterId: target, txn: txn);
      for (final slot in plan.newSlots) {
        await Dao.instance.updateTimeSlot(slot, semesterId: target, txn: txn);
      }
      for (final c in plan.updatedCourses) {
        await Dao.instance.updateCourse(c, txn: txn);
      }
      for (final c in plan.deletedCourses) {
        await Dao.instance.deleteCourse(c.id!, txn: txn);
      }
      for (final o in plan.updatedOverrides) {
        await Dao.instance.updateOverride(o, txn: txn);
      }
      for (final o in plan.deletedOverrides) {
        await Dao.instance.deleteOverride(o.id!, txn: txn);
      }
    });
    // 分段点只在删当前学期的节时前移：分段设置是全局的，改别学期的节
    // 不应动当前学期的带子。
    // 顺序：先更新 state 再移分段点——分段点变动会触发页面重建，
    // 必须让重建时看到的已经是删节后的作息（否则已滑走的 Dismissible
    // 还在树里会抛错）。
    if (isCurrent) {
      state = AsyncData(plan.newSlots);
      await _applySegmentShift(plan);
      // 课程与调课被改动，两个 provider 的 state 已过期，重读。
      // 删节本身已落库：重读失败只影响页面刷新，不应误报「删除失败」。
      try {
        await ref.read(coursesProvider.notifier).reload();
        await ref.read(courseOverridesProvider.notifier).reload();
      } catch (_) {
        // 下次打开页面时会重读，忽略本次刷新失败。
      }
    }
    // 作息变了 → 统一联动（见类注释）；只在当前学期时联动——
    // 改别学期的作息不影响当前学期的提醒、常驻通知与小组件。
    if (isCurrent) _notifyDataChanged();
    return plan;
  }

  /// WB_SPEC_276 §1.4：删节后分段点前移的落库。
  ///
  /// 先写午间点再写晚间点：新午间点 <= 旧午间点 <= 旧晚间点 - 1，不会被
  /// 旧晚间点钳住；新晚间点 >= 新午间点 + 1（plan 已保证），写晚间点时
  /// 不被新午间点钳住。写失败不阻断删节主流程（与 removeLastSection 的
  /// 钳制同口径）。
  Future<void> _applySegmentShift(SectionRemovalPlan plan) async {
    try {
      final seg = await ref.read(segmentSettingsProvider.future);
      if (plan.newLunchAfterSection != seg.lunchAfterSection) {
        await ref
            .read(segmentSettingsProvider.notifier)
            .setLunchAfterSection(plan.newLunchAfterSection);
      }
      if (plan.newDinnerAfterSection != seg.dinnerAfterSection) {
        await ref
            .read(segmentSettingsProvider.notifier)
            .setDinnerAfterSection(plan.newDinnerAfterSection);
      }
    } catch (_) {
      // 分段设置写失败时不阻断删节与后续通知联动
    }
  }

  /// WB_SPEC_276 §3.2：把源学期 A 的整份作息覆到目标学期 B（套用）。
  ///
  /// 源学期无落库作息时套用整份默认作息（先落库到 B，不只写引用）。
  /// 目标是当前学期时同步刷新本 provider 的 state；只写库不动课程，
  /// 超出新作息节数的课保留记录（周视图不显示时间、提醒不触发，见 §3.2）。
  Future<void> applySlotsFromSemester({
    required int sourceSemesterId,
    required int targetSemesterId,
  }) async {
    // 作息数据加载失败时不能静默返回：调用方会提示「已套用」，实际没写库。
    if (state.hasError) {
      throw StateError('套用作息失败：作息数据加载失败');
    }

    final sourceSlots = [
      ...await Dao.instance
          .getTimeSlotsOrDefault(semesterId: sourceSemesterId),
    ];
    if (sourceSlots.isEmpty) return;
    await Dao.instance.runInTransaction((txn) async {
      await Dao.instance.deleteAllTimeSlots(
        semesterId: targetSemesterId,
        txn: txn,
      );
      for (final slot in sourceSlots) {
        await Dao.instance.updateTimeSlot(
          slot,
          semesterId: targetSemesterId,
          txn: txn,
        );
      }
    });
    if (targetSemesterId == _currentSemesterId()) {
      state = AsyncData([...sourceSlots]);
    }
    // 作息变了 → 统一联动（见类注释）；目标不是当前学期时不联动。
    if (targetSemesterId == _currentSemesterId()) _notifyDataChanged();
  }

  /// WB_SPEC_277：恢复默认作息的预览（供 UI 弹窗点名用）：只读库、不写库。
  ///
  /// 方案按钟点把课程/调课对应回默认作息（见 [planSlotReset]），
  /// 绝不用节次号 +1/-1 硬编码偏移（g 设计评审 2026-12-08 强调）。
  Future<SlotResetPlan> previewSlotsReset({required int semesterId}) async {
    final slots =
        await Dao.instance.getTimeSlotsOrDefault(semesterId: semesterId);
    final courses = await Dao.instance.getCoursesBySemester(semesterId);
    final overrides = await Dao.instance.getOverridesBySemester(semesterId);
    return planSlotReset(
      currentSlots: slots,
      courses: courses,
      overrides: overrides,
      defaultSlots: defaultTimeSlots,
    );
  }

  /// WB_SPEC_277：把单个学期的作息恢复为浙师大默认。
  ///
  /// 清掉该学期的已存作息行（之后读作息回落到 [defaultTimeSlots]，
  /// 与本 provider 的 build 同口径），课程与调课按当前作息里的钟点
  /// 对应回默认作息的节次——只清作息、不动课程节次会让课错位
  /// （截图现场：晚上第一节 18:00–18:40 被删后，晚上的课在 10–11 节、
  /// 18:50–20:20，重置后 10–11 节是 18:00–19:30，必须按钟点映回 11–12 节）。
  /// 时间对不上默认作息的课/调课保持原节次（见 [planSlotReset]）。
  /// 分段点是全局设置：目标是当前学期时一并把午间/晚间分段点恢复到
  /// 默认 5/9——否则 13 节默认作息会按旧分段点切带子（删第 9 节后
  /// 晚间点剩 8，第 9 节 16:30 会被算进晚间，重置看起来像没生效）。
  /// 目标是当前学期时同步刷新 state 并走统一联动；目标不是当前学期时
  /// 只写库（与 [applySlotsFromSemester] 同口径）。
  Future<void> resetSlotsToDefault({required int semesterId}) async {
    // L3（DeepSeek 264 复审）同口径：数据加载失败时直接返回，不写库。
    if (state.hasError) return;
    final plan = await previewSlotsReset(semesterId: semesterId);
    await _applySlotResetPlan(semesterId: semesterId, plan: plan);
    if (semesterId != _currentSemesterId()) return;
    state = AsyncData([...defaultTimeSlots]);
    await _resetSegmentsToDefault();
    // 课程与调课被改动，两个 provider 的 state 已过期，重读
    // （与 removeSectionAt 同口径）。
    await _reloadCoursesAndOverrides();
    // 作息变了 → 统一联动（见类注释）。
    _notifyDataChanged();
  }

  /// 落库一份重置方案：清作息行 + 按钟点映射改写课程/调课节次。
  /// 未传 [txn] 时自建事务；传了则并入调用方的事务。
  Future<void> _applySlotResetPlan({
    required int semesterId,
    required SlotResetPlan plan,
    DatabaseExecutor? txn,
  }) async {
    Future<void> write(DatabaseExecutor exec) async {
      await Dao.instance.deleteAllTimeSlots(
        semesterId: semesterId,
        txn: exec,
      );
      for (final ch in plan.changedCourses) {
        await Dao.instance.updateCourse(
          ch.course.copyWith(
            startSection: ch.newStartSection,
            endSection: ch.newEndSection,
          ),
          txn: exec,
        );
      }
      for (final ch in plan.changedOverrides) {
        await Dao.instance.updateOverride(
          ch.override.copyWith(
            targetStartSection: ch.newTargetStartSection,
            targetEndSection: ch.newTargetEndSection,
          ),
          txn: exec,
        );
      }
    }

    if (txn != null) {
      await write(txn);
      return;
    }
    await Dao.instance.runInTransaction(write);
  }

  /// 课程与调课 provider 重读（删节/重置后 state 过期时用）。
  /// 重读失败只影响页面刷新，不阻断主流程。
  Future<void> _reloadCoursesAndOverrides() async {
    try {
      await ref.read(coursesProvider.notifier).reload();
      await ref.read(courseOverridesProvider.notifier).reload();
    } catch (_) {
      // 下次打开页面时会重读，忽略本次刷新失败。
    }
  }

  /// 分段点恢复默认（午间 5 / 晚间 9），与当前值相同的不重复写库。
  /// 先写午间再写晚间（与 [_applySegmentShift] 同顺序，避免钳制互卡）。
  /// 写失败不阻断作息重置主流程。
  Future<void> _resetSegmentsToDefault() async {
    try {
      final seg = await ref.read(segmentSettingsProvider.future);
      if (seg.lunchAfterSection != 5) {
        await ref
            .read(segmentSettingsProvider.notifier)
            .setLunchAfterSection(5);
      }
      if (seg.dinnerAfterSection != 9) {
        await ref
            .read(segmentSettingsProvider.notifier)
            .setDinnerAfterSection(9);
      }
    } catch (_) {
      // 分段设置写失败时不阻断作息重置与后续通知联动
    }
  }

  /// 一键套用常用大节时间（1-2 节 09:40-12:00，3-4 节 14:00-16:20）
  /// 事务内同步顺延第 5 节之后的冲突节次（超出 23:59 的节次自动清理），消除时间倒置。
  Future<void> applyPresetBigSections() async {
    // L3（DeepSeek 264 复审）：数据加载失败时 state.value 为空，await future 会
    // 把原始异常抛给 UI（未捕获）；此时直接返回，错误页/重试是恢复路径。
    if (state.hasError) return;

    const preset = {
      1: ('09:40', '10:40'),
      2: ('10:40', '12:00'),
      3: ('14:00', '15:10'),
      4: ('15:10', '16:20'),
    };
    const maxMinute = 23 * 60 + 59; // 1439（23:59）
    final current = [...(state.value ?? await future)]
      ..sort((a, b) => a.section.compareTo(b.section));

    final semesterId = _currentSemesterId();
    if (semesterId == null) return;
    await _materializeIfEmpty(semesterId, current);
    await Dao.instance.runInTransaction((txn) async {
      for (final entry in preset.entries) {
        await Dao.instance.updateTimeSlot(
          TimeSlot(
            section: entry.key,
            startTime: entry.value.$1,
            endTime: entry.value.$2,
          ),
          semesterId: semesterId,
          txn: txn,
        );
      }
      var prevEnd = _slotMin(preset[4]!.$2)!; // 第 4 节结束 16:20
      for (final slot in current) {
        if (slot.section <= 4) continue;
        final origStart = _slotMin(slot.startTime);
        final origEnd = _slotMin(slot.endTime);
        final duration = (origStart != null &&
                origEnd != null &&
                origEnd > origStart)
            ? origEnd - origStart
            : 40;
        if (origStart != null &&
            origEnd != null &&
            origStart >= prevEnd &&
            origEnd > origStart &&
            origEnd <= maxMinute) {
          prevEnd = origEnd;
          continue;
        }
        final shiftedStart = prevEnd + 10;
        if (shiftedStart >= maxMinute) {
          await Dao.instance.deleteTimeSlot(
            slot.section,
            semesterId: semesterId,
            txn: txn,
          );
          continue;
        }
        final shiftedEnd =
            (shiftedStart + duration).clamp(shiftedStart + 1, maxMinute);
        await Dao.instance.updateTimeSlot(
          slot.copyWith(
            startTime: _slotHm(shiftedStart),
            endTime: _slotHm(shiftedEnd),
          ),
          semesterId: semesterId,
          txn: txn,
        );
        prevEnd = shiftedEnd;
      }
    });
    await reload();
    final remainingCount = state.valueOrNull?.length ?? 0;
    await _clampSegmentsToSectionCount(remainingCount);
    // 作息变了 → 统一联动（见类注释）
    _notifyDataChanged();
  }

  Future<void> reload() async {
    // C18：仅从错误态重试时切加载态；已有数据时静默刷新，保留旧数据不闪全屏转圈
    if (state.hasError) {
      state = const AsyncLoading();
    }
    state = await AsyncValue.guard(build);
  }
}

/// "HH:mm" → 当天分钟数（非法返回 null），供节次增减推算时间用
int? _slotMin(String s) {
  final m = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(s);
  if (m == null) return null;
  final h = int.parse(m.group(1)!);
  final min = int.parse(m.group(2)!);
  if (h > 23 || min > 59) return null;
  return h * 60 + min;
}

/// 当天分钟数 → "HH:mm"
String _slotHm(int minutes) =>
    '${(minutes ~/ 60).toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')}';

final timeSlotsProvider =
    AsyncNotifierProvider<TimeSlotsNotifier, List<TimeSlot>>(
      TimeSlotsNotifier.new,
    );

/// 当前学期下的全部课程（含增删改）
class CoursesNotifier extends AsyncNotifier<List<Course>> {
  @override
  Future<List<Course>> build() async {
    final semester = await ref.watch(currentSemesterProvider.future);
    return Dao.instance.getCoursesBySemester(semester.id!);
  }

  Future<int> addCourse(Course course) async {
    final semester = await ref.read(currentSemesterProvider.future);
    final id = await Dao.instance.insertCourse(
      course.copyWith(semesterId: semester.id!),
    );
    await reload();
    // 新增课程后重排提醒、重建常驻通知并重排闹钟链、刷新桌面小组件
    _notifyDataChanged();
    return id;
  }

  Future<void> updateCourse(Course course) async {
    await Dao.instance.updateCourse(course);
    await reload();
    // 改课时间/教室后重排提醒、重建常驻通知并重排闹钟链、刷新桌面小组件
    _notifyDataChanged();
  }

  /// 多时段一起保存（WB_SPEC_231 第 10.4 节）：当前时段 + 兄弟时段的共享字段
  /// 在**一个事务**里写完，成功后只刷新一次列表，再走一次与单条更新相同的联动
  /// （重排提醒 → 重建常驻通知并重排闹钟链 → 刷新桌面小部件）。
  /// 循环里不触发任何 provider 刷新，避免 N 次重建课表。
  ///
  /// 返回实际写进库的总行数（当前时段 + 兄弟时段）；调用方据此核对同步是否写全
  /// （Kimi 复审 Bug 2 / 优化 3：个别兄弟行在编辑期间被删时 update 只影响 0 行，
  /// 不抛错，靠返回值才能发现）。
  Future<int> updateCourseWithSiblings(
    Course current,
    List<Course> siblings,
  ) async {
    final written =
        await Dao.instance.updateCourseWithSiblings(current, siblings);
    final expected = siblings.length + 1;
    if (written < expected) {
      debugPrint('多时段同步：期望写 $expected 行，实际写了 $written 行');
    }
    await reload();
    _notifyDataChanged();
    return written;
  }

  Future<void> deleteCourse(int id) async {
    await Dao.instance.deleteCourse(id);
    await reload();
    // 删课后重排提醒、重建常驻通知并重排闹钟链、刷新桌面小组件
    _notifyDataChanged();
  }

  Future<void> reload() async {
    // C18：仅从错误态重试时切加载态；已有数据时静默刷新，保留旧数据不闪全屏转圈
    if (state.hasError) {
      state = const AsyncLoading();
    }
    state = await AsyncValue.guard(build);
  }
}

final coursesProvider = AsyncNotifierProvider<CoursesNotifier, List<Course>>(
  CoursesNotifier.new,
);

/// 当前学期的全部单次调课记录（阶段五·节假日调课）
///
/// watch 当前学期，切学期自动联动。增删调课后除刷新本 provider 外，
/// 还要触发与课程增删改相同的三处联动（提醒重排 / 常驻通知 / 小组件），
/// 因为调课会改变未来 7 天的提醒计划与今日课程文案。
class CourseOverridesNotifier extends AsyncNotifier<List<CourseOverride>> {
  @override
  Future<List<CourseOverride>> build() async {
    final semester = await ref.watch(currentSemesterProvider.future);
    return Dao.instance.getOverridesBySemester(semester.id!);
  }

  /// 保存一条单次调课（同一课程同一周至多一条，重复保存等同覆盖）。
  /// [o.targetWeek]：正常调整传 originalWeek；停课传 CourseOverride.cancelFlag。
  Future<void> saveOverride(CourseOverride o) async {
    await Dao.instance.upsertOverride(o);
    await reload();
    _notifyServices();
  }

  /// 撤销一条单次调课，课程回到原规律
  Future<void> deleteOverride(int id) async {
    await Dao.instance.deleteOverride(id);
    await reload();
    _notifyServices();
  }

  /// 与 CoursesNotifier 增删改相同的联动：提醒重排 + 常驻通知 + 小组件。
  /// 三个服务内部均已捕获异常，fire-and-forget 不阻塞 UI。
  void _notifyServices() => _notifyDataChanged();

  Future<void> reload() async {
    // C18：仅从错误态重试时切加载态；已有数据时静默刷新，保留旧数据不闪全屏转圈
    if (state.hasError) {
      state = const AsyncLoading();
    }
    state = await AsyncValue.guard(build);
  }
}

final courseOverridesProvider =
    AsyncNotifierProvider<CourseOverridesNotifier, List<CourseOverride>>(
      CourseOverridesNotifier.new,
    );

/// 全部备注（v3·AI 备注）：按日期升序，与学期无关。
///
/// 增删改后只联动「备注常驻通知 + 桌面小部件」两处——备注不参与上课提醒，
/// 不需要 rescheduleAll（那里面第一步就是 cancelAll，白清一遍滚动窗口）。
class NotesNotifier extends AsyncNotifier<List<Note>> {
  @override
  Future<List<Note>> build() => Dao.instance.getAllNotes();

  Future<int> addNote(Note note) async {
    final id = await Dao.instance.insertNote(note);
    await reload();
    _notifyServices();
    return id;
  }

  Future<void> updateNote(Note note) async {
    await Dao.instance.updateNote(note);
    await reload();
    _notifyServices();
  }

  Future<void> deleteNote(int id) async {
    await Dao.instance.deleteNote(id);
    await reload();
    _notifyServices();
  }

  /// 备注变化的联动：常驻通知重算（今天/明天没备注时会自己取消）+ 小部件重推。
  /// 两个服务内部均已捕获异常，fire-and-forget 不阻塞 UI。
  void _notifyServices() {
    unawaited(NotificationService.instance.refreshNoteNotice());
    unawaited(WidgetService.instance.refreshWidgets());
  }

  Future<void> reload() async {
    // C18：仅从错误态重试时切加载态；已有数据时静默刷新，保留旧数据不闪全屏转圈
    if (state.hasError) {
      state = const AsyncLoading();
    }
    state = await AsyncValue.guard(build);
  }
}

final notesProvider = AsyncNotifierProvider<NotesNotifier, List<Note>>(
  NotesNotifier.new,
);

/// 今天是本学期第几周（依赖当前学期，设置页改开学日期或前后台切换/跨午夜时自动刷新）
final todayWeekProvider = Provider<int>((ref) {
  final semester = ref.watch(currentSemesterProvider).value;
  if (semester == null) return 0;
  return WeekCalc.currentWeek(semester.startDateParsed, DateTime.now());
});

/// 周视图当前正在浏览的周次（PageView 滑动切换，默认跳到本周）
///
/// 1.2.5 修复偶尔停在第一周：旧实现 build 时一次性 read 今天周次，启动
/// 瞬间学期还没加载完就读到兜底值、之后不再纠正。现改为：用户没手动
/// 切周前持续 watch 今天的周次（数据一到自动落到本周）；setWeek 定住
/// 后以用户操作为准；goToday 解除定住重新跟随。
///
/// 1.3.1 越界钳制：[WeekCalc.currentWeek] 允许返回超过学期总周数的实际
/// 周数（学期已结束仍继续计数），但本值直接用作 PageView 的页码，
/// 超出 totalWeeks 会越界崩溃，故一律钳到 [1, totalWeeks]；
/// 学期未加载（totalWeeks = 0）时保持原行为——只保下限 1。
class DisplayWeekNotifier extends Notifier<int> {
  /// 用户手动定住的周次；null 表示跟随「今天是第几周」
  int? _pinned;

  @override
  int build() {
    final today = ref.watch(todayWeekProvider);
    final totalWeeks = _totalWeeks();
    return WeekCalc.clampForPage(_pinned ?? today, totalWeeks);
  }

  void setWeek(int week) {
    _pinned = WeekCalc.clampForPage(week, _totalWeeks());
    state = _pinned!;
  }

  /// 回到「本周」：解除定住，重新跟随今天
  void goToday() {
    _pinned = null;
    state = WeekCalc.clampForPage(ref.read(todayWeekProvider), _totalWeeks());
  }

  /// 学期总周数变化后重新钳制浏览周（编辑当前学期时用）。
  ///
  /// 总周数被改小时，原浏览周可能超出范围，而它直接用作 PageView 的页码，
  /// 越界会崩。没越界时保持用户当前浏览的周不动（不做「回到本周」的跳页）。
  void clampToTotalWeeks() {
    final clamped = WeekCalc.clampForPage(state, _totalWeeks());
    if (_pinned != null) _pinned = clamped;
    state = clamped;
  }

  /// 当前学期总周数；学期未加载（value 为 null）返回 0，表示「不限制上限」
  int _totalWeeks() => ref.read(currentSemesterProvider).value?.totalWeeks ?? 0;
}

final displayWeekProvider = NotifierProvider<DisplayWeekNotifier, int>(
  DisplayWeekNotifier.new,
);

/// 周数跳转条是否展开（WB_SPEC_223）
///
/// 单一事实来源：原来存在 `_WeekViewPageState._showJumper` 本地字段；
/// 底部标签栏在 `main.dart` 的壳里（WeekViewPage 的祖先），点底部栏也要
/// 只收起跳转条、不切页，所以开关必须提到 provider 层共享。
/// 值不变时不写 state，避免无谓重建。
class WeekJumperNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void setOpen(bool value) {
    if (state == value) return;
    state = value;
  }
}

final weekJumperOpenProvider = NotifierProvider<WeekJumperNotifier, bool>(
  WeekJumperNotifier.new,
);

/// 设置开关：是否显示非本周课程（置灰），默认隐藏；持久化到 app_settings（B37）
class ShowOtherWeeksNotifier extends Notifier<bool> {
  static const String _key = 'show_other_weeks';
  int _gen = 0;
  Future<void> _writeChain = Future<void>.value();

  @override
  bool build() {
    final gen = _gen;
    var disposed = false;
    ref.onDispose(() => disposed = true);
    unawaited(_hydrate(gen, () => disposed));
    return false;
  }

  Future<void> _hydrate(int gen, bool Function() isDisposed) async {
    try {
      final saved = await Dao.instance.getSettingBool(_key, false);
      if (isDisposed() || _gen != gen) return;
      if (state != saved) state = saved;
    } catch (e) {
      debugPrint('读取非本周课程开关失败：$e');
    }
  }

  Future<void> toggle(bool value) {
    final gen = ++_gen;
    state = value;
    _writeChain = _writeChain.then((_) async {
      if (_gen != gen) return;
      try {
        await Dao.instance.setSetting(_key, value ? '1' : '0');
      } catch (e) {
        debugPrint('保存非本周课程开关失败：$e');
      }
    });
    return _writeChain;
  }
}

final showOtherWeeksProvider = NotifierProvider<ShowOtherWeeksNotifier, bool>(
  ShowOtherWeeksNotifier.new,
);

/// 设置开关：周末无课时自动收起周六日（5 列宽屏显示），默认关闭；持久化到 app_settings（B37）：
/// 默认显示全部 7 天，周末没课也不收起；想收起再手动打开
class AutoCollapseWeekendNotifier extends Notifier<bool> {
  static const String _key = 'auto_collapse_weekend';
  int _gen = 0;
  Future<void> _writeChain = Future<void>.value();

  @override
  bool build() {
    final gen = _gen;
    var disposed = false;
    ref.onDispose(() => disposed = true);
    unawaited(_hydrate(gen, () => disposed));
    return false;
  }

  Future<void> _hydrate(int gen, bool Function() isDisposed) async {
    try {
      final saved = await Dao.instance.getSettingBool(_key, false);
      if (isDisposed() || _gen != gen) return;
      if (state != saved) state = saved;
    } catch (e) {
      debugPrint('读取周末自动收起开关失败：$e');
    }
  }

  Future<void> toggle(bool value) {
    final gen = ++_gen;
    state = value;
    _writeChain = _writeChain.then((_) async {
      if (_gen != gen) return;
      try {
        await Dao.instance.setSetting(_key, value ? '1' : '0');
      } catch (e) {
        debugPrint('保存周末自动收起开关失败：$e');
      }
    });
    return _writeChain;
  }
}

final autoCollapseWeekendProvider =
    NotifierProvider<AutoCollapseWeekendNotifier, bool>(
      AutoCollapseWeekendNotifier.new,
    );

/// 上课提醒设置（阶段四）：开关 + 提前分钟，持久化到 app_settings 表
class ReminderSettings {
  final bool enabled;
  final int advanceMinutes; // 可选 5/10/15/30，默认 15

  const ReminderSettings({required this.enabled, required this.advanceMinutes});

  ReminderSettings copyWith({bool? enabled, int? advanceMinutes}) =>
      ReminderSettings(
        enabled: enabled ?? this.enabled,
        advanceMinutes: advanceMinutes ?? this.advanceMinutes,
      );
}

/// 上课提醒设置状态：读自 app_settings 表；改动即持久化并触发重排
class ReminderSettingsNotifier extends AsyncNotifier<ReminderSettings> {
  @override
  Future<ReminderSettings> build() async {
    final enabled = await Dao.instance.getSettingBool(
      'reminder_enabled',
      false,
    );
    final advance = await Dao.instance.getSettingInt(
      'reminder_advance_minutes',
      15,
    );
    return ReminderSettings(enabled: enabled, advanceMinutes: advance);
  }

  /// 开启/关闭提醒。开启时由 UI 先申请权限再调用；此处只负责持久化 + 联动重排
  Future<void> setEnabled(bool value) async {
    // L3（DeepSeek 264 复审）：数据加载失败时 state.value 为空，await future 会
    // 把原始异常抛给 UI（未捕获）；此时直接返回，错误页/重试是恢复路径。
    if (state.hasError) return;

    final cur = state.value ?? await future;
    await Dao.instance.setSetting('reminder_enabled', value ? '1' : '0');
    state = AsyncData(cur.copyWith(enabled: value));
    // 走统一联动（rescheduleAll → OngoingNoticeService.refresh + 刷新小组件），
    // 避免 rescheduleAll 的 cancelAll 清掉 id 1001 常驻通知后未重建（C7）。
    _notifyDataChanged();
  }

  /// 修改提前分钟（5/10/15/30）
  Future<void> setAdvanceMinutes(int minutes) async {
    // L3（DeepSeek 264 复审）：数据加载失败时 state.value 为空，await future 会
    // 把原始异常抛给 UI（未捕获）；此时直接返回，错误页/重试是恢复路径。
    if (state.hasError) return;

    final cur = state.value ?? await future;
    await Dao.instance.setSetting('reminder_advance_minutes', '$minutes');
    state = AsyncData(cur.copyWith(advanceMinutes: minutes));
    _notifyDataChanged();
  }
}

final reminderSettingsProvider =
    AsyncNotifierProvider<ReminderSettingsNotifier, ReminderSettings>(
      ReminderSettingsNotifier.new,
    );

/// 今日课程常驻通知栏开关（阶段四·第 3 项）：读自 app_settings 表，默认开启
class OngoingNoticeSettingsNotifier extends AsyncNotifier<bool> {
  bool _updating = false;
  bool? _pendingValue;
  Future<void>? _updateFuture;

  @override
  Future<bool> build() async {
    return Dao.instance.getSettingBool('ongoing_enabled', true);
  }

  /// 开/关常驻通知。开启时立即重算下发 + 重排闹钟链；关闭时清通知 + 停链。
  ///
  /// 2.2.0（WB_SPEC_229）起不再有前台 Service：refresh() 内部既重建通知也排链，
  /// stop() 内部既取消通知也取消链闹钟，开关语义对用户一字未改。
  /// B36：补充 hasError 守卫，并用单飞合并串行队列按序落库与 await refresh()/stop()，
  /// 不再 unawaited 裸调导致快速连点状态倒挂。
  Future<void> setEnabled(bool value) {
    if (state.hasError) return Future.value();
    if (_updating) {
      _pendingValue = value;
      return _updateFuture ?? Future.value();
    }
    _updating = true;
    final future = _drainSetEnabled(value);
    _updateFuture = future;
    return future;
  }

  Future<void> _drainSetEnabled(bool initial) async {
    bool? next = initial;
    try {
      while (next != null) {
        final target = next;
        _pendingValue = null;
        await Dao.instance.setSetting('ongoing_enabled', target ? '1' : '0');
        state = AsyncData(target);
        if (target) {
          await OngoingNoticeService.instance.refresh();
        } else {
          await OngoingNoticeService.instance.stop();
        }
        next = _pendingValue;
      }
    } finally {
      _updating = false;
      _updateFuture = null;
    }
  }
}

final ongoingNoticeSettingsProvider =
    AsyncNotifierProvider<OngoingNoticeSettingsNotifier, bool>(
      OngoingNoticeSettingsNotifier.new,
    );

/// 主题模式设置（阶段五·深色适配）：跟随系统 / 浅色 / 深色三档，
/// 持久化到 app_settings 表（键 theme_mode，值 "system"/"light"/"dark"，默认 system）。
/// main.dart 的 MaterialApp.themeMode watch 本 provider，切换即时生效且重启后保持。
class ThemeSettingsNotifier extends AsyncNotifier<ThemeMode> {
  @override
  Future<ThemeMode> build() async {
    // 数据库读取异常（如表损坏）时兜底回跟随系统，不能让主题设置拖垮启动
    try {
      return _fromString(await Dao.instance.getSetting('theme_mode'));
    } catch (_) {
      return ThemeMode.system;
    }
  }

  /// app_settings 存的字符串 → ThemeMode；非法值/空值一律回跟随系统
  static ThemeMode _fromString(String? v) {
    switch (v) {
      case 'light':
        return ThemeMode.light;
      case 'dark':
        return ThemeMode.dark;
      default:
        return ThemeMode.system;
    }
  }

  /// 切换主题模式：先持久化再更新内存 state，MaterialApp watch 后即时重建
  Future<void> setMode(ThemeMode mode) async {
    final value = switch (mode) {
      ThemeMode.light => 'light',
      ThemeMode.dark => 'dark',
      ThemeMode.system => 'system',
    };
    try {
      await Dao.instance.setSetting('theme_mode', value);
    } catch (e) {
      // 持久化失败不阻断切换（本次会话内仍生效），只打日志
      debugPrint('主题模式持久化失败：$e');
    }
    state = AsyncData(mode);
  }
}

final themeSettingsProvider =
    AsyncNotifierProvider<ThemeSettingsNotifier, ThemeMode>(
      ThemeSettingsNotifier.new,
    );

/// 作息分段设置（阶段六·作息三段化）：午间/晚间分段点，持久化到 app_settings 表。
/// 键名 lunch_after_section（默认 5）、dinner_after_section（默认 9）。
/// 分段规则：节次 ≤ 午间分段点为上午，≤ 晚间分段点为下午，其余为晚上。
class SegmentSettings {
  final int lunchAfterSection; // 午间在第几节课之后
  final int dinnerAfterSection; // 晚间在第几节课之后

  const SegmentSettings({
    required this.lunchAfterSection,
    required this.dinnerAfterSection,
  });

  SegmentSettings copyWith({int? lunchAfterSection, int? dinnerAfterSection}) =>
      SegmentSettings(
        lunchAfterSection: lunchAfterSection ?? this.lunchAfterSection,
        dinnerAfterSection: dinnerAfterSection ?? this.dinnerAfterSection,
      );
}

/// 作息分段设置状态：读自 app_settings 表；改动即持久化并触发下游刷新分组/分隔带。
class SegmentSettingsNotifier extends AsyncNotifier<SegmentSettings> {
  @override
  Future<SegmentSettings> build() async {
    final rawLunch = await Dao.instance.getSettingInt('lunch_after_section', 5);
    final rawDinner =
        await Dao.instance.getSettingInt('dinner_after_section', 9);
    final lunch = rawLunch < 1 ? 1 : rawLunch;
    final dinner = rawDinner <= lunch ? lunch + 1 : rawDinner;
    return SegmentSettings(
      lunchAfterSection: lunch,
      dinnerAfterSection: dinner,
    );
  }

  /// 修改午间分段点。钳制到 [1, 晚间分段点-1]，保证午间点 < 晚间点且上午段至少 1 节。
  Future<void> setLunchAfterSection(int value) async {
    // L3（DeepSeek 264 复审）：数据加载失败时 state.value 为空，await future 会
    // 把原始异常抛给 UI（未捕获）；此时直接返回，错误页/重试是恢复路径。
    if (state.hasError) return;

    final cur = state.value ?? await future;
    final dinner = cur.dinnerAfterSection;
    final max = dinner - 1;
    final v = value < 1 ? 1 : (value > max ? max : value);
    await Dao.instance.setSetting('lunch_after_section', '$v');
    state = AsyncData(
      SegmentSettings(lunchAfterSection: v, dinnerAfterSection: dinner),
    );
  }

  /// 修改晚间分段点。钳制到 [午间分段点+1, +∞)，保证午间点 < 晚间点；
  /// 上限由作息设置页按当前最大节次进一步钳制。
  Future<void> setDinnerAfterSection(int value) async {
    // L3（DeepSeek 264 复审）：数据加载失败时 state.value 为空，await future 会
    // 把原始异常抛给 UI（未捕获）；此时直接返回，错误页/重试是恢复路径。
    if (state.hasError) return;

    final cur = state.value ?? await future;
    final lunch = cur.lunchAfterSection;
    final min = lunch + 1;
    final v = value < min ? min : value;
    await Dao.instance.setSetting('dinner_after_section', '$v');
    state = AsyncData(
      SegmentSettings(lunchAfterSection: lunch, dinnerAfterSection: v),
    );
  }
}

final segmentSettingsProvider =
    AsyncNotifierProvider<SegmentSettingsNotifier, SegmentSettings>(
      SegmentSettingsNotifier.new,
    );

/// 休息时段设置状态（WB_SPEC_209 第 6 节）：午间/晚间各自显隐 + 自定义起止时间，
/// 持久化到 app_settings 表。键名 band_lunch_visible / band_dinner_visible /
/// band_lunch_start / band_lunch_end / band_dinner_start / band_dinner_end。
/// 起止时间必须是合法 "HH:mm" 且开始早于结束，否则不保存（返回 false）。
class BandSettingsNotifier extends AsyncNotifier<BandSettings> {
  @override
  Future<BandSettings> build() async {
    final rawLunchStart =
        await Dao.instance.getSetting('band_lunch_start') ?? '12:00';
    final rawLunchEnd =
        await Dao.instance.getSetting('band_lunch_end') ?? '14:00';
    final rawDinnerStart =
        await Dao.instance.getSetting('band_dinner_start') ?? '17:10';
    final rawDinnerEnd =
        await Dao.instance.getSetting('band_dinner_end') ?? '18:00';
    final lunchOk = bandRangeValid(rawLunchStart, rawLunchEnd);
    final dinnerOk = bandRangeValid(rawDinnerStart, rawDinnerEnd);
    return BandSettings(
      lunchVisible:
          await Dao.instance.getSettingBool('band_lunch_visible', true),
      dinnerVisible:
          await Dao.instance.getSettingBool('band_dinner_visible', true),
      lunchStart: lunchOk ? rawLunchStart : '12:00',
      lunchEnd: lunchOk ? rawLunchEnd : '14:00',
      dinnerStart: dinnerOk ? rawDinnerStart : '17:10',
      dinnerEnd: dinnerOk ? rawDinnerEnd : '18:00',
    );
  }

  Future<BandSettings> _current() async => state.value ?? await future;

  Future<void> setLunchVisible(bool value) async {
    // L3（DeepSeek 264 复审）：数据加载失败时 state.value 为空，await future 会
    // 把原始异常抛给 UI（未捕获）；此时直接返回，错误页/重试是恢复路径。
    if (state.hasError) return;

    final cur = await _current();
    await Dao.instance.setSetting('band_lunch_visible', value ? '1' : '0');
    state = AsyncData(cur.copyWith(lunchVisible: value));
  }

  Future<void> setDinnerVisible(bool value) async {
    // L3（DeepSeek 264 复审）：数据加载失败时 state.value 为空，await future 会
    // 把原始异常抛给 UI（未捕获）；此时直接返回，错误页/重试是恢复路径。
    if (state.hasError) return;

    final cur = await _current();
    await Dao.instance.setSetting('band_dinner_visible', value ? '1' : '0');
    state = AsyncData(cur.copyWith(dinnerVisible: value));
  }

  /// 设置午间起止时间；开始早于结束才保存，返回是否保存成功。
  Future<bool> setLunchTime(String start, String end) async {
    // L3（DeepSeek 264 复审）：数据加载失败时 state.value 为空，await future 会
    // 把原始异常抛给 UI（未捕获）；此时直接返回，错误页/重试是恢复路径。
    if (state.hasError) return false;

    if (!bandRangeValid(start, end)) return false;
    final cur = await _current();
    await Dao.instance.setSetting('band_lunch_start', start);
    await Dao.instance.setSetting('band_lunch_end', end);
    state = AsyncData(cur.copyWith(lunchStart: start, lunchEnd: end));
    return true;
  }

  /// 设置晚间起止时间；开始早于结束才保存，返回是否保存成功。
  Future<bool> setDinnerTime(String start, String end) async {
    // L3（DeepSeek 264 复审）：数据加载失败时 state.value 为空，await future 会
    // 把原始异常抛给 UI（未捕获）；此时直接返回，错误页/重试是恢复路径。
    if (state.hasError) return false;

    if (!bandRangeValid(start, end)) return false;
    final cur = await _current();
    await Dao.instance.setSetting('band_dinner_start', start);
    await Dao.instance.setSetting('band_dinner_end', end);
    state = AsyncData(cur.copyWith(dinnerStart: start, dinnerEnd: end));
    return true;
  }
}

final bandSettingsProvider =
    AsyncNotifierProvider<BandSettingsNotifier, BandSettings>(
      BandSettingsNotifier.new,
    );

/// 界面设置状态（1.1.1）：整体 JSON 持久化到 app_settings 的 ui_settings 键。
/// 改动即落库并通知全 App（主题色/字体在 MaterialApp 层监听，格子外观在周视图监听）。
class UiSettingsNotifier extends AsyncNotifier<UiSettings> {
  /// WB_SPEC_233 §6.2 一次性迁移标志（app_settings 键）
  static const String kDefaultsMigratedKey = 'v250_defaults_migrated';

  @override
  Future<UiSettings> build() async {
    final stored = UiSettings.fromEncoded(
      await Dao.instance.getSetting('ui_settings'),
    );
    // 2.5.0 上课播报默认值翻转（默认开）：老装机用户库里存的是旧默认值写下的
    // 字段，光改默认值救不回来，这里覆盖一次并立标志。只跑一次——标志为 1 后
    // 用户自己的开关不再被覆盖。（WB_SPEC_234 起底部栏开关字段已整体删除，
    // 底栏无条件常显，这里不再覆盖它，也不需要新的迁移。）
    // 新安装：库里无 ui_settings 键时 fromEncoded 已给新默认，这里的
    // copyWith 是等值操作，无害；全程只读写 app_settings 键值，不碰权限/通知。
    final migratedFlag = await Dao.instance.getSetting(kDefaultsMigratedKey);
    if (migratedFlag != '1') {
      final migrated = stored.copyWith(showClassBroadcast: true);
      await Dao.instance.setSetting('ui_settings', migrated.encode());
      await Dao.instance.setSetting(kDefaultsMigratedKey, '1');
      // WB_SPEC_235 §3：震动门控与界面设置同源，全 App 只有这里和 apply()
      // 两处写 AppHaptics.enabled（别在页面里散着改）
      AppHaptics.enabled = migrated.enableHaptics;
      return migrated;
    }
    AppHaptics.enabled = stored.enableHaptics;
    return stored;
  }

  /// 整体替换（设置页每次调节都走这里）：先落库再发状态，保证重启后一致
  Future<void> apply(UiSettings next) async {
    await Dao.instance.setSetting('ui_settings', next.encode());
    // WB_SPEC_235 §3：第二处（也是最后一处）同步点——开关一关，下一次按键
    // 起就不再震动；这里同步写在落库之后、发状态之前，避免 UI 先于门控生效
    AppHaptics.enabled = next.enableHaptics;
    state = AsyncData(next);
  }

  /// 便捷更新：基于当前值 copyWith 后整体替换
  Future<void> updateWith(UiSettings Function(UiSettings) fn) async {
    // L3（DeepSeek 264 复审）：数据加载失败时 state.value 为空，await future 会
    // 把原始异常抛给 UI（未捕获）；此时直接返回，错误页/重试是恢复路径。
    if (state.hasError) return;

    final cur = state.value ?? await future;
    await apply(fn(cur));
  }
}

final uiSettingsProvider =
    AsyncNotifierProvider<UiSettingsNotifier, UiSettings>(
      UiSettingsNotifier.new,
    );

/// 首次启动引导是否已看完（1.2.4）：app_settings 的 onboarding_done 键。
/// 恢复出厂会清掉这个键，引导会重新出现（符合出厂语义）。
final onboardingDoneProvider = FutureProvider<bool>((ref) async {
  return await Dao.instance.getSetting('onboarding_done') == '1';
});

/// 主页「更多」菜单配置（WB_SPEC_212 第 4 节）：五个功能项的显隐 + 顺序，
/// 持久化到 app_settings 的 `home_menu_config` 键（JSON 数组，见 MenuConfig）。
///
/// 「设置」不在配置里：固定显示、不可关闭、不可排序移出（兜底入口）。
class MenuConfigNotifier extends AsyncNotifier<MenuConfig> {
  @override
  Future<MenuConfig> build() async {
    try {
      return MenuConfig.fromEncoded(
        await Dao.instance.getSetting('home_menu_config'),
      );
    } catch (_) {
      return MenuConfig.defaults();
    }
  }

  /// 写操作串行队列（2.1.0 返修）：快速连续开关/拖拽/恢复默认时，
  /// 后一次写必须读到前一次写完的状态，否则后写会覆盖先写导致配置丢失。
  ///
  /// 队列实现刻意让空闲时的第一次写立即启动（与改动前的时序一致，
  /// 不多一个 microtask  hop，避免 UI 回调 fire-and-forget 后单次 pump
  /// 看不到更新）；忙碌时后来者排队，绝不并发写。
  final List<Future<void> Function()> _pendingWrites = [];
  bool _writing = false;

  Future<void> _pumpWrites() {
    if (_writing || _pendingWrites.isEmpty) return Future.value();
    _writing = true;
    final job = _pendingWrites.removeAt(0);
    return job().whenComplete(() {
      _writing = false;
      _pumpWrites();
    });
  }

  /// 在队列里跑一次「读当前配置 → 算出下一配置 → 落库 → 更新 state」。
  ///
  /// 当前配置优先取已加载的 state；加载未完成时先等 build 的 Future
  /// 读出已存配置，绝不拿默认值覆盖已存配置（2.1.0 返修 P1）。
  Future<void> _runLocked(
    MenuConfig Function(MenuConfig current) compute,
  ) {
    final completer = Completer<void>();
    _pendingWrites.add(() async {
      try {
        MenuConfig current;
        if (state is AsyncData<MenuConfig>) {
          current = state.value!;
        } else {
          try {
            current = await future;
          } catch (_) {
            current = MenuConfig.defaults();
          }
        }
        final next = compute(current);
        await Dao.instance.setSetting('home_menu_config', next.encode());
        state = AsyncData(next);
        completer.complete();
      } catch (e, s) {
        completer.completeError(e, s);
      }
    });
    unawaited(_pumpWrites());
    return completer.future;
  }

  /// 切换某项显隐（只改这一项，不影响其余项的顺序/显隐）。
  Future<void> setVisible(String id, bool visible) =>
      _runLocked((cur) => cur.copyWithVisible(id, visible));

  /// 按 ReorderableListView 的 (oldIndex, newIndex) 语义重排并持久化。
  Future<void> reorder(int oldIndex, int newIndex) =>
      _runLocked((cur) => cur.reorder(oldIndex, newIndex));

  /// 恢复默认：五项全显示、顺序回到第 4 节定版顺序。
  Future<void> reset() => _runLocked((_) => MenuConfig.defaults());
}

final menuConfigProvider = AsyncNotifierProvider<MenuConfigNotifier, MenuConfig>(
  MenuConfigNotifier.new,
);
