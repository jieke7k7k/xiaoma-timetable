import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/semester.dart';
import '../providers/providers.dart';
import '../utils/app_haptics.dart';
import '../utils/term_start_date_helper.dart';
import 'app_dialog.dart';
import 'semester_start_dialog.dart';

/// 开学日期日历的可选区间（与 [SemesterFormDialog] 里的日期选择器同一份口径）。
final DateTime kSemesterFirstDate = DateTime(2020, 1, 1);
final DateTime kSemesterLastDate = DateTime(2035, 12, 31);

/// 把日期夹进开学日期的可选区间（复审 Bug 2/4：回落值与编辑回填的脏数据都可能越界）。
DateTime _clampSemesterDate(DateTime date) {
  if (date.isBefore(kSemesterFirstDate)) return kSemesterFirstDate;
  if (date.isAfter(kSemesterLastDate)) return kSemesterLastDate;
  return date;
}

/// 弹出学期表单；确认返回填好的学期与「用户是否在表单里主动选过开学日期」，
/// 取消返回 null。学期管理页、导入页（选目标学期时当场新建）与主页 ＋ 菜单（WB_SPEC_224）共用。
///
/// 传 [initial] 即进入编辑模式：回填该学期的名称 / 开学日期 / 总周数，
/// 返回时保留原 id 与 isCurrent；不传就是原来的新建模式（返回无 id 的学期）。
/// [startDatePicked] 在新建模式下为真当且仅当用户在表单里点过一天；
/// 编辑模式下日期由原学期回填，恒为真（日期不是静默的「今天」回落）。
/// WB_SPEC_268：核对页据此判断「刚新建且未主动选过日期」时是否轻提醒一次。
Future<({Semester semester, bool startDatePicked})?> showSemesterFormDialog(
  BuildContext context, {
  Semester? initial,
  // WB_SPEC_270 §2.3：导入新建时不显示总周数行（按检测的课表自动算）
  bool hideWeeksField = false,
}) {
  return showDialog<({Semester semester, bool startDatePicked})>(
    context: context,
    builder: (ctx) =>
        SemesterFormDialog(initial: initial, hideWeeksField: hideWeeksField),
  );
}

/// 学期表单校验（新建与编辑共用同一套，不要另写一份）。
///
/// 通过返回 null，否则返回中文提示文案，调用方直接拿去弹 SnackBar。
/// 抽成纯函数是为了可单测（页面里的对话框不好测）。
String? validateSemesterForm({
  required String name,
  required String weeks,
}) {
  if (name.trim().isEmpty) return '请填写学期名称';
  final v = int.tryParse(weeks.trim());
  if (v == null || v < 1 || v > 30) return '请输入 1~30 之间的周数';
  return null;
}

/// 新建学期时总周数的默认值（WB_SPEC_224 第 3.2 节）
///
/// 跟随当前课表的总周数（换学期多半沿用同一套周数习惯），读不到或脏数据才回落 20。
/// 有效区间与 [validateSemesterForm] 一致（1~30），越界一律当「读不到」。
int defaultWeeksForNewSemester(int? currentTotalWeeks) {
  final w = currentTotalWeeks;
  if (w == null || w < 1 || w > 30) return 20;
  return w;
}

