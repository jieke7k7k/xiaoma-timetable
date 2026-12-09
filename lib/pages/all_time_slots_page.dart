import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/dao.dart';
import '../database/db_helper.dart';
import '../models/course.dart';
import '../models/semester.dart';
import '../models/time_slot.dart';
import '../providers/providers.dart';
import '../ui/app_select_field.dart';
import '../ui/app_styles.dart';
import '../ui/settings_line_frame.dart';
import '../utils/app_haptics.dart';
import '../utils/slot_reset.dart';
import '../widgets/app_dialog.dart';
import 'time_settings_page.dart';

/// WB_SPEC_276 §3.1：统一管理各课表作息。
///
/// 列出全部学期（当前学期置顶并标「当前」）；点一行进该学期的作息编辑页
/// （[TimeSettingsPage] 传 semesterId，不切换当前学期）；每行右侧「套用」
/// 把该学期的作息覆到另一个学期（§3.2，第一版只做单选）。
class AllTimeSlotsPage extends ConsumerStatefulWidget {
  const AllTimeSlotsPage({super.key});

  @override
  ConsumerState<AllTimeSlotsPage> createState() => _AllTimeSlotsPageState();
}

class _SemesterSlotsRow {
  final Semester semester;

  /// 展示用作息：有记录用记录，无记录用默认作息。
  final List<TimeSlot> slots;

  /// 该学期 time_slots 表里有没有记录（决定「已设置 / 默认作息」标记）。
  final bool hasStored;

  const _SemesterSlotsRow({
    required this.semester,
    required this.slots,
    required this.hasStored,
  });
}

