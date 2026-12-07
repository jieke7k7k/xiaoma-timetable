import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/dao.dart';
import '../main.dart';
import '../models/course.dart';
import '../models/school_entry.dart';
import '../models/semester.dart';
import '../models/time_slot.dart';
import '../models/ui_settings.dart';
import '../providers/providers.dart';
import '../ui/app_choice_chip.dart';
import '../ui/app_styles.dart';
import '../utils/app_haptics.dart';
import '../utils/color_schemes.dart';
import '../utils/conflict_detector.dart';
import '../utils/ics_parser.dart';
import '../utils/import_planner.dart';
import '../utils/morandi_palette.dart';
import '../utils/same_name_weeks.dart';
import '../utils/slot_calibrator.dart';
import '../utils/term_start_date_helper.dart';
import '../utils/time_slots_checker.dart';
import '../utils/week_infer.dart';
import '../utils/week_parser.dart';
import '../widgets/app_dialog.dart';
import '../widgets/draft_edit_dialog.dart';
import '../widgets/empty_state.dart';
import '../widgets/semester_form_dialog.dart';
import 'import_conflicts_page.dart';
import 'school_picker_page.dart';

/// WB_SPEC_268：开学日期周数比对（纯函数，可单测）。
///
/// 由 [startDate] 算今日所在周数，与教务读到的 [detectedCurrentWeek] 比对；
/// 不一致时返回按教务周数反推的建议开学日期。教务没读到周数（null）或一致时
/// 不提示（mismatch 为 false）。
({bool mismatch, DateTime? suggestedDate}) evaluateStartDateWeek({
  required DateTime startDate,
  required int? detectedCurrentWeek,
  required DateTime today,
}) {
  if (detectedCurrentWeek == null) {
    return (mismatch: false, suggestedDate: null);
  }
  final calcWeek = TermStartDateHelper.calculateWeekNumber(
    startDate: startDate,
    today: today,
  );
  if (calcWeek == detectedCurrentWeek) {
    return (mismatch: false, suggestedDate: null);
  }
  return (
    mismatch: true,
    suggestedDate: TermStartDateHelper.suggestStartDateFromCurrentWeek(
      detectedCurrentWeek: detectedCurrentWeek,
      today: today,
    ),
  );
}

/// 导入预览页的作息选择：二选一（WB_SPEC_227，架构 A+：全局作息、零迁移）。
///
/// 不设单独的「设为默认」勾选框：全局作息模型下「选用文件作息」与
/// 「设为默认」是同一件事，分开给会造出「选了文件作息、又取消设为默认」
/// 的逻辑死角。两个单选项本身即承载这个二选一。
enum _ScheduleChoice { useFile, keepGlobal }

/// 导入人工核对页
///
/// 展示导入解析出的草稿课程，逐条可编辑字段、删除误识别项、手动补录漏识别项。
/// 目标学期由导入页显式传入（[targetSemester]），页头横幅明示去向；
/// 点击「确认导入」先用 [ImportPlanner] 全量预检冲突——有冲突进批量清单页
/// 统一决策（1.2.0 起取代逐条弹窗），无冲突直接按计划写入数据库。
/// 同名周数弹窗里的周次文案（WB_SPEC_270 §2.2）：真实周次分段，与核对页卡片同一口径
/// （`WeekParser.toText`）；此前只显示最小–最大，「1-15、1-15」看着相同实则不同。
/// 顶层纯函数，供测试直接断言。
String formatInconsistentWeeks(List<int> weeks) {
  if (weeks.isEmpty) return '';
  return WeekParser.toText(weeks, 0);
}

class ImportReviewPage extends ConsumerStatefulWidget {
  const ImportReviewPage({
    super.key,
    required this.drafts,
    required this.targetSemester,
    this.timeBlocks = const [],
    this.webImportSummary,
    this.webTimeSlots,
    this.schoolPresetTimeSlots,
    this.ocrTimeSlots,
    this.confirmedStartDate,
    this.detectedCurrentWeek,
    this.isFreshSemesterWithoutPickedDate = false,
  });

  final List<Course> drafts;

  /// 本次导入的目标学期：冲突检测与入库都严格限定在它之内
  final Semester targetSemester;

  /// ICS 导入解析出的作息校准块；图片/PDF 等路径不传、保持空列表
  final List<IcsTimeBlock> timeBlocks;

  /// 教务网页抓取结果的汇总文案（WB_SPEC_231 第 5.4 节）：
  /// 只有网页抓取这个来源才传，横幅才出现；ICS / 图片 / PDF 导入不传、不出现
  final String? webImportSummary;

  /// §8 来源 1：教务网页节次栏读到的作息（WebScheduleResult.extractedTimeSlots）
  final List<TimeSlot>? webTimeSlots;

  /// §8 来源 2：schools.json 预设作息（兜底）
  final List<TimeSlot>? schoolPresetTimeSlots;

  /// §8 来源 3：OCR 图片识别出的作息
  final List<TimeSlot>? ocrTimeSlots;

  /// WB_SPEC_268：开学日期（名义开学日，如 9 月 1 日；第 1 周从当周周一开始算）——web 流由选校器透传目标学期已存日期；
  /// 其它来源为 null，内联展示回落到 target.startDateParsed。
  final DateTime? confirmedStartDate;

  /// §9：教务页读到的当前第 X 周（读不到为 null）
  final int? detectedCurrentWeek;

  /// WB_SPEC_268：目标学期是否刚在本页导入流程里新建、且新建时用户未主动选过
  /// 开学日期。仅当它为真且教务没读到周数时，核对页给一次轻量提示。
  final bool isFreshSemesterWithoutPickedDate;

  @override
  ConsumerState<ImportReviewPage> createState() => _ImportReviewPageState();
}

class _ImportReviewPageState extends ConsumerState<ImportReviewPage> {
  late final List<Course> _drafts;
  bool _importing = false;
  // 导入完成后允许直接返回，不再弹「放弃核对」确认
  bool _done = false;
  // 周次超出学期总周数时，是否顺手把总周数扩到推断值（默认勾选）
  bool _extendTotalWeeks = true;

  // —— 开学日期内联展示（WB_SPEC_268）——
  /// 当前内联展示的开学日期：初值 = 确认过的日期（web 流）或目标学期已存日期；
  /// 用户点「修改」或采纳提示条后更新，点「确认导入」时以它为准写库。
  late DateTime _startDate;

  static const _weekdayNames = ['一', '二', '三', '四', '五', '六', '日'];
  /// 用户已对周数不一致提示条点过「保持不变」：不再追问，直到日期被改动。
  bool _startDateHintDismissed = false;
  /// WB_SPEC_268 复审 D-2：用户在核对页手动改过日期后，轻提醒不再显示
  /// （已不是「新建时未选、按本周周一填写」的状态）。
  bool _startDateModifiedInReview = false;