/// 推测下学期开学月（WB_SPEC_224 第 3.3 节 / 第 8 节第 4 条）：只到月份，不猜具体哪天。
///
/// - 有当前学期开学日：1–6 月算春季 → 当年 9 月 1 日；7–12 月算秋季 → 次年 3 月 1 日。
/// - 没有当前学期（读不到）：按今天推——1 月 → 当年 3 月 1 日；2–7 月 → 当年 9 月 1 日；
///   8–12 月 → 次年 3 月 1 日。
///
/// 返回值只用于把日历翻到那一页（[showDatePicker] 的 initialDate），
/// **绝不写入表单的开学日期**（`_startDate` 保持 null，直到用户自己点了一天）。
/// 推测结果超出生效区间（[kSemesterFirstDate]~[kSemesterLastDate]）时回落到
/// 区间内最近的一天（先回今天、再夹到区间里——今天本身也可能越界）。
DateTime guessNextSemesterStartMonth(DateTime? currentStart, {DateTime? now}) {
  final today = now ?? DateTime.now();
  final int year;
  final int month;
  if (currentStart != null) {
    if (currentStart.month <= 6) {
      year = currentStart.year;
      month = 9;
    } else {
      year = currentStart.year + 1;
      month = 3;
    }
  } else if (today.month == 1) {
    year = today.year;
    month = 3;
  } else if (today.month <= 7) {
    year = today.year;
    month = 9;
  } else {
    year = today.year + 1;
    month = 3;
  }
  final guess = DateTime(year, month, 1);
  if (guess.isBefore(kSemesterFirstDate) || guess.isAfter(kSemesterLastDate)) {
    return _clampSemesterDate(DateTime(today.year, today.month, today.day));
  }
  return guess;
}

/// 学期表单对话框（新建 / 编辑共用）
class SemesterFormDialog extends ConsumerStatefulWidget {
  const SemesterFormDialog({this.initial, this.hideWeeksField = false});

  /// 非 null 即编辑模式：回填该学期并在返回时保留 id / isCurrent
  final Semester? initial;

  /// 为 true 时不显示总周数行（WB_SPEC_270 §2.3：导入新建，总周数按检测的课表算）
  final bool hideWeeksField;

  @override
  ConsumerState<SemesterFormDialog> createState() =>
      SemesterFormDialogState();
}

class SemesterFormDialogState extends ConsumerState<SemesterFormDialog> {
  final _nameController = TextEditingController();
  // 初始值只是占位：initState 里编辑/新建两个分支都会立即覆盖（复审优化 2）
  final _weeksController = TextEditingController();
  DateTime? _startDate;
  String? _nameError;
  String? _weeksError;

  /// 用户是否在表单里主动点过日期（日历或快捷芯片；WB_SPEC_270 §2.3）：
  /// 只预填本季默认值不算主动选过，核对页轻提醒逻辑因此不变。
  bool _userPickedDate = false;

  /// 新建时两个快捷日期（本季默认 + 另一季默认），仅新建模式有值
  ({DateTime season, DateTime other})? _seasonPair;

  /// 新建时日历的定位日（推测月份的 1 号，WB_SPEC_224 第 3.3 节）。
  ///
  /// 只用来决定日历打开时停在哪个月，**不是已选日期**：`_startDate` 仍为 null，
  /// 直到用户自己点了一天。编辑模式不使用它（日历停在原日期所在月）。
  DateTime? _suggestedStart;

  /// 编辑中的原学期（新建为 null）
  Semester? get _initial => widget.initial;

  @override
  void initState() {
    super.initState();
    final initial = _initial;
    if (initial != null) {
      _nameController.text = initial.name;
      _weeksController.text = '${initial.totalWeeks}';
      // 开学日期按库里原样回填（名义日期，如 9 月 1 日）；周数计算内部对齐周一
      _startDate = initial.startDateParsed;
    } else {
      // 新建（WB_SPEC_224 + 270 §2.3）：总周数跟当前课表走，读不到才回落 20；
      // 开学日期直接预填本季默认（不再是「本周一」），用户可点芯片或日历改。
      // 本表单是学期管理页 / 导入页 / 主页 ＋ 菜单三处共用，新建默认值同步生效（有意为之）。
      // currentSemesterProvider 可能是 AsyncError（没有当前学期）：用 valueOrNull，
      // 别用 .value——后者在 AsyncError 下会直接抛出
      final current = ref.read(currentSemesterProvider).valueOrNull;
      _weeksController.text =
          '${defaultWeeksForNewSemester(current?.totalWeeks)}';
      _suggestedStart = guessNextSemesterStartMonth(current?.startDateParsed);
      final pair = TermStartDateHelper.seasonDefaultPair(DateTime.now());
      _seasonPair = pair;
      _startDate = pair.season;
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _weeksController.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      // 已选过就停在已选日期那月；没选过则停在推测月份那页（新建）；
      // 都没有才退回今天——推测月只是翻页定位，不写入 _startDate。
      // initialDate 越界会触发 showDatePicker 断言：统一夹一次（复审 Bug 2/4，
      // 编辑回填的脏数据也一样，基线同款边界问题顺带兜住）。
      initialDate:
          _clampSemesterDate(_startDate ?? _suggestedStart ?? DateTime.now()),
      firstDate: kSemesterFirstDate,
      lastDate: kSemesterLastDate,
      helpText: '选择开学日期',
    );
    if (picked == null) return;
    // 开学日期按所选原样存；第 1 周从当周周一开始算（周数计算内部对齐）
    setState(() {
      _startDate = picked;
      _userPickedDate = true;
    });
  }

