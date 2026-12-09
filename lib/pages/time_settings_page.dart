import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/dao.dart';
import '../models/course.dart';
import '../models/semester.dart';
import '../models/time_slot.dart';
import '../providers/providers.dart';
import '../ui/app_select_field.dart';
import '../ui/app_styles.dart';
import '../ui/grid_metrics.dart';
import '../ui/settings_entry_row.dart';
import '../ui/settings_line_frame.dart';
import '../utils/app_haptics.dart';
import '../widgets/app_dialog.dart';

/// 作息时间设置页（WB_SPEC_228 §5 / WB_SPEC_236 §2 & §6）。
///
/// 父页从「4 张卡 + 13 节全平铺」收成「2 行入口 + 上/下/晚三段折叠」：
/// - 「每日节数与分段」进专项子页（[SectionRulesBody] 承接原 4 张卡的控件，
///   绑定、校验、持久化一字未动）；
/// - 三段各成独立线框（2.5.0 WB_SPEC_233 §5.1 去套娃），默认只展开当前时段；
/// - 单节卡片 72dp → 56dp，2.5.0 起去 ▷/▢ 大按钮，改「第 X 节」+ 两个时间块。
///
/// WB_SPEC_276 §3.1：[semesterId] 指定目标学期时（统一管理页点某行进来），
/// 编该学期的作息、不切换当前学期；顶部的「节数与快捷设置」入口只在当前
/// 学期模式下出现（分段点与模板都是当前学期的），目标模式底部另有「增加一节」。
class TimeSettingsPage extends ConsumerStatefulWidget {
  const TimeSettingsPage({super.key, this.semesterId});

  /// 目标学期 id；为 null 时编当前学期的作息（原行为）。
  final int? semesterId;

  @override
  ConsumerState<TimeSettingsPage> createState() => _TimeSettingsPageState();
}

class _TimeSettingsPageState extends ConsumerState<TimeSettingsPage> {
  bool get _isTarget => widget.semesterId != null;

  /// 目标模式的本地数据（直接读库，不走 timeSlotsProvider / coursesProvider，
  /// 它们存的是当前学期的）。
  List<TimeSlot>? _targetSlots;
  List<Course>? _targetCourses;
  Semester? _targetSemester;
  bool _targetLoading = false;
  bool _targetError = false;

  /// 删节进行中的逻辑锁：时间块与左滑都不响应（不触发 setState，
  /// 避免 Dismissible 滑走动画中途被重建打断）。
  bool _busy = false;

  /// 已滑走、等落库的节次：onDismissed 里同步记下、下一帧就把行从树里
  /// 摘掉——Dismissible 滑走后若下一帧重建时行还在树里会抛错，而落库
  /// 是异步的，等 provider state 更新有几毫秒空档，必须先乐观移除。
  final _dismissedSections = <int>{};

  @override
  void initState() {
    super.initState();
    if (_isTarget) _loadTarget();
  }

