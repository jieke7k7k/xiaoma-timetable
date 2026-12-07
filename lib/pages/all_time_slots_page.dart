import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/dao.dart';
import '../database/db_helper.dart';
import '../models/semester.dart';
import '../models/time_slot.dart';
import '../providers/providers.dart';
import '../ui/app_select_field.dart';
import '../ui/app_styles.dart';
import '../ui/settings_line_frame.dart';
import '../utils/app_haptics.dart';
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
                    '点一行修改该课表的作息；「套用」把一份作息覆到另一个课表。修改不切换当前课表。',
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
}