  Future<void> _submit() async {
    final name = _nameController.text.trim();
    // S4-3：校验改走输入框内联 errorText，不再弹底层 SnackBar
    // （文案与 validateSemesterForm 逐字一致）
    final nameErr = name.isEmpty ? '请填写学期名称' : null;
    // WB_SPEC_270 §2.3：导入新建时不显示总周数行（按检测的课表自动算），
    // 这里用回落值占位；其余流程照常校验周数。
    final int weeks;
    String? weeksErr;
    if (widget.hideWeeksField) {
      weeks = defaultWeeksForNewSemester(
        ref.read(currentSemesterProvider).valueOrNull?.totalWeeks,
      );
    } else {
      final parsedWeeks = int.tryParse(_weeksController.text.trim());
      weeksErr = (parsedWeeks == null || parsedWeeks < 1 || parsedWeeks > 30)
          ? '请输入 1~30 之间的周数'
          : null;
      weeks = parsedWeeks ?? 20;
    }
    if (nameErr != null || weeksErr != null) {
      setState(() {
        _nameError = nameErr;
        _weeksError = weeksErr;
      });
      return;
    }
    // 默认开学日期：本季默认（新建已预填；防御性回落仍走同一口径）
    final start =
        _startDate ?? TermStartDateHelper.defaultStartDateFor(DateTime.now());
    // WB_SPEC_270 §2.3：新建不再弹确认开学日期弹窗（表单里已选过，问两遍多余）；
    // 编辑只有真的换了日期才弹——只改名/改周数不该反复打扰。
    DateTime confirmed = start;
    final initial = _initial;
    if (initial != null &&
        DateFormat('yyyy-MM-dd').format(start) != initial.startDate) {
      final res = await showSemesterStartConfirmDialog(
        context,
        semesterName: name,
        initialStart: start,
        totalWeeks: weeks,
      );
      if (res == null || !mounted) return;
      confirmed = res;
    }
    final iso = DateFormat('yyyy-MM-dd').format(confirmed);
    Navigator.pop(
      context,
      (
        // 编辑模式保留 id 与 isCurrent（落库按 id 更新同一行）
        semester: initial == null
            ? Semester(
                name: name,
                startDate: iso,
                totalWeeks: weeks,
              )
            : initial.copyWith(
                name: name,
                startDate: iso,
                totalWeeks: weeks,
              ),
        // WB_SPEC_270 §2.3：新建模式下只有用户点过日历/快捷芯片才算主动选过
        // （只预填本季默认值不算，核对页轻提醒逻辑因此不变）；
        // 编辑模式下日期由原学期回填，恒为真。
        startDatePicked: _initial != null ? true : _userPickedDate,
      ),
    );
  }

  void _selectQuickDate(DateTime date) {
    AppHaptics.select();
    setState(() {
      _startDate = date;
      _userPickedDate = true;
    });
  }

  static const _weekdayNames = ['一', '二', '三', '四', '五', '六', '日'];

  static bool _isSameDay(DateTime? a, DateTime b) =>
      a != null && a.year == b.year && a.month == b.month && a.day == b.day;