  Future<void> _loadTarget() async {
    final id = widget.semesterId!;
    setState(() {
      _targetLoading = true;
      _targetError = false;
    });
    try {
      final slots = await Dao.instance.getTimeSlotsOrDefault(semesterId: id);

      final courses = await Dao.instance.getCoursesBySemester(id);

      final semesters = await Dao.instance.getAllSemesters();

      if (!mounted) return;
      Semester? found;
      for (final s in semesters) {
        if (s.id == id) {
          found = s;
          break;
        }
      }
      setState(() {
        _targetSlots = slots;
        _targetCourses = courses;
        _targetSemester = found;
        _targetLoading = false;
      });
    } catch (_) {
      // 加载失败不表现成空作息（0 节）：给错误态与重试。
      if (mounted) {
        setState(() {
          _targetLoading = false;
          _targetError = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final allSlots = _isTarget
        ? (_targetSlots ?? const <TimeSlot>[])
        : ref.watch(timeSlotsProvider).value ?? [];
    // 已滑走、等落库的节次先乐观隐藏（见 _dismissedSections）。
    final slots = allSlots
        .where((s) => !_dismissedSections.contains(s.section))
        .toList();
    final segSettings = ref.watch(segmentSettingsProvider).value;
    final lunch = segSettings?.lunchAfterSection ?? 5;
    final dinner = segSettings?.dinnerAfterSection ?? 9;
    final initialBand = currentTimeBand(timeSettingsNow());

    final morning = slots.where((s) => s.section <= lunch).toList();
    final afternoon = slots
        .where((s) => s.section > lunch && s.section <= dinner)
        .toList();
    final evening = slots.where((s) => s.section > dinner).toList();

    // WB_SPEC_276 §3.2：有课超出作息节数时，顶部提示（点进去看是哪几门）。
    // 当前学期模式也要算：套用目标是当前学期时，提示就出现在这页。
    final currentCourses =
        ref.watch(coursesProvider).valueOrNull ?? const <Course>[];
    final overLimit = (_isTarget
            ? (_targetCourses ?? const <Course>[])
            : currentCourses)
        .where((c) => c.endSection > slots.length)
        .toList();

    return Scaffold(
      appBar: AppBar(
        title: Text(
          _isTarget ? '${_targetSemester?.name ?? '学期'} · 作息时间' : '作息时间',
        ),
      ),
      body: _isTarget && _targetLoading
          ? const Center(child: CircularProgressIndicator())
          : _isTarget && _targetError && _targetSlots == null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('作息加载失败'),
                      const SizedBox(height: 12),
                      FilledButton(
                        onPressed: _loadTarget,
                        child: const Text('重试'),
                      ),
                    ],
                  ),
                )
              : ListView(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.m),
              children: [
                if (overLimit.isNotEmpty)
                  _buildOverLimitBanner(overLimit, slots.length),
                if (!_isTarget)
                  // §5 / WB_SPEC_236 §6：2 行入口，各 56dp，标题左、右端当前值 + ›
                  SettingsLineFrame(
                    title: '节数与快捷设置',
                    children: [
                      SettingsEntryRow(
                        title: '每日节数与分段',
                        value:
                            '共 ${slots.length} 节 · 上$lunch 下${dinner - lunch} 晚${slots.length - dinner}',
                        route: '/settings-section-rules',
                      ),
                      SettingsEntryRow(
                        title: '套用作息模板',
                        value: '常用大节时间',
                        onTap: () => _openPresetSheet(context),
                      ),
                    ],
                  ),

                // §5（233 重构）：组标题留在框外，上午 / 下午 / 晚上各成独立线框，
                // 框内只放一个段头；午间 / 晚间间隔行移到框与框之间的留白区。
                // 「默认展开当前时段」保持现状（跟随时钟走，不固定上午）。
                const SettingsGroupHeader('上下课时间（点击时间可修改）'),
                if (morning.isNotEmpty)
                  SettingsLineFrame(
                    title: '上午',
                    showTitle: false,
                    dividers: false,
                    children: [
                      _BandTile(
                        key: const Key('time_band_morning'),
                        title: '上午',
                        sectionRange: _sectionRange(morning),
                        timeRange: _timeRange(morning),
                        expanded: initialBand == TimeBand.morning,
                        children: [
                          for (final s in morning)
                            _buildSlotCard(s, slots.length),
                        ],
                      ),
                    ],
                  ),
                if (morning.isNotEmpty && afternoon.isNotEmpty)
                  _buildIntervalRow(context, '午间', morning.last.endTime,
                      afternoon.first.startTime),
                if (afternoon.isNotEmpty)
                  SettingsLineFrame(
                    title: '下午',
                    showTitle: false,
                    dividers: false,
                    children: [
                      _BandTile(
                        key: const Key('time_band_afternoon'),
                        title: '下午',
                        sectionRange: _sectionRange(afternoon),
                        timeRange: _timeRange(afternoon),
                        expanded: initialBand == TimeBand.afternoon,
                        children: [
                          for (final s in afternoon)
                            _buildSlotCard(s, slots.length),
                        ],
                      ),
                    ],
                  ),
                if (afternoon.isNotEmpty && evening.isNotEmpty)
                  _buildIntervalRow(context, '晚间', afternoon.last.endTime,
                      evening.first.startTime),
                if (evening.isNotEmpty)
                  SettingsLineFrame(
                    title: '晚上',
                    showTitle: false,
                    dividers: false,
                    children: [
                      _BandTile(
                        key: const Key('time_band_evening'),
                        title: '晚上',
                        sectionRange: _sectionRange(evening),
                        timeRange: _timeRange(evening),
                        expanded: initialBand == TimeBand.evening,
                        tailHint: true,
                        children: [
                          for (final s in evening)
                            _buildSlotCard(s, slots.length),
                        ],
                      ),
                    ],
                  ),
                // WB_SPEC_276 §3.1：目标模式没有「每日节数与分段」入口，
                // 在底部放一个「增加一节」（与左滑删节配对，增减节都在本页完成）。
                if (_isTarget)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : _addSection,
                      icon: const Icon(Icons.add),
                      label: const Text('增加一节'),
                    ),
                  ),
                const SizedBox(height: AppSpacing.group),
              ],
            ),
    );
  }

  /// 段头节次范围：按实际分段的节次起止算（14 节时晚上是 10–14 节，
  /// 不得按默认 14 节写死 10–14）。
  String _sectionRange(List<TimeSlot> band) {
    final first = band.first.section;
    final last = band.last.section;
    return first == last ? '（第 $first 节）' : '（第 $first–$last 节）';
  }

  /// 段头时段范围（空段不显示由调用方判空，这里只处理非空）
  String _timeRange(List<TimeSlot> band) =>
      '${band.first.startTime} – ${band.last.endTime}';

  /// WB_SPEC_276 §3.2：超出作息节数的课程提示条（目标模式）。
  /// 点进去弹列表：课名 + 它占的节次，由用户手动处理。
  Widget _buildOverLimitBanner(List<Course> overLimit, int sectionCount) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: InkWell(
        onTap: () => _showOverLimitDialog(overLimit),
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: Colors.amber.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              Icon(
                Icons.warning_amber_rounded,
                size: 20,
                color: scheme.brightness == Brightness.dark
                    ? const Color(0xFFFFD54F)
                    : const Color(0xFF8D6E00),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '有 ${overLimit.length} 门课超出作息节数（共 $sectionCount 节），点此查看',
                  style: const TextStyle(fontWeight: FontWeight.w500),
                ),
              ),
              Icon(
                Icons.chevron_right,
                size: 20,
                color: scheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showOverLimitDialog(List<Course> overLimit) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AppDialog(
        title: '超出作息节数的课程',
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const AppDialogText('以下课程占的节次超出了当前作息表，'
                  '周视图里不显示时间、提醒也不触发，请手动调整：'),
              const SizedBox(height: 8),
              for (final c in overLimit)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    '· ${c.name}（第 ${c.startSection}–${c.endSection} 节）',
                  ),
                ),
            ],
          ),
        ),
        actions: [
          AppDialogAction(
            label: '知道了',
            primary: true,
            onPressed: () => Navigator.of(ctx).pop(),
          ),
        ],
      ),
    );
  }

  Future<void> _addSection() async {
    if (_busy) return;
    // 加锁要 setState：「增加一节」按钮按 _busy 置灰，锁的状态要反映到按钮上。
    setState(() => _busy = true);
    try {
      await ref
          .read(timeSlotsProvider.notifier)
          .addSection(semesterId: widget.semesterId);
      await _loadTarget();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('增加失败：$e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 套用作息模板弹层（WB_SPEC_256 §3.3 / §7）：统一复用 showAppSelectSheet。
  Future<void> _openPresetSheet(BuildContext context) async {
    final picked = await showAppSelectSheet<String>(
      context: context,
      title: '选择作息模板',
      currentValue: null,
      options: const [
        AppSelectOption<String>(
          value: 'big_sections',
          shortLabel: '常用大节时间（前 4 节）',
        ),
      ],
    );
    if (picked == 'big_sections' && context.mounted) {
      await _applyPreset(context);
    }
  }

  Future<void> _applyPreset(BuildContext context) async {
    final ok = await showAppConfirmDialog(
      context,
      title: '套用「常用大节时间」',
      message: '前 4 节将改为以下时间（其余节次不变）：\n\n第 1 节 09:40-10:40\n第 2 节 10:40-12:00\n'
          '第 3 节 14:00-15:10\n第 4 节 15:10-16:20',
      confirmLabel: '确认套用',
    );
    if (ok != true) return;
    try {
      await ref.read(timeSlotsProvider.notifier).applyPresetBigSections();
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('已更新前 4 节上下课时间')));
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('套用失败：$e')));
      }
    }
  }

  Future<void> _pickTime(TimeSlot slot, bool isStart) async {
    if (_busy) return;
    // WB_SPEC_278 §1.2：全链路锁——入口即置 true（不 setState，时间块
    // 点按时重查即可，与 _confirmDeleteSection 同口径），覆盖
    // showTimePicker、预演、确认弹窗、落库、目标模式 _loadTarget()；
    // 取消、校验拦截、弹窗取消、落库异常、重读异常等所有路径都在
    // finally 里释放，不留卡死。
    _busy = true;
    try {
      final initial =
          _parseTimeOfDay(isStart ? slot.startTime : slot.endTime);
      final picked = await showTimePicker(
        context: context,
        initialTime: initial,
        helpText: isStart ? '第 ${slot.section} 节上课时间' : '第 ${slot.section} 节下课时间',
      );
      if (picked == null) return;
      final text =
          '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
      final updated = isStart
          ? slot.copyWith(startTime: text)
          : slot.copyWith(endTime: text);
      // WB_SPEC_278 §1.2：校验与预演在写库之前——拦截时一行不写、不弹窗。
      final plan = await ref.read(timeSlotsProvider.notifier).previewSlotCascade(
            section: slot.section,
            updated: updated,
            semesterId: widget.semesterId,
          );
      if (plan == null || plan.isSingleSave) {
        // Δ = 0、段内最后一节、脏数据回退：按现状单节保存，不弹窗。
        await _saveSingleSlot(updated);
        return;
      }
      if (plan.blockedReason != null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(plan.blockedReason!)),
          );
        }
        return;
      }
      if (!mounted) return;
      final message = StringBuffer();
      for (final shift in plan.shifts) {
        message.writeln(
          '第 ${shift.newSlot.section} 节：${shift.oldSlot.startTime}–${shift.oldSlot.endTime} → ${shift.newSlot.startTime}–${shift.newSlot.endTime}',
        );
      }
      message.writeln('每节时长和间隔不变；只改时间，不改课程节次');
      final ok = await showAppConfirmDialog(
        context,
        title: '第 ${slot.section} 节改为 ${updated.startTime}–${updated.endTime}',
        message: message.toString().trimRight(),
        confirmLabel: '确认顺延',
      );
      if (ok != true) return;
      // 确认后、事务前重读最新作息再算一次方案（applySlotCascade 内重算）；
      // 重算后被拦截时同样一行不写，报拦截原因。
      final applied = await ref
          .read(timeSlotsProvider.notifier)
          .applySlotCascade(
            section: slot.section,
            updated: updated,
            semesterId: widget.semesterId,
          );
      if (applied?.blockedReason != null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(applied!.blockedReason!)),
          );
        }
        return;
      }
      // 目标模式：provider 只写库不动 state，本地重读刷新；重读失败
      // 不误报「保存失败」（保存成功就是成功）。
      if (_isTarget) {
        try {
          await _loadTarget();
        } catch (_) {
          // 页面自身的 _targetError + 重试入口会接住。
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存失败：$e')));
      }
    } finally {
      _busy = false;
    }
  }

  /// WB_SPEC_278：单节保存（Δ = 0 / 段内最后一节 / 脏数据回退）走
  /// updateSlot 原路；目标模式重读失败不误报「保存失败」。
  Future<void> _saveSingleSlot(TimeSlot updated) async {
    await ref
        .read(timeSlotsProvider.notifier)
        .updateSlot(updated, semesterId: widget.semesterId);
    if (_isTarget) {
      try {
        await _loadTarget();
      } catch (_) {
        // 同上：重读失败不误报保存失败。
      }
    }
  }

  TimeOfDay _parseTimeOfDay(String hhmm) {
    final parts = hhmm.split(':');
    if (parts.length < 2) return const TimeOfDay(hour: 8, minute: 0);
    return TimeOfDay(
      hour: (int.tryParse(parts[0]) ?? 8).clamp(0, 23),
      minute: (int.tryParse(parts[1]) ?? 0).clamp(0, 59),
    );
  }

  /// §5.2（233 重构）：单节行 56dp，左侧「第 X 节」，右侧两个极简时间块
  /// `[开始] – [结束]`（不再是 ▷ / ▢ 两个大按钮）。点时间块仍弹 showTimePicker。
  ///
  /// WB_SPEC_276 §1.1：包一层 [Dismissible]，左滑删节；总节数 <= 4 时
  /// 不出现删除底衬（与 removeLastSection 的最少 4 节同口径）。
  Widget _buildSlotCard(TimeSlot slot, int totalSections) {
    final scheme = Theme.of(context).colorScheme;
    final card = SizedBox(
      height: kSettingsSingleRowHeight,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            Text(
              '第 ${slot.section} 节',
              maxLines: 1,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: scheme.onSurface,
              ),
            ),
            const Spacer(),
            _SlotTimeChip(
              key: ValueKey('slot_time_${slot.section}_start'),
              text: slot.startTime,
              semanticLabel: '第 ${slot.section} 节上课时间',
              onTap: () => _pickTime(slot, true),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                '–',
                style: TextStyle(fontSize: 13, color: scheme.outline),
              ),
            ),
            _SlotTimeChip(
              key: ValueKey('slot_time_${slot.section}_end'),
              text: slot.endTime,
              semanticLabel: '第 ${slot.section} 节下课时间',
              onTap: () => _pickTime(slot, false),
            ),
          ],
        ),
      ),
    );
    if (totalSections <= 4) return card;
    return Dismissible(
      key: ValueKey('dismiss_slot_${slot.section}'),
      direction: DismissDirection.endToStart,
      background: Container(
        color: scheme.error,
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.delete_outline, color: Colors.white),
            SizedBox(width: 4),
            Text(
              '删除',
              style:
                  TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
      confirmDismiss: (_) => _confirmDeleteSection(slot.section),
      onDismissed: (_) => _deleteSection(slot.section),
      child: card,
    );
  }

  /// WB_SPEC_276 §1.3：删节确认。
  /// 没课受影响时直接删；有课占着被删节或其后的节时先弹窗：列出往前顺位
  /// 的节数、跨节课数、将被删除的课程名（逐个点名）与调课记录影响。
  Future<bool> _confirmDeleteSection(int section) async {
    if (_busy) return false;
    // 确认到落库整段加锁：防止确认等待期间「增加一节」等改动插进来，
    // 导致 onDismissed 时 _deleteSection 被 _busy 挡住、行还留在树里
    // （已滑走的 Dismissible 还在树里会抛错）。锁交接给 _deleteSection，
    // 由它的 finally 放；本方法内任何提前返回（预演失败、未挂载、取消、
    // 预演或弹窗抛错）都在 finally 里放锁，不留卡死。
    _busy = true;
    var handedOff = false;
    try {
      final plan = await ref
          .read(timeSlotsProvider.notifier)
          .previewRemoveSection(section, semesterId: widget.semesterId);
      if (plan == null) return false;
      // 没课受影响、但有调课记录要调或要删时也要弹窗，不能静默删调课记录。
      if (!plan.hasAffectedCourse &&
          plan.updatedOverrides.isEmpty &&
          plan.deletedOverrides.isEmpty) {
        handedOff = true;
        return true;
      }
      if (!mounted) return false;
      final totalSections = plan.newSlots.length + 1;
      final message = StringBuffer();
      if (section < totalSections) {
        message.writeln(
          '第 ${section + 1}–$totalSections 节往前顺一位（共 ${totalSections - section} 节）。',
        );
      }
      if (plan.shiftedCourseCount > 0) {
        message.writeln('${plan.shiftedCourseCount} 门课往前挪一节（上课时间不变）。');
      }
      if (plan.spanningCourseCount > 0) {
        message.writeln('${plan.spanningCourseCount} 门课少掉第 $section 节。');
      }
      if (plan.deletedCourses.isNotEmpty) {
        message.writeln('以下课程将被删除：');
        for (final c in plan.deletedCourses) {
          message.writeln('· ${c.name}');
        }
      }
      if (plan.updatedOverrides.isNotEmpty ||
          plan.deletedOverrides.isNotEmpty) {
        message.writeln(
          '另有 ${plan.updatedOverrides.length} 条调课记录随之调整，'
          '${plan.deletedOverrides.length} 条删除。',
        );
      }
      final ok = await showAppConfirmDialog(
        context,
        title: '删除第 $section 节',
        message: message.toString().trimRight(),
        confirmLabel: '确定删除',
        destructive: true,
      );
      if (ok == true) handedOff = true;
      return ok == true;
    } finally {
      if (!handedOff) _busy = false;
    }
  }

  Future<void> _deleteSection(int section) async {
    // 锁由 _confirmDeleteSection 持有（本方法只从 onDismissed 调）；
    // 这里不再重复加锁，finally 里放锁。
    assert(_busy, '_deleteSection 须由 _confirmDeleteSection 持锁后调用');
    // 同步乐观移除：下一帧重建时行已不在树里，Dismissible 不报错。
    setState(() => _dismissedSections.add(section));
    try {
      final plan = await ref
          .read(timeSlotsProvider.notifier)
          .removeSectionAt(section, semesterId: widget.semesterId);
      if (plan == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('删除失败：节次不存在或已达最少 4 节')),
          );
        }
      } else if (_isTarget) {
        // 目标模式：provider 只写库不动 state，本地重读刷新。
        await _loadTarget();
      }
      // 当前学期模式：provider 已更新 state，页面自动重建。
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('删除失败：$e')));
        if (_isTarget) await _loadTarget();
      }
    } finally {
      _busy = false;
      // 落库完成（或失败）后清掉乐观移除标记：成功时 provider/本地
      // 数据已更新，行不会再回来；失败时行恢复显示。
      if (mounted) setState(() => _dismissedSections.remove(section));
    }
  }
}

