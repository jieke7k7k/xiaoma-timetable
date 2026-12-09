import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/db_helper.dart';
import '../main.dart';
import '../models/course.dart';
import '../models/time_slot.dart';
import '../models/ui_settings.dart';
import '../providers/providers.dart';
import '../ui/app_select_field.dart';
import '../ui/app_styles.dart';
import '../utils/app_haptics.dart';
import '../utils/color_schemes.dart';
import '../utils/conflict_detector.dart';
import '../utils/morandi_palette.dart';
import '../utils/same_name_weeks.dart';
import '../utils/term_start_date_helper.dart';
import '../utils/week_parser.dart';
import '../widgets/app_dialog.dart';
import '../widgets/select_time_sheet.dart';
import '../widgets/week_picker.dart';

/// 课程新建/编辑页（阶段二完整版，WB_SPEC_231 第 10 节：多时段一起编辑）
///
/// 三种进入方式：
/// - 点击周视图空白格：arguments = {'dayOfWeek': x, 'startSection': y}（自动带入）
/// - 编辑已有课程：arguments = course.id
/// - 同名快捷录入：arguments = {'name': 课程名, 'teacher': 老师, 'colorValue': 颜色}
///
/// 一门课在库里是「同学期、同名」的多行，一行一个时段。编辑其中任意一行时：
/// - 页面列出它的其他时段（「其他时段」区），点一条原地切过去编辑；
/// - 保存时把名/师/室/注 4 个共享字段同步到本课全部时段，颜色按用户的
///   「应用到全部 / 仅改本节」选择**按需**同步（第 12.2 节）；时间只改当前这一条，
///   周次默认同步到全部时段（WB_SPEC_246 §2，可用「仅改本节」关掉）
///   （详见 [_buildSiblingsToSync] 与 [CoursesNotifier]）。
class CourseEditPage extends ConsumerStatefulWidget {
  const CourseEditPage({super.key, this.courseId});

  /// 非空表示编辑该课程；空表示新建
  final int? courseId;

  @override
  ConsumerState<CourseEditPage> createState() => _CourseEditPageState();
}

