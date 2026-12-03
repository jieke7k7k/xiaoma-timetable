import 'package:flutter/material.dart';

import '../utils/term_start_date_helper.dart';
import 'app_dialog.dart';

/// 开学日期确认弹窗（1.2.1）
///
/// 开学日期错一位，全表周次全错。新学期创建与课程导入两个入口共用：
/// 大字展示开学日期与第 1 周范围，「改日期」在弹窗内换日期（按所选保存，
/// 第 1 周范围按当周周一算），「确认无误」返回最终日期，用户取消返回 null。
/// 调用方负责把返回的日期落库/用于建学期。
Future<DateTime?> showSemesterStartConfirmDialog(
  BuildContext context, {
  required String semesterName,
  required DateTime initialStart,
  required int totalWeeks,
}) {
  return showDialog<DateTime>(
    context: context,
    builder: (ctx) => _StartConfirmDialog(
      semesterName: semesterName,
      initialStart: initialStart,
      totalWeeks: totalWeeks,
    ),
  );
}

class _StartConfirmDialog extends StatefulWidget {
  const _StartConfirmDialog({
    required this.semesterName,
    required this.initialStart,
    required this.totalWeeks,
  });

  final String semesterName;
  final DateTime initialStart;
  final int totalWeeks;

  @override
  State<_StartConfirmDialog> createState() => _StartConfirmDialogState();
}

class _StartConfirmDialogState extends State<_StartConfirmDialog> {
  late DateTime _date = DateTime(
      widget.initialStart.year, widget.initialStart.month, widget.initialStart.day);

  static const _weekdayNames = ['一', '二', '三', '四', '五', '六', '日'];

  static final _minDate = DateTime(2020, 1, 1);
  static final _maxDate = DateTime(2035, 12, 31);

  String _fmt(DateTime d) => '${d.year}年${d.month}月${d.day}日';
  String _fmtShort(DateTime d) => '${d.month}月${d.day}日';

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: TermStartDateHelper.clampDate(_date, _minDate, _maxDate),
      firstDate: _minDate,
      lastDate: _maxDate,
      helpText: '选择开学日期',
    );
    if (picked == null) return;
    // 开学日期按所选原样存；第 1 周范围另按当周周一算（见 build）
    setState(() => _date = DateTime(picked.year, picked.month, picked.day));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // 第 1 周范围按当周周一算（开学日本身可以是周二，如 9 月 1 日）
    final weekMonday = _date.subtract(Duration(days: _date.weekday - 1));
    final weekEnd = weekMonday.add(const Duration(days: 6));
    // WB_SPEC_230 第 4.2 节第 5 类：只换外层壳（标题/正文/按钮文案一字不动）
    return AppDialog(
      title: '确认开学日期',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('学期：${widget.semesterName}',
              style: TextStyle(color: scheme.outline)),
          const SizedBox(height: 10),
          Text(
            _fmt(_date),
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 4),
          Text(
            '星期${_weekdayNames[_date.weekday - 1]}开学 · '
            '第 1 周：${_fmtShort(weekMonday)} – ${_fmtShort(weekEnd)} · '
            '全学期共 ${widget.totalWeeks} 周',
            style: const TextStyle(fontSize: 13),
          ),
          const SizedBox(height: 10),
          Text(
            '全部课程周次均按此日期推算，错一日则全表错位，请核对无误。',
            style: TextStyle(fontSize: 12, color: scheme.error),
          ),
        ],
      ),
      actions: [
        // WB_SPEC_235 跟进 §1-15 / §4：三键走标准 action 构造
        AppDialogAction(
          label: '取消',
          onPressed: () => Navigator.pop(context),
        ),
        // 「改日期」= 换开学日期，属于选择类 → select 档（由标准构造代发，
        // 这里不能再手写一次 AppHaptics，否则就是双写）
        AppDialogAction(
          label: '改日期',
          haptic: AppDialogHaptic.select,
          onPressed: _pickDate,
        ),
        AppDialogAction(
          label: '确认无误',
          primary: true,
          onPressed: () => Navigator.pop(context, _date),
        ),
      ],
    );
  }
}