  // —— 导入作息选择（WB_SPEC_227）——
  /// 是否渲染作息选择卡片：仅 timeBlocks 非空且预演 diff 非空时为 true
  bool _hasScheduleChoice = false;
  /// 当前选中项；卡片出现时按 3.3「是否有差异 + 目标学期是否已有课程」定默认值
  _ScheduleChoice _scheduleChoice = _ScheduleChoice.useFile;
  /// 预演差异逐条描述（卡片展开区展示，也用于完成弹窗一句话汇总的计数）
  List<String> _previewDiffs = const [];
  /// 预演中有变化的节次（新增或起止变化）：写库只写这些，不写原样带出的节次
  /// （复审 Bug 2：写库口径与弹窗计数口径对齐）。
  List<TimeSlot> _previewChangedSlots = const [];
  /// 预演 Future：[_importAll] 开头 await 它，关掉「预演完成前点确认导入静默
  /// 跳过作息」的时序窗口（复审 Bug 1）。预演内部已 catch 全部异常，await 永不抛。
  late final Future<void> _schedulePreviewFuture;
  /// 「查看 N 处差异 ▾」展开开关
  bool _showScheduleDiffs = false;

  /// 草稿最晚周次超过目标学期总周数时，建议调整到的总周数；否则 null（不展示任何提示）
  ///
  /// 钳到 1~30（2.0.0 复审 C7）：与学期表单校验、[Semester.fromMap] 同一区间。
  /// 提示条里写的数就是保存时写进库的数，不会出现「说好改成 40 周、结果 30 周」。
  int? get _inferredTotalWeeks {
    final inferred = WeekInfer.inferredTotalWeeks(
      _drafts,
      widget.targetSemester.totalWeeks,
    );
    if (inferred == null) return null;
    return inferred.clamp(1, 30);
  }

  @override
  void initState() {
    super.initState();
    _drafts = List.of(widget.drafts);
    // WB_SPEC_270 补：初值按原样回填（名义日期不强制对齐周一；周数计算内部对齐）。
    _startDate =
        widget.confirmedStartDate ?? widget.targetSemester.startDateParsed;
    // 存下预演 Future 供 _importAll 开头 await（复审 Bug 1 的门禁）；
    // 存字段即是处理，不用再包 unawaited（复审优化 3 顺带解决）。
    _schedulePreviewFuture = _prepareSchedulePreview();
  }

  /// WB_SPEC_275：读目标学期的作息；目标学期没存过作息时，回退到当前学期的
  /// 作息当参照（与旧全局行为一致），避免新学期导入时无参照可比。
  Future<List<TimeSlot>> _targetSlots() async {
    final target = await Dao.instance.getTimeSlots(
      semesterId: widget.targetSemester.id!,
    );
    if (target.isNotEmpty) return target;
    return ref.read(timeSlotsProvider.future);
  }

  /// 进页时做纯计算预演：直接调已是纯函数的 [SlotCalibrator.calibrate]，
  /// 只算结果与 diff，不写 Dao、不写回 provider（坑点 ①）。calibrate 本身
  /// 不改入参，无需拆「预演 + 落盘」两步；只有用户确认导入且选中
  /// 「使用读取到的作息」时才在 [_importAll] 里逐节落库。
  Future<void> _prepareSchedulePreview() async {
    // 图片/PDF 路径 timeBlocks 为空：完全隐藏卡片（3.4）
    if (widget.timeBlocks.isEmpty) return;
    try {
      final currentSlots = await _targetSlots();
      final newSlots =
          SlotCalibrator.calibrate(currentSlots, widget.timeBlocks);
      final change = _previewScheduleChange(currentSlots, newSlots);
      final diffs = change.diffs;
      // 预演 diff 为空 → 不渲染卡片、完成弹窗也不提作息（3.3）
      if (diffs.isEmpty) return;
      // 防误伤：目标学期已有课程时默认「保持现有作息」，避免已有课显示时间突变
      final hasCourses = await _targetSemesterHasCourses();
      if (!mounted) return;
      setState(() {
        _previewDiffs = diffs;
        _previewChangedSlots = change.changedSlots;
        _hasScheduleChoice = true;
        _scheduleChoice =
            hasCourses ? _ScheduleChoice.keepGlobal : _ScheduleChoice.useFile;
      });
    } catch (e) {
      // 预演读作息/查课程失败都不拖垮核对页，静默跳过作息选择
      debugPrint('作息预演失败，跳过作息选择：$e');
    }
  }

  /// 预演变化：一次遍历同时算出「有变化的节次」与「差异逐条描述」。
  /// 未被文件触及的节次保留原值、不计入；用 Map 查旧值，避免 O(n²)
  /// （复审优化 4；写库口径也取这里的 changedSlots，复审 Bug 2）。
  ({List<TimeSlot> changedSlots, List<String> diffs}) _previewScheduleChange(
    List<TimeSlot> currentSlots,
    List<TimeSlot> newSlots,
  ) {
    final currentBySection = {
      for (final s in currentSlots) s.section: s,
    };
    final changedSlots = <TimeSlot>[];
    final diffs = <String>[];
    for (final ns in newSlots) {
      final old = currentBySection[ns.section];
      if (old == null) {
        changedSlots.add(ns);
        diffs.add('第 ${ns.section} 节：新增 ${ns.startTime}–${ns.endTime}');
      } else if (old.startTime != ns.startTime || old.endTime != ns.endTime) {
        changedSlots.add(ns);
        diffs.add('第 ${ns.section} 节：'
            '${old.startTime}–${old.endTime} → ${ns.startTime}–${ns.endTime}');
      }
    }
    return (changedSlots: changedSlots, diffs: diffs);
  }

  /// 目标学期是否已有课程（3.3 防误伤分支唯一用的现成信号，不发明字段）。
  /// 查不到或异常都按「空学期」处理，退回「使用读取到的作息」默认。
  Future<bool> _targetSemesterHasCourses() async {
    final id = widget.targetSemester.id;
    if (id == null) return false;
    try {
      return (await Dao.instance.getCoursesBySemester(id)).isNotEmpty;
    } catch (e) {
      debugPrint('读取目标学期课程失败，按空学期处理：$e');
      return false;
    }
  }

  void _editDraft(int index) async {
    final edited = await showDraftEditDialog(context, _drafts[index]);
    if (edited != null && mounted) {
      setState(() => _drafts[index] = edited);
    }
  }

  void _removeDraft(int index) {
    setState(() => _drafts.removeAt(index));
  }

