import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../database/dao.dart';
import '../models/course.dart';
import '../models/time_slot.dart';
import '../models/ui_settings.dart';
import '../providers/providers.dart';
import '../services/backup_service.dart';
import '../services/fonts_service.dart';
import '../services/notification_service.dart';
import '../services/ongoing_notice_service.dart';
import '../services/permission_service.dart';
import '../services/widget_service.dart';
import '../ui/app_select_field.dart';
import '../ui/app_styles.dart';
import '../ui/grid_metrics.dart';
import '../ui/settings_icon_box.dart';
import '../ui/settings_entry_row.dart';
import '../ui/settings_line_frame.dart';
import '../utils/app_haptics.dart';
import '../utils/backup_codec.dart';
import '../utils/color_schemes.dart';
import '../utils/ics_export.dart';
import '../utils/morandi_palette.dart';
import '../utils/override_effect.dart';
import '../utils/slot_layout.dart';
import '../utils/term_start_date_helper.dart';
import '../utils/widget_style.dart';
import '../widgets/app_dialog.dart';
import '../widgets/course_card.dart';
import '../widgets/empty_state.dart';

/// 设置分类子页（WB_SPEC_205 第 1 节·QQ 式分级）
///
/// 设置首页只留分组标题 + 每类一行入口，点进分类才到本文件的各子页。
/// 这些子页里的控件与业务逻辑全部从 settings_page.dart **原样搬来**（搬家），
/// 不许丢项、不许改行为：
/// - [SemesterSettingsPage]（/settings-semester）：学期名称 / 开学日期 / 总周数
/// - [AppearanceSettingsPage]（/settings-appearance）：实时预览 + 8 行入口（WB_SPEC_228）
/// - [RemindersSettingsPage]（/settings-reminders）：上课提醒 / 上课播报 / 常驻通知 / 提前提醒
/// - [DataSettingsPage]（/settings-data）：导入 / 学期管理 / 备份 / 恢复 / 导出 ICS / 数据管理
/// - [WidgetSettingsPage]（/settings-widget）：桌面小组件说明 + 立即刷新桌面小部件 / 部件状态（WB_SPEC_219）
///
/// 2.0.7（WB_SPEC_208 第 2 节）Taste 化只动布局与层级：同一节内连续行之间用 1px
/// 分隔线（现有主题 dividerColor）、节与节之间间距统一 24（`AppSpacing.group`）、
/// 节标题主文字色 + semibold、行标题 medium。设置项、顺序、默认值、保存逻辑、
/// 校验、跳转、控件类型与颜色一律不动。

/// 实时预览「今天整列边框」覆盖层的 Key：测试据此断言开关开/关时该层的有无。
const Key kPreviewTodayHighlightKey = ValueKey('preview_today_highlight');

/// WB_SPEC_233 §2：预览的两条基准分界线（表头下沿 / 时间列右沿）。
///
/// 它们与 `showGridLines` 开关无关、恒定显示；课程区十字线仍只在开关打开时画。
const Key kPreviewHeaderBaselineKey = ValueKey('preview_header_baseline');
const Key kPreviewAxisBaselineKey = ValueKey('preview_axis_baseline');

/// 把同一组内连续行用轻量分隔线隔开（与 settings_page 的 Taste 口径一致）。
///
/// WB_SPEC_222：分隔线 thickness 0.5、outlineVariant 20%，对齐标题文字左缘。
/// 组内行都有 leading 槽时文字左缘在 x=72（ListTile 标题起始位置是
/// max(minLeadingWidth=40, leading 宽) + horizontalTitleGap=16，再加内容边距左 16；
/// Argon 给的 64 漏算了 40dp leading 槽宽，已纠正），此时 indent 取 72。
/// 组内行没有 leading（如 _SliderRow、无 secondary 的 SwitchListTile）时文字左缘
/// 在 x=16，调用处须传 indent: 16，否则分隔线会越过文字左缘（222 复审 Bug 4）。
/// 只作用于「行与行之间」，节标题、预览、下拉、色板等非行控件不走这里。
List<Widget> _divideRows(ColorScheme scheme, List<Widget> rows,
    {double indent = 72}) {
  return [
    for (var i = 0; i < rows.length; i++) ...[
      if (i > 0)
        Divider(
          height: 1,
          thickness: 0.5,
          color: scheme.outlineVariant.withValues(alpha: 0.2),
          indent: indent,
          endIndent: 16,
        ),
      rows[i],
    ],
  ];
}

/// 行尾小箭头（WB_SPEC_222：20dp、onSurfaceVariant 60%）。
///
/// 单独成组件是因为各行处于不同的 builder 作用域（Consumer 的 ctx、
/// FutureBuilder 的 ctx 等），直接取 Theme 不方便。
class _Chevron extends StatelessWidget {
  const _Chevron();

  @override
  Widget build(BuildContext context) {
    return Icon(
      Icons.chevron_right,
      size: 20,
      color: Theme.of(context)
          .colorScheme
          .onSurfaceVariant
          .withValues(alpha: 0.6),
    );
  }
}

/// 学期设置子页：学期名称（只读）、开学日期、总周数
class SemesterSettingsPage extends ConsumerWidget {
  const SemesterSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final semesterAsync = ref.watch(currentSemesterProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('学期设置'), centerTitle: true),
      body: semesterAsync.when(
        data: (semester) => ListView(
          children: _divideRows(Theme.of(context).colorScheme, [
            ListTile(
              leading: const SettingsIconBox(icon: Icons.badge_outlined, category: SettingsIconCategory.schedule),
              title: const Text(
                '学期名称',
                style: TextStyle(fontWeight: FontWeight.w500),
              ),
              subtitle: Text(semester.name),
            ),
            ListTile(
              leading: const SettingsIconBox(icon: Icons.event_outlined, category: SettingsIconCategory.schedule),
              title: const Text(
                '开学日期',
                style: TextStyle(fontWeight: FontWeight.w500),
              ),
              subtitle: Text('${semester.startDate}（自动对齐到当周周一）'),
              trailing: const _Chevron(),
              // WB_SPEC_235 跟进：设置子页入口行（开学日期 = 选择档）
              onTap: () {
                AppHaptics.select();
                _pickStartDate(context, ref, semester.startDate);
              },
              enableFeedback: false,
            ),
            ListTile(
              leading: const SettingsIconBox(icon: Icons.view_week_outlined, category: SettingsIconCategory.schedule),
              title: const Text(
                '总周数',
                style: TextStyle(fontWeight: FontWeight.w500),
              ),
              subtitle: Text('${semester.totalWeeks} 周'),
              trailing: const _Chevron(),
              // WB_SPEC_235 跟进：设置子页入口行 = 轻点档
              onTap: () {
                AppHaptics.tap();
                _editTotalWeeks(context, ref, semester.totalWeeks);
              },
              enableFeedback: false,
            ),
          ]),
        ),
        loading: () => const Center(child: CircularProgressIndicator()),
        // 数据库异常兜底：图标 + 中文说明 + 重试入口，不允许白屏/闪退
        error: (e, _) => EmptyState(
          icon: Icons.error_outline,
          title: '设置加载失败',
          message: '$e',
          actionLabel: '重试',
          onAction: () => ref.read(currentSemesterProvider.notifier).reload(),
        ),
      ),
    );
  }

  Future<void> _pickStartDate(
    BuildContext context,
    WidgetRef ref,
    String current,
  ) async {
    final rawInitial = DateTime.tryParse(current) ?? DateTime.now();
    final initial = TermStartDateHelper.clampDate(
      rawInitial,
      DateTime(2020, 1, 1),
      DateTime(2035, 12, 31),
    );
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2020, 1, 1),
      lastDate: DateTime(2035, 12, 31),
      helpText: '选择开学日期',
    );
    if (picked == null) return;
    // 开学日期按所选原样存；第 1 周从当周周一开始算（周数计算内部对齐）
    final pickedDate = DateTime(picked.year, picked.month, picked.day);
    final old = ref.read(currentSemesterProvider).value;
    if (old == null) return;
    try {
      // 走学期管理页「编辑学期」的同一个入口（2.0.0 复审 C3）：改库 → 同步内存
      // → 刷列表 → 浏览周钳制 → 提醒重排 / 常驻通知 / 小部件三联动，
      // 与管理页改同一门数据走同一条路，口径不再分叉
      await ref.read(semestersProvider.notifier).updateSemester(
            old.copyWith(startDate: DateFormat('yyyy-MM-dd').format(pickedDate)),
          );
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('开学日期已更新')));
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存失败：$e')));
      }
    }
  }

  Future<void> _editTotalWeeks(
    BuildContext context,
    WidgetRef ref,
    int current,
  ) async {
    final result = await showDialog<int>(
      context: context,
      builder: (_) => _TotalWeeksEditDialog(initialWeeks: current),
    );
    if (result == null) return;
    final notifier = ref.read(currentSemesterProvider.notifier);
    final old = ref.read(currentSemesterProvider).valueOrNull;
    if (old == null) return;
    try {
      await notifier.updateSemester(old.copyWith(totalWeeks: result));
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('总周数已更新')));
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存失败：$e')));
      }
    }
  }
}

/// 总周数编辑弹窗（F48②）：独立 StatefulWidget 持有并在 dispose 释放控制器，
/// 校验失败改为输入框内联 errorText，避免 SnackBar 落在弹窗背后。
class _TotalWeeksEditDialog extends StatefulWidget {
  const _TotalWeeksEditDialog({required this.initialWeeks});
  final int initialWeeks;

  @override
  State<_TotalWeeksEditDialog> createState() => _TotalWeeksEditDialogState();
}

class _TotalWeeksEditDialogState extends State<_TotalWeeksEditDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: '${widget.initialWeeks}');
  String? _errorText;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final v = int.tryParse(_controller.text.trim());
    if (v == null || v < 1 || v > 30) {
      setState(() => _errorText = '请输入 1~30 之间的周数');
      return;
    }
    Navigator.pop(context, v);
  }

  @override
  Widget build(BuildContext context) {
    return AppDialog(
      title: '设置总周数',
      content: TextField(
        controller: _controller,
        keyboardType: TextInputType.number,
        decoration: InputDecoration(
          hintText: '如 20',
          suffixText: '周',
          errorText: _errorText,
        ),
        onChanged: (_) {
          if (_errorText != null) setState(() => _errorText = null);
        },
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        // WB_SPEC_235 跟进 §1-15 / §4：弹窗按钮走标准 action 构造
        AppDialogAction(
          label: '取消',
          onPressed: () => Navigator.pop(context),
        ),
        AppDialogAction(
          label: '保存',
          primary: true,
          // 保存类 → 中档（§2）
          haptic: AppDialogHaptic.medium,
          onPressed: _submit,
        ),
      ],
    );
  }
}

/// 外观子页（WB_SPEC_219 第 2 节）：实时预览置页首，其余条目按 4 组重排。
///
/// 预览吸顶（SliverPersistentHeader）与现有「ListView + 单一 _AppearanceGroup」
/// 结构冲突：预览高度动态依赖 ui.cellHeight（44–96）与 columnCount，改造成
/// slivers 需拆分预览网格参数计算、并会改动现有 widget 测试依赖的 ListView 结构。
/// 按规格书 2.2 允许的退路，退为「页面第 1 项不吸顶」：预览区仍是列表首个
/// 可视块，网格参数计算逻辑原样留在 [_AppearanceGroup] 内，未搬动。
class AppearanceSettingsPage extends StatelessWidget {
  const AppearanceSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('外观'), centerTitle: true),
      body: ListView(
        children: const [_AppearanceGroup()],
      ),
    );
  }
}

