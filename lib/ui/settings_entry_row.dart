import 'package:flutter/material.dart';

import '../utils/app_haptics.dart';
import '../widgets/app_dialog.dart';

/// WB_SPEC_228 §2 全站统一 Token：
/// 单行 56dp / 双行 72dp / 滑杆行 72dp；组间距 24dp；
/// 行内边距左右 16dp、上下 12dp。
const double kSettingsSingleRowHeight = 56;
const double kSettingsDoubleRowHeight = 72;
const double kSettingsSliderRowHeight = 72;

/// 标准入口行：56dp（带副标题时 72dp），标题左、副标题可选、右端 ›。
///
/// 导航层级封顶 3 层：第 3 层专项子页全平铺，不再用本组件放 › 入口。
///
/// WB_SPEC_233 §3 对齐口径：标题独享 [Expanded]（吃掉全部剩余宽度），右侧
/// 值区上界为**屏宽**的 45%（不是行宽 45%），内部 `MainAxisAlignment.end`
/// 靠右排——全站所有入口行的 › 与值文字右缘因此落在同一条竖线上，
/// 不会随标题/值的字长浮动。长值只在 45% 内做省略号，不挤爆标题。
/// 切勿把值改成 `Expanded`（会把左右五五开、腰斩长标题，并让色块+文字行左偏）。
class SettingsEntryRow extends StatelessWidget {
  const SettingsEntryRow({
    super.key,
    required this.title,
    this.subtitle,
    this.value,
    this.valueWidget,
    this.route,
    this.onTap,
    this.showChevron = true,
  });

  final String title;
  final String? subtitle;

  /// 右端当前值文案（如「柔和」「系统默认」）
  final String? value;

  /// 右端富内容（如主题色圆点、课程配色 4 色带），排在文字值之前
  final Widget? valueWidget;

  final String? route;
  final VoidCallback? onTap;
  final bool showChevron;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final handler = onTap ??
        (route == null ? null : () => Navigator.pushNamed(context, route!));
    return InkWell(
      // WB_SPEC_235 §6：入口行统一轻点反馈；`enableFeedback: false` 关掉
      // InkWell 自带的系统反馈，避免「系统 click + 自定义震动」双震
      onTap: handler == null
          ? null
          : () {
              AppHaptics.tap();
              handler();
            },
      enableFeedback: false,
      child: SizedBox(
        height: subtitle == null
            ? kSettingsSingleRowHeight
            : kSettingsDoubleRowHeight,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              // WB_SPEC_233 §3：右侧值区定宽上界（屏宽 45%），内部靠右排。
              // 标题已独享 Expanded，把本块推到最右边缘，箭头因此恒在同一竖线上。
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.sizeOf(context).width * 0.45,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (valueWidget != null) valueWidget!,
                    if (value != null)
                      Flexible(
                        child: Padding(
                          padding: const EdgeInsets.only(left: 8),
                          child: Text(
                            value!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.right,
                            style: TextStyle(
                              fontSize: 15,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (showChevron) ...[
                const SizedBox(width: 6),
                Icon(
                  Icons.chevron_right,
                  // WB_SPEC_270 §2.6：入口行一眼能看出能点（此前 20px + 60% 灰，
                  // 他真机反馈「不说都不知道能点」）
                  size: 22,
                  color: scheme.primary,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 滑杆行 72dp（§2）：标题固定宽 108，滑杆占满，右侧当前值。
class SettingsSliderRow extends StatelessWidget {
  const SettingsSliderRow({
    super.key,
    required this.label,
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.onChanged,
  });

  final String label;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: kSettingsSliderRowHeight,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Row(
          children: [
            SizedBox(
              width: 108,
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w500),
              ),
            ),
            Expanded(
              child: Slider(
                value: value,
                min: min,
                max: max,
                divisions: divisions,
                // WB_SPEC_235 §6：档位**真的变了**才震一下（拖动过程中的
                // 像素级连续回调不重复震）；HSV 色盘滑杆不走本组件，保持安静
                onChanged: (v) {
                  // WB_SPEC_235 §6 / S4-4：带 divisions 的滑杆回调已是离散档位，
                  // 值真的变化即触发选择震动（AppHaptics 内部有 45ms 节流兜底）
                  if ((v - value).abs() > 1e-6) AppHaptics.select();
                  onChanged(v);
                },
              ),
            ),
            SizedBox(
              width: 52,
              child: Text(
                valueText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 开关行：内部仍是 SwitchListTile（保留既有 widget 测试与 ⓘ 说明按钮语义），
/// 描边与分隔线交给外层 [SettingsLineFrame]。
class SettingsSwitchRow extends StatelessWidget {
  const SettingsSwitchRow({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.infoMessage,
    this.secondary,
  });

  final String title;
  final bool value;
  final ValueChanged<bool> onChanged;
  final String? subtitle;
  final String? infoMessage;
  final Widget? secondary;

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      secondary: secondary,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      title: infoMessage != null
          ? SettingsInfoTitle(title: title, message: infoMessage!)
          : Text(
              title,
              style: const TextStyle(fontWeight: FontWeight.w500),
            ),
      subtitle: subtitle != null ? Text(subtitle!) : null,
      value: value,
      // WB_SPEC_235 §6：开关统一「先 select 再回调」——§5 那行开关因此只写
      // apply，不重复写 select（写了就是双震）；`enableFeedback: false`
      // 同理关掉 ListTile 自带反馈
      onChanged: (v) {
        AppHaptics.select();
        onChanged(v);
      },
      enableFeedback: false,
    );
  }
}

/// 条目标题 + 旁挂 ⓘ 说明按钮（原 `_InfoTitle`，样式与交互一字不动）。
class SettingsInfoTitle extends StatelessWidget {
  const SettingsInfoTitle({
    super.key,
    required this.title,
    required this.message,
  });

  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Flexible(
          child: Text(
            title,
            style: const TextStyle(fontWeight: FontWeight.w500),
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