class _AllTimeSlotsPageState extends ConsumerState<AllTimeSlotsPage> {
  List<_SemesterSlotsRow>? _rows;
  bool _applying = false;
  bool _loadError = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final semesters = await Dao.instance.getAllSemesters();
      final current = await Dao.instance.getCurrentSemester();
      // 各学期作息并发读，不逐个串行等。
      final storedList = await Future.wait([
        for (final s in semesters)
          Dao.instance.getTimeSlots(semesterId: s.id!),
      ]);
      final rows = <_SemesterSlotsRow>[
        for (var i = 0; i < semesters.length; i++)
          _SemesterSlotsRow(
            semester: semesters[i],
            slots: storedList[i].isNotEmpty
                ? storedList[i]
                : [...defaultTimeSlots],
            hasStored: storedList[i].isNotEmpty,
          ),
      ];
      // 当前学期置顶，其余按 id 升序。
      rows.sort((a, b) {
        final aCur = a.semester.id == current?.id;
        final bCur = b.semester.id == current?.id;
        if (aCur != bCur) return aCur ? -1 : 1;
        return a.semester.id!.compareTo(b.semester.id!);
      });
      if (mounted) {
        setState(() {
          _rows = rows;
          _loadError = false;
        });
      }
    } catch (_) {
      // 加载失败不表现成空作息：首屏给错误态与重试，刷新失败给提示。
      if (!mounted) return;
      setState(() => _loadError = true);
      if (_rows != null && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('刷新作息失败，请重试')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    // 「当前」标记按 currentSemesterId 判断，不按列表第一项。
    final currentId = ref.watch(currentSemesterProvider).valueOrNull?.id;
    return Scaffold(
      appBar: AppBar(title: const Text('管理各课表作息')),
      body: rows == null
          ? Center(
              child: _loadError
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('作息加载失败'),
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: () {
                            // 先回 spinner 再读库，否则界面停在错误卡片上、像按钮没反应。
                            setState(() => _loadError = false);
                            _load();
                          },
                          child: const Text('重试'),
                        ),
                      ],
                    )
                  : const CircularProgressIndicator(),
            )
          : ListView(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.m),
              children: [
                SettingsLineFrame(
                  title: '全部课表',
                  children: [
                    for (final row in rows)
                      _buildRow(context, row, row.semester.id == currentId),
                  ],
                ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: Text(
                    '点一行修改该课表的作息；「套用」把一份作息覆到另一个课表，「恢复默认」把该课表恢复为浙师大默认。修改不切换当前课表。',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildRow(
    BuildContext context,
    _SemesterSlotsRow row,
    bool isCurrent,
  ) {
    final slots = row.slots;
    final range = slots.isEmpty
        ? ''
        : '${slots.first.startTime}–${slots.last.endTime}';
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      title: Row(
        children: [
          Flexible(
            child: Text(
              row.semester.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w500),
            ),
          ),
          if (isCurrent) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '当前',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: scheme.primary,
                ),
              ),
            ),
          ],
        ],
      ),
      subtitle: Text(
        '共 ${slots.length} 节 · $range · ${row.hasStored ? '已设置' : '默认作息'}',
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextButton(
            onPressed: _applying ? null : () => _applyFrom(context, row),
            child: const Text('套用'),
          ),
          // WB_SPEC_277：已有自定义作息才给恢复默认入口；已是默认作息时
          // 重置是空操作，不占位置。
          if (row.hasStored)
            TextButton(
              onPressed:
                  _applying ? null : () => _resetToDefault(context, row),
              child: const Text('恢复默认'),
            ),
          Icon(
            Icons.chevron_right,
            size: 20,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
          ),
        ],
      ),
      onTap: () async {
        if (_applying) return;
        AppHaptics.tap();
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) =>
                TimeSettingsPage(semesterId: row.semester.id),
          ),
        );
        await _load();
      },
    );
  }

  /// WB_SPEC_276 §3.2：套用（第一版只做单选）。
  ///
  /// 点某行的「套用」= 该行学期是源 A，再选一个目标学期 B；弹窗列出
  /// 源/目标学期名，B 有超出新作息节数的课时逐个列出课程名与节次；
  /// 确认后整份覆盖（走事务），套用不切换当前学期。
  Future<void> _applyFrom(
    BuildContext context,
    _SemesterSlotsRow source,
  ) async {
    final rows = _rows;
    if (rows == null || rows.length < 2) return;
    final targets = [
      for (final r in rows)
        if (r.semester.id != source.semester.id) r,
    ];
    final picked = await showAppSelectSheet<int>(
      context: context,
      title: '把「${source.semester.name}」的作息套用到：',
      currentValue: null,
      options: [
        for (final t in targets)
          AppSelectOption<int>(
            value: t.semester.id!,
            shortLabel: t.semester.name,
          ),
      ],
    );
    if (picked == null || !context.mounted) return;
    final target =
        targets.firstWhere((r) => r.semester.id == picked);
    final targetCourses = await Dao.instance.getCoursesBySemester(picked);
    final newCount = source.slots.length;
    final overLimit =
        targetCourses.where((c) => c.endSection > newCount).toList();
    if (!context.mounted) return;
    final message = StringBuffer(
      '把「${source.semester.name}」的作息套用到「${target.semester.name}」：'
      '目标原有作息将被覆盖，改为共 $newCount 节'
      '（${source.slots.first.startTime}–${source.slots.last.endTime}）。',
    );
    if (overLimit.isNotEmpty) {
      message.write(
        '\n\n以下 ${overLimit.length} 门课超出新作息节数，套用后保留记录'
        '但不显示时间、不触发提醒，请手动处理：',
      );
      for (final c in overLimit) {
        message.write('\n· ${c.name}（第 ${c.startSection}–${c.endSection} 节）');
      }
    }
    final ok = await showAppConfirmDialog(
      context,
      title: '套用作息',
      message: message.toString(),
      confirmLabel: '确认套用',
    );
    if (ok != true || !context.mounted) return;
    setState(() => _applying = true);
    try {
      await ref.read(timeSlotsProvider.notifier).applySlotsFromSemester(
            sourceSemesterId: source.semester.id!,
            targetSemesterId: picked,
          );
      await _load();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '已把「${source.semester.name}」的作息套用到「${target.semester.name}」',
            ),
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('套用失败：$e')),
        );
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  /// WB_SPEC_277：单课表恢复默认。
  ///
  /// 确认框按预览方案点名：节次会变的课（按钟点映回默认作息）、
  /// 时间对不上默认作息保持原节次的课、超出默认节数的课（与套用同口径：
  /// 重置后保留记录但不显示时间、不触发提醒）；确认后落库重置，刷新列表。
  Future<void> _resetToDefault(
    BuildContext context,
    _SemesterSlotsRow row,
  ) async {
    // g 代码审查 2026-12-08：预览读库期间也要锁住入口，否则慢速设备上
    // 快速连点会弹出多个确认框。
    if (_applying) return;
    setState(() => _applying = true);
    try {
      // 预览读库失败时报恢复失败，不弹确认框。
      late final SlotResetPlan plan;
      try {
        plan = await ref
            .read(timeSlotsProvider.notifier)
            .previewSlotsReset(semesterId: row.semester.id!);
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('恢复失败：$e')),
          );
        }
        return;
      }
      if (!context.mounted) return;
      final ok = await showAppConfirmDialog(
        context,
        title: '恢复默认作息',
        message: _resetDialogMessage(row.semester.name, plan),
        confirmLabel: '确定恢复',
        destructive: true,
      );
      if (ok != true || !context.mounted) return;
      try {
        await ref
            .read(timeSlotsProvider.notifier)
            .resetSlotsToDefault(semesterId: row.semester.id!);
        await _load();
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('已把「${row.semester.name}」的作息恢复为浙师大默认'),
            ),
          );
        }
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('恢复默认失败：$e')),
          );
        }
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  /// WB_SPEC_277 §1.2：恢复确认弹窗，三段式（按需显示）。
  /// 节数与首末时间按默认作息现算，不写死。
  String _resetDialogMessage(String semesterName, SlotResetPlan plan) {
    final defaultCount = plan.defaultSlots.length;
    final defaultFirst = plan.defaultSlots.first;
    final defaultLast = plan.defaultSlots.last;
    final message = StringBuffer(
      '把「$semesterName」的作息恢复为浙师大默认作息'
      '（$defaultCount 节，每节 40 分钟，${defaultFirst.startTime}–${defaultLast.endTime}），该课表现有的作息修改将被清除。',
    );
    if (plan.alreadyDefault) {
      message.write('\n当前作息已是浙师大默认。');
    }
    if (plan.changedCourses.isNotEmpty ||
        plan.changedOverrides.isNotEmpty) {
      message.write('\n\n将调整节次（时间不变）：');
      for (final ch in plan.changedCourses) {
        message.write(
          '\n· ${ch.course.name}：第 ${ch.course.startSection}–${ch.course.endSection} 节'
          ' → 第 ${ch.newStartSection}–${ch.newEndSection} 节'
          '${_slotRangeText(plan, ch.course.startSection, ch.course.endSection)}',
        );
      }
      for (final ch in plan.changedOverrides) {
        message.write(
          '\n· ${ch.courseName}（调课）：第 ${ch.override.targetStartSection}–${ch.override.targetEndSection} 节'
          ' → 第 ${ch.newTargetStartSection}–${ch.newTargetEndSection} 节'
          '${_slotRangeText(plan, ch.override.targetStartSection!, ch.override.targetEndSection!)}',
        );
      }
    } else {
      message.write('\n\n没有课程或调课需要调整节次。');
    }
    // g 代码审查 2026-12-08：unmapped 不能只按 endSection <= 默认节数 / > 默认节数
    // 硬切——脏数据（起止非法、超出当前节数）会被误写成「时间对不上」，
    // 超默认节数的调课也会被漏进「保持原节次」。按原因分三组：
    // 无法映射（节次不存在或起止非法）/ 时间对不上（节次在默认节数内）/
    // 超出默认节数（节次存在但超出默认作息）。
    final currentCount = plan.currentSlots.length;
    bool invalidCourse(Course c) =>
        c.startSection < 1 ||
        c.startSection > c.endSection ||
        c.endSection > currentCount;
    bool invalidOverride(ResetOverrideKept o) =>
        o.override.targetStartSection! < 1 ||
        o.override.targetStartSection! > o.override.targetEndSection! ||
        o.override.targetEndSection! > currentCount;
    final invalidCourses =
        plan.unmappedCourses.where(invalidCourse).toList();
    final invalidOverrides =
        plan.unmappedOverrides.where(invalidOverride).toList();
    final keptCourses = plan.unmappedCourses
        .where((c) => !invalidCourse(c) && c.endSection <= defaultCount)
        .toList();
    final keptOverrides = plan.unmappedOverrides
        .where(
          (o) =>
              !invalidOverride(o) &&
              o.override.targetEndSection! <= defaultCount,
        )
        .toList();
    final overCourses = plan.unmappedCourses
        .where((c) => !invalidCourse(c) && c.endSection > defaultCount)
        .toList();
    final overOverrides = plan.unmappedOverrides
        .where(
          (o) =>
              !invalidOverride(o) &&
              o.override.targetEndSection! > defaultCount,
        )
        .toList();
    if (invalidCourses.isNotEmpty || invalidOverrides.isNotEmpty) {
      message.write('\n\n以下课程/调课的节次无法对应到默认作息，保持节次不变：');
      for (final c in invalidCourses) {
        message.write('\n· ${c.name}（第 ${c.startSection}–${c.endSection} 节）');
      }
      for (final o in invalidOverrides) {
        message.write(
          '\n· ${o.courseName}（调课，第 ${o.override.targetStartSection}–${o.override.targetEndSection} 节）',
        );
      }
    }
    if (keptCourses.isNotEmpty || keptOverrides.isNotEmpty) {
      message.write('\n\n以下课程/调课的时间对不上默认作息，保持原节次：');
      for (final c in keptCourses) {
        message.write('\n· ${c.name}（第 ${c.startSection}–${c.endSection} 节）');
      }
      for (final o in keptOverrides) {
        message.write(
          '\n· ${o.courseName}（调课，第 ${o.override.targetStartSection}–${o.override.targetEndSection} 节）',
        );
      }
    }
    if (overCourses.isNotEmpty || overOverrides.isNotEmpty) {
      message.write(
        '\n\n以下课程/调课超出 $defaultCount 节，重置后保留记录'
        '但不显示时间、不触发提醒，请手动处理：',
      );
      for (final c in overCourses) {
        message.write('\n· ${c.name}（第 ${c.startSection}–${c.endSection} 节）');
      }
      for (final o in overOverrides) {
        message.write(
          '\n· ${o.courseName}（调课，第 ${o.override.targetStartSection}–${o.override.targetEndSection} 节）',
        );
      }
    }
    return message.toString();
  }

  /// 某节次范围在当前作息里的钟点（恢复后钟点不变，映射前后同一段）。
  String _slotRangeText(SlotResetPlan plan, int start, int end) {
    final bySection = {for (final s in plan.currentSlots) s.section: s};
    final s = bySection[start];
    final e = bySection[end];
    if (s == null || e == null) return '';
    return '（${s.startTime}–${e.endTime}）';
  }
}