class _CourseEditPageState extends ConsumerState<CourseEditPage> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _teacherController = TextEditingController();
  final _classroomController = TextEditingController();
  final _noteController = TextEditingController();

  int _dayOfWeek = 1;
  int _startSection = 1;
  int _endSection = 2;
  int _colorValue = MorandiPalette.defaultColor;
  List<int> _weeks = [];
  int _weekType = WeekParser.allWeeks;
  int? _examDate; // 考试日期毫秒时间戳，null 表示未设置（阶段五·倒计时）
  String? _examEndTime; // 考试结束时间 HH:mm（云同步 2.1.0，小马直连写入，编辑页透传不丢）
  String? _examPlace; // 考试地点（云同步 2.1.0，小马直连写入，编辑页透传不丢）
  int _semesterId = 0; // 编辑时记录原学期 id，避免更新时被清零
  int? _editId; // 编辑模式下的课程 id（来自路由参数或构造参数）
  bool _loading = true;
  bool _saving = false;

  // —— 多时段一起编辑（WB_SPEC_231 第 10 节）——
  /// 进页面时锁死的原课程名：查兄弟时段**永远**用它，绝不用改名后的输入框文本
  /// （否则把「药理学」改成「临床药理学」再保存，新名字查出 0 条兄弟，一门课被拆成两门）
  String _originalCourseName = '';

  /// 当前时段的库里原值：未保存改动的判定基准 + 教室/备注异构保护的比对基准
  Course? _initialCourse;

  /// 本课的其他时段（不含正在编辑的这条），按星期 + 开始节次排序
  List<Course> _siblings = const [];

  /// 正在切换时段（防连点）
  bool _switching = false;

  /// 颜色是否同步到本课全部时段（WB_SPEC_231 第 12.2 节，内联行二选一）
  ///
  /// 默认 true（选了颜色就默认整门课一起变）；用户点「仅改本节」置 false。
  /// 切换时段时随 [_applyCourseToForm] 回到默认态——新时段有它自己的初始颜色。
  bool _syncColorToAll = true;

  /// 周次是否同步到本课全部时段（WB_SPEC_246 §2.2，内联行二选一）
  ///
  /// 默认 true（改了周次就默认整门课一起变）；用户点「仅改本节」置 false。
  /// 切换时段时随 [_applyCourseToForm] 回到默认态；只影响本次保存，不持久化。
  bool _syncWeeksToAll = true;

  /// 只跑一次加载（[didChangeDependencies] 可能被多次调用）
  bool _loadStarted = false;

  /// F40：跟踪最近一次脏态与返回弹窗防重入标志，文本输入首次变脏/还原时及时刷新
  /// PopScope.canPop，避免仅改文本 rebuild 导致返回拦截失效
  bool _lastDirty = false;
  bool _handlingPop = false;

  /// F40：用户在返回弹窗里选定「放弃」或保存成功后置 true 放行本次返回，
  /// 避免 canPop 仍为 false 时 Navigator.pop 被 PopScope 再次拦截
  bool _allowPop = false;

  @override
  void initState() {
    super.initState();
    _nameController.addListener(_onFormTextChanged);
    _teacherController.addListener(_onFormTextChanged);
    _classroomController.addListener(_onFormTextChanged);
    _noteController.addListener(_onFormTextChanged);
  }

  void _onFormTextChanged() {
    final dirty = _isDirty;
    if (dirty != _lastDirty && mounted) {
      setState(() => _lastDirty = dirty);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 读路由参数要用 ModalRoute.of(context)，它在 initState 里取会踩
    // 「initState 期间依赖 InheritedWidget」的断言；放到这里才是正确时机
    if (_loadStarted) return;
    _loadStarted = true;
    _load();
  }

  Future<void> _load() async {
    // 从路由参数读取：int 表示编辑指定课程，Map 表示新建并带入星期/节次
    final args = ModalRoute.of(context)?.settings.arguments;
    _editId = widget.courseId ?? (args is int ? args : null);
    if (_editId != null) {
      // 编辑：加载已有课程。
      // 安全查找（防御性）：课程可能刚被删除或属于别的学期，
      // firstWhere 找不到会抛 StateError 直接崩页，这里改为找不到就提示并退出。
      late final List<Course> courses;
      try {
        courses = await ref.read(coursesProvider.future);
      } catch (e) {
        // provider 层抛错（如数据库异常）时旧代码会 unhandled async error，
        // 页面永久卡在 loading（Kimi 复审 Bug 4）：给提示并退出页面
        debugPrint('加载课程失败：$e');
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('课程加载失败，请重试')));
          Navigator.pop(context);
        }
        return;
      }
      Course? course;
      for (final c in courses) {
        if (c.id == _editId) {
          course = c;
          break;
        }
      }
      if (course == null) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('课程已不存在')));
          Navigator.pop(context);
        }
        return;
      }
      _applyCourseToForm(course);
      _initialCourse = course;
      _originalCourseName = course.name;
      await _reloadSiblings();
    } else if (args is Map) {
      // 新建：带入点击格子的星期与节次；
      // 同名快捷录入（详情页「新增本课其他时段」）时额外带入名称/老师/莫兰迪颜色
      _dayOfWeek = args['dayOfWeek'] as int? ?? 1;
      _startSection = args['startSection'] as int? ?? 1;
      // 长按高亮建课会带入结束节次（拖动选了多节）；没有时与起始节相同
      final presetEnd = args['endSection'] as int?;
      _endSection =
          (presetEnd != null && presetEnd > _startSection) ? presetEnd : _startSection;
      final presetName = args['name'] as String?;
      if (presetName != null && presetName.isNotEmpty) {
        _nameController.text = presetName;
      }
      final presetTeacher = args['teacher'] as String?;
      if (presetTeacher != null && presetTeacher.isNotEmpty) {
        _teacherController.text = presetTeacher;
      }
      final presetColor = args['colorValue'] as int?;
      if (presetColor != null && MorandiPalette.colors.contains(presetColor)) {
        _colorValue = presetColor;
      }
    }
    // 新建页也要等课程列表就绪再出表单：撞色占用表第一次 build 就读它，
    // 不等的话占用小圆点要等用户点一下才出现（复审补测 1 咬住的真问题）。
    // 编辑页前面已经 await 过，走到这里 future 早已完成，不会多等。
    if (_editId == null) {
      try {
        await ref.read(coursesProvider.future);
      } catch (_) {
        // 列表读失败不拦新建，撞色提示本次没有而已
      }
    }
    if (mounted) setState(() => _loading = false);
  }

  /// 把一条课程的全部字段灌进表单（首次加载、切换时段、放弃改动后重置都用它）
  void _applyCourseToForm(Course course) {
    _nameController.text = course.name;
    _teacherController.text = course.teacher ?? '';
    _classroomController.text = course.classroom ?? '';
    _noteController.text = course.note ?? '';
    _dayOfWeek = course.dayOfWeek;
    _startSection = course.startSection;
    _endSection = course.endSection;
    _colorValue = course.colorValue;
    _weeks = course.weeks;
    _weekType = course.weekType;
    _examDate = course.examDate;
    _examEndTime = course.examEndTime;
    _examPlace = course.examPlace;
    _semesterId = course.semesterId;
    // 换了时段就等于换了「初始颜色」，颜色同步选择回到默认的「应用到全部」
    _syncColorToAll = true;
    // 周次同步选择同样回到默认的「应用到全部」（WB_SPEC_246 §2.2）
    _syncWeeksToAll = true;
  }

  /// 重新拉一份「其他时段」：同学期、同名（用锁死的 [_originalCourseName]）、
  /// 排除正在编辑的这条；按星期再按开始节次排序
  Future<void> _reloadSiblings() async {
    final all = ref.read(coursesProvider).value;
    // provider 还在加载时不要拿空列表把已有快照清掉（保存前重拉的场景）
    if (all == null) return;
    final list = <Course>[
      for (final c in all)
        if (c.name == _originalCourseName && c.id != null && c.id != _editId) c,
    ];
    list.sort((a, b) {
      final byDay = a.dayOfWeek.compareTo(b.dayOfWeek);
      return byDay != 0 ? byDay : a.startSection.compareTo(b.startSection);
    });
    if (!mounted) return;
    setState(() => _siblings = list);
  }

  @override
  void dispose() {
    _nameController.removeListener(_onFormTextChanged);
    _teacherController.removeListener(_onFormTextChanged);
    _classroomController.removeListener(_onFormTextChanged);
    _noteController.removeListener(_onFormTextChanged);
    _nameController.dispose();
    _teacherController.dispose();
    _classroomController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  /// 「在课表上选」（WB_SPEC_232 第 6 节）：迷你周视图里点两下定一段，
  /// 确认后把星期与节次一次性写回三个状态量；下划 / scrim / 返回键关闭 = 取消不写回。
  Future<void> _pickOnGrid() async {
    final picked = await showSelectTimeSheet(
      context: context,
      dayOfWeek: _dayOfWeek,
      startSection: _startSection,
      endSection: _endSection,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _dayOfWeek = picked.dayOfWeek;
      _startSection = picked.startSection;
      _endSection = picked.endSection;
    });
  }

  /// 当前表单相对「这条时段在库里的原值」有没有未保存改动
  ///
  /// 归一化口径（规格第 10.2 节）：字符串统一 trim、空串与 null 等价，
  /// weeks 用 listEquals。进页面没动任何东西时点切换**不该**弹框。
  bool get _isDirty {
    final b = _initialCourse;
    if (b == null) return false;
    String norm(String? v) => (v ?? '').trim();
    if (_nameController.text.trim() != norm(b.name)) return true;
    if (_teacherController.text.trim() != norm(b.teacher)) return true;
    if (_classroomController.text.trim() != norm(b.classroom)) return true;
    if (_noteController.text.trim() != norm(b.note)) return true;
    if (_colorValue != b.colorValue) return true;
    if (_dayOfWeek != b.dayOfWeek) return true;
    if (_startSection != b.startSection) return true;
    if (_endSection != b.endSection) return true;
    if (_weekType != b.weekType) return true;
    if (!listEquals(_weeks, b.weeks)) return true;
    // 考试日期三字段也是表单状态（Kimi 复审 Bug 1）：漏了它们，改了考试日期
    // 再切时段不会弹三选框，改动会被 _applyCourseToForm(fresh) 静默丢掉
    if (_examDate != b.examDate) return true;
    if (norm(_examEndTime) != norm(b.examEndTime)) return true;
    if (norm(_examPlace) != norm(b.examPlace)) return true;
    return false;
  }

  /// 本次是否改了颜色（对当前时段的库内原值而言）
  bool get _colorChanged =>
      _initialCourse != null && _colorValue != _initialCourse!.colorValue;

  /// 是否展开「颜色同步」内联行（第 12.2 节）：多时段课 + 本次改了颜色
  ///
  /// 只有一个时段的课不显示；没改颜色不显示（不打扰用户，也不改变原有行为）。
  bool get _showColorSyncRow => _siblings.isNotEmpty && _colorChanged;

  /// 本次是否改了周次（对当前时段的库内原值而言；weeks 按集合比较）
  bool get _weeksChanged {
    final base = _initialCourse;
    if (base == null) return false;
    return !weeksListEquals(_weeks, base.weeks) ||
        _weekType != base.weekType;
  }

  /// 是否展开「周次同步」内联行（WB_SPEC_246 §2.2）：多时段课 + 本次改了周次，
  /// 与颜色同步行同款门控——没改周次时不显示，避免与颜色行的「应用至本课程全部」
  /// 选择重文案（两行同时出现时 find.text 会撞上，复审 P1-2 跟进）。
  bool get _showWeeksSyncRow => _siblings.isNotEmpty && _weeksChanged;

  /// 本学期别的课（不同名；本课自己所有时段除外）占用的颜色 → 课程名列表
  ///
  /// 撞色提示用：比对的是莫兰迪基准色值（Course.colorValue），与色板色位一一对应。
  /// 新建课程时 [_originalCourseName] 为空、[_siblings] 为空，全表课程都算「别的课」。
  Map<int, List<String>> get _usedColorsByOtherCourses {
    final all = ref.read(coursesProvider).value ?? const <Course>[];
    final ownIds = <int?>{_editId, for (final s in _siblings) s.id};
    final map = <int, Set<String>>{};
    for (final c in all) {
      if (ownIds.contains(c.id)) continue;
      if (c.name.trim() == _originalCourseName.trim()) continue;
      map.putIfAbsent(c.colorValue, () => <String>{}).add(c.name.trim());
    }
    return map.map((k, v) => MapEntry(k, v.toList()..sort()));
  }

  String _collisionHintText(List<String> names) {
    if (names.length == 1) return '该颜色已用于『${names.first}』，仍可继续使用';
    return '该颜色已用于『${names.first}』等 ${names.length} 门课程，仍可继续使用';
  }

  /// 撞色提示行（§12 第二批）：选中颜色已被别的课占用时出现，不弹窗、不拦保存。
  ///
  /// 与多时段同步行共用色块下方的 AnimatedSize 容器；点到空闲色块时自动收起。
  /// [names] 是占用当前选中颜色的课程名（调用方 build 里一次算好传进来，
  /// 复审低：此前每颗色块都重算一遍占用表）。
  Widget _buildColorCollisionHint(List<String> names) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(8),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, size: 14, color: scheme.onSurfaceVariant),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              _collisionHintText(names),
              style: TextStyle(
                fontSize: 12,
                color: scheme.onSurfaceVariant,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 当前学期里是否已经存在另一门叫 [name] 的课（不含本课现有全部时段）
  bool _hasOtherCourseNamed(String name) {
    final all = ref.read(coursesProvider).value ?? const <Course>[];
    final ownIds = <int?>{_editId, for (final s in _siblings) s.id};
    for (final c in all) {
      if (c.name != name) continue;
      if (ownIds.contains(c.id)) continue;
      return true;
    }
    return false;
  }

  /// 保存。返回 true 表示真正写库成功（切换时段前要用它决定是否继续切）。
  Future<bool> _save({bool popOnSuccess = true}) async {
    if (!_formKey.currentState!.validate()) return false;
    if (_startSection > _endSection) {
      _showError('开始节次不能大于结束节次');
      return false;
    }
    if (_weeks.isEmpty) {
      _showError('请至少选择一周');
      return false;
    }
    final newName = _nameController.text.trim();
    var confirmedMerge = false;
    // 改名撞车：保存前先确认要不要把两门课合并管理（规格第 10.1 节）
    if (_editId != null &&
        newName != _originalCourseName &&
        _hasOtherCourseNamed(newName)) {
      if (!mounted) return false;
      final go = await showAppConfirmDialog(
        context,
        title: '合并同名课程',
        message: '当前学期已存在同名课程「$newName」，保存后将合并时段'
            '并同步共享属性。是否继续？',
        confirmLabel: '继续',
        cancelLabel: '取消',
      );
      if (go != true) return false;
      if (!mounted) return false;
      confirmedMerge = true;
    }
    final course = Course(
      id: _editId,
      // 新建时占位，addCourse 会替换为当前学期 id；编辑时保留原学期
      semesterId: _semesterId,
      name: newName,
      teacher: _teacherController.text.trim().isEmpty
          ? null
          : _teacherController.text.trim(),
      classroom: _classroomController.text.trim().isEmpty
          ? null
          : _classroomController.text.trim(),
      colorValue: _colorValue,
      dayOfWeek: _dayOfWeek,
      startSection: _startSection,
      endSection: _endSection,
      weeks: _weeks,
      weekType: _weekType,
      note:
          _noteController.text.trim().isEmpty ? null : _noteController.text.trim(),
      // 考试日期：null 即未设置/已清除，updateCourse 直接整对象落库可正常清空
      examDate: _examDate,
      // 考试结束时间/地点：编辑页不直接改这两个字段（小马直连写入），
      // 重建课程时原样透传原值，避免「编辑课程」把云端已写入的考试信息清空
      examEndTime: _examEndTime,
      examPlace: _examPlace,
    );

    // 保存前先做时间冲突预检：只算**当前这一个时段**（规格第 10.4 节）——
    // 兄弟时段本次只改文本/颜色字段、不动时间，对它们重算会拦住「改个备注都不让存」。
    // 冲突池仍取同学期课程，排除自身但包含本课其他时段（防止把当前时段改到与
    // 兄弟时段完全重叠）。语义与导入链路一致（同星期 + 周次有交集 + 节次重叠）。
    final conflicts = _findConflicts(course);
    if (conflicts.isNotEmpty) {
      final keepSaving = await _showConflictDialog(conflicts);
      if (keepSaving != true) return false;
      if (!mounted) return false;
    }

    setState(() => _saving = true);
    try {
      if (_editId == null) {
        final newId =
            await ref.read(coursesProvider.notifier).addCourse(course);
        _initialCourse = course.copyWith(id: newId);
        if (mounted && popOnSuccess) {
          // 先取 messenger 再 pop：pop 之后 context 已失效，不能再往上找祖先
          final messenger = ScaffoldMessenger.of(context);
          Navigator.pop(context);
          messenger.showSnackBar(const SnackBar(content: Text('课程添加成功')));
        }
        return true;
      }
      // 保存前重拉一次兄弟时段：进页面/切换时的快照可能已过期（别的页面删了某时段），
      // 用快照直接写事务会静默半同步（Kimi 复审 Bug 2）
      await _reloadSiblings();
      final targets = List<Course>.of(_siblings);
      // F41：确认合并同名课程时，将目标名称对应的已有时段一并纳入本次同步集合
      if (confirmedMerge) {
        final all = ref.read(coursesProvider).valueOrNull ?? const <Course>[];
        final seenIds = <int>{
          if (_editId != null) _editId!,
          for (final s in targets)
            if (s.id != null) s.id!,
        };
        for (final c in all) {
          if (c.name == newName && c.id != null && seenIds.add(c.id!)) {
            targets.add(c);
          }
        }
      }
      final siblings = _buildSiblingsToSync(course, targets: targets);
      // 一次事务写多行：当前时段整行 + 每个兄弟时段只覆盖 5 个共享字段
      final written = await ref
          .read(coursesProvider.notifier)
          .updateCourseWithSiblings(course, siblings);
      // 保存成功后把「原课程名」更新为保存后的名字，后续切换/再保存都以它为准
      _originalCourseName = course.name;
      final expected = siblings.length + 1;
      // 先算 Toast 文案：_savedToast 读 _colorChanged（以 _initialCourse 的
      // 保存前原值为基准）；刷新 _initialCourse 后 _colorChanged 即为 false，
      // 「颜色仅应用于当前时段」会被常规同步文案顶掉（F40 落盘回归，265 补）。
      final toast = _savedToast(written, expected);
      // 同步刷新脏态基准：否则保存成功后 _isDirty 仍为真，返回还会再弹确认框
      _initialCourse = course;
      if (mounted && popOnSuccess) {
        final messenger = ScaffoldMessenger.of(context);
        Navigator.pop(context);
        messenger.showSnackBar(
          SnackBar(content: Text(toast)),
        );
      }
      return true;
    } catch (e) {
      // 写库失败整批回滚（事务保证），兄弟时段保持原值；原始异常只进日志
      debugPrint('保存课程失败：$e');
      if (mounted) _showError('保存失败，请重试');
      return false;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// 保存成功 Toast 文案（第 12.2 节改法 7）
  ///
  /// 优先级：有未同步时段 > 「颜色仅应用于当前时段」 > 常规同步/更新文案。
  /// [_colorChanged] 读的是本次保存前的原值基准，此时仍有效。
  String _savedToast(int written, int expected) {
    if (written < expected) return '已保存，但有 ${expected - written} 个时段未同步';
    if (_colorChanged && !_syncColorToAll) return '已保存（颜色仅应用于当前时段）';
    return expected > 1 ? '已同步到本课共 $expected 个时段' : '课程已更新';
  }

  /// 把共享字段（课程名/老师/教室/备注，颜色与周次按需）铺到每个兄弟时段上。
  ///
  /// 关键点（规格第 10.3 节 + 第 12.2 节改法 4 + WB_SPEC_246 §2.3）：
  /// - 兄弟行以**库里的原对象**为底，只覆盖共享字段——时间/考试日期原样保留；
  ///   周次默认同步（本次改过周次且开关开），关掉开关时保留兄弟自己的周次；
  /// - 教室/备注异构保护：用户本次没亲手改教室（或备注）时，兄弟时段里本来就
  ///   不同的那个值保留不动（周二理论课 302、周四实验课 105 不会被一起改成 302）；
  /// - 颜色**按需**同步（第 12.2 节取代第 10.3 节的「无条件同步」）：只有本次真改了
  ///   颜色、且内联行选了「应用至本课程全部」时，兄弟行才换成 [updated] 的新颜色；
  ///   没改颜色、或选了「仅改本节」时，兄弟行保留自己库里的 colorValue 不动
  ///   ——否则「只改个老师」会把各时段各自的颜色一起洗掉。
  List<Course> _buildSiblingsToSync(Course updated, {List<Course>? targets}) {
    final base = _initialCourse;
    final list = targets ?? _siblings;
    if (base == null || list.isEmpty) return const [];
    String norm(String? v) => (v ?? '').trim();
    final classroomTouched =
        _classroomController.text.trim() != norm(base.classroom);
    final noteTouched = _noteController.text.trim() != norm(base.note);
    // 颜色同步判定：本次改过颜色 + 用户选了「应用至本课程全部」
    final syncColor = updated.colorValue != base.colorValue && _syncColorToAll;
    // 周次同步判定（WB_SPEC_246 §2.3）：本次改过周次（weeks 或 weekType）
    // + 用户选了「应用至本课程全部」。weeks 按集合比较（顺序打乱不算改过），
    // 与 §1.2 的口径一致。
    final weeksTouched = !weeksListEquals(updated.weeks, base.weeks) ||
        updated.weekType != base.weekType;
    final syncWeeks = weeksTouched && _syncWeeksToAll;
    return [
      for (final s in list)
        Course(
          id: s.id,
          semesterId: s.semesterId,
          name: updated.name,
          teacher: updated.teacher,
          colorValue: syncColor ? updated.colorValue : s.colorValue,
          dayOfWeek: s.dayOfWeek,
          startSection: s.startSection,
          endSection: s.endSection,
          weeks: syncWeeks ? updated.weeks : s.weeks,
          weekType: syncWeeks ? updated.weekType : s.weekType,
          // 教室：本次亲手改过 → 跟着变；没碰过且兄弟时段自己另有一个非空教室 → 保留
          classroom: _keepOwnValue(
            touched: classroomTouched,
            own: s.classroom,
            baseValue: base.classroom,
            incoming: updated.classroom,
          ),
          note: _keepOwnValue(
            touched: noteTouched,
            own: s.note,
            baseValue: base.note,
            incoming: updated.note,
          ),
          examDate: s.examDate,
          examEndTime: s.examEndTime,
          examPlace: s.examPlace,
        ),
    ];
  }

  /// 异构保护判定：没被用户本次改动过、且兄弟时段自己的值与基准不同且非空 → 保留自己的
  String? _keepOwnValue({
    required bool touched,
    required String? own,
    required String? baseValue,
    required String? incoming,
  }) {
    String norm(String? v) => (v ?? '').trim();
    if (!touched && norm(own).isNotEmpty && norm(own) != norm(baseValue)) {
      return own;
    }
    return incoming;
  }

  /// 切到同课的另一条时段（同一页换 courseId，不新开路由）
  Future<void> _switchTo(Course target) async {
    if (_switching || _saving) return;
    if (_editId == null || target.id == null) return;
    if (_isDirty) {
      final choice = await _askUnsavedChoice();
      if (choice == null) return; // 取消：留在当前时段
      if (choice == 'save') {
        // 保存必须整条流程走完（校验 → 冲突 → 事务）才允许切换
        final ok = await _save(popOnSuccess: false);
        if (!ok) return;
      }
    }
    if (!mounted) return;
    // 切前先收软键盘，避免切换后键盘浮在别的字段上
    FocusScope.of(context).unfocus();
    setState(() => _switching = true);
    final all = ref.read(coursesProvider).value ?? const <Course>[];
    Course? fresh;
    for (final c in all) {
      if (c.id == target.id) {
        fresh = c;
        break;
      }
    }
    if (fresh == null) {
      setState(() => _switching = false);
      _showError('这个时段已不存在');
      return;
    }
    setState(() {
      _editId = fresh!.id;
      _initialCourse = fresh;
      _originalCourseName = fresh.name;
      _applyCourseToForm(fresh);
      _switching = false;
    });
    await _reloadSiblings();
  }

  /// 三选确认框（左一右二：最左「取消」，右侧「放弃」红字 + 「保存」实心）
  Future<String?> _askUnsavedChoice({
    String message = '切换前是否先保存当前改动？',
  }) {
    return showDialog<String>(
      context: context,
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        return AppDialog(
          title: '当前时段有未保存的改动',
          content: AppDialogText(message),
          actions: [
            Row(
              children: [
                // WB_SPEC_235 跟进 §1-15 / §4：外壳内手写按钮改走标准构造
                AppDialogAction(
                  label: '取消',
                  onPressed: () => Navigator.pop(ctx),
                ),
                const Spacer(),
                AppDialogAction(
                  label: '放弃',
                  // 视觉沿用原来的 error 色文字（234 表现不变）
                  foreground: scheme.error,
                  // 放弃改动 = 破坏性，给中档
                  haptic: AppDialogHaptic.medium,
                  onPressed: () => Navigator.pop(ctx, 'discard'),
                ),
                const SizedBox(width: AppSpacing.xs),
                AppDialogAction(
                  label: '保存',
                  primary: true,
                  // 保存类 → 中档（§2）
                  haptic: AppDialogHaptic.medium,
                  onPressed: () => Navigator.pop(ctx, 'save'),
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  /// 候选课程与同学期已有课程的时间冲突列表（编辑时排除自身）
  ///
  /// 冲突池取 `coursesProvider`（恒为当前学期的课程）：新建的课程由
  /// `addCourse` 盖上学期的 id，编辑的课程本就来自这份列表，两边都对得上。
  List<CourseConflict> _findConflicts(Course candidate) {
    final existing = ref.read(coursesProvider).value ?? const <Course>[];
    return ConflictDetector.detect(
      candidate,
      existing,
      ignoreCourseId: _editId,
    );
  }

  /// 冲突确认框：列出冲突课程名与时间，返回 true 表示用户仍要保存
  ///
  /// WB_SPEC_230 第 4.2 节第 4 类：直接嵌 [AppDialog]，原本的
  /// SingleChildScrollView 原样传入 content（不拆）。
  Future<bool?> _showConflictDialog(List<CourseConflict> conflicts) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AppDialog(
        title: '检测到时间冲突',
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('本课程与已有课程存在 ${conflicts.length} 处冲突：'),
              const SizedBox(height: AppSpacing.s),
              for (final c in conflicts)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                  child: Text(
                    '· ${c.describe()}',
                    style: TextStyle(
                      fontSize: 13,
                      color: Theme.of(ctx).colorScheme.outline,
                    ),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          // WB_SPEC_235 跟进 §1-15 / §4：外壳内手写按钮改走标准构造
          AppDialogAction(
            label: '返回修改',
            onPressed: () => Navigator.pop(ctx, false),
          ),
          AppDialogAction(
            label: '仍要保存',
            primary: true,
            haptic: AppDialogHaptic.medium,
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
  }

  void _showError(String msg) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(msg)));
  }

  /// 毫秒时间戳 → 「yyyy年M月d日」展示文本（数字占位符不依赖 intl locale 数据）
  String _examDateText(int millis) {
    final d = DateTime.fromMillisecondsSinceEpoch(millis);
    return '${d.year}年${d.month}月${d.day}日';
  }

  static final _examMinDate = DateTime(2020, 1, 1);
  static final _examMaxDate = DateTime(2035, 12, 31);

  /// 选择考试日期（可反复改，也可通过右侧按钮清除）
  Future<void> _pickExamDate() async {
    final raw = _examDate != null
        ? DateTime.fromMillisecondsSinceEpoch(_examDate!)
        : DateTime.now();
    final initial =
        TermStartDateHelper.clampDate(raw, _examMinDate, _examMaxDate);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: _examMinDate,
      lastDate: _examMaxDate,
      helpText: '选择考试日期',
    );
    // 用户取消（返回 null）不动现有值
    if (picked != null) {
      setState(() => _examDate = picked.millisecondsSinceEpoch);
    }
  }

  /// 一条「其他时段」的展示文案：周X 第 a-b 节 · 1-16 周（格式与详情/搜索页一致）
  String _slotText(Course c) {
    final weeks = WeekParser.toText(c.weeks, c.weekType);
    final sectionText = c.startSection == c.endSection
        ? '第${c.startSection}节'
        : '第${c.startSection}-${c.endSection}节';
    final weeksText = weeks.isEmpty
        ? ''
        : (weeks.endsWith('周') ? ' · $weeks' : ' · $weeks 周');
    return '周${'一二三四五六日'[c.dayOfWeek - 1]} $sectionText$weeksText';
  }

  /// 改色内联行（第 12.2 节改法 2）：36dp 高，一行放下「已更改颜色」＋二选一
  ///
  /// [total] 是本课时段总数（当前这条 + 兄弟时段）。
  /// 用 Wrap 兜底：正常宽度下就是一行；320dp 这类窄屏上折成两行而不是报
  /// RenderFlex 溢出（文案是规格定死的，不能靠缩短文字来凑宽度）。
  Widget _buildColorSyncRow({required int total}) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      constraints: const BoxConstraints(minHeight: 36),
      alignment: Alignment.centerLeft,
      child: Wrap(
        spacing: AppSpacing.m,
        runSpacing: AppSpacing.xs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            '已更改颜色：',
            style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
          ),
          _ColorSyncChoice(
            key: const ValueKey('color-sync-all'),
            selected: _syncColorToAll,
            label: '应用至本课程全部 $total 个时段',
            onTap: () => setState(() => _syncColorToAll = true),
          ),
          _ColorSyncChoice(
            key: const ValueKey('color-sync-current'),
            selected: !_syncColorToAll,
            label: '仅改本节',
            onTap: () => setState(() => _syncColorToAll = false),
          ),
        ],
      ),
    );
  }

  /// WB_SPEC_246 §2.2：周次同步内联行，复用颜色同步的 [_ColorSyncChoice] 样式
  Widget _buildWeeksSyncRow({required int total}) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      constraints: const BoxConstraints(minHeight: 36),
      alignment: Alignment.centerLeft,
      child: Wrap(
        spacing: AppSpacing.m,
        runSpacing: AppSpacing.xs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            '周次：',
            style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
          ),
          _ColorSyncChoice(
            key: const ValueKey('weeks-sync-all'),
            selected: _syncWeeksToAll,
            label: '应用至本课程全部 $total 个时段',
            onTap: () => setState(() => _syncWeeksToAll = true),
          ),
          _ColorSyncChoice(
            key: const ValueKey('weeks-sync-current'),
            selected: !_syncWeeksToAll,
            label: '仅改本节',
            onTap: () => setState(() => _syncWeeksToAll = false),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dirty = _isDirty;
    _lastDirty = dirty;
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final slots = ref.watch(timeSlotsProvider).value ?? [];
    // 节次选项的数据源与「在课表上选」的迷你网格共用这一份：
    // 正常情况就是学期作息表的节数；作息还没读出来时退化成默认节数的空节次，
    // 与 DB 种子一致（草稿弹窗同款回退；Kimi 复审低：四处回退值统一为默认节数）
    final sectionSlots = slots.isNotEmpty
        ? slots
        : [
            for (var s = 1; s <= defaultTimeSlots.length; s++)
              TimeSlot(section: s, startTime: '', endTime: ''),
          ];
    // 分段点（午间/晚间）决定节次抽屉里的分隔行插在哪一节之后
    final seg = ref.watch(segmentSettingsProvider).value;
    final scheme = Theme.of(context).colorScheme;
    // 界面设置（配色方案 / 色板）只在这里取一次：色块、其他时段小圆点共用同一口径
    final ui = ref.watch(uiSettingsProvider).value ?? const UiSettings();
    // 撞色占用表每 build 只算一次：色板循环、提示行共用同一份（复审低）
    final usedColors = _usedColorsByOtherCourses;
    // 当前选中的颜色被别的课占用的课程名（空 = 没撞色）
    final collisionNames = usedColors[_colorValue] ?? const <String>[];

    // 课程存储色 → 屏幕上真正的显示色（先按当前配色方案映射，深色再降饱和），
    // 与周视图课程卡片、色板圆点保持同一套口径
    Color displayColor(int storedValue) {
      final mapped = Color(mapCourseColor(storedValue, ui.colorScheme));
      return Theme.of(context).brightness == Brightness.dark
          ? MorandiPalette.desaturateForDark(mapped)
          : mapped;
    }

    return PopScope(
      canPop: _allowPop || (!_isDirty && !_saving),
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop || _saving || _handlingPop) return;
        if (!_isDirty) {
          if (mounted) Navigator.pop(context);
          return;
        }
        _handlingPop = true;
        try {
          final choice = await _askUnsavedChoice(
            message: '退出前是否先保存当前改动？',
          );
          if (choice == null) return;
          if (choice == 'save') {
            final ok = await _save(popOnSuccess: false);
            if (!ok) return;
          }
          if (!mounted) return;
          setState(() => _allowPop = true);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) Navigator.pop(context);
          });
        } finally {
          _handlingPop = false;
        }
      },
      child: Scaffold(
      appBar: AppBar(
        // WB_SPEC_256 §6.2：移除顶栏右侧 TextButton「保存」，仅保留底部固定 48dp 主按钮
        title: Text(_editId == null ? '新建课程' : '编辑课程'),
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            // 课程名（必填）
            TextFormField(
              controller: _nameController,
              // §12 第二批：outline 边框的内容恒居中于整个 rect，框顶下移 9dp 后
              // 文字比框几何中心偏高约 4.5dp；显式指定 y:0.45 让字沉回框正中央，
              // 也就不再跟浮起的标签撞在一起（三处单行框都加，见下）
              textAlignVertical: const TextAlignVertical(y: 0.45),
              decoration: const InputDecoration(
                labelText: '课程名 *',
                hintText: '如 药物分析',
                prefixIcon: Icon(Icons.book_outlined),
              ),
              validator: (v) =>
                  (v == null || v.trim().isEmpty) ? '课程名不能为空' : null,
            ),
            const SizedBox(height: 12),
            // 老师
            TextFormField(
              controller: _teacherController,
              textAlignVertical: const TextAlignVertical(y: 0.45),
              decoration: const InputDecoration(
                labelText: '老师（可空）',
                prefixIcon: Icon(Icons.person_outline),
              ),
            ),
            const SizedBox(height: 12),
            // 教室
            TextFormField(
              controller: _classroomController,
              textAlignVertical: const TextAlignVertical(y: 0.45),
              decoration: const InputDecoration(
                labelText: '教室（可空）',
                hintText: '如 16-222',
                prefixIcon: Icon(Icons.place_outlined),
              ),
            ),
            const SizedBox(height: 16),
            // 组头：左侧组名（与其他时段组头同款 labelLarge）+ 右侧「在课表上选」
            // 入口（WB_SPEC_232 第 6.1 节）。新建、编辑、新增时段预填三种进入方式共用。
            Row(
              children: [
                Expanded(
                  child: Text('星期与节次',
                      style: Theme.of(context).textTheme.labelLarge),
                ),
                TextButton.icon(
                  // WB_SPEC_235 §7：「在课表上选」= 轻点档
                  onPressed: () {
                    AppHaptics.tap();
                    _pickOnGrid();
                  },
                  style: TextButton.styleFrom(
                    // WB_SPEC_256 §6.5：视觉高从 32dp 升至 36dp，移除 shrinkWrap 保证 48dp 命中区
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 36),
                  ),
                  icon: const Icon(Icons.calendar_month_outlined, size: 18),
                  label: const Text('在课表上选'),
                ),
              ],
            ),
            // 下方三个框的浮动标签会向上凸出约 7dp，组头下留 10dp 别压住
            const SizedBox(height: 10),
            // WB_SPEC_232 第 5 节：原生下拉换成统一选择框（点击弹底部抽屉）。
            // 新组件是受控的，切换兄弟时段后直接读新状态即可，不再需要 ValueKey 重建。
            Row(
              children: [
                Expanded(
                  child: AppSelectField<int>(
                    labelText: '星期',
                    value: _dayOfWeek,
                    options: buildWeekdayOptions(),
                    onChanged: (v) => setState(() => _dayOfWeek = v),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: AppSelectField<int>(
                    labelText: '开始节次',
                    value: _startSection,
                    options: buildSectionOptions(slots: sectionSlots, seg: seg),
                    onChanged: (v) => setState(() {
                      _startSection = v;
                      if (_endSection < _startSection) _endSection = _startSection;
                    }),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: AppSelectField<int>(
                    labelText: '结束节次',
                    value: _endSection,
                    // 小于开始节次的那几节置灰（不藏掉，用户才知道为什么点不了）
                    options: buildSectionOptions(
                      slots: sectionSlots,
                      seg: seg,
                      minSection: _startSection,
                    ),
                    onChanged: (v) => setState(() {
                      _endSection = v;
                      if (_startSection > _endSection) _startSection = _endSection;
                    }),
                  ),
                ),
              ],
            ),
            // 其他时段（WB_SPEC_231 第 10.2 节）：放在「星期与节次」与「课程颜色」之间。
            // 只有 1 个时段的课不显示该区，页面与改前一致。
            if (_siblings.isNotEmpty) ...[
              // 上间距 14：上方星期/节次框的浮动标签会向上凸出约 7dp，别压住它
              const SizedBox(height: 14),
              Text('其他时段（同一门课）',
                  style: Theme.of(context).textTheme.labelLarge),
              const SizedBox(height: AppSpacing.xs),
              for (final s in _siblings)
                InkWell(
                  // WB_SPEC_235 §7：切换要编辑的时段 = 选择档
                  onTap: _switching
                      ? null
                      : () {
                          AppHaptics.select();
                          _switchTo(s);
                        },
                  enableFeedback: false,
                  borderRadius: BorderRadius.circular(AppRadii.chip),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Row(
                      children: [
                        // 该时段当前的实时有效颜色（第 12.2 节改法 5）：改色且选
                        // 「应用到全部」时跟着变新色，否则是兄弟时段自己的原色
                        Container(
                          key: ValueKey('sibling-dot-${s.id}'),
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            color: displayColor(
                              (_colorChanged && _syncColorToAll)
                                  ? _colorValue
                                  : s.colorValue,
                            ),
                            // 直径 10 的小圆点（半径=宽高一半），不属于 AppRadii 圆角体系
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: AppSpacing.s),
                        Icon(Icons.schedule_outlined,
                            size: 18, color: scheme.outline),
                        const SizedBox(width: AppSpacing.s),
                        Expanded(
                          child: Text(
                            _slotText(s),
                            style: const TextStyle(fontSize: 14),
                          ),
                        ),
                        Text(
                          '去编辑',
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.primary,
                          ),
                        ),
                        Icon(Icons.chevron_right,
                            size: 18, color: scheme.outline),
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: 2),
              Text(
                '课程名、老师、教室与备注的修改将同步至本课程全部时段；'
                '颜色与周次按上方选项同步；时间仅修改本条。',
                style: TextStyle(fontSize: 12, color: scheme.outline),
              ),
              // 下间距 18：保证与下方输入框（浮动标签会向上凸出）之间留足空
              const SizedBox(height: 18),
            ] else
              const SizedBox(height: 20),
            // 课程颜色：显示当前配色方案的颜色，选中后仍存「莫兰迪色位」的
            // 标准值（见 color_schemes.dart 的映射原理），以后切方案能整表换色
            Text('课程颜色（${ui.colorScheme.name}）',
                style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 8),
            Wrap(
              spacing: AppSpacing.m,
              runSpacing: AppSpacing.m,
              children: [
                for (var i = 0; i < MorandiPalette.colors.length; i++)
                  _ColorDot(
                    key: ValueKey('color-dot-$i'),
                    color: ui.colorScheme.colors[i],
                    selected: MorandiPalette.colors[i] == _colorValue,
                    // §12 第二批：已被别的课占用的色块右下角带 4dp 小圆点，点前就看得见
                    occupied:
                        (usedColors[MorandiPalette.colors[i]] ?? const [])
                            .isNotEmpty,
                    onTap: () =>
                        setState(() => _colorValue = MorandiPalette.colors[i]),
                  ),
                // 课程存了非色板色（历史自定义色）时，把它也列出来保持可选
                if (!MorandiPalette.colors.contains(_colorValue))
                  _ColorDot(
                    key: const ValueKey('color-dot-custom'),
                    color: _colorValue,
                    selected: true,
                    onTap: () {},
                  ),
              ],
            ),
            // 改色提示行（WB_SPEC_231 第 12.2 节，取代第 10.3 节的「颜色无条件同步」）：
            // 多时段课改了颜色才在色块正下方展开，不弹窗，二选一决定要不要同步。
            // §12 第二批：撞色提示行共用这个 AnimatedSize 容器（在同步行上方），
            // 选中颜色被别的课占用就出现，点到空闲色块自动收起；两者都不显示时不占位。
            // 用 AnimatedSize 让展开/收起不突兀；高度归零时不占位。
            AnimatedSize(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOut,
              alignment: Alignment.topCenter,
              child: (_showColorSyncRow || collisionNames.isNotEmpty)
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (collisionNames.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: _buildColorCollisionHint(collisionNames),
                          ),
                        if (collisionNames.isNotEmpty && _showColorSyncRow)
                          const SizedBox(height: 8),
                        if (_showColorSyncRow)
                          _buildColorSyncRow(total: _siblings.length + 1),
                      ],
                    )
                  : const SizedBox(width: double.infinity, height: 0),
            ),
            const SizedBox(height: 20),
            // 周次选择器
            Text('上课周次', style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 8),
            WeekPicker(
              // 切换时段要重置内部选中态：按 courseId 换 key 让组件整体重建
              key: ValueKey('week-picker-$_editId'),
              initialWeeks: _weeks,
              initialWeekType: _weekType,
              onChanged: (weeks, weekType) {
                // 改周次要 setState：周次同步行按「本次改过周次」门控，
                // 不重建的话开关行不会在改完周次的第一时间出现。
                setState(() {
                  _weeks = weeks;
                  _weekType = weekType;
                });
              },
            ),
            // WB_SPEC_246 §2.2：改过周次且有兄弟时段时显示周次同步开关
            // （与颜色同步行同款门控；新建/单时段/没改周次都不显示）
            if (_showWeeksSyncRow) ...[
              const SizedBox(height: 8),
              _buildWeeksSyncRow(total: _siblings.length + 1),
            ],
            const SizedBox(height: 16),
            // 备注
            TextFormField(
              controller: _noteController,
              decoration: const InputDecoration(
                labelText: '备注（可空）',
                prefixIcon: Icon(Icons.edit_note_outlined),
              ),
              maxLines: 2,
            ),
            const SizedBox(height: 20),
            // 考试日期（阶段五·倒计时）：设置后在「考试倒计时」页按时间排序展示
            Text('考试日期', style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 4),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.event_note_outlined),
              title: Text(_examDate == null
                  ? '未设置'
                  : _examDateText(_examDate!)),
              subtitle:
                  _examDate == null ? const Text('设置后可在考试倒计时页查看') : null,
              trailing: _examDate == null
                  ? const Icon(Icons.chevron_right)
                  : IconButton(
                      icon: const Icon(Icons.close_outlined),
                      tooltip: '清除考试日期',
                      // WB_SPEC_235 §7：清除 = 轻点档
                      onPressed: () {
                        AppHaptics.tap();
                        setState(() => _examDate = null);
                      },
                    ),
              // WB_SPEC_235 §7：打开考试日期选择 = 轻点档
              onTap: () {
                AppHaptics.tap();
                _pickExamDate();
              },
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
      // WB_SPEC_256 §6.2：底部操作栏固定可见，统一 48dp 主按钮
      // WB_SPEC_256 复审优化（#81）：Scaffold.bottomNavigationBar 不随键盘
      // 顶起，键盘弹出时会盖住保存按钮；包 AnimatedPadding 随
      // MediaQuery.viewInsets.bottom 把按钮顶到键盘上方。
      bottomNavigationBar: AnimatedPadding(
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
        padding:
            EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.l,
              AppSpacing.s,
              AppSpacing.l,
              AppSpacing.l,
            ),
            child: FilledButton(
              onPressed: _saving
                  ? null
                  : () {
                      // WB_SPEC_235 §7：保存 = 中档
                      AppHaptics.medium();
                      _save();
                    },
              style: appBottomBarFilledButtonStyle(),
              child: _saving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(_editId == null ? '添加课程' : '保存修改'),
            ),
          ),
        ),
      ),
    ),
    );
  }
}

