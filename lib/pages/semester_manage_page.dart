import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/semester.dart';
import '../providers/providers.dart';
import '../ui/app_popup_menu.dart';
import '../ui/app_styles.dart';
import '../ui/settings_icon_box.dart';
import '../ui/settings_line_frame.dart';
import '../utils/app_haptics.dart';
import '../widgets/app_dialog.dart';
import '../widgets/empty_state.dart';
import '../widgets/semester_form_dialog.dart';

/// 学期管理页
///
/// 功能：
/// - 学期列表：名称、开学日期、总周数、当前激活徽标
/// - 新建学期：名称 + 开学日期（日期选择器，自动对齐周一）+ 总周数（默认 20）
/// - 编辑学期：所有学期（含当前学期）都能改名称 / 开学日期 / 总周数；
///   改的是当前学期时，保存后周次与课表立即按新日期、新总周数重算
/// - 切换激活学期：事务保证同时只有一个 isCurrent，切换后周视图/设置页自动联动刷新
/// - 删除旧学期：不允许删除当前激活学期；二次确认；级联删除该学期下所有课程
class SemesterManagePage extends ConsumerWidget {
  const SemesterManagePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final semestersAsync = ref.watch(semestersProvider);
    final current = ref.watch(currentSemesterProvider).value;

    return Scaffold(
      appBar: AppBar(title: const Text('学期管理'), centerTitle: true),
      floatingActionButton: FloatingActionButton.extended(
        // WB_SPEC_235 跟进 §1-11：新建学期 FAB = 轻点档
        // 复审 O1：补 enableFeedback: false 防双写
        enableFeedback: false,
        onPressed: () {
          AppHaptics.tap();
          _createSemester(context, ref);
        },
        icon: const Icon(Icons.add),
        label: const Text('新建学期'),
      ),
      body: semestersAsync.when(
        data: (semesters) {
          if (semesters.isEmpty) {
            // 统一空状态占位（阶段五·视觉打磨）：直接给「新建学期」入口
            return EmptyState(
              icon: Icons.school_outlined,
              title: '还没有学期',
              message: '创建学期以开始排课',
              actionLabel: '新建学期',
              onAction: () => _createSemester(context, ref),
            );
          }
          // WB_SPEC_228 §6：学期页补「学期信息」分组标题。
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SettingsGroupHeader('学期信息', top: 12),
              Expanded(
                child: ListView.separated(
                  padding: const EdgeInsets.fromLTRB(12, 2, 12, 88),
            itemCount: semesters.length,
            separatorBuilder: (_, __) => const SizedBox(height: 8),
            itemBuilder: (ctx, i) {
              final s = semesters[i];
              // current 为 null（未加载完）时回退用数据库里的 isCurrent 标记
              final isCurrent = s.id == current?.id || s.isCurrent;
              return Card(
                child: ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius:
                        BorderRadius.circular(AppRadii.card),
                  ),
                  title: Row(
                    children: [
                      Expanded(
                        child: Text(
                          s.name,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (isCurrent)
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: Theme.of(context)
                                .colorScheme
                                .primaryContainer,
                            // 「当前学期」徽标属于 chip 级小元素，圆角统一取全局常量
                            borderRadius:
                                BorderRadius.circular(AppRadii.chip),
                          ),
                          child: Text(
                            '当前学期',
                            style: TextStyle(
                              fontSize: 11,
                              color: Theme.of(context)
                                  .colorScheme
                                  .onPrimaryContainer,
                            ),
                          ),
                        ),
                    ],
                  ),
                  subtitle: Text(
                    '${s.startDate} 开学 · 共 ${s.totalWeeks} 周',
                    style: const TextStyle(fontSize: 12),
                  ),
                  // WB_SPEC_256 §3.2：当前学期行改用行尾直接编辑图标按钮，不再使用单项 ⋮ 菜单；
                  // 非当前学期行保留 3 项 ⋮ 菜单（切换 / 编辑 / 删除）。
                  trailing: isCurrent
                      ? IconButton(
                          tooltip: '编辑学期',
                          enableFeedback: false,
                          // WB_SPEC_256 §6.1：行尾图标按钮渲染尺寸与命中区一致为 48×48
                          //（M3 默认只渲染 40×40，见第 3 部分课程详情删除按钮同款处理）
                          style: IconButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          icon: const Icon(Icons.edit_outlined),
                          onPressed: () {
                            AppHaptics.tap();
                            _editSemester(context, ref, s);
                          },
                        )
                      : PopupMenuButton<String>(
                          tooltip: '更多',
                          offset: const Offset(-8, 8),
                          position: PopupMenuPosition.under,
                          onSelected: (action) {
                            if (action == 'edit') {
                              _editSemester(context, ref, s);
                            } else if (action == 'switch') {
                              _confirmSwitch(context, ref, s);
                            } else if (action == 'delete') {
                              _confirmDelete(context, ref, s);
                            }
                          },
                          itemBuilder: (ctx) => [
                            buildAppPopupMenuItem<String>(
                              value: 'switch',
                              icon: Icons.swap_horiz,
                              category: SettingsIconCategory.data,
                              title: '切换到该学期',
                            ),
                            buildAppPopupMenuItem<String>(
                              value: 'edit',
                              icon: Icons.edit_outlined,
                              category: SettingsIconCategory.schedule,
                              title: '编辑学期',
                            ),
                            buildAppPopupMenuItem<String>(
                              value: 'delete',
                              icon: Icons.delete_outline,
                              category: SettingsIconCategory.destructive,
                              title: '删除该学期',
                            ),
                          ],
                        ),
                  // WB_SPEC_235 跟进 §1-11 / §2：点学期行 = 选择档（select）；
                  // 当前学期不可切换，点了不震（没有状态变化就不该给反馈）
                  onTap: () {
                    if (isCurrent) return;
                    AppHaptics.select();
                    _confirmSwitch(context, ref, s);
                  },
                  enableFeedback: false,
                ),
              );
            },
                ),
              ),
            ],
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('加载学期列表失败：$e', textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton.tonal(
                // WB_SPEC_235 跟进 §1-11：加载失败的重试 = 轻点档
                style: FilledButton.styleFrom(enableFeedback: false),
                onPressed: () {
                  AppHaptics.tap();
                  ref.read(semestersProvider.notifier).reload();
                },
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 新建学期：表单含名称、开学日期（日期选择器）、总周数（默认 20）
  Future<void> _createSemester(BuildContext context, WidgetRef ref) async {
    final result = await showSemesterFormDialog(context);
    if (result == null) return;
    final created = result.semester;
    try {
      await ref.read(semestersProvider.notifier).addSemester(created);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已创建「${created.name}」，点击卡片可切换')),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('创建失败：$e')));
      }
    }
  }

  /// 编辑学期（名称 / 开学日期 / 总周数），当前学期与其它学期走同一套表单与保存路径。
  ///
  /// 保存后的内存同步与「提醒重排 / 常驻通知 / 小组件」联动都在
  /// `SemestersNotifier.updateSemester` 里（被编辑的是当前学期时才做），页面不自己拼。
  Future<void> _editSemester(
      BuildContext context, WidgetRef ref, Semester s) async {
    final result = await showSemesterFormDialog(context, initial: s);
    if (result == null) return;
    final updated = result.semester;
    try {
      await ref.read(semestersProvider.notifier).updateSemester(updated);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已更新「${updated.name}」')),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存失败：$e')));
      }
    }
  }

  /// 切换激活学期（二次确认）
  ///
  /// WB_SPEC_230 第 4.2 节第 1 类：标准二次确认（非破坏性）走统一确认弹窗。
  Future<void> _confirmSwitch(
      BuildContext context, WidgetRef ref, Semester s) async {
    final ok = await showAppConfirmDialog(
      context,
      title: '切换学期',
      message: '确定切换至「${s.name}」吗？切换后，课表与周次将显示该学期内容。',
      confirmLabel: '切换',
    );
    if (ok != true) return;
    try {
      await ref.read(semestersProvider.notifier).switchTo(s.id!);
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('已切换到「${s.name}」')));
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('切换失败：$e')));
      }
    }
  }

  /// 删除学期（二次确认，级联删除课程；当前学期已在 UI 层隐藏入口，此处再兜底）
  Future<void> _confirmDelete(
      BuildContext context, WidgetRef ref, Semester s) async {
    final current = ref.read(currentSemesterProvider).value;
    if (current?.id == s.id) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('当前学期不可删除，请先切换至其他学期')));
      return;
    }
    final ok = await showAppConfirmDialog(
      context,
      title: '删除学期',
      message: '确定删除「${s.name}」吗？该学期全部课程将一并删除，且不可恢复。',
      confirmLabel: '删除',
      // 破坏性确认：确认按钮统一由 AppDialog 渲染 error 色，不再手写 styleFrom
      destructive: true,
    );
    if (ok != true) return;
    try {
      await ref.read(semestersProvider.notifier).deleteSemester(s.id!);
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('已删除「${s.name}」')));
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('删除失败：$e')));
      }
    }
  }
}