/// 提醒子页：上课提醒 / 上课播报 / 今日课程常驻通知 / 提前提醒
///
/// WB_SPEC_231 第 4.2–4.4 节起改成「用到时才申请权限」：
/// - 上课提醒、今日课程常驻通知两个开关在打开前先查通知权限，被拒时开关保持
///   关闭并弹带引导的确认框（不再出现「开关亮着、提醒收不到」的假开启）；
/// - 精确闹钟未授权时开关仍保持开（照旧降级为非精确排期），开关行下方常驻一行
///   轻量提示，点按跳系统「闹钟和提醒」页，授权后自动消失；
/// - 首次成功开启提醒后只提示一次电池优化（标记 `battery_hint_shown`）。
class RemindersSettingsPage extends ConsumerStatefulWidget {
  const RemindersSettingsPage({super.key});

  @override
  ConsumerState<RemindersSettingsPage> createState() =>
      _RemindersSettingsPageState();
}

class _RemindersSettingsPageState extends ConsumerState<RemindersSettingsPage>
    with WidgetsBindingObserver {
  /// 电池优化轻提示的一次性标记键（只写 '1'）
  static const String _batteryHintKey = 'battery_hint_shown';

  /// 精确闹钟当前未授权（只有在提醒开关已开时才展示那条轻量提示）
  bool _exactAlarmMissing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshExactAlarmState();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// 从系统设置页授权回来（经 Home 切回，不经过拨开关/点提示的路径）时补刷一次，
  /// 否则已授权了降级提示行还残留着（Kimi 复审 Bug 5）。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshExactAlarmState();
  }

  /// 查一次精确闹钟状态：进页面时、每次拨动提醒开关后、从系统页返回后
  Future<void> _refreshExactAlarmState() async {
    bool exact;
    try {
      exact = await NotificationService.instance.canScheduleExact();
    } catch (e) {
      // 插件没就绪（测试环境 / 通道异常）时查不出来：按「已授权」处理，
      // 宁可不显示降级提示，也不要让设置页崩在这里
      debugPrint('读取精确闹钟状态失败：$e');
      exact = true;
    }
    if (!mounted) return;
    setState(() => _exactAlarmMissing = !exact);
  }

  @override
  Widget build(BuildContext context) {
    // WB_SPEC_222：组内分隔线颜色取自当前主题。
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('提醒'), centerTitle: true),
      body: ListView(
        children: [
          Consumer(
            builder: (ctx, ref, _) {
              final settings = ref.watch(reminderSettingsProvider);
              return settings.when(
                data: (s) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SwitchListTile(
                      secondary: const SettingsIconBox(icon: Icons.notifications_active_outlined, category: SettingsIconCategory.reminder),
                      title: const Text(
                        '上课提醒',
                        style: TextStyle(fontWeight: FontWeight.w500),
                      ),
                      subtitle: const Text('每节课前提醒；应用被系统清理后仍可准时提醒'),
                      value: s.enabled,
                      // WB_SPEC_235 §7：这三行是裸 SwitchListTile（没走
                      // SettingsSwitchRow），震动要在这里自己包一下
                      onChanged: (v) {
                        AppHaptics.select();
                        _onReminderToggle(v);
                      },
                      enableFeedback: false,
                    ),
                    // 精确闹钟未授权且提醒已开：轻量提示，点按跳系统「闹钟和提醒」页
                    if (s.enabled && _exactAlarmMissing) _exactAlarmHint(scheme),
                  ],
                ),
                loading: () => const ListTile(
                  leading: SettingsIconBox(icon: Icons.notifications_active_outlined, category: SettingsIconCategory.reminder),
                  title: Text('上课提醒'),
                  subtitle: Text('加载中…'),
                ),
                error: (e, _) => ListTile(
                  leading: const SettingsIconBox(icon: Icons.notifications_active_outlined, category: SettingsIconCategory.reminder),
                  title: const Text('上课提醒'),
                  subtitle: Text('加载失败：$e'),
                ),
              );
            },
          ),
          Divider(
            height: 1,
            thickness: 0.5,
            color: scheme.outlineVariant.withValues(alpha: 0.2),
            indent: 72,
            endIndent: 16,
          ),
          // 上课播报（2.0.2 起从「外观」页归入提醒组）：主页顶部状态条开关
          Consumer(
            builder: (ctx, ref, _) {
              final ui =
                  ref.watch(uiSettingsProvider).value ?? const UiSettings();
              return SwitchListTile(
                secondary: const SettingsIconBox(icon: Icons.campaign_outlined, category: SettingsIconCategory.reminder),
                title: const Text(
                  '上课播报',
                  style: TextStyle(fontWeight: FontWeight.w500),
                ),
                subtitle: const Text('主页顶部显示当前与下一节课状态条，默认开启'),
                value: ui.showClassBroadcast,
                onChanged: (v) {
                  AppHaptics.select();
                  ref
                      .read(uiSettingsProvider.notifier)
                      .apply(ui.copyWith(showClassBroadcast: v));
                },
                enableFeedback: false,
              );
            },
          ),
          Divider(
            height: 1,
            thickness: 0.5,
            color: scheme.outlineVariant.withValues(alpha: 0.2),
            indent: 72,
            endIndent: 16,
          ),
          Consumer(
            builder: (ctx, ref, _) {
              final enabled = ref.watch(ongoingNoticeSettingsProvider);
              return enabled.when(
                data: (on) => SwitchListTile(
                  secondary: const SettingsIconBox(icon: Icons.pin_outlined, category: SettingsIconCategory.reminder),
                  title: const Text(
                    '今日课程常驻通知',
                    style: TextStyle(fontWeight: FontWeight.w500),
                  ),
                  subtitle: const Text('通知栏常驻显示今日剩余课程或明日课程预告'),
                  value: on,
                  onChanged: (v) {
                    AppHaptics.select();
                    _onOngoingToggle(v);
                  },
                  enableFeedback: false,
                ),
                loading: () => const ListTile(
                  leading: SettingsIconBox(icon: Icons.pin_outlined, category: SettingsIconCategory.reminder),
                  title: Text('今日课程常驻通知'),
                  subtitle: Text('加载中…'),
                ),
                error: (e, _) => ListTile(
                  leading: const SettingsIconBox(icon: Icons.pin_outlined, category: SettingsIconCategory.reminder),
                  title: const Text('今日课程常驻通知'),
                  subtitle: Text('加载失败：$e'),
                ),
              );
            },
          ),
          Divider(
            height: 1,
            thickness: 0.5,
            color: scheme.outlineVariant.withValues(alpha: 0.2),
            indent: 72,
            endIndent: 16,
          ),
          Consumer(
            builder: (ctx, ref, _) {
              final advance =
                  ref.watch(reminderSettingsProvider).value?.advanceMinutes ??
                  15;
              return ListTile(
                leading: const SettingsIconBox(icon: Icons.timer_outlined, category: SettingsIconCategory.reminder),
                title: const Text(
                  '提前提醒',
                  style: TextStyle(fontWeight: FontWeight.w500),
                ),
                subtitle: Text('提前 $advance 分钟'),
                trailing: const _Chevron(),
                // WB_SPEC_235 跟进：设置子页入口行 = 轻点档
                onTap: () {
                  AppHaptics.tap();
                  _pickAdvanceMinutes(ctx, ref);
                },
                enableFeedback: false,
              );
            },
          ),
        ],
      ),
    );
  }

  /// 精确闹钟降级提示：一行轻量文字（字号/字色沿用设置页副标题口径），点按跳设置
  Widget _exactAlarmHint(ColorScheme scheme) {
    return InkWell(
      // WB_SPEC_235 跟进：精确闹钟提示行 = 轻点档
      // WB_SPEC_261 §5：补圆角 8，避免长按整行空白高亮像空框。
      borderRadius: BorderRadius.circular(8),
      onTap: () async {
        AppHaptics.tap();
        await PermissionService.instance.openExactAlarmSettings();
        await _refreshExactAlarmState();
      },
      enableFeedback: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(72, 0, 16, 12),
        child: Row(
          children: [
            Icon(Icons.info_outline, size: 16, color: scheme.outline),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '精确闹钟未授权，提醒可能延迟数分钟',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 上课提醒开关：严格两步事务（WB_SPEC_231 第 4.2 节）
  ///
  /// 第一步通知权限被拒 → 开关**绝不**变成 true（不写库），弹带引导的确认框；
  /// 第二步通知通过后先落库（开关正式变 true），再查精确闹钟——未授权只降级为
  /// 非精确排期 + 常驻轻量提示，开关保持开。
  Future<void> _onReminderToggle(bool value) async {
    final notifier = ref.read(reminderSettingsProvider.notifier);
    if (!value) {
      // 关闭：直接落库，不申请权限、不弹框（规格第 4.2 节末）
      await notifier.setEnabled(false);
      return;
    }
    // 第一步：核心必选权限——通知
    final granted =
        await NotificationService.instance.ensureNotificationPermission();
    if (!granted) {
      if (!mounted) return;
      final go = await showAppConfirmDialog(
        context,
        title: '需要通知权限',
        message: '发送上课提醒需要通知权限，是否前往系统设置开启？',
        confirmLabel: '去设置',
        cancelLabel: '暂不',
      );
      if (go == true) await PermissionService.instance.openAppDetails();
      return;
    }
    // 第二步：增强权限——精确闹钟（先落库，开关正式变 true）
    await notifier.setEnabled(true);
    if (!mounted) return;
    await _refreshExactAlarmState();
    if (_exactAlarmMissing && mounted) {
      await _showExactAlarmGuide(context);
    }
    await _maybeShowBatteryHint();
  }

  /// 今日课程常驻通知开关：与上课提醒第一步同一套事务（WB_SPEC_231 第 4.3 节）
  ///
  /// 只在用户手动拨开关时检查权限——进主页时不弹、不申请（否则又变回冷启动
  /// 要权限）；Android 13+ 全新安装默认值 true 但没权限时发不出通知属正常现象。
  Future<void> _onOngoingToggle(bool value) async {
    final notifier = ref.read(ongoingNoticeSettingsProvider.notifier);
    if (!value) {
      await notifier.setEnabled(false);
      return;
    }
    final granted =
        await NotificationService.instance.ensureNotificationPermission();
    if (!granted) {
      if (!mounted) return;
      final go = await showAppConfirmDialog(
        context,
        title: '需要通知权限',
        message: '常驻显示今日课程需要通知权限，是否前往系统设置开启？',
        confirmLabel: '去设置',
        cancelLabel: '暂不',
      );
      if (go == true) await PermissionService.instance.openAppDetails();
      return;
    }
    await notifier.setEnabled(true);
  }

  /// 电池优化轻提示：只在**首次**成功开启提醒后出现一次（规格第 4.4 节）
  ///
  /// 跳系统电池优化列表页（ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS），
  /// 所以文案写「在列表里找到小马课表设为不优化」，不承诺一键搞定。
  Future<void> _maybeShowBatteryHint() async {
    if (!mounted) return;
    try {
      final shown = await Dao.instance.getSetting(_batteryHintKey);
      if (shown == '1') return;
      await Dao.instance.setSetting(_batteryHintKey, '1');
    } catch (e) {
      // 标记读写失败就让提示再来一次，绝不影响开关本身
      debugPrint('电池优化提示标记读写失败：$e');
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text(
          '为防止系统后台清理导致漏报，建议于电池优化列表中将小马课表设为「不优化」',
        ),
        duration: const Duration(seconds: 6),
        action: SnackBarAction(
          label: '去设置',
          // WB_SPEC_235 跟进：SnackBar 里的动作按钮 = 轻点档
          onPressed: () {
            AppHaptics.tap();
            PermissionService.instance.openBatterySettings();
          },
        ),
      ),
    );
  }

  /// 精确闹钟授权引导对话框（拒绝也不闪退，只是提醒可能延迟）
  Future<void> _showExactAlarmGuide(BuildContext context) async {
    final go = await showAppConfirmDialog(
      context,
      title: '开启精确闹钟',
      message: '为保证应用被系统清理后提醒仍准时，请在系统设置中允许「闹钟和提醒」权限。'
          '拒绝亦可继续使用，但提醒可能略有延迟。',
      confirmLabel: '去设置',
      cancelLabel: '暂不',
    );
    if (go == true) {
      // requestExactAlarmsPermission 会跳系统「闹钟和提醒」设置页
      await NotificationService.instance.requestExactAlarmPermission();
      await _refreshExactAlarmState();
    }
  }

  /// 提前分钟选择（5/10/15/30，默认 15）
  /// WB_SPEC_256 §3.3 / §7：改用统一 showAppSelectSheet
  Future<void> _pickAdvanceMinutes(BuildContext context, WidgetRef ref) async {
    const options = [5, 10, 15, 30];
    final current =
        ref.read(reminderSettingsProvider).value?.advanceMinutes ?? 15;
    final picked = await showAppSelectSheet<int>(
      context: context,
      title: '提前提醒时间',
      currentValue: current,
      options: [
        for (final o in options)
          AppSelectOption<int>(value: o, shortLabel: '$o 分钟'),
      ],
    );
    // WB_SPEC_256 复审优化：await 弹层期间页面可能被销毁，ref.read 前先守卫，
    // 否则 WidgetRef 已失效会抛异常（常见 async-gap 坑）。
    if (!context.mounted) return;
    if (picked != null) {
      await ref
          .read(reminderSettingsProvider.notifier)
          .setAdvanceMinutes(picked);
    }
  }
}

/// 数据备份与换机子页：导入课表 / 学期管理 / 备份到文件 / 从备份恢复 /
/// 导出课表（ICS）/ 数据管理，共 6 行（2.0.2 起由「高级与数据」拆解并入；
/// 2.1.7 WB_SPEC_218 第 ③/④ 节改名为「数据备份与换机」，顶部加纯本地存储提示条）。
class DataSettingsPage extends ConsumerStatefulWidget {
  const DataSettingsPage({super.key});

  @override
  ConsumerState<DataSettingsPage> createState() => _DataSettingsPageState();
}

class _DataSettingsPageState extends ConsumerState<DataSettingsPage> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    // WB_SPEC_222：组内分隔线颜色取自当前主题。
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('数据备份与换机'), centerTitle: true),
      body: ListView(
        children: [
          // 2.1.7（WB_SPEC_218 第 ③ 节）：删云同步后的纯本地存储说明，
          // 顶部 InfoBanner 常驻提示换机/重装前先导出备份，不弹全屏公告。
          const _LocalOnlyInfoBanner(),
          ListTile(
            leading: const SettingsIconBox(icon: Icons.upload_file_outlined, category: SettingsIconCategory.data),
            title: const _InfoTitle(
              title: '导入课表',
              message: '支持 ICS、图片 OCR 与 PDF 导入，含冲突检测',
            ),
            trailing: const _Chevron(),
            // WB_SPEC_235 跟进：设置子页入口行 = 轻点档
            onTap: () {
              AppHaptics.tap();
              Navigator.pushNamed(context, '/import');
            },
            enableFeedback: false,
          ),
          Divider(
            height: 1,
            thickness: 0.5,
            color: scheme.outlineVariant.withValues(alpha: 0.2),
            indent: 72,
            endIndent: 16,
          ),
          ListTile(
            leading: const SettingsIconBox(icon: Icons.school_outlined, category: SettingsIconCategory.data),
            title: const _InfoTitle(
              title: '学期管理',
              message: '新建、切换或删除学期',
            ),
            trailing: const _Chevron(),
            // WB_SPEC_235 跟进：设置子页入口行 = 轻点档
            onTap: () {
              AppHaptics.tap();
              Navigator.pushNamed(context, '/semester-manage');
            },
            enableFeedback: false,
          ),
          Divider(
            height: 1,
            thickness: 0.5,
            color: scheme.outlineVariant.withValues(alpha: 0.2),
            indent: 72,
            endIndent: 16,
          ),
          ListTile(
            leading: const SettingsIconBox(icon: Icons.backup_outlined, category: SettingsIconCategory.data),
            title: const _InfoTitle(
              title: '备份到文件',
              message: '将全部数据导出为 JSON 文件，用于换机或重装恢复',
            ),
            trailing: const _Chevron(),
            enabled: !_busy,
            // WB_SPEC_235 跟进：设置子页入口行 = 轻点档
            onTap: _busy
                ? null
                : () {
                    AppHaptics.tap();
                    _exportBackup(context);
                  },
            enableFeedback: false,
          ),
          Divider(
            height: 1,
            thickness: 0.5,
            color: scheme.outlineVariant.withValues(alpha: 0.2),
            indent: 72,
            endIndent: 16,
          ),
          ListTile(
            leading: const SettingsIconBox(icon: Icons.restore_outlined, category: SettingsIconCategory.data),
            // WB_SPEC_256 §7：「从备份恢复」入口行标题改为 error 色
            title: _InfoTitle(
              title: '从备份恢复',
              message: '选择备份 JSON 文件，恢复前将再次确认（覆盖现有数据）',
              titleColor: scheme.error,
            ),
            trailing: const _Chevron(),
            enabled: !_busy,
            // WB_SPEC_235 跟进：设置子页入口行 = 轻点档
            onTap: _busy
                ? null
                : () {
                    AppHaptics.tap();
                    _restoreBackup(context, ref);
                  },
            enableFeedback: false,
          ),
          Divider(
            height: 1,
            thickness: 0.5,
            color: scheme.outlineVariant.withValues(alpha: 0.2),
            indent: 72,
            endIndent: 16,
          ),
          ListTile(
            leading: const SettingsIconBox(icon: Icons.calendar_month_outlined, category: SettingsIconCategory.data),
            title: const _InfoTitle(
              title: '导出课表（ICS）',
              message: '将当前学期课表导出为日历文件，可分享或导入其他日历应用',
            ),
            trailing: const _Chevron(),
            enabled: !_busy,
            // WB_SPEC_235 跟进：设置子页入口行 = 轻点档
            onTap: _busy
                ? null
                : () {
                    AppHaptics.tap();
                    _exportIcs(context, ref);
                  },
            enableFeedback: false,
          ),
          Divider(
            height: 1,
            thickness: 0.5,
            color: scheme.outlineVariant.withValues(alpha: 0.2),
            indent: 72,
            endIndent: 16,
          ),
          ListTile(
            leading: const SettingsIconBox(icon: Icons.sd_storage_outlined, category: SettingsIconCategory.data),
            title: const _InfoTitle(
              title: '数据管理',
              message: '存储占用、备份快捷入口与恢复出厂',
            ),
            trailing: const _Chevron(),
            // WB_SPEC_235 跟进：设置子页入口行 = 轻点档
            onTap: () {
              AppHaptics.tap();
              Navigator.pushNamed(context, '/data-manage');
            },
            enableFeedback: false,
          ),
        ],
      ),
    );
  }

  /// 备份提示的附加文案（如某个字体超限没写进备份）；没有提示时为空串
  String _warnText(List<String> warnings) =>
      warnings.isEmpty ? '' : '\n${warnings.join('\n')}';

  /// 导出 JSON 全量备份：读库组装（含自定义字体）→ 用户选保存位置 → 落盘。
  /// 用户取消（返回 null）不算失败，静默返回。
  Future<void> _exportBackup(BuildContext context) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final bundle = await BackupService.instance.buildBackup(
        now: DateTime.now(),
      );
      // 缩进美化：备份要人肉应急查看/修改时更可读，体积代价可忽略
      const pretty = JsonEncoder.withIndent('  ');
      final stamp = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());
      final path = await BackupService.instance.saveTextFile(
        fileName: '小马课表备份_$stamp.json',
        content: pretty.convert(bundle.json),
        extension: 'json',
      );
      if (path == null) return;
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('备份已保存到：$path${_warnText(bundle.warnings)}')),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('备份导出失败：$e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 恢复备份后：提醒重排 → 常驻通知重建 + 排链（串行，理由见调用处注释）
  Future<void> _refreshNoticesAfterRestore() async {
    try {
      await NotificationService.instance.rescheduleAll();
      await OngoingNoticeService.instance.refresh();
    } catch (e) {
      debugPrint('恢复备份后刷新通知失败：$e');
    }
  }

  /// 从备份恢复：选文件 → 内存校验 → 二次确认（覆盖现有数据）→ 单事务恢复。
  /// 校验发生在确认弹窗之前，因此格式错误时数据库完全没被碰过，现有数据无损。
  Future<void> _restoreBackup(BuildContext context, WidgetRef ref) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final path = await BackupService.instance.pickJsonFile();
      if (path == null) return;
      final data = await BackupService.instance.readBackup(path);
      if (!context.mounted) return;

      // 二次确认：恢复是覆盖式操作且不可撤销，必须让用户明确知晓代价
      final confirmed = await showAppConfirmDialog(
        context,
        title: '确认恢复备份？',
        message: '备份中包含 ${data.semesters.length} 个学期、${data.courses.length} 门课程'
            '${data.courseOverrides.isEmpty ? '' : '、${data.courseOverrides.length} 条调课记录'}。'
            '\n\n恢复会覆盖现有全部数据（含节次时间与设置），且无法撤销。',
        confirmLabel: '覆盖并恢复',
        destructive: true,
      );
      if (confirmed != true || !context.mounted) return;

      // 恢复期间用对话框遮罩，禁止外部点击与系统返回键提前关闭，避免误 pop 掉设置页（F49①）
      var dialogOpen = true;
      var shouldClose = false;
      var closeScheduled = false;
      BuildContext? dialogCtx;
      final closing = showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) {
          dialogCtx = ctx;
          // A3：restore 若在首帧前已完成，dialogCtx 仍为 null，现有 pop 会跳过；
          // builder 跑到时 shouldClose 已真，post-frame 调度一次 pop，避免永久等待。
          if (shouldClose && !closeScheduled) {
            closeScheduled = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (dialogCtx != null && dialogCtx!.mounted) {
                Navigator.of(dialogCtx!).pop();
              }
            });
          }
          return const PopScope(
            canPop: false,
            child: AppDialog(
              title: '正在恢复',
              content: Row(
                children: [
                  CircularProgressIndicator(),
                  SizedBox(width: 20),
                  Text('正在恢复…'),
                ],
              ),
            ),
          );
        },
      ).whenComplete(() => dialogOpen = false);
      RestoreSummary? summary;
      Object? error;
      try {
        summary = await BackupService.instance.restore(data);
      } catch (e) {
        error = e;
      }
      // 无论成败先关进度框（仅关闭进度框自身路由）；事务失败会整体回滚，现有数据完好
      shouldClose = true;
      if (dialogOpen && dialogCtx != null && dialogCtx!.mounted) {
        Navigator.of(dialogCtx!).pop();
      }
      await closing;
      if (error != null || summary == null) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('恢复失败：$error\n现有数据未受影响，可放心重试')),
          );
        }
        return;
      }

      // 刷新所有读库的 Provider：app_settings 也被覆盖，
      // 主题/提醒/常驻通知设置必须一并重建，否则界面还停留在旧设置
      ref.invalidate(currentSemesterProvider);
      ref.invalidate(semestersProvider);
      ref.invalidate(timeSlotsProvider);
      ref.invalidate(coursesProvider);
      ref.invalidate(themeSettingsProvider);
      ref.invalidate(reminderSettingsProvider);
      ref.invalidate(ongoingNoticeSettingsProvider);
      ref.invalidate(notesProvider);
      ref.invalidate(courseOverridesProvider);
      ref.invalidate(segmentSettingsProvider);
      ref.invalidate(bandSettingsProvider);
      ref.invalidate(uiSettingsProvider);
      ref.invalidate(menuConfigProvider);
      ref.invalidate(autoCollapseWeekendProvider);
      ref.invalidate(showOtherWeeksProvider);
      ref.invalidate(onboardingDoneProvider);
      ref.read(displayWeekProvider.notifier).goToday();
      // 通知/常驻通知/小组件基于恢复后的数据重排刷新（内部均已捕获异常）。
      // 提醒重排与常驻通知重建必须串行：rescheduleAll 的 cancelAll 会连课程常驻
      // 通知一起清掉，并行时谁后到谁说了算（WB_SPEC_229 第 6.3 节）
      unawaited(WidgetService.instance.refreshWidgets());
      unawaited(_refreshNoticesAfterRestore());
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '恢复完成：${summary.semesters} 个学期、'
              '${summary.courses} 门课程'
              '${summary.courseOverrides > 0 ? '、${summary.courseOverrides} 条调课记录' : ''}',
            ),
          ),
        );
      }
    } catch (e) {
      // 文件读取/解析阶段的失败：数据库尚未被触碰，现有数据完好
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('恢复失败：$e\n现有数据未受影响，可放心重试')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 导出当前学期课表为 ICS 日历文件（逐周展开，每次上课一个事件）
  Future<void> _exportIcs(BuildContext context, WidgetRef ref) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final semester = ref.read(currentSemesterProvider).valueOrNull;
      if (semester == null) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('尚未加载当前学期，请稍后再试')));
        }
        return;
      }
      final courses = ref.read(coursesProvider).valueOrNull;
      if (courses == null || courses.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('当前学期没有课程，无需导出')));
        }
        return;
      }
      final result = IcsExporter.build(
        semester: semester,
        courses: courses,
        slots: ref.read(timeSlotsProvider).valueOrNull ?? const [],
        overrides: ref.read(courseOverridesProvider).valueOrNull ?? const [],
        now: DateTime.now(),
      );
      // 学期名进入文件名，过滤文件系统非法字符（Windows 同步盘也可能存这份文件）
      final safeName = semester.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      final path = await BackupService.instance.saveTextFile(
        fileName: '小马课表_${safeName}_课表.ics',
        content: result.content,
        extension: 'ics',
      );
      if (path == null) return;
      var msg = '已导出 ${result.eventCount} 节课：$path';
      if (result.skippedCount > 0) {
        msg += '\n（另有 ${result.skippedCount} 次因节次时间缺失被跳过）';
      }
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(msg)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('ICS 导出失败：$e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}

/// 纯本地存储提示条（WB_SPEC_218 第 ③ 节）：数据备份与换机页顶部的常驻说明。
///
/// 删云同步后 App 不再往云端同步数据，换机靠手动备份恢复。这条提示在备份页
/// 顶部常驻说明，不弹全屏公告，也不阻断任何操作。
class _LocalOnlyInfoBanner extends StatelessWidget {
  const _LocalOnlyInfoBanner();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      color: scheme.tertiaryContainer,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, size: 18, color: scheme.onTertiaryContainer),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '小马课表采用纯本地存储，不含云端同步。换机或重装前，'
              '请点击下方「备份到文件」，并保存至微信文件传输助手或系统下载目录。',
              style: TextStyle(
                fontSize: 13,
                color: scheme.onTertiaryContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 桌面小组件子页：说明文字搬进来，首页只留一行入口
class WidgetSettingsPage extends StatefulWidget {
  const WidgetSettingsPage({super.key});

  @override
  State<WidgetSettingsPage> createState() => _WidgetSettingsPageState();
}

class _WidgetSettingsPageState extends State<WidgetSettingsPage> {
  late Future<({int ts, int ids, String? error})> _statusFuture;

  /// 当前样式预设（WB_SPEC_281）；null = 还在读，样式区先占位防选中态闪跳。
  WidgetStylePreset? _preset;

  /// 当前磨砂强度（WB_SPEC_284）；null = 还在读。
  WidgetFrostLevel? _frost;

  /// 点选写入中锁（WB_SPEC_281）：防快速连点导致桌面停在中间档。
  bool _isUpdating = false;

  /// 深浅模式（WB_SPEC_292）；null = 还在读。
  WidgetThemeMode? _themeMode;

  @override
  void initState() {
    super.initState();
    _statusFuture = WidgetService.instance.debugStatus();
    WidgetService.instance.stylePreset().then((preset) {
      if (!mounted) return;
      setState(() => _preset = preset);
    });
    WidgetService.instance.frostLevel().then((level) {
      if (!mounted) return;
      setState(() => _frost = level);
    });
    WidgetService.instance.themeMode().then((mode) {
      if (!mounted) return;
      setState(() => _themeMode = mode);
    });
  }

  /// 点选预设：先乐观更新选中态与预览，再写偏好推桌面；写入期间锁住选项。
  Future<void> _selectPreset(WidgetStylePreset preset) async {
    if (_isUpdating || preset == _preset) return;
    AppHaptics.select();
    setState(() {
      _preset = preset;
      _isUpdating = true;
    });
    try {
      await WidgetService.instance.setStylePreset(preset);
    } finally {
      // WB_SPEC_282：锁兜底释放，写入异常或挂起也不把选项锁死。
      if (mounted) setState(() => _isUpdating = false);
    }
  }

  /// 点选磨砂强度：与预设同款乐观更新 + 写入锁（WB_SPEC_284）。
  Future<void> _selectFrost(WidgetFrostLevel level) async {
    if (_isUpdating || level == _frost) return;
    AppHaptics.select();
    setState(() {
      _frost = level;
      _isUpdating = true;
    });
    try {
      await WidgetService.instance.setFrostLevel(level);
    } finally {
      if (mounted) setState(() => _isUpdating = false);
    }
  }

  /// 点选深浅模式：与预设同款乐观更新 + 写入锁（WB_SPEC_292）。
  Future<void> _selectThemeMode(WidgetThemeMode mode) async {
    if (_isUpdating || mode == _themeMode) return;
    AppHaptics.select();
    setState(() {
      _themeMode = mode;
      _isUpdating = true;
    });
    try {
      await WidgetService.instance.setThemeMode(mode);
    } finally {
      if (mounted) setState(() => _isUpdating = false);
    }
  }

  void _reloadStatus() {
    if (!mounted) return;
    setState(() {
      _statusFuture = WidgetService.instance.debugStatus();
    });
  }

  @override
  Widget build(BuildContext context) {
    // WB_SPEC_222：组内分隔线颜色取自当前主题。
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('桌面小组件'), centerTitle: true),
      body: ListView(
        children: [
          // WB_SPEC_286：样式区栅格卡 + 一键添加（原长按说明行删除，
          // 降级为按钮小字与不支持时的说明弹层）。
          _WidgetStyleSection(
            preset: _preset,
            frost: _frost,
            themeMode: _themeMode,
            isUpdating: _isUpdating,
            systemDark: scheme.brightness == Brightness.dark,
            onPresetChanged: _selectPreset,
            onFrostChanged: _selectFrost,
            onThemeModeChanged: _selectThemeMode,
          ),
          const _PinWidgetButton(),
          Divider(
            height: 1,
            thickness: 0.5,
            color: scheme.outlineVariant.withValues(alpha: 0.2),
            indent: 72,
            endIndent: 16,
          ),
          // WB_SPEC_219：从外观页移入「立即刷新桌面小部件」「部件状态」，
          // 追加在「今日课程小组件」说明行之后，中间用 0.5 Divider 隔开；
          // 两项 onTap 逻辑、SnackBar 文案、FutureBuilder 逻辑一字不动。
          Divider(
            height: 1,
            thickness: 0.5,
            color: scheme.outlineVariant.withValues(alpha: 0.2),
            indent: 72,
            endIndent: 16,
          ),
          ListTile(
            leading: const SettingsIconBox(icon: Icons.widgets_outlined, category: SettingsIconCategory.appearance),
            title: const _InfoTitle(
              title: '立即刷新桌面小部件',
              message: '将最新课程重新推送至桌面小部件',
            ),
            // WB_SPEC_235 跟进复审 L1：补 enableFeedback: false 防双写
            enableFeedback: false,
            onTap: () async {
              AppHaptics.tap();
              await WidgetService.instance.refreshWidgets();
              if (!mounted) return;
              _reloadStatus();
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('已推送。若桌面仍不显示，请删除小部件后重新添加。')),
              );
            },
          ),
          Divider(
            height: 1,
            thickness: 0.5,
            color: scheme.outlineVariant.withValues(alpha: 0.2),
            indent: 72,
            endIndent: 16,
          ),
          // 部件自检状态（1.2.7）：Provider 回写的上次更新记录
          FutureBuilder<({int ts, int ids, String? error})>(
            future: _statusFuture,
            builder: (ctx, snap) {
              final d = snap.data;
              if (d == null || d.ts == 0) {
                return const ListTile(
                  leading: SettingsIconBox(icon: Icons.info_outline, category: SettingsIconCategory.system),
                  title: Text(
                    '部件状态',
                    style: TextStyle(fontWeight: FontWeight.w500),
                  ),
                  subtitle: Text('暂无小部件更新记录，请先添加桌面小部件'),
                );
              }
              final t = DateTime.fromMillisecondsSinceEpoch(d.ts);
              final hh = t.hour.toString().padLeft(2, '0');
              final mm = t.minute.toString().padLeft(2, '0');
              return ListTile(
                leading: const SettingsIconBox(icon: Icons.info_outline, category: SettingsIconCategory.system),
                title: const Text(
                  '部件状态',
                  style: TextStyle(fontWeight: FontWeight.w500),
                ),
                subtitle: Text(
                  d.error == null
                      ? '上次更新 $hh:$mm · 共 ${d.ids} 个小部件 · 无异常'
                      : '上次更新 $hh:$mm · 共 ${d.ids} 个小部件 · 异常：${d.error}',
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

/// 样式预览面板的 Key：测试据此断言预设/深浅切换时面板底色（WB_SPEC_281）。
const Key kWidgetStylePreviewKey = ValueKey('widget_style_preview');

/// 设置页 SegmentedButton 共用样式（与深浅模式行同款，WB_SPEC_256 口径：
/// 不用 compact + shrinkWrap，默认 40dp 视觉高 + padded 48dp 命中区）。
const ButtonStyle _segmentedButtonStyle = ButtonStyle(
  enableFeedback: false,
  padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 6)),
  textStyle: WidgetStatePropertyAll(TextStyle(fontSize: 12)),
);

/// 小部件样式区（WB_SPEC_281）：四档预设点选 + 模拟桌面预览 + 预览深浅切换。
/// 点选即时生效（预览与桌面同步变），不弹 SnackBar。
class _WidgetStyleSection extends StatelessWidget {
  const _WidgetStyleSection({
    required this.preset,
    required this.frost,
    required this.themeMode,
    required this.isUpdating,
    required this.systemDark,
    required this.onPresetChanged,
    required this.onFrostChanged,
    required this.onThemeModeChanged,
  });

  /// 当前预设；null = 还在读，整区等高占位防选中态闪跳。
  final WidgetStylePreset? preset;

  /// 当前磨砂强度；null = 还在读。
  final WidgetFrostLevel? frost;

  /// 写入中锁：true 时四档选项禁用，防快速连点竞态。
  final bool isUpdating;

  /// 深浅模式；null = 还在读。
  final WidgetThemeMode? themeMode;

  /// 系统当前是否深色（跟随档预览用）。
  final bool systemDark;

  final ValueChanged<WidgetStylePreset> onPresetChanged;
  final ValueChanged<WidgetFrostLevel> onFrostChanged;
  final ValueChanged<WidgetThemeMode> onThemeModeChanged;

  @override
  Widget build(BuildContext context) {
    final preset = this.preset;
    final scheme = Theme.of(context).colorScheme;
    // WB_SPEC_286 栅格化：样式区一张卡，标签列固定 72、控件列占满，
    // 三组分段按钮外框等宽对齐；行距统一 12。
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
      child: Card(
        margin: EdgeInsets.zero,
        elevation: 0,
        color: scheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                '小部件样式',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              Text(
                '原版为默认，玻璃三档透明度递增；点选即时生效',
                style: TextStyle(
                  fontSize: 13,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              if (preset == null || frost == null || themeMode == null)
                const SizedBox(
                  height: 280,
                  child: Center(child: CircularProgressIndicator()),
                )
              else ...[
                _WidgetStylePreview(
                  preset: preset,
                  frost: frost!,
                  dark: themeMode!.effectiveDark(systemDark: systemDark),
                ),
                const SizedBox(height: 16),
                _StyleRow(
                  label: '深浅模式',
                  child: SegmentedButton<WidgetThemeMode>(
                    segments: [
                      for (final m in WidgetThemeMode.values)
                        ButtonSegment<WidgetThemeMode>(
                          value: m,
                          label: Text(m.label),
                        ),
                    ],
                    selected: {themeMode!},
                    showSelectedIcon: false,
                    style: _segmentedButtonStyle,
                    onSelectionChanged: isUpdating
                        ? null
                        : (s) => onThemeModeChanged(s.first),
                  ),
                ),
                const SizedBox(height: 12),
                _StyleRow(
                  label: '玻璃档位',
                  child: SegmentedButton<WidgetStylePreset>(
                    segments: [
                      for (final p in WidgetStylePreset.values)
                        ButtonSegment<WidgetStylePreset>(
                          value: p,
                          label: Text(p.label),
                        ),
                    ],
                    selected: {preset},
                    showSelectedIcon: false,
                    style: _segmentedButtonStyle,
                    onSelectionChanged: isUpdating
                        ? null
                        : (s) => onPresetChanged(s.first),
                  ),
                ),
                const SizedBox(height: 12),
                _StyleRow(
                  label: '磨砂强度',
                  child: SegmentedButton<WidgetFrostLevel>(
                    segments: [
                      for (final f in WidgetFrostLevel.values)
                        ButtonSegment<WidgetFrostLevel>(
                          value: f,
                          label: Text(f.label),
                        ),
                    ],
                    selected: {frost!},
                    showSelectedIcon: false,
                    style: _segmentedButtonStyle,
                    onSelectionChanged: isUpdating
                        ? null
                        : (s) => onFrostChanged(s.first),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 栅格行（WB_SPEC_286）：标签列固定 72，控件列占满剩余宽度，
/// 所有行共用，保证控件外框左右边缘对齐。
class _StyleRow extends StatelessWidget {
  const _StyleRow({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(
          width: 72,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 14,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Expanded(child: child),
      ],
    );
  }
}

/// 一键添加小部件（WB_SPEC_286）：支持则拉系统弹窗；不支持或弹窗
/// 未拉起（2.5 秒内 App 未失焦，HyperOS 常见）弹手动添加说明。
class _PinWidgetButton extends StatefulWidget {
  const _PinWidgetButton();

  @override
  State<_PinWidgetButton> createState() => _PinWidgetButtonState();
}

class _PinWidgetButtonState extends State<_PinWidgetButton>
    with WidgetsBindingObserver {
  Timer? _fallbackTimer;
  bool _lostFocus = false;
  DateTime? _tapAt;

  /// 已跳权限页，返回后自动重试一次添加（WB_SPEC_287）。
  bool _retryAfterPermission = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    _fallbackTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _lostFocus = true;
    }
    // WB_SPEC_286 g 审查 BLOCK：系统弹窗快速取消也会失焦再恢复，
    // 5 秒内恢复视为未确认添加，弹中性说明兜底。
    if (state == AppLifecycleState.resumed && _retryAfterPermission) {
      _retryAfterPermission = false;
      _tapAt = null;
      _fallbackTimer?.cancel();
      if (mounted) _onTap();
      return;
    }
    if (state == AppLifecycleState.resumed && _tapAt != null) {
      final elapsed = DateTime.now().difference(_tapAt!);
      _tapAt = null;
      _fallbackTimer?.cancel();
      if (elapsed < const Duration(seconds: 5) && mounted) {
        _showManualSheet(neutral: true);
      }
    }
  }

  Future<void> _onTap() async {
    AppHaptics.tap();
    final supported = await WidgetService.instance.isPinSupported();
    if (!mounted) return;
    if (!supported) {
      _showManualSheet();
      return;
    }
    _lostFocus = false;
    _tapAt = DateTime.now();
    _fallbackTimer?.cancel();
    try {
      await WidgetService.instance.requestPin();
    } catch (_) {
      if (mounted) _showManualSheet();
      return;
    }
    _fallbackTimer = Timer(const Duration(milliseconds: 2500), () {
      if (mounted && !_lostFocus) {
        _tapAt = null;
        _showManualSheet();
      }
    });
  }

  void _showManualSheet({bool neutral = false}) {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '手动添加小部件',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
              ),
              if (neutral) ...[
                const SizedBox(height: 8),
                const Text('如果桌面上没出现小部件，可按以下步骤手动添加。'),
              ],
              const SizedBox(height: 16),
              const Text('1. 长按桌面空白处'),
              const SizedBox(height: 8),
              const Text('2. 点「添加小部件」或「窗口小工具」'),
              const SizedBox(height: 8),
              const Text('3. 找到「小马课表」，把今日课程小组件拖到桌面'),
              const SizedBox(height: 24),
              // WB_SPEC_287：HyperOS 需先开创建桌面快捷方式权限，
              // 开完返回自动重试添加。
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () async {
                    _retryAfterPermission = true;
                    Navigator.of(ctx).pop();
                    await WidgetService.instance.openShortcutPermission();
                  },
                  child: const Text('去开启「创建桌面快捷方式」权限'),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('知道了'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 52,
            child: FilledButton.icon(
              onPressed: _onTap,
              icon: const Icon(Icons.add_to_home_screen_outlined),
              label: const Text('添加到桌面'),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '点击后在系统弹窗中确认；也可长按桌面空白处手动添加。',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

/// 样式预览：示例壁纸底 + 面板 mock（WB_SPEC_281）。
/// 面板填充/描边/文字色与原生 drawable、colors 同源（WidgetStylePreset /
/// WidgetTextColors），保证预览与真机一致；不渲染真实 RemoteViews。
class _WidgetStylePreview extends StatelessWidget {
  const _WidgetStylePreview({
    required this.preset,
    required this.frost,
    required this.dark,
  });

  final WidgetStylePreset preset;
  final WidgetFrostLevel frost;
  final bool dark;

  /// 磨砂柔光覆盖（WB_SPEC_284）：渐变光泽 + 微粒整图，与原生覆盖层
  /// nine-patch 同参数（光泽 alpha/截止/底部压暗/强档底色洗）；原版或
  /// 磨砂关闭时无覆盖。微粒强度强档预览以 opacity 1 近似（原生烘焙
  /// 上限更高），其余档位按倍率缩放。
  BoxDecoration? _frostDecoration() {
    if (preset == WidgetStylePreset.original ||
        frost == WidgetFrostLevel.off) {
      return null;
    }
    // WB_SPEC_286：与原生覆盖层同参数表（光泽/洗色随档位拉开）。
    final s = frost.strength;
    final sheenAlpha = switch (frost) {
      WidgetFrostLevel.light => dark ? 0.09 : 0.14,
      WidgetFrostLevel.mid => dark ? 0.24 : 0.36,
      WidgetFrostLevel.strong => dark ? 0.38 : 0.55,
      WidgetFrostLevel.off => 0.0,
    };
    final cutoff = dark ? 0.32 : 0.38;
    final washAlpha = switch (frost) {
      WidgetFrostLevel.mid => dark ? 0.14 : 0.10,
      WidgetFrostLevel.strong => dark ? 0.34 : 0.28,
      _ => 0.0,
    };
    final wash = washAlpha == 0
        ? Colors.transparent
        : (dark ? Colors.black : Colors.white).withValues(alpha: washAlpha);
    final top = Color.alphaBlend(
      Colors.white.withValues(alpha: sheenAlpha.clamp(0.0, 1.0)),
      wash,
    );
    final bottomAlpha = switch (frost) {
      WidgetFrostLevel.light => 0.04,
      WidgetFrostLevel.mid => 0.10,
      WidgetFrostLevel.strong => 0.16,
      WidgetFrostLevel.off => 0.0,
    };
    final bottom = dark
        ? Color.alphaBlend(
            Colors.black.withValues(alpha: bottomAlpha),
            wash,
          )
        : wash;
    return BoxDecoration(
      borderRadius: BorderRadius.circular(16),
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [top, wash, wash, bottom],
        stops: [0, cutoff, 0.70, 1],
      ),
      image: DecorationImage(
        image: AssetImage(
          dark
              ? 'assets/icon/frost_grain_dark.png'
              : 'assets/icon/frost_grain_light.png',
        ),
        fit: BoxFit.cover,
        opacity: s.clamp(0.0, 1.0),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final stroke = preset.stroke(dark: dark);
    // 浅色文字带淡阴影（与 WidgetGlassText 对齐），深色阴影色透明不画。
    final shadow = dark
        ? null
        : const [
            Shadow(
              color: WidgetTextColors.lightShadow,
              offset: Offset(0, 1),
              blurRadius: 1.5,
            ),
          ];
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: CustomPaint(
        painter: const _SampleWallpaperPainter(),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Container(
            key: kWidgetStylePreviewKey,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: preset.fill(dark: dark),
              borderRadius: BorderRadius.circular(16),
              border: stroke == null
                  ? null
                  : Border.all(color: stroke, width: 1),
            ),
            foregroundDecoration: _frostDecoration(),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Flexible(
                      child: Text(
                        '大三下',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: WidgetTextColors.title(dark: dark),
                          shadows: shadow,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Flexible(
                      child: Text(
                        '12.12 第14周 周六',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.end,
                        style: TextStyle(
                          fontSize: 13,
                          color: WidgetTextColors.line(dark: dark),
                          shadows: shadow,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _previewRow(
                  shadow: shadow,
                  bar: const Color(0xFFE3B341),
                  name: '药理学实验',
                  sub: '12-人体解剖生理学实验室',
                  start: '14:00',
                  end: '17:10',
                ),
                const SizedBox(height: 12),
                _previewRow(
                  shadow: shadow,
                  bar: const Color(0xFF8FB996),
                  name: '计算机辅助药物设计',
                  sub: '16-222',
                  start: '18:00',
                  end: '19:25',
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _previewRow({
    required List<Shadow>? shadow,
    required Color bar,
    required String name,
    required String sub,
    required String start,
    required String end,
  }) {
    return Row(
      children: [
        Container(
          width: 4,
          height: 36,
          decoration: BoxDecoration(
            color: bar,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                  color: WidgetTextColors.title(dark: dark),
                  shadows: shadow,
                ),
              ),
              Text(
                sub,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: WidgetTextColors.sub(dark: dark),
                  shadows: shadow,
                ),
              ),
            ],
          ),
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              start,
              style: TextStyle(
                fontSize: 13,
                color: WidgetTextColors.line(dark: dark),
                shadows: shadow,
              ),
            ),
            Text(
              end,
              style: TextStyle(
                fontSize: 13,
                color: WidgetTextColors.line(dark: dark),
                shadows: shadow,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// 示例壁纸（WB_SPEC_281）：深青底 + 高对比度色块，模拟花壁纸的细节穿透，
/// 让用户预判玻璃档在真实壁纸下的可读性；不用柔和渐变。
class _SampleWallpaperPainter extends CustomPainter {
  const _SampleWallpaperPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = const Color(0xFF14555E);
    canvas.drawRect(Offset.zero & size, paint);
    paint.color = const Color(0xFFE8873A);
    canvas.drawCircle(
      Offset(size.width * 0.18, size.height * 0.85),
      size.width * 0.22,
      paint,
    );
    paint.color = const Color(0xFFD96C8A);
    canvas.drawCircle(
      Offset(size.width * 0.82, size.height * 0.18),
      size.width * 0.16,
      paint,
    );
    paint.color = const Color(0xFF3E7CB1);
    canvas.drawRect(
      Rect.fromLTWH(
        size.width * 0.55,
        size.height * 0.55,
        size.width * 0.5,
        size.height * 0.3,
      ),
      paint,
    );
    paint.color = const Color(0xFF5E9C59);
    canvas.drawCircle(
      Offset(size.width * 0.45, size.height * 0.1),
      size.width * 0.12,
      paint,
    );
    paint.color = const Color(0xFFF2E3C9);
    canvas.drawRect(
      Rect.fromLTWH(0, size.height * 0.42, size.width * 0.3, size.height * 0.14),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// 外观分组（2.0.3 起由原「外观」二级页平铺进设置首页，2.0.5 起随 QQ 式整顿
/// 整体搬进外观子页 [AppearanceSettingsPage]）：
/// 外观页重组后的全部条目（WB_SPEC_219 第 2 节）：
/// 页首实时预览 + 4 个分组（色彩与主题 / 课表网格与表头 / 课程卡片样式与字体 /
/// 导航与交互动效）。只移动位置与分组，控件、provider、字段、行为原样。
/// 节次时间入口移到设置首页；立即刷新桌面小部件、部件状态移到 WidgetSettingsPage。
/// 外观父页（WB_SPEC_228 §3）：只剩 1 个实时预览 + 7 行入口。
///
/// 全部细节控件按 §4 对照表搬进 4 个专项子页；父页不再出现宫格、滑杆、
/// 竖排三按钮，只保留导航入口与留在本页的控件（深浅模式）。
/// 三处 Argon 第四轮补齐：主题色收成行（宫格进 BottomSheet）、同步链收进
/// 课程配色面板底部、切换动效收成单行（选项进 BottomSheet）。
class _AppearanceGroup extends ConsumerWidget {
  const _AppearanceGroup();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ui = ref.watch(uiSettingsProvider).value ?? const UiSettings();
    final notifier = ref.read(uiSettingsProvider.notifier);
    void apply(UiSettings next) => notifier.apply(next);

    // provider 未加载完（首帧）时按跟随系统显示，加载后自动到位
    final themeMode =
        ref.watch(themeSettingsProvider).value ?? ThemeMode.system;
    final themeLabel = ui.themeCustomColor != null
        ? '自定义'
        : themePresetById(ui.themePresetId).name;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // §3：顶部实时预览卡片，不吸顶（随页面滚动）；卡片本身有边框，不另加框
        const AppearancePreviewCard(),

        // ── 第 1 组「色彩与字体」4 行 ────────────────────────────
        SettingsLineFrame(
          title: '色彩与字体',
          children: [
            _ThemeModeRow(
              themeMode: themeMode,
              onChanged: (m) =>
                  ref.read(themeSettingsProvider.notifier).setMode(m),
            ),
            SettingsEntryRow(
              title: '界面主题色',
              valueWidget: Padding(
                padding: const EdgeInsets.only(right: 6),
                child: _ThemeDot(color: Color(ui.themeSeedValue)),
              ),
              value: themeLabel,
              onTap: () => _openThemeSheet(context, ui, apply),
            ),
            SettingsEntryRow(
              title: '课程配色',
              valueWidget: Padding(
                padding: const EdgeInsets.only(right: 6),
                child: _ColorStrip(
                  colors: ui.colorScheme.colors.take(4).toList(),
                ),
              ),
              value: ui.colorScheme.name,
              onTap: () => _openSchemeSheet(context, ui, apply),
            ),
            SettingsEntryRow(
              title: '显示字体',
              value: fontLabelOf(ui.fontId),
              route: '/settings-font',
            ),
          ],
        ),

        // ── 第 2 组「课表排版与细节」2 行 ─────────────────────────
        SettingsLineFrame(
          title: '课表排版与细节',
          children: [
            SettingsEntryRow(
              title: '课表网格与表头',
              subtitle: '周末收起、非本周课程、行高与网格线',
              value: ui.autoFitHeight
                  ? '自适应'
                  : '${ui.cellHeight.round()}px',
              route: '/settings-appearance-grid',
            ),
            SettingsEntryRow(
              title: '课程卡片样式',
              subtitle: '卡片圆角、字号大小、教室与教师显示',
              value:
                  '${ui.cornerRadius.round()}px · ${(ui.cardTextScale * 100).round()}%',
              route: '/settings-card-style',
            ),
          ],
        ),

        // ── 第 3 组「导航」2 行 ───────────────────────────────────
        // WB_SPEC_234：底部栏开关行整行删除（底栏无条件常显），切换动效行
        // 不再受任何开关约束，无条件进 children、永远显示。
        // WB_SPEC_235 §5：第 2 行加「触感震动反馈」开关（按键震动的总闸）。
        SettingsLineFrame(
          title: '导航',
          children: [
            SettingsEntryRow(
              title: '切换动效',
              value: ui.shellTransitionStyle.label,
              onTap: () => _openTransitionSheet(context, ui, apply),
            ),
            // 开关那一下的「先 select 再 apply」由 SettingsSwitchRow 内部统一
            // 承担（WB_SPEC_235 §6），这一行只写业务写入，绝不重复震一次。
            SettingsSwitchRow(
              title: '触感震动反馈',
              subtitle: '点击按钮、切换开关或操作课表时提供轻微震动',
              value: ui.enableHaptics,
              onChanged: (v) => apply(ui.copyWith(enableHaptics: v)),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.group),
      ],
    );
  }

  /// §3.1 界面主题色：色点宫格放进 BottomSheet，父页不直接展开宫格。
  void _openThemeSheet(
    BuildContext context,
    UiSettings ui,
    void Function(UiSettings) apply,
  ) {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('界面主题色',
                  style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final preset in kThemePresets)
                    _ThemeChip(
                      name: preset.name,
                      color: Color(preset.seed),
                      selected: ui.themeCustomColor == null &&
                          ui.themePresetId == preset.id,
                      onTap: () {
                        apply(ui.copyWith(
                          themePresetId: preset.id,
                          clearThemeCustomColor: true,
                        ));
                        Navigator.pop(ctx);
                      },
                    ),
                  _ThemeChip(
                    name: '自定义',
                    color: ui.themeCustomColor != null
                        ? Color(ui.themeCustomColor!)
                        : Theme.of(context)
                            .colorScheme
                            .surfaceContainerHighest,
                    selected: ui.themeCustomColor != null,
                    isCustom: true,
                    onTap: () async {
                      // WB_SPEC_256 §3.5：先关闭底部弹层再弹 HSV AppDialog
                      Navigator.pop(ctx);
                      if (!context.mounted) return;
                      final picked = await showDialog<Color>(
                        context: context,
                        builder: (_) => _HsvPickerDialog(
                          initial: Color(ui.themeSeedValue),
                        ),
                      );
                      if (picked != null) {
                        apply(ui.copyWith(
                          themeCustomColor: picked.toARGB32(),
                        ));
                      }
                    },
                  ),
                ],
              ),
              if (ui.themeCustomColor != null)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    // WB_SPEC_235 跟进 §2：颜色相关的二选一 = select 档
                    style: TextButton.styleFrom(enableFeedback: false),
                    onPressed: () {
                      AppHaptics.select();
                      apply(ui.copyWith(clearThemeCustomColor: true));
                      Navigator.pop(ctx);
                    },
                    child: const Text('清除自定义，恢复预置主题色'),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// §3.2 课程配色面板：方案列表 + 底部灰白小按钮（原橙色文字链收进来）。
  void _openSchemeSheet(
    BuildContext context,
    UiSettings ui,
    void Function(UiSettings) apply,
  ) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.7,
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Text('课程配色',
                  style: Theme.of(context).textTheme.titleMedium),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final scheme in kCourseColorSchemes)
                    ListTile(
                      leading: _ColorDots(
                        colors: scheme.colors.take(4).toList(),
                      ),
                      title: Text(scheme.name),
                      trailing: ui.colorSchemeId == scheme.id
                          ? Icon(Icons.check,
                              color: Theme.of(context).colorScheme.primary)
                          : null,
                      // WB_SPEC_235 跟进 §2：选配色方案 = 选择档
                      onTap: () {
                        AppHaptics.select();
                        apply(ui.copyWith(colorSchemeId: scheme.id));
                        Navigator.pop(ctx);
                      },
                      enableFeedback: false,
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: FilledButton.tonal(
                // WB_SPEC_235 跟进：同步推荐主题色 = 轻点档
                style: FilledButton.styleFrom(enableFeedback: false),
                onPressed: () {
                  AppHaptics.tap();
                  apply(ui.copyWith(
                    themePresetId: ui.colorScheme.recommendedThemeId,
                    clearThemeCustomColor: true,
                  ));
                  Navigator.pop(ctx);
                },
                child: const Text('同步应用推荐界面主题色'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// §3.3 切换动效：单行入口 + 底部弹层 SegmentedButton 三选一。
  void _openTransitionSheet(
    BuildContext context,
    UiSettings ui,
    void Function(UiSettings) apply,
  ) {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('切换动效',
                  style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 12),
              SegmentedButton<ShellTransitionStyle>(
                segments: [
                  for (final style in ShellTransitionStyle.values)
                    ButtonSegment<ShellTransitionStyle>(
                      value: style,
                      label: Text(style.label),
                    ),
                ],
                selected: {ui.shellTransitionStyle},
                showSelectedIcon: false,
                style: const ButtonStyle(enableFeedback: false),
                onSelectionChanged: (selection) {
                  AppHaptics.select();
                  apply(ui.copyWith(
                    shellTransitionStyle: selection.first,
                  ));
                  Navigator.pop(ctx);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 实时预览卡片（父页 + 网格/卡片两个专项子页共用）。
///
/// 预览 1:1 所需的真实网格参数计算与迁移前完全一致，只抽成共用组件搬位置，
/// provider、绑定、算法一字未动。
class AppearancePreviewCard extends ConsumerWidget {
  const AppearancePreviewCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ui = ref.watch(uiSettingsProvider).value ?? const UiSettings();
    final courses = ref.watch(coursesProvider).value ?? const [];
    final overrides = ref.watch(courseOverridesProvider).value ?? const [];
    final displayWeek = ref.watch(displayWeekProvider);
    final showOther = ref.watch(showOtherWeeksProvider);
    final autoCollapse = ref.watch(autoCollapseWeekendProvider);
    final previewDays = computeDisplayDays(
      effectiveCoursesForWeek(
        courses: courses,
        overrides: overrides,
        week: displayWeek,
      ),
      displayWeek,
      showOther,
      autoCollapse,
    );
    final slots = ref.watch(timeSlotsProvider).value ?? const <TimeSlot>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _Header('实时预览'),
        Preview(ui: ui, columnCount: previewDays.length, slots: slots),
      ],
    );
  }
}

/// 深浅模式：56dp 标准行，右端 3 选项 SegmentedButton（§2 控件映射）。
class _ThemeModeRow extends StatelessWidget {
  const _ThemeModeRow({
    required this.themeMode,
    required this.onChanged,
  });

  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onChanged;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: kSettingsSingleRowHeight),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: SizedBox(
          width: double.infinity,
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 8,
            children: [
              const Text(
                '深浅模式',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w500,
                ),
              ),
              SegmentedButton<ThemeMode>(
                segments: const [
                  ButtonSegment<ThemeMode>(
                    value: ThemeMode.system,
                    label: Text('跟随系统'),
                  ),
                  ButtonSegment<ThemeMode>(
                    value: ThemeMode.light,
                    label: Text('浅色'),
                  ),
                  ButtonSegment<ThemeMode>(
                    value: ThemeMode.dark,
                    label: Text('深色'),
                  ),
                ],
                selected: {themeMode},
                showSelectedIcon: false,
                style: const ButtonStyle(
                  enableFeedback: false,
                  // WB_SPEC_256 复审优化：SegmentedButton 是按钮控件，按 §5/§10.6
                  // 不得用 compact + shrinkWrap（原两行会把段高压缩到 48dp 命中区以下）；
                  // 去掉后走默认 40dp 视觉高 + padded 48dp 命中区。
                  padding: WidgetStatePropertyAll(
                    EdgeInsets.symmetric(horizontal: 6),
                  ),
                  textStyle: WidgetStatePropertyAll(TextStyle(fontSize: 12)),
                ),
                onSelectionChanged: (s) {
                  AppHaptics.select();
                  onChanged(s.first);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 界面主题色入口行右侧的紧凑色点（§3.1 文案「● 可可棕」）。
class _ThemeDot extends StatelessWidget {
  const _ThemeDot({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        width: 16,
        height: 16,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      );
}

/// 显示字体入口行的当前值回显（标题以现代码为准，只读不改）。
String fontLabelOf(String fontId) {
  final imported = FontsService.byId(fontId);
  if (imported != null) return '${imported.name}（导入）';
  return switch (fontId) {
    'lxgw' => '霞鹜文楷',
    'zcool' => '站酷快乐体',
    'smiley' => '得意黑',
    'noto' => '思源黑体',
    _ => '系统默认',
  };
}


/// 条目标题 + 旁挂 ⓘ 说明按钮（WB_SPEC_205 第 9 节）
///
/// 说明性副标题不再行内平铺，改成标题旁一个 ⓘ 小图标，点开 [showAppInfoDialog]
/// 看原文。行本身只剩标题 + 控件，回到 QQ 式干净排版。
class _InfoTitle extends StatelessWidget {
  const _InfoTitle({
    required this.title,
    required this.message,
    this.titleColor,
  });

  final String title;

  /// 弹窗正文（原副标题说明文字，一字未改）
  final String message;

  /// 可选标题前景色（如破坏性入口行传 error 色）
  final Color? titleColor;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        // 2.0.7 Taste 化：行标题字重 medium（颜色沿用 ListTile 标题主题色）
        Flexible(
          child: Text(
            title,
            style: TextStyle(fontWeight: FontWeight.w500, color: titleColor),
          ),
        ),
        AppInfoIconButton(
          tooltip: title,
          onPressed: () => showAppInfoDialog(
            context,
            title: title,
            message: message,
          ),
        ),
      ],
    );
  }
}

/// 外观分组里的节标题（2.0.7 Taste 化：主文字颜色 onSurface、字重 semibold、
/// 字号不放大；上边距 24 统一节与节之间的间距）
class _Header extends StatelessWidget {
  const _Header(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 6),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          // WB_SPEC_222：弱化标题、突出内容；小标题不上彩色。
          color: Theme.of(context)
              .colorScheme
              .onSurfaceVariant
              .withValues(alpha: 0.6),
        ),
      ),
    );
  }
}

/// 方案色带：前 6 个颜色的小色块（设置页里一眼看全方案气质）
class _ColorStrip extends StatelessWidget {
  const _ColorStrip({required this.colors});

  final List<int> colors;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final c in colors.take(6))
          Container(
            width: 13,
            height: 22,
            margin: const EdgeInsets.only(right: 2),
            decoration: BoxDecoration(
              color: Color(c),
              borderRadius: BorderRadius.circular(3),
            ),
          ),
      ],
    );
  }
}

/// 4 颗代表色圆点（WB_SPEC_232 第 5.3 节：课程配色抽屉行右侧）
class _ColorDots extends StatelessWidget {
  const _ColorDots({required this.colors});

  final List<int> colors;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final c in colors)
          Container(
            width: 10,
            height: 10,
            margin: const EdgeInsets.only(right: 4),
            decoration: BoxDecoration(
              color: Color(c),
              shape: BoxShape.circle,
            ),
          ),
      ],
    );
  }
}

/// 主题色圆点选项（预置与自定义共用）
class _ThemeChip extends StatelessWidget {
  const _ThemeChip({
    required this.name,
    required this.color,
    required this.selected,
    required this.onTap,
    this.isCustom = false,
  });

  final String name;
  final Color color;
  final bool selected;
  final VoidCallback onTap;
  final bool isCustom;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      // WB_SPEC_235 跟进 §2：主题色 chip = 选择档（本组件是唯一实现）
      onTap: () {
        AppHaptics.select();
        onTap();
      },
      enableFeedback: false,
      borderRadius: BorderRadius.circular(AppRadii.chip),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          border: Border.all(
            color: selected ? scheme.primary : scheme.outlineVariant,
            width: selected ? 2 : 1,
          ),
          borderRadius: BorderRadius.circular(AppRadii.chip),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              child: isCustom
                  ? const Icon(Icons.colorize, size: 12, color: Colors.white)
                  : null,
            ),
            const SizedBox(width: 6),
            Text(name),
          ],
        ),
      ),
    );
  }
}

/// 自定义主题色取色器：HSV 三滑杆 + 实时预览（无第三方依赖）
class _HsvPickerDialog extends StatefulWidget {
  const _HsvPickerDialog({required this.initial});

  final Color initial;

  @override
  State<_HsvPickerDialog> createState() => _HsvPickerDialogState();
}

class _HsvPickerDialogState extends State<_HsvPickerDialog> {
  late HSVColor _hsv = HSVColor.fromColor(widget.initial);

  @override
  Widget build(BuildContext context) {
    final color = _hsv.toColor();
    final previewTextColor =
        color.computeLuminance() > 0.5 ? Colors.black87 : Colors.white;
    return AppDialog(
      title: '自定义主题色',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            height: 56,
            width: double.infinity,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(AppRadii.chip),
            ),
            alignment: Alignment.center,
            child: Text(
              '#${color.toARGB32().toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}',
              style: TextStyle(
                color: previewTextColor,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          const SizedBox(height: 8),
          _hsvSlider(
            '色相',
            _hsv.hue,
            360,
            (v) => setState(() => _hsv = _hsv.withHue(v)),
          ),
          _hsvSlider(
            '饱和',
            _hsv.saturation,
            1,
            (v) => setState(() => _hsv = _hsv.withSaturation(v)),
          ),
          _hsvSlider(
            '明度',
            _hsv.value,
            1,
            (v) => setState(() => _hsv = _hsv.withValue(v)),
          ),
        ],
      ),
      actions: [
        // WB_SPEC_235 跟进 §1-15 / §4：色盘弹窗按钮走标准 action 构造
        AppDialogAction(
          label: '取消',
          onPressed: () => Navigator.pop(context),
        ),
        AppDialogAction(
          label: '应用',
          primary: true,
          onPressed: () => Navigator.pop(context, color),
        ),
      ],
    );
  }

  Widget _hsvSlider(
    String label,
    double value,
    double max,
    ValueChanged<double> onChanged,
  ) {
    return Row(
      children: [
        SizedBox(width: 36, child: Text(label)),
        Expanded(
          child: Slider(
            value: value.clamp(0, max),
            min: 0,
            max: max,
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }
}

/// 实时预览（1.2.0 改 1:1）：从真实课表「截一角」出来渲染——
/// 格高 = 真实格高、列宽 =（屏宽 − 节次栏宽）÷ 主页当前列数、
/// 表头高/节次栏宽/字号全部与主界面同一套常量和组件，
/// 所见即所得，不再有缩放比例差。
///
/// 2.0.5（WB_SPEC_205 第 6 节）起：展示「今天起连续三天」的列（今天是第一列），
/// 列头为真实星期与日期；[UiSettings.highlightTodayColumn] 开时按主页同款样式
/// （主题色描边、线宽 1.5、圆角 6）给第一列画整列边框，关时不画。
class Preview extends StatelessWidget {
  const Preview({
    super.key,
    required this.ui,
    required this.columnCount,
    required this.slots,
  });

  final UiSettings ui;

  /// 主页当前实际显示的列数（与主页同源计算），决定真实列宽
  final int columnCount;

  /// 真实作息（节次栏时间文案与主页一致）
  final List<TimeSlot> slots;

  static final _sampleA = Course(
    semesterId: 0,
    name: '药理学',
    teacher: '周老师',
    classroom: '教3-201',
    colorValue: MorandiPalette.colors[3],
    dayOfWeek: 1,
    startSection: 1,
    endSection: 2,
    weeks: const [1],
    note: '带实验报告',
  );
  static final _sampleB = Course(
    semesterId: 0,
    name: '有机化学',
    teacher: '李老师',
    classroom: '实验楼402',
    colorValue: MorandiPalette.colors[8],
    dayOfWeek: 2,
    startSection: 2,
    endSection: 3,
    weeks: const [1],
  );

  static const _rows = 3;
  static const _showCols = 3;
  static const _weekNames = ['一', '二', '三', '四', '五', '六', '日'];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final screenW = MediaQuery.sizeOf(context).width;
    // 与主页完全相同的列宽公式（主页网格占满屏宽）
    final colW = (screenW - kTimeAxisWidth) / columnCount;
    final rowH = ui.cellHeight;
    final contentW = kTimeAxisWidth + colW * _showCols;
    // 今天起连续三天（今天是第一列）
    final today = DateTime.now();
    final days = [
      today,
      today.add(const Duration(days: 1)),
      today.add(const Duration(days: 2)),
    ];
    // WB_SPEC_233 §2：外框与基准分界线统一用 SettingsLineFrame 的同一套
    // Token（浅色 #E5E7EB / 深色纯白 9%），不再用偏淡的 scheme.outlineVariant
    // （浅可可棕底上对比度不足 1.15:1，真机看着像外框缺了一段）。
    final dark = Theme.of(context).brightness == Brightness.dark;
    final lineColor = dark
        ? Colors.white.withValues(alpha: SettingsLineFrame.kDarkBorderAlpha)
        : SettingsLineFrame.kLightBorder;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppRadii.card),
          color: scheme.surface,
        ),
        // 边框改画在 foregroundDecoration：表头底色与网格都压不住它，
        // 整圈 1.0px 边框始终清晰闭合（§2.2 防遮挡条款）。
        foregroundDecoration: BoxDecoration(
          border: Border.all(color: lineColor, width: 1.0),
          borderRadius: BorderRadius.circular(AppRadii.card),
        ),
        clipBehavior: Clip.antiAlias,
        // 窄屏时从右侧裁切，如同透过窗口看真实课表的一角
        child: Align(
          alignment: Alignment.centerLeft,
          child: SizedBox(
            width: contentW,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // 表头：与主页同高、同字号（月份 + 星期/日期），今天列第一列
                Container(
                  height: kGridHeaderHeight,
                  color: scheme.surfaceContainerLow,
                  child: Row(
                    children: [
                      SizedBox(
                        width: kTimeAxisWidth,
                        child: Center(
                          child: Text(
                            '${today.month}月',
                            style: TextStyle(
                              fontSize: 11,
                              color: scheme.outline,
                            ),
                          ),
                        ),
                      ),
                      for (final day in days)
                        SizedBox(
                          width: colW,
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(
                                _weekNames[day.weekday - 1],
                                style: TextStyle(
                                  fontSize: 10,
                                  color: identical(day, today)
                                      ? scheme.primary
                                      : scheme.outline,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Container(
                                width: 22,
                                height: 22,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: identical(day, today)
                                      ? scheme.primary
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(11),
                                ),
                                child: Text(
                                  '${day.day}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: identical(day, today)
                                        ? FontWeight.bold
                                        : FontWeight.normal,
                                    color: identical(day, today)
                                        ? scheme.onPrimary
                                        : scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                // WB_SPEC_233 §2：表头下沿基准分界线（常显，不受网格线开关
                // 控制；课程区十字线仍只在 showGridLines 开时画）
                Container(
                  key: kPreviewHeaderBaselineKey,
                  height: 0.5,
                  color: lineColor,
                ),
                SizedBox(
                  height: rowH * _rows,
                  child: Row(
                    children: [
                      // 节次栏：与主页同宽、同字号（节次 12 号、时间 8 号）
                      SizedBox(
                        width: kTimeAxisWidth,
                        child: Column(
                          children: [
                            for (var i = 0; i < _rows; i++)
                              SizedBox(
                                height: rowH,
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Text(
                                      '${i + 1}',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                                    if (ui.axisShowTime &&
                                        slots.length > i) ...[
                                      Text(
                                        slots[i].startTime,
                                        style: TextStyle(
                                          fontSize: 8,
                                          color: scheme.outline,
                                        ),
                                      ),
                                      Text(
                                        slots[i].endTime,
                                        style: TextStyle(
                                          fontSize: 8,
                                          color: scheme.outline,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                      // 网格 + 示例卡片（卡片内边距与主页同为 1.5）
                      SizedBox(
                        width: colW * _showCols,
                        child: Stack(
                          children: [
                            // WB_SPEC_233 §2：左侧时间列右沿基准分界线（常显，
                            // 不受网格线开关控制）
                            Positioned(
                              left: 0,
                              top: 0,
                              bottom: 0,
                              width: 0.5,
                              child: ColoredBox(
                                key: kPreviewAxisBaselineKey,
                                color: lineColor,
                              ),
                            ),
                            if (ui.showGridLines)
                              CustomPaint(
                                size: Size(colW * _showCols, rowH * _rows),
                                painter: _PreviewGridPainter(
                                  colW: colW,
                                  rowH: rowH,
                                  rows: _rows,
                                  cols: _showCols,
                                  color: lineColor,
                                ),
                              ),
                            _previewCard(_sampleA, 0, 0, 2, colW, rowH),
                            _previewCard(_sampleB, 1, 1, 2, colW, rowH),
                            // 今天整列边框高亮（2.0.5）：给第一列画一圈主题色框，
                            // 与主页同款样式（线宽 1.5、圆角 6），压在最上层保证连续
                            if (ui.highlightTodayColumn)
                              Positioned(
                                left: 0,
                                top: 0,
                                width: colW,
                                height: rowH * _rows,
                                child: IgnorePointer(
                                  child: DecoratedBox(
                                    key: kPreviewTodayHighlightKey,
                                    decoration: BoxDecoration(
                                      border: Border.all(
                                        color: scheme.primary,
                                        width: 1.5,
                                      ),
                                      borderRadius: BorderRadius.circular(
                                        AppRadii.chip,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _previewCard(
    Course course,
    int col,
    int row,
    int span,
    double colW,
    double rowH,
  ) {
    const pad = 1.5;
    return Positioned(
      left: col * colW + pad,
      top: row * rowH + pad,
      width: colW - pad * 2,
      height: span * rowH - pad * 2,
      child: CourseCard(
        course: course,
        onTap: () {},
        onLongPress: () {},
        displayColorValue: mapCourseColor(course.colorValue, ui.colorScheme),
        cornerRadius: ui.cornerRadius,
        borderWidth: ui.borderWidth,
        textScale: ui.cardTextScale,
        showClassroom: ui.showClassroom,
        showTeacher: ui.showTeacher,
        showNote: ui.showNote,
        // F50② / 合并 (b)：补传 WB_SPEC_253 卡片格式化与格子内时间参数
        hideNameMarks: ui.hideNameMarks,
        hideCampus: ui.hideCampus,
        showCellTime: ui.showCellTime,
        showLocationAt: ui.showLocationAt,
        timeSlots: slots,
      ),
    );
  }
}

class _PreviewGridPainter extends CustomPainter {
  _PreviewGridPainter({
    required this.colW,
    required this.rowH,
    required this.rows,
    required this.cols,
    required this.color,
  });

  final double colW;
  final double rowH;
  final int rows;
  final int cols;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 0.5;
    for (var r = 1; r < rows; r++) {
      canvas.drawLine(Offset(0, r * rowH), Offset(size.width, r * rowH), paint);
    }
    for (var c = 1; c < cols; c++) {
      canvas.drawLine(
        Offset(c * colW, 0),
        Offset(c * colW, size.height),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_PreviewGridPainter old) =>
      old.colW != colW ||
      old.rowH != rowH ||
      old.cols != cols ||
      old.color != color;
}

/// 显示字体区（1.2.1）：内置五款单选 + 用户导入字体（列表/导入/删除）。
/// 导入字体的注册表在 FontsService（静态），本组件用本地状态触发重建。
/// WB_SPEC_228 §4.3：228 专项子页用 [FontSettingsSection.inline] 平铺形态。
class FontSettingsSection extends StatefulWidget {
  const FontSettingsSection({
    super.key,
    required this.ui,
    required this.apply,
    this.inline = false,
  });

  final UiSettings ui;
  final void Function(UiSettings next) apply;

  /// true = 第 3 层子页内的线框平铺形态（字体网格 + 框外导入按钮）
  final bool inline;

  @override
  State<FontSettingsSection> createState() => FontSettingsSectionState();
}

class FontSettingsSectionState extends State<FontSettingsSection> {

  bool _importing = false;

  Future<void> _importFont() async {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['ttf', 'otf'],
    );
    if (picked.isEmpty || !mounted) return;
    final path = picked.first.path;
    if (path == null) return;
    final baseName = path.split('/').last;
    final name = baseName.replaceAll(
      RegExp(r'\.(ttf|otf)$', caseSensitive: false),
      '',
    );
    setState(() => _importing = true);
    try {
      final font = await FontsService.importFont(
        File(path),
        name.isEmpty ? '导入字体' : name,
      );
      widget.apply(widget.ui.copyWith(fontId: font.id));
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('已导入并应用「${font.name}」')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('导入失败：该文件不是有效的字体文件（仅支持 TTF / OTF）')),
        );
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _removeFont(ImportedFont font) async {
    final ok = await showAppConfirmDialog(
      context,
      title: '删除导入字体',
      message: '删除「${font.name}」后，使用该字体的设置将恢复系统默认。',
      confirmLabel: '删除',
      destructive: true,
    );
    if (ok != true) return;
    await FontsService.removeFont(font);
    if (widget.ui.fontId == font.id) {
      widget.apply(widget.ui.copyWith(fontId: 'system'));
    }
    if (mounted) setState(() {});
  }

  /// WB_SPEC_256 §6.4 / §7：合并两处重复的字体操作区，并将「删除所选字体」改为 error 色
  Widget _buildFontActionBar(
    BuildContext context,
    ImportedFont? selectedImported,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Row(
            children: [
              OutlinedButton.icon(
                icon: _importing
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.add_circle_outline, size: 18),
                label: const Text('导入字体文件'),
                // WB_SPEC_235 跟进 §1-16：导入字体 = 轻点档
                // 复审 L2：补 enableFeedback: false 防双写
                style: OutlinedButton.styleFrom(enableFeedback: false),
                onPressed: _importing
                    ? null
                    : () {
                        AppHaptics.tap();
                        _importFont();
                      },
              ),
              if (selectedImported != null) ...[
                const SizedBox(width: 8),
                TextButton.icon(
                  icon: const Icon(Icons.delete_outline, size: 18),
                  label: const Text('删除所选字体'),
                  // WB_SPEC_256 §6.4：破坏性入口统一使用 error 色前景
                  style: TextButton.styleFrom(
                    foregroundColor: scheme.error,
                    enableFeedback: false,
                  ),
                  onPressed: () {
                    AppHaptics.medium();
                    _removeFont(selectedImported);
                  },
                ),
              ],
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: Text(
            '从手机选择 TTF / OTF 字体，导入后立即全应用生效',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      ],
    );
  }

  /// WB_SPEC_228 §4.3：第 3 层《显示字体》子页内全平铺——线框内字体网格，
  /// 框外只留导入/删除入口与说明。选项点击仍走原 `apply(copyWith(fontId:))`。
  Widget _inlineBody(BuildContext context) {
    final ui = widget.ui;
    final imported = FontsService.fonts;
    final selectedImported = FontsService.byId(ui.fontId);
    const builtins = [
      (id: 'system', name: '系统默认', family: null),
      (id: 'lxgw', name: '霞鹜文楷', family: 'LXGWWenKai'),
      (id: 'zcool', name: '站酷快乐体', family: 'ZCOOLKuaiLe'),
      (id: 'smiley', name: '得意黑', family: 'SmileySans'),
      (id: 'noto', name: '思源黑体', family: 'NotoSansSC'),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsLineFrame(
          title: '字体',
          children: [
            for (final f in builtins)
              _FontOptionRow(
                name: f.name,
                fontFamily: f.family,
                selected: ui.fontId == f.id,
                onTap: () => widget.apply(ui.copyWith(fontId: f.id)),
              ),
            for (final f in imported)
              _FontOptionRow(
                name: '${f.name}（导入）',
                fontFamily: f.family,
                selected: ui.fontId == f.id,
                onTap: () => widget.apply(ui.copyWith(fontId: f.id)),
              ),
          ],
        ),
        _buildFontActionBar(context, selectedImported),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.inline) return _inlineBody(context);
    final ui = widget.ui;
    final imported = FontsService.fonts;
    // 当前选中的导入字体（若有）；final 便于在下方删除按钮闭包里安全判空
    final selectedImported = FontsService.byId(ui.fontId);
    const builtins = [
      (id: 'system', name: '系统默认', family: null),
      (id: 'lxgw', name: '霞鹜文楷', family: 'LXGWWenKai'),
      (id: 'zcool', name: '站酷快乐体', family: 'ZCOOLKuaiLe'),
      (id: 'smiley', name: '得意黑', family: 'SmileySans'),
      (id: 'noto', name: '思源黑体', family: 'NotoSansSC'),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _Header('显示字体'),
        // 当前字体预览（下拉项本身也各自用自己的字体渲染）
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
          child: Text(
            '小马课表 · 药理学',
            style: TextStyle(
              fontSize: 17,
              fontFamily: FontsService.resolveFamily(ui),
            ),
          ),
        ),
        // 显示字体：标准 56dp 设置行（WB_SPEC_232 第 5.3 节），行尾用该字体本身渲染；
        // 抽屉里每行也用各自字体渲染，导入的带「（导入）」后缀
        AppSelectSettingRow<String>(
          title: '显示字体',
          value: ui.fontId,
          sheetTitle: '显示字体',
          options: [
            for (final f in builtins)
              AppSelectOption(
                value: f.id,
                shortLabel: f.name,
                labelStyle: TextStyle(fontFamily: f.family),
              ),
            for (final f in imported)
              AppSelectOption(
                value: f.id,
                shortLabel: '${f.name}（导入）',
                labelStyle: TextStyle(fontFamily: f.family),
              ),
          ],
          // 抽屉底部：导入入口（调现有 _importFont；先关抽屉再选文件，
          // 否则文件选择器会被抽屉盖住、导入后列表也不刷新）
          footer: Builder(
            builder: (sheetContext) => TextButton.icon(
              icon: const Icon(Icons.add_circle_outline, size: 18),
              label: const Text('导入本地 TTF/OTF 字体'),
              // WB_SPEC_235 跟进 §1-16：字体抽屉底部导入入口 = 轻点档
              style: TextButton.styleFrom(enableFeedback: false),
              onPressed: () {
                AppHaptics.tap();
                Navigator.pop(sheetContext);
                _importFont();
              },
            ),
          ),
          trailing: Text(
            selectedImported != null
                ? '${selectedImported.name}（导入）'
                : builtins
                    .firstWhere(
                      (f) => f.id == ui.fontId,
                      orElse: () => builtins.first,
                    )
                    .name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontFamily: FontsService.resolveFamily(ui)),
          ),
          onChanged: (v) => widget.apply(ui.copyWith(fontId: v)),
        ),
        _buildFontActionBar(context, selectedImported),
      ],
    );
  }
}

/// §4.3 字体网格行：56dp 平铺，选中打勾，字体名用自身字体渲染。
class _FontOptionRow extends StatelessWidget {
  const _FontOptionRow({
    required this.name,
    required this.fontFamily,
    required this.selected,
    required this.onTap,
  });

  final String name;
  final String? fontFamily;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      // WB_SPEC_235 §7：字体行 = 选择档
      onTap: () {
        AppHaptics.select();
        onTap();
      },
      enableFeedback: false,
      child: SizedBox(
        height: kSettingsSingleRowHeight,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w500,
                    fontFamily: fontFamily,
                  ),
                ),
              ),
              if (selected)
                Icon(
                  Icons.check,
                  size: 20,
                  color: Theme.of(context).colorScheme.primary,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