/// 色板小圆点
class _ColorDot extends StatelessWidget {
  const _ColorDot({
    super.key,
    required this.color,
    required this.selected,
    this.occupied = false,
    required this.onTap,
  });

  final int color;
  final bool selected;

  /// 该颜色已被本学期别的课占用（§12 第二批）：未选中时右下角带 4dp 小圆点；
  /// 选中时圆点藏起来（中央是对勾，占用信息由色块下方的提示行说）。
  /// 位置 right:5/bottom:5（复审低：right:4 时圆点外角约 1dp 越出正圆边界；
  /// 5 时圆心距 15.56dp＋圆角半径 2dp＝17.56dp＜18dp，完全落在圆内）。
  final bool occupied;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // 深色模式下色板圆点直接展示降饱和后的实际卡片效果（所见即所得），
    // 勾选图标随之换浅色才看得清
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final dotColor = isDark
        ? MorandiPalette.desaturateForDark(Color(color))
        : Color(color);
    final checkColor = isDark
        ? const Color(MorandiPalette.darkTextColor)
        : const Color(MorandiPalette.textColor);
    return Semantics(
      button: true,
      selected: selected,
      label: occupied ? '课程颜色（已被其他课程使用）' : '课程颜色',
      child: GestureDetector(
        // WB_SPEC_235 §7：色板色块 = 选择档（编辑页改色）
        onTap: () {
          AppHaptics.select();
          onTap();
        },
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: dotColor,
                // 色板圆点是正圆（半径=宽高一半），不属于 AppRadii 圆角体系
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: selected
                      ? Theme.of(context).colorScheme.primary
                      : Colors.transparent,
                  width: 2.5,
                ),
              ),
              child: selected ? Icon(Icons.check, size: 18, color: checkColor) : null,
            ),
            if (occupied && !selected)
              Positioned(
                right: 5,
                bottom: 5,
                child: Container(
                  key: const ValueKey('color-occupied-dot'),
                  width: 4,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 改色内联行的二选一（WB_SPEC_231 第 12.2 节）：实心圆 = 选中，空心圆 = 未选
class _ColorSyncChoice extends StatelessWidget {
  const _ColorSyncChoice({
    super.key,
    required this.selected,
    required this.label,
    required this.onTap,
  });

  final bool selected;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      // WB_SPEC_235 §7：改色同步二选一 = 选择档
      onTap: () {
        AppHaptics.select();
        onTap();
      },
      enableFeedback: false,
      borderRadius: BorderRadius.circular(AppRadii.chip),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              selected
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
              size: 16,
              color: selected ? scheme.primary : scheme.outline,
            ),
            const SizedBox(width: AppSpacing.xs),
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                color: selected ? scheme.primary : scheme.onSurfaceVariant,
                fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
