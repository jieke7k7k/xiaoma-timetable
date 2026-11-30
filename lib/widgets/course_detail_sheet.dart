import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../main.dart';
import '../models/course.dart';
import '../models/ui_settings.dart';
import '../providers/providers.dart';
import '../ui/app_styles.dart';
import '../utils/app_haptics.dart';
import '../utils/color_schemes.dart';
import '../utils/exam_countdown.dart';
import '../utils/week_parser.dart';
import 'app_dialog.dart';

/// 课程详情底部弹窗：完整展示课程信息，提供编辑/删除入口
///
/// 1.1.1 起详情页不再受周视图「编辑模式」限制：点课程进详情即可编辑、
/// 删除、加时段、改备注（用户拍板）；编辑模式开关只管空白新建与长按菜单。
class CourseDetailSheet extends ConsumerWidget {
  const CourseDetailSheet({
    super.key,
    required this.course,
    this.parentContext,
  });

  final Course course;

  /// 打开弹层时的父级 context：先关弹层再弹确认框 / SnackBar 时使用。
  final BuildContext? parentContext;

  /// 展示课程详情 BottomSheet
  static Future<void> show(BuildContext context, Course course) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      // 弹层圆角统一走全局常量（与 main.dart 的 bottomSheetTheme 一致）
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(AppRadii.sheet)),
      ),
      builder: (_) => CourseDetailSheet(
        course: course,
        parentContext: context,
      ),
    );
  }

  static String _weekdayText(int d) {
    const names = ['', '一', '二', '三', '四', '五', '六', '日'];
    return names[d];
  }

  /// 考试日期展示文本：「yyyy年M月d日（还有 X 天 / 今天考试 / 已结束）」
  static String _examText(int millis) {
    final examDate = DateTime.fromMillisecondsSinceEpoch(millis);
    final days = ExamCountdown.daysUntil(examDate, DateTime.now());
    return '${DateFormat('yyyy年M月d日').format(examDate)}'
        '（${ExamCountdown.countdownText(days)}）';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
      ),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.outlineVariant,
                    // 弹层顶部拖动条是微小装饰元素，2px 微圆角不归入 AppRadii
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Container(
                    width: 12,
                    height: 12,
                    decoration: BoxDecoration(
                      // 色点跟随当前课程配色方案与深浅色模式（与卡片显示色同源）
                      color: resolveCourseDisplayColor(
                        course.colorValue,
                        (ref.watch(uiSettingsProvider).value ?? const UiSettings())
                            .colorScheme,
                        Theme.of(context).brightness,
                      ),
                      // 12px 考试色点近似正圆的微圆角，属微小装饰元素，不归入 AppRadii
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      course.name,
                      style: Theme.of(context)
                          .textTheme
                          .titleLarge
                          ?.copyWith(fontWeight: FontWeight.bold),
                    ),
                  ),
                  // WB_SPEC_256 §6.1：「删除」移至弹层右上角，纯 error 色 IconButton（48×48dp）
                  IconButton(
                    tooltip: '删除课程',
                    enableFeedback: false,
                    // 显式 48×48：IconButton 默认视觉只有 40×40（命中区虽已是 48），
                    // 显式约束让渲染与命中一致、验收可直接量
                    style: IconButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    icon: const Icon(Icons.delete_outline),
                    color: Theme.of(context).colorScheme.error,
                    onPressed: () {
                      AppHaptics.tap();
                      _confirmDelete(context, ref);
                    },
                  ),
                ],
              ),
              const SizedBox(height: 12),
              // F17 / 合并 (d3)：信息区可滚动，底部操作栏固定在外层下方
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                    _InfoRow(
                      icon: Icons.schedule_outlined,
                      label: '时间',
                      value: '周${_weekdayText(course.dayOfWeek)} 第${course.startSection}'
                          '${course.endSection > course.startSection ? "-${course.endSection}" : ""}节',
                    ),
                    _InfoRow(
                      icon: Icons.date_range_outlined,
                      label: '周次',
                      value: course.weeks.isEmpty
                          ? '未设置'
                          : WeekParser.toText(course.weeks, course.weekType),
                    ),
                    _InfoRow(
                      icon: Icons.person_outline,
                      label: '老师',
                      value: (course.teacher == null || course.teacher!.isEmpty)
                          ? '未填写'
                          : course.teacher!,
                    ),
                    _InfoRow(
                      icon: Icons.place_outlined,
                      label: '教室',
                      value: (course.classroom == null || course.classroom!.isEmpty)
                          ? '未填写'
                          : course.classroom!,
                    ),
                    // 考试日期（阶段五·倒计时）：设置了才显示，附当天倒计时文案
                    if (course.examDate != null)
                      _InfoRow(
                        icon: Icons.event_note_outlined,
                        label: '考试',
                        value: _examText(course.examDate!),
                      ),
                    _InfoRow(
                      icon: Icons.edit_note_outlined,
                      label: '备注',
                      value: (course.note == null || course.note!.isEmpty)
                          ? '无'
                          : course.note!,
                    ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 16),
            // WB_SPEC_256 §6.1：底部改为双键 48dp 布局（左新增时段 flex 4 + 右编辑 flex 5，间距 12dp）
            Row(
              children: [
                Expanded(
                  flex: 4,
                  child: OutlinedButton.icon(
                    style: appBottomBarOutlinedButtonStyle(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                    ).copyWith(enableFeedback: false),
                    onPressed: () {
                      AppHaptics.tap();
                      Navigator.pop(context); // 先关弹窗
                      Navigator.pushNamed(context, '/course-edit', arguments: {
                        'name': course.name,
                        'teacher': course.teacher,
                        'colorValue': course.colorValue,
                      });
                    },
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text(
                      '新增时段',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 5,
                  child: FilledButton.icon(
                    style: appBottomBarFilledButtonStyle(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                    ).copyWith(enableFeedback: false),
                    onPressed: () {
                      AppHaptics.tap();
                      Navigator.pop(context); // 先关弹窗
                      Navigator.pushNamed(context, '/course-edit',
                          arguments: course.id);
                    },
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: const Text(
                      '编辑',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
    );
  }

  Future<void> _confirmDelete(BuildContext context, WidgetRef ref) async {
    final hostContext = parentContext ?? Navigator.of(context).context;
    final coursesNotifier = ref.read(coursesProvider.notifier);
    // WB_SPEC_256 §3.5 / §6.1：先关闭详情弹层，再弹出破坏性删除确认
    Navigator.pop(context);
    if (!hostContext.mounted) return;
    final ok = await showAppConfirmDialog(
      hostContext,
      title: '删除课程',
      message: '确定删除《${course.name}》吗？删除后不可恢复。',
      confirmLabel: '删除',
      destructive: true,
    );
    if (ok != true) return;
    try {
      await coursesNotifier.deleteCourse(course.id!);
      if (hostContext.mounted) {
        ScaffoldMessenger.of(hostContext).showSnackBar(
          SnackBar(content: Text('已删除《${course.name}》')),
        );
      }
    } catch (e) {
      if (hostContext.mounted) {
        ScaffoldMessenger.of(hostContext)
            .showSnackBar(SnackBar(content: Text('删除失败：$e')));
      }
    }
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: Theme.of(context).colorScheme.outline),
          const SizedBox(width: 10),
          SizedBox(
            width: 44,
            child: Text(label,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.outline)),
          ),
          Expanded(
            child: Text(value, style: Theme.of(context).textTheme.bodyLarge),
          ),
        ],
      ),
    );
  }
}