  /// 快捷日期文案：季节 + 日期（如「秋季 2026-09-01」）
  static String _seasonLabel(DateTime date) {
    final season = date.month >= 8 ? '秋季' : '春季';
    return '$season ${DateFormat('yyyy-MM-dd').format(date)}';
  }

  @override
  Widget build(BuildContext context) {
    final editing = _initial != null;
    final dateText = _startDate == null
        ? '未选择'
        : '${DateFormat('yyyy-MM-dd').format(_startDate!)}（周${_weekdayNames[_startDate!.weekday - 1]}）';
    // WB_SPEC_230 第 4.2 节第 5 类：含表单的弹窗只换外层壳；content 的 Column
    // 外包 SingleChildScrollView，避免小屏软键盘顶起时 autofocus 输入框溢出。
    return AppDialog(
      title: editing ? '编辑学期' : '新建学期',
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
          TextField(
            controller: _nameController,
            autofocus: true,
            decoration: InputDecoration(
              labelText: '学期名称',
              hintText: '如：大三下学期',
              errorText: _nameError,
            ),
            onChanged: (_) {
              if (_nameError != null) setState(() => _nameError = null);
            },
          ),
          const SizedBox(height: 8),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.event_outlined),
            title: const Text('开学日期'),
            subtitle: Text(dateText),
            trailing: const Icon(Icons.chevron_right),
            // WB_SPEC_235 跟进 §1-15：表单内「开学日期」= 选择档
            onTap: () {
              AppHaptics.select();
              _pickDate();
            },
            enableFeedback: false,
          ),
          // WB_SPEC_270 补：开学日期按所选保存，第 1 周从当周周一开始算
          // left: 40 对齐上方 ListTile 的 leading 图标缩进（复审优化 1：魔法数留口径说明）
          Padding(
            padding: const EdgeInsets.only(left: 40, bottom: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.info_outline,
                  size: 14,
                  color: Theme.of(context).colorScheme.outline,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    '开学日期按所选保存，第 1 周从当周周一开始算',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.outline,
                        ),
                  ),
                ),
              ],
            ),
          ),
          // WB_SPEC_270 §2.3：新建时开学日期行下方两个快捷日期（本季默认 + 另一季默认）
          if (!editing && _seasonPair != null) ...[
            const SizedBox(height: 4),
            Padding(
              padding: const EdgeInsets.only(left: 40),
              child: Wrap(
                spacing: 8,
                children: [
                  _QuickDateChip(
                    label: _seasonLabel(_seasonPair!.season),
                    selected: _isSameDay(_startDate, _seasonPair!.season),
                    onTap: () => _selectQuickDate(_seasonPair!.season),
                  ),
                  _QuickDateChip(
                    label: _seasonLabel(_seasonPair!.other),
                    selected: _isSameDay(_startDate, _seasonPair!.other),
                    onTap: () => _selectQuickDate(_seasonPair!.other),
                  ),
                ],
              ),
            ),
          ],
          if (!widget.hideWeeksField)
            TextField(
              controller: _weeksController,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: '总周数',
                suffixText: '周',
                errorText: _weeksError,
              ),
              onChanged: (_) {
                if (_weeksError != null) setState(() => _weeksError = null);
              },
            ),
          ],
        ),
      ),
      actions: [
        // WB_SPEC_235 跟进 §1-15 / §4：弹窗按钮走标准 action 构造
        AppDialogAction(
          label: '取消',
          onPressed: () => Navigator.pop(context),
        ),
        AppDialogAction(
          label: editing ? '保存' : '创建',
          primary: true,
          // 保存/创建 = 落库类动作 → 中档（§2）
          haptic: AppDialogHaptic.medium,
          onPressed: _submit,
        ),
      ],
    );
  }
}

/// 新建学期表单的快捷日期芯片（WB_SPEC_270 §2.3）：点一下即选中该日期。
class _QuickDateChip extends StatelessWidget {
  const _QuickDateChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => onTap(),
      selectedColor: scheme.primaryContainer,
      labelStyle: TextStyle(
        color: selected ? scheme.onPrimaryContainer : scheme.onSurface,
      ),
    );
  }
}