/// §5.2：极简时间块（68×30、圆角 8、无描边、13.5sp w600 等宽数字）。
///
/// 仍是可点按钮（点按区域就是这个 68×30 的块），点开 showTimePicker。
class _SlotTimeChip extends StatelessWidget {
  const _SlotTimeChip({
    super.key,
    required this.text,
    required this.onTap,
    required this.semanticLabel,
  });

  final String text;
  final VoidCallback onTap;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Semantics(
      label: semanticLabel,
      button: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 68, minHeight: 48),
        child: InkWell(
          // WB_SPEC_235 跟进：节次时间 chip（上课/下课）= 轻点档
          onTap: () {
            AppHaptics.tap();
            onTap();
          },
          enableFeedback: false,
          borderRadius: BorderRadius.circular(8),
          child: Center(
            child: Container(
              constraints: const BoxConstraints(minWidth: 68),
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                // 浅色 #F3F4F6 / 深色 #222428（规格 §5.2 定值），无描边
                color: dark ? const Color(0xFF222428) : const Color(0xFFF3F4F6),
                borderRadius: BorderRadius.circular(8),
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  text,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                    // 等宽数字：两个块宽高一致，时间换位也不抖
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 可替换的「现在」时钟（WB_SPEC_264 T10）：运行时即 [DateTime.now]，
/// 仅测试锁定早/午/晚三个固定时刻时替换，避免整点分界跨分钟抖动。
DateTime Function() timeSettingsNow = DateTime.now;

/// 当前时段（§5）：06:00–12:00 上午、12:00–18:00 下午、18:00–次日 06:00 晚上。
///
/// 抽成纯函数便于测试；抽出来后「默认只展开当前时段」不依赖真实时钟注入。
enum TimeBand { morning, afternoon, evening }

TimeBand currentTimeBand(DateTime now) {
  final h = now.hour;
  if (h >= 6 && h < 12) return TimeBand.morning;
  if (h >= 12 && h < 18) return TimeBand.afternoon;
  return TimeBand.evening;
}

/// 三段折叠之一（WB_SPEC_236 §2）：弃用 ExpansionTile，改为自画段头 + AnimatedSize。
///
/// - 段头 52dp：GestureDetector(opaque) + Semantics(button + expanded)，无 ListTile / InkWell；
/// - 箭头：AnimatedRotation(0.0 ↔ 0.5, 160ms, easeOutCubic)，收起 onSurfaceVariant、展开 primary；
/// - 子项区：ClipRect + AnimatedSize(alignment: Alignment.topCenter, 160ms, easeOutCubic)，
///   展开时顶部带一条 0.5dp 缩进分隔线，从上往下卷帘展开。
class _BandTile extends StatefulWidget {
  const _BandTile({
    super.key,
    required this.title,
    required this.sectionRange,
    required this.expanded,
    required this.children,
    this.tailHint = false,
    this.timeRange,
  });

  final String title;

  /// 节次范围（如「（第 1–5 节）」），按实际分段点算
  final String sectionRange;

  final bool expanded;
  final List<Widget> children;
  final bool tailHint;

  /// 段头时段范围（如 08:00 – 12:00），空段为 null 时不显示
  final String? timeRange;

  @override
  State<_BandTile> createState() => _BandTileState();
}

class _BandTileState extends State<_BandTile> {
  late bool _expanded = widget.expanded;

  static const Duration _kAnimDuration = Duration(milliseconds: 160);

  void _toggle() {
    AppHaptics.select();
    setState(() {
      _expanded = !_expanded;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final dividerColor = dark
        ? Colors.white.withValues(alpha: SettingsLineFrame.kDarkDividerAlpha)
        : SettingsLineFrame.kLightDivider;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: _expanded,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _toggle,
            child: SizedBox(
              height: 52,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          Text(
                            widget.title,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurface,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              widget.sectionRange,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 13, color: scheme.outline),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (widget.timeRange != null)
                      Text(
                        widget.timeRange!,
                        style: TextStyle(
                          fontSize: 13.5,
                          color: scheme.outline,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    const SizedBox(width: 4),
                    AnimatedRotation(
                      turns: _expanded ? 0.5 : 0.0,
                      duration: _kAnimDuration,
                      curve: Curves.easeOutCubic,
                      child: Icon(
                        Icons.expand_more,
                        size: 24,
                        color: _expanded
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        ClipRect(
          child: AnimatedSize(
            alignment: Alignment.topCenter,
            duration: _kAnimDuration,
            reverseDuration: _kAnimDuration,
            curve: Curves.easeOutCubic,
            clipBehavior: Clip.antiAlias,
            child: _expanded
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Divider(
                        height: 1,
                        thickness: 0.5,
                        indent: 16,
                        endIndent: 16,
                        color: dividerColor,
                      ),
                      ...widget.children,
                      if (widget.tailHint)
                        const Padding(
                          padding: EdgeInsets.fromLTRB(16, 8, 16, 12),
                          child: Text(
                            '修改即时生效，周视图左侧时间轴将自动同步。',
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                    ],
                  )
                : const SizedBox(width: double.infinity, height: 0),
          ),
        ),
      ],
    );
  }
}

/// 段间间隔信息行（§5.1）：移到框外留白区，纯文字居中、无图标无 emoji、36dp 高。
///
/// 时长仍由上一段最后一节的 endTime 到下一段第一节的 startTime 自动算出。
Widget _buildIntervalRow(
    BuildContext context, String label, String from, String to) {
  final minutes = _minutesBetween(from, to);
  final colorScheme = Theme.of(context).colorScheme;
  return SizedBox(
    height: 36,
    child: Center(
      child: Text(
        '$label $from – $to · ${_formatDuration(minutes)}',
        style: TextStyle(color: colorScheme.outline, fontSize: 13),
      ),
    ),
  );
}

/// WB_SPEC_228 §4.4《节次数量与分段规则》的正文（作息父页第 1 行入口进来）。
///
/// 原作息页 4 张卡里的控件按 §4.4 归进三个线框组，provider、校验、
/// 落库、SnackBar 文案一字未动；第 3 层全平铺。
class SectionRulesBody extends ConsumerStatefulWidget {
  const SectionRulesBody({super.key});

  @override
  ConsumerState<SectionRulesBody> createState() => _SectionRulesBodyState();
}

class _SectionRulesBodyState extends ConsumerState<SectionRulesBody> {
  bool _changingSections = false;

  @override
  Widget build(BuildContext context) {
    final slots = ref.watch(timeSlotsProvider).value ?? [];
    final courses = ref.watch(coursesProvider).value ?? [];
    final segSettings = ref.watch(segmentSettingsProvider).value;
    final lunch = segSettings?.lunchAfterSection ?? 5;
    final dinner = segSettings?.dinnerAfterSection ?? 9;
    final maxSection = slots.isEmpty ? 12 : slots.length;
    final band = ref.watch(bandSettingsProvider).value ?? const BandSettings();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsLineFrame(
          title: '节次数量',
          children: [
            _StepperRow(
              title: '每日节次总数',
              subtitle: '可自定义 4 ~ 20 节',
              value: slots.length,
              min: 4,
              max: 20,
              enabled: !_changingSections,
              onChanged: (v) => _changeSectionCount(
                  context, ref, v, slots.length, courses),
            ),
          ],
        ),
        SettingsLineFrame(
          title: '分段设置',
          children: [
            _StepperRow(
              title: '第几节课后开始午间',
              value: lunch,
              valueLabel: '第 $lunch 节后',
              min: 1,
              max: dinner - 1,
              onChanged: (v) => ref
                  .read(segmentSettingsProvider.notifier)
                  .setLunchAfterSection(v),
            ),
            _StepperRow(
              title: '第几节课后开始晚间',
              value: dinner,
              valueLabel: '第 $dinner 节后',
              min: lunch + 1,
              max: maxSection,
              onChanged: (v) => ref
                  .read(segmentSettingsProvider.notifier)
                  .setDinnerAfterSection(v),
            ),
          ],
        ),
        SettingsLineFrame(
          title: '课表午间与晚间分隔',
          children: [
            SettingsSwitchRow(
              title: '显示午间分隔条',
              subtitle: '显示在上午与下午之间',
              value: band.lunchVisible,
              onChanged: (v) => ref
                  .read(bandSettingsProvider.notifier)
                  .setLunchVisible(v),
            ),
            _TimeRow(
              title: '午间开始',
              value: band.lunchStart,
              onTap: () => _pickBandTime(context, ref,
                  lunch: true, isStart: true),
            ),
            _TimeRow(
              title: '午间结束',
              value: band.lunchEnd,
              onTap: () => _pickBandTime(context, ref,
                  lunch: true, isStart: false),
            ),
            SettingsSwitchRow(
              title: '显示晚间分隔条',
              subtitle: '显示在下午与晚上之间',
              value: band.dinnerVisible,
              onChanged: (v) => ref
                  .read(bandSettingsProvider.notifier)
                  .setDinnerVisible(v),
            ),
            _TimeRow(
              title: '晚间开始',
              value: band.dinnerStart,
              onTap: () => _pickBandTime(context, ref,
                  lunch: false, isStart: true),
            ),
            _TimeRow(
              title: '晚间结束',
              value: band.dinnerEnd,
              onTap: () => _pickBandTime(context, ref,
                  lunch: false, isStart: false),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _changeSectionCount(BuildContext context, WidgetRef ref,
      int target, int current, List<Course> courses) async {
    if (_changingSections) return;
    setState(() => _changingSections = true);
    try {
      final notifier = ref.read(timeSlotsProvider.notifier);
      if (target > current) {
        for (var i = current; i < target; i++) {
          final before = ref.read(timeSlotsProvider).valueOrNull?.length;
          await notifier.addSection();
          final after = ref.read(timeSlotsProvider).valueOrNull?.length;
          if (before != null && after != null && after <= before) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('已达当天 23:59 上限，无法继续增加节次')),
              );
            }
            break;
          }
        }
      } else if (target < current) {
      final affected = courses.where((c) => c.endSection > target).length;
      if (affected > 0) {
        final ok = await showAppConfirmDialog(
          context,
          title: '减少节次',
          message: '第 ${target + 1} 节及之后仍有 $affected 门课程，'
              '减少后这些课程将无对应上课时间，是否继续？',
          confirmLabel: '确定减少',
        );
        if (ok != true) return;
      }
      for (var i = current; i > target; i--) {
        await notifier.removeLastSection();
      }
      }
    } finally {
      if (mounted) setState(() => _changingSections = false);
    }
  }

  Future<void> _pickBandTime(
    BuildContext context,
    WidgetRef ref, {
    required bool lunch,
    required bool isStart,
  }) async {
    final band = ref.read(bandSettingsProvider).value ?? const BandSettings();
    final current = isStart
        ? (lunch ? band.lunchStart : band.dinnerStart)
        : (lunch ? band.lunchEnd : band.dinnerEnd);
    final picked = await showTimePicker(
      context: context,
      initialTime: _parseTimeOfDay(current),
      helpText: lunch ? '午间时间' : '晚间时间',
    );
    if (picked == null) return;
    final text =
        '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
    final start = isStart ? text : (lunch ? band.lunchStart : band.dinnerStart);
    final end = isStart ? (lunch ? band.lunchEnd : band.dinnerEnd) : text;
    final ok = lunch
        ? await ref.read(bandSettingsProvider.notifier).setLunchTime(start, end)
        : await ref
            .read(bandSettingsProvider.notifier)
            .setDinnerTime(start, end);
    if (!ok && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('开始时间必须早于结束时间')),
      );
    }
  }

  TimeOfDay _parseTimeOfDay(String hhmm) {
    final parts = hhmm.split(':');
    if (parts.length < 2) return const TimeOfDay(hour: 0, minute: 0);
    return TimeOfDay(
      hour: (int.tryParse(parts[0]) ?? 0).clamp(0, 23),
      minute: (int.tryParse(parts[1]) ?? 0).clamp(0, 59),
    );
  }
}

/// 步进器行（最小高 56dp / 带副标题 72dp，大字号可自然撑开）
class _StepperRow extends StatelessWidget {
  const _StepperRow({
    required this.title,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.subtitle,
    this.valueLabel,
    this.enabled = true,
  });

  final String title;
  final String? subtitle;
  final int value;
  final String? valueLabel;
  final int min;
  final int max;
  final ValueChanged<int> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: subtitle == null
            ? kSettingsSingleRowHeight
            : kSettingsDoubleRowHeight,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w500)),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(subtitle!,
                        style: TextStyle(
                            fontSize: 12, color: scheme.onSurfaceVariant)),
                  ],
                ],
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: '减少$title',
                  enableFeedback: false,
                  // WB_SPEC_235 §7：分钟数 ± 一格 = 选择档
                  onPressed: (enabled && value > min)
                      ? () {
                          AppHaptics.select();
                          onChanged(value - 1);
                        }
                      : null,
                  icon: const Icon(Icons.remove_circle_outline),
                ),
                Text(valueLabel ?? '$value',
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w600)),
                IconButton(
                  tooltip: '增加$title',
                  enableFeedback: false,
                  onPressed: (enabled && value < max)
                      ? () {
                          AppHaptics.select();
                          onChanged(value + 1);
                        }
                      : null,
                  icon: const Icon(Icons.add_circle_outline),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 休息时段起止时间行（最小高 56dp，大字号可自然撑开）
class _TimeRow extends StatelessWidget {
  const _TimeRow({
    required this.title,
    required this.value,
    required this.onTap,
  });

  final String title;
  final String value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      // WB_SPEC_235 跟进：午间/晚间时间行 = 轻点档
      onTap: () {
        AppHaptics.tap();
        onTap();
      },
      enableFeedback: false,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: kSettingsSingleRowHeight),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              Expanded(
                child: Text(title,
                    style: const TextStyle(fontWeight: FontWeight.w500)),
              ),
              Text(
                value,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 将 "HH:mm" 转为当天分钟数
int _toMinutes(String hhmm) {
  final parts = hhmm.split(':');
  if (parts.length < 2) return 0;
  return (int.tryParse(parts[0]) ?? 0) * 60 + (int.tryParse(parts[1]) ?? 0);
}

/// 两时刻间隔分钟数（跨天则按次日凌晨计）
int _minutesBetween(String from, String to) {
  var m = _toMinutes(to) - _toMinutes(from);
  if (m < 0) m += 24 * 60;
  return m;
}

/// 间隔时长文案：满 1 小时用「约 X 小时[ Y 分钟]」，不足 1 小时用「约 Y 分钟」
String _formatDuration(int minutes) {
  final h = minutes ~/ 60;
  final m = minutes % 60;
  if (h == 0) return '约 $m 分钟';
  if (m == 0) return '约 $h 小时';
  return '约 $h 小时 $m 分钟';
}