  Future<void> _addDraft() async {
    // 手动补录默认填满目标学期总周次：空周次会导致课程永久不显示且无报错
    final totalWeeks = widget.targetSemester.totalWeeks;
    final blank = Course(
      semesterId: 0,
      name: '新课程',
      colorValue: MorandiPalette.defaultColor,
      dayOfWeek: 1,
      startSection: 1,
      endSection: 2,
      weeks: List.generate(totalWeeks, (i) => i + 1),
    );
    final edited = await showDraftEditDialog(context, blank);
    if (edited != null && mounted) {
      setState(() => _drafts.add(edited));
    }
  }

  Future<void> _importAll() async {
    if (_drafts.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('没有可导入的课程')));
      return;
    }
    // 空周次拦截：周次为空的课程入库后永不显示，必须先补
    for (var i = 0; i < _drafts.length; i++) {
      if (_drafts[i].weeks.isEmpty) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              '第 ${i + 1} 门课《${_drafts[i].name}》未设置上课周次，请点击卡片补充后再导入'),
        ));
        return;
      }
    }
    // 复审 Bug 1：等预演完成再往下走，否则 _hasScheduleChoice 仍为 false、
    // 选了文件作息也会静默跳过写库。预演内部已 catch，await 永不抛。
    await _schedulePreviewFuture;
    if (!mounted) return;
    setState(() => _importing = true);
    try {
      final dao = Dao.instance;
      final target = widget.targetSemester;
      // 冲突池严格限定目标学期：其它学期的课程永远不会进来（跨学期误报的根源修复）
      final existing = await dao.getCoursesBySemester(target.id!);

      // 全量预检冲突；有冲突先进批量清单页统一决策，不再逐条弹窗
      final items = ImportPlanner.preScan(_drafts, existing);
      var choices = List<ConflictResolution>.filled(
          items.length, ConflictResolution.keepBoth);
      if (items.isNotEmpty) {
        if (!mounted) return;
        final result = await Navigator.push<List<ConflictResolution>>(
          context,
          MaterialPageRoute(
            builder: (_) => ImportConflictsPage(
              drafts: _drafts,
              items: items,
              colorScheme: (ref.read(uiSettingsProvider).value ??
                      const UiSettings())
                  .colorScheme,
            ),
          ),
        );
        if (result == null) {
          // 用户在清单页返回 = 取消本次导入，停留在核对页
          if (mounted) setState(() => _importing = false);
          return;
        }
        choices = result;
      }

      // 照计划落库：删除覆盖对象 → 插入保留的草稿（盖上目标学期 id）。
      // 整段包进一个事务（1.3.1）：旧课逐条删除与新课逐条插入要么全成功、
      // 要么整体回滚，中途失败不会留下「旧课已删、新课没进」的半批数据。
      final plan = ImportPlanner.buildPlan(_drafts, items, choices);
      final insertedIds = <int, int>{};
      final result = await dao.runInTransaction((txn) async {
        var imported = 0;
        var skipped = 0;
        var overwritten = 0;
        for (final p in plan) {
          if (!p.shouldImport) {
            skipped++;
            continue;
          }
          for (final id in p.deleteExistingIds) {
            await dao.deleteCourse(id, txn: txn);
            overwritten++;
          }
          for (final di in p.deleteDraftIndexes) {
            final nid = insertedIds[di];
            if (nid != null) {
              await dao.deleteCourse(nid, txn: txn);
              overwritten++;
            }
          }
          final newId = await dao.insertCourse(
            _drafts[p.draftIndex].copyWith(semesterId: target.id!),
            txn: txn,
          );
          insertedIds[p.draftIndex] = newId;
          imported++;
        }
        return (imported: imported, skipped: skipped, overwritten: overwritten);
      });
      final imported = result.imported;
      final skipped = result.skipped;
      final overwritten = result.overwritten;

      // 刷新 provider 让周视图同步
      await ref.read(coursesProvider.notifier).reload();
      // 课程整批换过了：提醒计划 / 常驻通知 / 小部件都要按新数据重算
      notifyDataChanged();

      // 周次溢出：导入的课最晚周次超过学期总周数时，按用户勾选把总周数补齐。
      // 放在落库成功之后——课程已安全入库，这里失败也不回滚（与作息校准同一策略）。
      var extendedTo = 0;
      // 钳到 1~30（C7）：写进库的与提示条上写的必须是同一个数
      final inferred = WeekInfer.maxWeek(_drafts).clamp(1, 30);
      if (_extendTotalWeeks && target.id != null && inferred > target.totalWeeks) {
        try {
          final updated = target.copyWith(totalWeeks: inferred);
          // 走学期管理页「编辑学期」的同一个入口（2.0.0 复审 C2）：改库 → 当前
          // 学期同步内存 state → 刷学期列表 → 浏览周按新总周数钳制 → 三联动。
          // 本页不再自己拼这一串，免得日后一边加了联动另一边忘了
          await ref.read(semestersProvider.notifier).updateSemester(updated);
          extendedTo = updated.totalWeeks;
          // 总周数变了，再走一次统一联动
          notifyDataChanged();
        } catch (e) {
          debugPrint('调整学期总周数失败：$e');
        }
      }

      // 课程全部导入成功后，按用户选择决定是否用文件作息更新全局作息表。
      // 架构 A+（全局作息、零迁移）：仅选中「使用读取到的作息」才批量落库；
      // 选「仅导入课程」时作息表纹丝不动。单事务写完后在下方统一走一次
      // providers 串行联动，不再每节触发一次 rescheduleAll（F43）。
      // 校准失败（异常）不回滚已导入的课程，仅静默记录日志。
      // 复审 Bug 2：只写有变化的节次（_previewChangedSlots），不写原样带出的节次，
      // 写库口径与弹窗计数口径对齐。
      var syncedSections = 0;
      if (_hasScheduleChoice &&
          _scheduleChoice == _ScheduleChoice.useFile &&
          _previewChangedSlots.isNotEmpty) {
        try {
          await ref.read(timeSlotsProvider.notifier).updateSlotsBatch(
                _previewChangedSlots,
                notify: false,
                semesterId: widget.targetSemester.id!,
              );
          syncedSections = _previewChangedSlots.length;
        } catch (e) {
          debugPrint('作息时间校准失败：$e');
        }
        if (syncedSections > 0) {
          // 作息变了：提醒按新时间重排，走 providers 的统一串行联动
          notifyDataChanged();
        }
      }

      // WB_SPEC_268：开学日期收口到这里——以内联展示的值为准写库。
      // 只有改过才写；写失败不回滚已导入的课程（与总周数补齐同一策略）。
      // _saveStartDate 内部会先读最新学期再写，避免盖掉上面刚补的总周数；
      // 读不到列表的回落路径用补齐后的总周数兜底。
      if (_startDateIso != target.startDate) {
        try {
          await _saveStartDate(
            target.copyWith(
              totalWeeks: extendedTo > 0 ? extendedTo : target.totalWeeks,
            ),
            _startDate,
          );
        } catch (e) {
          debugPrint('保存开学日期失败：$e');
        }
      }

      if (mounted) {
        _done = true; // 导入完成，弹窗关闭后直接返回，不再弹「放弃核对」
        await showDialog<void>(
          context: context,
          // WB_SPEC_230 第 4.2 节第 4 类：展示弹窗嵌 AppDialog，
          // 原本的 SingleChildScrollView 原样传入 content
          builder: (ctx) => AppDialog(
            title: '导入完成',
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('已导入至《${target.name}》：\n'
                      '新增 $imported 门，覆盖 $overwritten 门，跳过 $skipped 门'),
                  if (extendedTo > 0) ...[
                    const SizedBox(height: 8),
                    Text('《${target.name}》的总周数已调整为 $extendedTo 周'
                        '（原 ${target.totalWeeks} 周）'),
                  ],
                  // 选「仅导入课程」时 syncedSections 为 0，完全不提作息；
                  // 选「使用读取到的作息」时只用一句话汇总，不再逐条罗列（3.5）
                  if (syncedSections > 0) ...[
                    const SizedBox(height: 12),
                    Text('已同步更新 $syncedSections 个节次的默认上下课时间'),
                  ],
                ],
              ),
            ),
            actions: [
              // WB_SPEC_235 跟进 §1-15 / §4：外壳内的手写按钮改走标准构造
              AppDialogAction(
                label: '好的',
                primary: true,
                onPressed: () => Navigator.pop(ctx),
              ),
            ],
          ),
        );
        if (mounted) {
          // WB_SPEC_246 §1：导入成功弹窗关闭后、返回前检查同名周数不一致。
          // 整个检查（含弹窗与统一）失败都不能反噬导入流程：外层 _confirmImport
          // 的 catch 会把任何外抛异常当成「导入失败」，所以这里再包一层。
          try {
            await _checkSameNameWeeks(target.id!);
          } catch (e) {
            debugPrint('同名周数检查外抛异常（已忽略）：$e');
          }
        }
        if (mounted) {
          // WB_SPEC_249 §8：同位置再检查作息时间，读到或没读到都要弹窗确认；
          // 用户点了「去修改作息」时，流程走完后打开作息时间页。
          var goToTimeSettings = false;
          try {
            goToTimeSettings = await _checkAndPromptTimeSlots();
          } catch (e) {
            debugPrint('作息时间检查外抛异常（已忽略）：$e');
          }
          if (mounted) {
            if (goToTimeSettings) {
              Navigator.pushReplacementNamed(context, '/time-settings');
            } else {
              Navigator.pop(context);
            }
          }
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => _importing = false);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('导入失败：$e')));
      }
    }
  }

  /// 三档作息确认弹窗的公共外壳：未挂载时返回 null（调用方按「否」处理）。
  Future<T?> _showTimeSlotDialog<T>(
    Widget Function(BuildContext dialogContext) builder,
  ) {
    if (!mounted) return Future.value(null);
    return showDialog<T>(context: context, builder: builder);
  }

  /// 把比对出的作息差异写库（只写有差异的节次，与 227 校准同一口径，
  /// 走 provider 单事务批量落库并统一触发一次串行联动），再按推算出的明显空档同步午间/晚间带子。
  /// 无明显空档时带子保持原样。
  Future<void> _applyTimeSlotDiff(TimeSlotCompareResult compare) async {
    final changedSections = compare.diffs.map((d) => d.section).toSet();
    final toWrite = <TimeSlot>[
      for (final slot in compare.mergedSlots)
        if (changedSections.contains(slot.section)) slot,
    ];
    if (toWrite.isNotEmpty) {
      await ref.read(timeSlotsProvider.notifier).updateSlotsBatch(
            toWrite,
            semesterId: widget.targetSemester.id!,
          );
    }
    // 仅当推算出明显午间/晚间空档时同步更新带子；无明显空档时保持原样
    if (compare.breakBands.hasLunch || compare.breakBands.hasDinner) {
      await _applyBreakBands(compare.breakBands);
    }
  }

  /// WB_SPEC_249 §8：导入完成后作息时间确认弹窗（2026-11-24 他定：不准默认沿用
  /// 旧作息，读到或没读到都要弹窗请用户确认是否正确）。
  ///
  /// 返回 true 表示用户点了「去修改作息」，调用方在流程走完后打开作息时间页。
  /// ICS 导入不走这里（timeBlocks 已在作息选择卡片里让用户选过）。
  /// 2.14.2：点「去修改作息」时先应用读到的作息差异，再跳转去微调（他定）；
  /// 点「切换」同样先写库，只是不跳转。
  Future<bool> _checkAndPromptTimeSlots() async {
    // ICS：时间块已在选择卡片里处理过，不再重复问
    if (widget.timeBlocks.isNotEmpty) return false;

    final preferred = TimeSlotsChecker.pickPreferredSlots(
      fromWebPage: widget.webTimeSlots,
      fromSchoolPreset: widget.schoolPresetTimeSlots,
      fromOcr: widget.ocrTimeSlots,
    );

    // S5（WB_SPEC_266 §5）：三个来源都没读到时间——不再静默沿用旧作息，
    // 先弹窗问要不要选学校看预设、或直接用 45 分钟通用默认；选完的作息
    // 继续走下面同一套「一致/不同」确认流程。
    // 用 final 接（不用 var）：后面弹窗闭包里用，final 的提升进闭包不会丢。
    final incoming = (preferred == null || preferred.isEmpty)
        ? await _resolveNoTimeSlots()
        : preferred;
    if (incoming == null || incoming.isEmpty) return false;

    final currentSlots = await _targetSlots();
    final compare = TimeSlotsChecker.compare(
      current: currentSlots,
      incoming: incoming,
    );

    // 读到了且与当前一致：也要弹窗确认一次
    if (!compare.hasDifference) {
      final goEdit = await _showTimeSlotDialog<bool>(
        (dialogContext) {
          return AppDialog(
            title: '作息时间一致',
            content: Text(
              '本次导入读取到该校作息（${incoming.length} 节），与当前设置一致，'
              '请确认是否正确。',
            ),
            actions: [
              AppDialogAction(
                label: '去修改作息',
                onPressed: () => Navigator.of(dialogContext).pop(true),
              ),
              AppDialogAction(
                label: '确认无误',
                primary: true,
                onPressed: () => Navigator.of(dialogContext).pop(false),
              ),
            ],
          );
        },
      );
      // WB_SPEC_270 §2.5：作息一致也同步一次带子（按同一份作息推算校正；
      // 无明显空档时 _applyBreakBands 不动，与 _applyTimeSlotDiff 同一口径）。
      if (compare.breakBands.hasLunch || compare.breakBands.hasDinner) {
        await _applyBreakBands(compare.breakBands);
      }
      return goEdit ?? false;
    }

    // WB_SPEC_256 §3.4 / §7：迁移至 AppDialog + AppDialogAction
    final choice = await _showTimeSlotDialog<String>(
      (dialogContext) {
        return AppDialog(
          title: '发现作息时间不同',
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '导入课表的作息与当前设置存在 ${compare.diffs.length} 处不同，是否切换为该校作息？',
                ),
                const SizedBox(height: 12),
                for (final diff in compare.diffs.take(8))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      '第 ${diff.section} 节：${diff.currentRange} → ${diff.incomingRange}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                if (compare.diffs.length > 8)
                  Text(
                    '……等共 ${compare.diffs.length} 节',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
              ],
            ),
          ),
          actions: [
            AppDialogAction(
              label: '保持不变',
              onPressed: () => Navigator.of(dialogContext).pop('keep'),
            ),
            AppDialogAction(
              label: '去修改作息',
              onPressed: () => Navigator.of(dialogContext).pop('edit'),
            ),
            AppDialogAction(
              label: '切换为该校作息',
              primary: true,
              onPressed: () => Navigator.of(dialogContext).pop('switch'),
            ),
          ],
        );
      },
    );

    if (choice == 'edit') {
      // 2.14.2：去修改 = 先应用读到的作息，再跳转到作息时间页微调（他定）。
      await _applyTimeSlotDiff(compare);
      return true;
    }
    if (choice != 'switch') return false;
    await _applyTimeSlotDiff(compare);
    return false;
  }

  /// S5：没读到作息时间时的兜底选择（WB_SPEC_266 §5）。
  ///
  /// [选择学校]进选校器（仅选校模式）：有预设用预设，无预设先明说再用 45 分钟
  /// 通用默认；[用45分钟通用作息]直接用默认。返回选定的作息；
  /// 返回 null 表示用户取消/关掉弹窗（沿用既有作息，不再追问）。
  Future<List<TimeSlot>?> _resolveNoTimeSlots() async {
    final action = await _showTimeSlotDialog<String>(
      (dialogContext) {
        return AppDialog(
          title: '未读到该校作息时间',
          content: const Text(
            '本次导入未读取到该校作息时间。要不要选一下学校，看看有没有预设的作息？'
            '也可以直接按 45 分钟通用作息填入，之后可以在设置里改。',
          ),
          actions: [
            AppDialogAction(
              label: '选择学校',
              onPressed: () => Navigator.of(dialogContext).pop('pick'),
            ),
            AppDialogAction(
              label: '用45分钟通用作息',
              primary: true,
              onPressed: () => Navigator.of(dialogContext).pop('default'),
            ),
          ],
        );
      },
    );
    if (action == null) return null;
    if (action == 'default') return TimeSlotsChecker.generic45MinSlots;
    final semesterId = widget.targetSemester.id;
    if (semesterId == null) return TimeSlotsChecker.generic45MinSlots;
    if (!mounted) return null;
    final school = await Navigator.of(context).push<SchoolEntry>(
      MaterialPageRoute(
        builder: (_) => SchoolPickerPage(
          semesterId: semesterId,
          pickOnly: true,
        ),
      ),
    );
    // 选校器里按返回、没挑学校：重回 S5 弹窗让用户再选（用默认或再挑），
    // 不许静默沿用旧作息；弹窗本身关掉（action == null）才算取消。
    if (school == null) return _resolveNoTimeSlots();
    final resolved = TimeSlotsChecker.resolvePickedSchoolSlots(school);
    if (resolved.hadPreset) return resolved.slots;
    // 该校没有预设：明说，改用 45 分钟通用默认。
    if (!mounted) return TimeSlotsChecker.generic45MinSlots;
    await _showTimeSlotDialog<void>(
      (dialogContext) {
        return AppDialog(
          title: '该校没有预设作息',
          content: Text(
            '「${school.name}」没有预设作息，已按 45 分钟通用作息（每节 45 分钟）填入，请确认。',
          ),
          actions: [
            AppDialogAction(
              label: '知道了',
              primary: true,
              onPressed: () => Navigator.of(dialogContext).pop(),
            ),
          ],
        );
      },
    );
    return TimeSlotsChecker.generic45MinSlots;
  }

  /// WB_SPEC_249 §8：把推算出的午间/晚间空档写进分段点与休息时段设置。
  /// 只覆写推算出非 null 的那条；另一条保持原样。写库失败静默忽略。
  Future<void> _applyBreakBands(BreakBandSuggestion suggestion) async {
    try {
      // 先写晚间分段点再写午间：setLunchAfterSection 会钳到晚间点 - 1，
      // 先定晚间点可避免午间点被旧晚间点钳住。
      if (suggestion.hasDinner) {
        await ref
            .read(segmentSettingsProvider.notifier)
            .setDinnerAfterSection(suggestion.dinnerAfterSection!);
        await ref
            .read(bandSettingsProvider.notifier)
            .setDinnerTime(suggestion.dinnerStart!, suggestion.dinnerEnd!);
      }
      if (suggestion.hasLunch) {
        await ref
            .read(segmentSettingsProvider.notifier)
            .setLunchAfterSection(suggestion.lunchAfterSection!);
        await ref
            .read(bandSettingsProvider.notifier)
            .setLunchTime(suggestion.lunchStart!, suggestion.lunchEnd!);
      }
    } catch (e) {
      debugPrint('带子同步失败（已忽略）：$e');
    }
  }

  /// 把开学日期写进目标学期：走学期管理页「编辑学期」的同一个入口
  /// （与总周数补齐同一写法），改库并同步当前学期状态。
  Future<void> _saveStartDate(Semester target, DateTime date) async {
    final iso =
        '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
    Semester latest = target;
    if (target.id != null) {
      try {
        final semesters = await ref.read(semestersProvider.future);
        for (final s in semesters) {
          if (s.id == target.id) {
            latest = s;
            break;
          }
        }
      } catch (_) {
        // 读取列表失败时退回原对象，不阻断开学日期写入
      }
    }
    await ref
        .read(semestersProvider.notifier)
        .updateSemester(latest.copyWith(startDate: iso));
  }

  /// WB_SPEC_246 §1：扫描目标学期全部课程，发现同名周数不一致时弹窗提醒。
  ///
  /// - 检测失败（异常）时静默跳过，不拦导入流程；
  /// - 点「保持不变」不做任何修改；
  /// - 点「自动统一」在一个事务里批量更新，成功后 reload + Toast，
  ///   失败 Toast「统一失败，请重试」，不回滚已导入课程。
  Future<void> _checkSameNameWeeks(int semesterId) async {
    // 检测阶段失败静默跳过（§1.1），与统一写库失败分开处理。
    List<Course> courses;
    List<InconsistentWeekGroup> groups;
    try {
      courses = await Dao.instance.getCoursesBySemester(semesterId);
      groups = findInconsistentWeekGroups(courses);
    } catch (e) {
      debugPrint('同名周数检查失败：$e');
      return;
    }
    if (groups.isEmpty) return;
    if (!mounted) return;

    final byId = <int, Course>{
      for (final c in courses)
        if (c.id != null) c.id!: c,
    };
    final lines = <String>[];
    for (final g in groups) {
      final parts = <String>[];
      for (final w in g.distinctWeeks) {
        final count = g.courseIds
            .where((id) =>
                byId[id] != null && weeksListEquals(byId[id]!.weeks, w))
            .length;
        parts.add(count > 1
            ? '${formatInconsistentWeeks(w)}周 ×$count'
            : '${formatInconsistentWeeks(w)}周');
      }
      lines.add('${g.name}：${parts.join('、')}');
    }

    // WB_SPEC_271 SS3：保持不变做实色主按钮，自动统一降成文字按钮（默认不点它）；
    // 文案讲清自动统一的风险：会把没课的周也加上。
    // g 271 第一轮 BLOCK 修复：showAppConfirmDialog 返回 Future<bool?>，
    // 点遮罩/返回键关闭时返回 null——null 必须当作「保持不变」，
    // 只有明确点「自动统一」（keep == false）才走统一写库。
    final keep = await showAppConfirmDialog(
      context,
      title: '同名课程周数不一致',
      message: '以下同名课程周数不一致：\n${lines.join('\n')}\n'
          '点「保持不变」，各排课按自己的周次显示；点「自动统一」，会把同名各排课的'
          '周次并成最长集合，没课的周也会出现这门课。',
      confirmLabel: '保持不变',
      cancelLabel: '自动统一',
    );
    if (keep != false) return;
    if (!mounted) return;

    // 一个事务里批量更新：目标行本身不写，只写其余行
    try {
      var changed = 0;
      await Dao.instance.runInTransaction((txn) async {
        for (final g in groups) {
          final target = g.targetWeeks;
          for (final id in g.courseIds) {
            final c = byId[id];
            if (c == null || weeksListEquals(c.weeks, target)) continue;
            await Dao.instance.updateCourse(
              c.copyWith(weeks: target),
              txn: txn,
            );
            changed++;
          }
        }
      });

      await ref.read(coursesProvider.notifier).reload();
      if (changed > 0) {
        notifyDataChanged();
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已统一 $changed 门课的周数')),
      );
    } catch (e) {
      debugPrint('同名周数统一失败：$e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('统一失败，请重试')),
        );
      }
    }
  }


  String get _startDateIso =>
      '${_startDate.year}-${_startDate.month.toString().padLeft(2, '0')}-${_startDate.day.toString().padLeft(2, '0')}';

  /// WB_SPEC_268：点「修改」改开学日期。范围与新建学期表单同一口径
  /// （2020–2035），选后按所选保存；改了日期就重新参与周数比对。
  Future<void> _pickStartDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: TermStartDateHelper.clampDate(
        _startDate,
        kSemesterFirstDate,
        kSemesterLastDate,
      ),
      firstDate: kSemesterFirstDate,
      lastDate: kSemesterLastDate,
      helpText: '选择第 1 周开学日期',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _startDate = picked;
      // 日期改了：之前「保持不变」的表态作废，重新比对
      _startDateHintDismissed = false;
      // WB_SPEC_268 复审 D-2：手动改过日期，轻提醒不再显示。
      _startDateModifiedInReview = true;
    });
  }

  /// WB_SPEC_268：开学日期内联区——目标学期横幅下方一行展示 + 提示条。
  ///
  /// 周数不一致时亮高亮提示条（采纳/保持不变）；教务没读到周数且是刚新建、
  /// 新建时又没主动选过日期时，给一次轻量提示；其余情况只展示、可点改。
  Widget _buildStartDateSection(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final evaluation = evaluateStartDateWeek(
      startDate: _startDate,
      detectedCurrentWeek: widget.detectedCurrentWeek,
      today: DateTime.now(),
    );
    final showHint = evaluation.mismatch && !_startDateHintDismissed;
    // WB_SPEC_268 复审 R-1：只有 ICS 会传 timeBlocks（_importIcs 的
    // parsed.timeBlocks），其余来源为空。
    final isIcs = widget.timeBlocks.isNotEmpty;
    final showLightPrompt = widget.detectedCurrentWeek == null &&
        widget.isFreshSemesterWithoutPickedDate &&
        !_startDateModifiedInReview;
    final suggested = evaluation.suggestedDate;
    final fmt = (DateTime d) =>
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    return Container(
      key: const Key('import-start-date-section'),
      width: double.infinity,
      color: cs.primaryContainer,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            key: const Key('import-start-date-row'),
            // WB_SPEC_268 复审 R-1：ICS 课程周次已按导入前确认的日期静态换算，
            // 核对页改日期会让整表周次静默错位——ICS 只读展示，不提供「修改」。
            onTap: isIcs ? null : _pickStartDate,
            child: ConstrainedBox(
              // WB_SPEC_268 复审 R-2：热区不低于 44dp，单手可点。
              constraints: const BoxConstraints(minHeight: 44),
              child: Row(
                children: [
                  const Icon(Icons.calendar_today_outlined, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '开学日期：$_startDateIso（周${_weekdayNames[_startDate.weekday - 1]}）',
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                  if (!isIcs)
                    Text(
                      '修改',
                      style: TextStyle(color: cs.primary, fontSize: 13),
                    ),
                ],
              ),
            ),
          ),
          if (showHint && suggested != null) ...[
            const SizedBox(height: 8),
            Container(
              key: const Key('import-start-date-hint'),
              width: double.infinity,
              decoration: BoxDecoration(
                color: cs.tertiaryContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '教务显示当前第 ${widget.detectedCurrentWeek} 周，'
                    '建议调整为 ${fmt(suggested)}（周一）',
                    style: TextStyle(
                      fontSize: 13,
                      color: cs.onTertiaryContainer,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      TextButton(
                        key: const Key('import-start-date-adopt'),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: Size.zero,
                        ),
                        onPressed: () {
                          AppHaptics.tap();
                          setState(() {
                            _startDate = suggested;
                            _startDateHintDismissed = false;
                          });
                        },
                        child: const Text('采纳'),
                      ),
                      TextButton(
                        key: const Key('import-start-date-keep'),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: Size.zero,
                        ),
                        onPressed: () {
                          AppHaptics.tap();
                          setState(() => _startDateHintDismissed = true);
                        },
                        child: const Text('保持不变'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
          if (showLightPrompt) ...[
            const SizedBox(height: 8),
            Row(
              key: const Key('import-start-date-prompt'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline, size: 16, color: cs.onPrimaryContainer),
                const SizedBox(width: 6),
                const Expanded(
                  child: Text(
                    '新建学期时未选开学日期，当前按本季默认填写，请核对。',
                    style: TextStyle(fontSize: 13),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// 周次溢出提示条：草稿最晚周次超过目标学期总周数时才出现，
  /// 勾选后随「确认导入」一起把学期总周数扩到 [inferred] 周；
  /// 不勾选则原样保存，学期总周数不动
  Widget _weekOverflowBanner(BuildContext context, int inferred) {
    final total = widget.targetSemester.totalWeeks;
    return Container(
      width: double.infinity,
      color: Theme.of(context).colorScheme.tertiaryContainer,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.l,
        vertical: AppSpacing.s,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '导入课程最晚至第 $inferred 周，超出当前学期总周数 $total 周',
            style: const TextStyle(fontSize: 13),
          ),
          InkWell(
            // WB_SPEC_235 跟进 §2：勾选行 = 选择档
            onTap: () {
              AppHaptics.select();
              setState(() => _extendTotalWeeks = !_extendTotalWeeks);
            },
            enableFeedback: false,
            child: Row(
              children: [
                Checkbox(
                  value: _extendTotalWeeks,
                  visualDensity: VisualDensity.compact,
                  onChanged: (v) =>
                      setState(() => _extendTotalWeeks = v ?? false),
                ),
                Expanded(
                  child: Text(
                    '保存时将总周数调整为 $inferred 周',
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 作息选择卡片（3.6）：圆角 AppRadii.card；标题「检测到课表自带作息时间」
  /// 右侧「查看 N 处差异 ▾」；两个单选项；AnimatedSize 差异展开区（3.5）。
  /// 两个单选项本身即二选一，不另设「设为默认」勾选框（3.2）。
  Widget _scheduleChoiceCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(
        AppSpacing.m,
        AppSpacing.s,
        AppSpacing.m,
        0,
      ),
      padding: const EdgeInsets.all(AppSpacing.m),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.schedule_outlined, size: 18, color: cs.primary),
              const SizedBox(width: AppSpacing.s),
              const Expanded(
                child: Text(
                  '检测到课表自带作息时间',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                ),
              ),
              // 「查看 N 处差异 ▾」：切换差异区展开/收起；选「仅导入课程」时
              // 差异区永不显示，切换器也禁用（复审优化 1：消除无效点击）。
              InkWell(
                // WB_SPEC_235 跟进：差异区展开/收起 = 轻点档
                onTap: _scheduleChoice == _ScheduleChoice.useFile
                    ? () {
                        AppHaptics.tap();
                        setState(() => _showScheduleDiffs = !_showScheduleDiffs);
                      }
                    : null,
                enableFeedback: false,
                borderRadius: BorderRadius.circular(AppRadii.chip),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '查看 ${_previewDiffs.length} 处差异',
                        style: TextStyle(
                            fontSize: 12,
                            color: _scheduleChoice == _ScheduleChoice.useFile
                                ? cs.primary
                                : cs.outline),
                      ),
                      Icon(
                        _showScheduleDiffs
                            ? Icons.expand_less
                            : Icons.expand_more,
                        size: 18,
                        color: _scheduleChoice == _ScheduleChoice.useFile
                            ? cs.primary
                            : cs.outline,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.m),
          Row(
            children: [
              // WB_SPEC_230 第 6.1 节：手搓芯片提为共用 AppChoiceChip，
              // expanded: true 等价于原来外层包 Expanded（并排两枚等宽）
              AppChoiceChip(
                label: '使用读取到的作息',
                selected: _scheduleChoice == _ScheduleChoice.useFile,
                onSelected: () =>
                    setState(() => _scheduleChoice = _ScheduleChoice.useFile),
                expanded: true,
              ),
              const SizedBox(width: AppSpacing.s),
              AppChoiceChip(
                label: '仅导入课程（保持现有作息）',
                selected: _scheduleChoice == _ScheduleChoice.keepGlobal,
                onSelected: () => setState(
                    () => _scheduleChoice = _ScheduleChoice.keepGlobal),
                expanded: true,
              ),
            ],
          ),
          // 选中项语义说明（相当于 3.2 的副标题），随二选一切换
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.s),
            child: Text(
              _scheduleChoice == _ScheduleChoice.useFile
                  ? '同步更新全局节次时间'
                  : '保持现有全局作息，上下课时间不变',
              style: TextStyle(fontSize: 12, color: cs.outline),
            ),
          ),
          // 差异区：选「使用读取到的作息」且点开「查看 N 处差异」时
          // AnimatedSize 展开逐条列出；切到「仅导入课程」时收起（3.5）。
          AnimatedSize(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: _scheduleChoice == _ScheduleChoice.useFile &&
                    _showScheduleDiffs
                ? Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.s),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final d in _previewDiffs)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 2),
                            child: Text('· $d',
                                style: const TextStyle(fontSize: 12)),
                          ),
                      ],
                    ),
                  )
                : const SizedBox(width: double.infinity, height: 0),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 防误触返回：草稿非空时先弹窗确认，避免辛苦核对的成果被一次滑动丢掉
    final inferred = _inferredTotalWeeks;
    final ui = ref.watch(uiSettingsProvider).valueOrNull ?? const UiSettings();
    // 未读到作息提示的口径与 _checkAndPromptTimeSlots 一致：pickPreferredSlots
    // 返回 null 或空列表都表示没读到（它永不返回空列表，isEmpty 是防御性判断）。
    final preferredTimeSlots = TimeSlotsChecker.pickPreferredSlots(
      fromWebPage: widget.webTimeSlots,
      fromSchoolPreset: widget.schoolPresetTimeSlots,
      fromOcr: widget.ocrTimeSlots,
    );
    return PopScope(
      canPop: _drafts.isEmpty || _done,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final leave = await showAppConfirmDialog(
          context,
          title: '放弃本次导入',
          message: '确定放弃本次导入？放弃后草稿将不予保存。',
          confirmLabel: '放弃',
          cancelLabel: '继续核对',
        );
        if (leave == true && context.mounted) {
          _done = true;
          Navigator.pop(context);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text('核对导入结果（${_drafts.length} 门）'),
        ),
        body: Column(
          children: [
            // 网页抓取结果确认条：常驻展示，告诉用户「抓到了多少」，
            // 不是 400ms 就消失的 Toast（WB_SPEC_231 第 5.4 节）
            if (widget.webImportSummary != null)
              Container(
                key: const Key('import-web-summary-banner'),
                width: double.infinity,
                color: Theme.of(context).colorScheme.secondaryContainer,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.l,
                  vertical: AppSpacing.s,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.check_circle_outline,
                      size: 18,
                      color: Theme.of(context).colorScheme.onSecondaryContainer,
                    ),
                    const SizedBox(width: AppSpacing.s),
                    Expanded(
                      child: Text(
                        widget.webImportSummary!,
                        style: TextStyle(
                          fontSize: 13,
                          color: Theme.of(
                            context,
                          ).colorScheme.onSecondaryContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            // 目标学期横幅：导入去向全程可见，导错学期当场能发现
            Container(
              width: double.infinity,
              color: Theme.of(context).colorScheme.primaryContainer,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(
                '导入到《${widget.targetSemester.name}》 · '
                // WB_SPEC_268：显示内联日期（用户改过/采纳后这里跟着变）
                '开学 $_startDateIso · '
                '共 ${widget.targetSemester.totalWeeks} 周',
                style: const TextStyle(fontSize: 13),
              ),
            ),
            // WB_SPEC_268：开学日期内联区（展示 + 周数提示条 + 轻提醒）
            _buildStartDateSection(context),
            // 未读到作息提示：三个来源都没读到时间且不是 ICS（ICS 自带时间块），
            // 导入后将保留当前作息——当场告诉用户，别等他发现时间不对才知道
            if (widget.timeBlocks.isEmpty &&
                (preferredTimeSlots == null || preferredTimeSlots.isEmpty))
              Container(
                width: double.infinity,
                color: Theme.of(context).colorScheme.tertiaryContainer,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.l,
                  vertical: AppSpacing.s,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.schedule_outlined,
                      size: 18,
                      color: Theme.of(
                        context,
                      ).colorScheme.onTertiaryContainer,
                    ),
                    const SizedBox(width: AppSpacing.s),
                    Expanded(
                      child: Text(
                        '本次导入没有读到该校的作息时间，当前沿用的是之前设置的作息'
                        '（默认为浙师大时间）；如时间有误，可于设置－作息时间中修改。',
                        style: TextStyle(
                          fontSize: 13,
                          color: Theme.of(
                            context,
                          ).colorScheme.onTertiaryContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            // 周次溢出提示：不改动任何数据，只在用户勾选时随保存一起生效
            if (inferred != null) _weekOverflowBanner(context, inferred),
            // 作息选择卡片：仅 ICS（timeBlocks 非空）且预演 diff 非空时渲染
            if (_hasScheduleChoice) _scheduleChoiceCard(context),
            Expanded(
              child: _drafts.isEmpty
                  // 统一空状态占位（阶段五·视觉打磨）：图标 + 文案 + 手动补录入口
                  ? EmptyState(
                      icon: Icons.inbox_outlined,
                      title: '没有解析出课程',
                      message: '可手动补录，或返回重新导入',
                      actionLabel: '手动补录',
                      onAction: _addDraft,
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.all(12),
                      itemCount: _drafts.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (context, index) {
                        final draft = _drafts[index];
                        return _DraftCard(
                          course: draft,
                          colorScheme: ui.colorScheme,
                          onTap: () => _editDraft(index),
                          onDelete: () => _removeDraft(index),
                        );
                      },
                    ),
            ),
          ],
        ),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    // WB_SPEC_256 §6.3 / §7：底部操作栏「手动补录」升至 48dp 高
                    style: appBottomBarOutlinedButtonStyle().copyWith(
                      enableFeedback: false,
                    ),
                    onPressed: _importing
                        ? null
                        : () {
                            AppHaptics.tap();
                            _addDraft();
                          },
                    icon: const Icon(Icons.add),
                    label: const Text('手动补录'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 2,
                  child: FilledButton.icon(
                    // WB_SPEC_256 §6.3 / §7：底部操作栏「确认导入」升至 48dp 高
                    style: appBottomBarFilledButtonStyle().copyWith(
                      enableFeedback: false,
                    ),
                    onPressed: _importing
                        ? null
                        : () {
                            AppHaptics.medium();
                            _importAll();
                          },
                    icon: _importing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.check),
                    label: Text(_importing ? '导入中…' : '确认导入'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DraftCard extends StatelessWidget {
  const _DraftCard({
    required this.course,
    required this.colorScheme,
    required this.onTap,
    required this.onDelete,
  });

  final Course course;
  final CourseColorScheme colorScheme;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  static const _weekNames = ['', '一', '二', '三', '四', '五', '六', '日'];

  @override
  Widget build(BuildContext context) {
    final displayColor = resolveCourseDisplayColor(
      course.colorValue,
      colorScheme,
      Theme.of(context).brightness,
    );
    return Card(
      margin: EdgeInsets.zero,
      child: ListTile(
        leading: Container(
          width: 14,
          height: 42,
          decoration: BoxDecoration(
            color: displayColor,
            // 色条是微小装饰元素，4px 微圆角不便归入 AppRadii 体系
            borderRadius: BorderRadius.circular(4),
          ),
        ),
        title: Text(course.name,
            style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(
          '周${_weekNames[course.dayOfWeek]} 第${course.startSection}'
          '${course.endSection > course.startSection ? "-${course.endSection}" : ""}节'
          ' · ${course.classroom?.isNotEmpty == true ? course.classroom : "未填教室"}'
          ' · ${course.weeks.isEmpty ? "周次未设置" : WeekParser.toText(course.weeks, course.weekType)}',
          style: const TextStyle(fontSize: 12),
        ),
        trailing: IconButton(
          icon: const Icon(Icons.close, size: 20),
          // WB_SPEC_256 §6.4 / §7：行尾删除图标改为 error 色并保留中文 tooltip
          color: Theme.of(context).colorScheme.error,
          tooltip: '删除此条',
          // WB_SPEC_235 §7：删除待导入条目 = 轻点档
          onPressed: () {
            AppHaptics.tap();
            onDelete();
          },
        ),
        // WB_SPEC_235 跟进：点草稿卡片进编辑器 = 轻点档
        onTap: () {
          AppHaptics.tap();
          onTap();
        },
        enableFeedback: false,
      ),
    );
  }
}

