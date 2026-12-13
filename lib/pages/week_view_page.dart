import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show DeviceGestureSettings;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:share_plus/share_plus.dart';

import '../models/course.dart';
import '../models/course_override.dart';
import '../models/menu_config.dart';
import '../models/semester.dart';
import '../models/time_slot.dart';
import '../models/ui_settings.dart';
import '../providers/providers.dart';
import 'share_image_page.dart';
import '../services/channel_service.dart';
import '../services/ongoing_notice_service.dart';
import '../services/sunday_dialog_service.dart';
import '../utils/app_haptics.dart';
import '../utils/color_schemes.dart';
import '../utils/deliberate_page_physics.dart';
import '../utils/next_class.dart';
import '../utils/override_effect.dart';
import '../utils/semester_export_helper.dart';
import '../utils/slot_layout.dart';
import '../utils/time_slots_checker.dart';
import '../utils/sunday_dialog.dart';
import '../utils/week_calc.dart';
import '../ui/app_popup_menu.dart';
import '../ui/app_styles.dart';
import '../ui/bottom_bar_metrics.dart';
import '../ui/grid_metrics.dart';
import '../ui/settings_icon_box.dart';
import '../widgets/app_dialog.dart';
import '../widgets/conflict_block.dart';
import '../widgets/course_card.dart';
import '../widgets/course_detail_sheet.dart';
import '../widgets/empty_state.dart';
import '../widgets/marquee_text.dart';
import '../widgets/semester_form_dialog.dart';

/// 周视图主页
///
/// 经典 7 列 × N 节次网格（周末无课时自动收起为 5 列）：
/// - 顶部栏：左上角只显示周数（第 X 周 · 单/双周），点标题展开周次快速跳转条；
///   右侧编辑/新建/更多三按钮位置固定
/// - 表头：月份列 + 周一~周日（几月几日，今天高亮）
/// - 网格：左侧节次号与上下课时间，右侧日期列，跨节次课程合并为圆角卡片
/// - 午间 / 晚间分隔带：位置由「作息分段设置」驱动（默认第 5 / 9 节后），
///   显隐与起止时间由「休息时段设置」驱动（见 grid_metrics.computeActiveBands）
/// - 非本周视图时右侧边缘中间显示「回到本周」竖条悬浮按钮，本周视图自动隐藏
/// - 格子三态布局（见 slot_layout.dart）：本周课优先，非本周课置灰且不遮挡本周课；
///   同格多课收敛为一张卡片 + 「+N」角标，点击先选课程再进详情
/// - PageView 左右滑动切换周次；编辑模式下锁定左右滑与纵向滚；严格按 weeksJson 与单双周过滤
class WeekViewPage extends ConsumerStatefulWidget {
  const WeekViewPage({super.key});

  @override
  ConsumerState<WeekViewPage> createState() => _WeekViewPageState();
}

/// 第 [section] 节卡片顶部的纵向偏移（含之前分隔带的累计高度）
double yOffsetTop(int section, double rowHeight, int bandCountBefore) =>
    (section - 1) * rowHeight + bandCountBefore * kBandHeight;

/// 第 [section] 节之前有几条分隔带
int bandsBefore(int section, List<GridBand> activeBands) {
  var n = 0;
  for (final b in activeBands) {
    if (section > b.after) n++;
  }
  return n;
}

/// 周视图数据门闩（WB-202 第 3 项）：异步数据尚未就绪时返回 true。
///
/// 冷启动 bug 的根因：课程 / 调课 / 作息 provider 首次构建还在 AsyncLoading 时
/// `.value` 是 null，旧代码一句 `?? []` 把「加载中」当成「没有课程」，
/// _WeekGrid 的 `visible.isEmpty` 直接渲染出「本周没有课程」空状态——杀进程
/// 冷启动时 DB 查询还没回来，用户就看到空课表（截图为证：第 6 周实际满周有课）。
/// 修法不是延时糊弄：数据未就绪就转圈，provider 推 AsyncData 时 Riverpod 自动
/// 重建周视图，真实课程自己出现，不需要用户切周或重启。
/// 纯函数，单测直接覆盖（见 test/week_view_load_gate_test.dart）。
bool weekDataNotReady<T>(AsyncValue<T> async) =>
    async.isLoading && async.value == null;

/// WB-202 第 3 项补充：PageController 的初始页码。
///
/// 冷启动 bug 的根因：旧代码在 initState 里读 todayWeekProvider——那一刻
/// currentSemesterProvider 还没就绪（value 为 null → 今天周次算成 0），
/// PageController 只能停在 initialPage=0（第 1 周）；而 displayWeekProvider
/// 的首值要到 build 里才第一次求值、ref.listen 不因首值触发，标题已经是
/// 「第 6 周」网格却还停在第 1 周，切一下周才同步。
/// 修法：PageController 延迟到学期就绪后的首次 build 里创建，initialPage
/// 直接取钳制后的显示周（本函数），标题与网格首帧即一致，不需要跳页、
/// 也不会闪烁。钳制口径与 DisplayWeekNotifier 完全一致（见 clampForPage）。
/// 纯函数，单测直接覆盖（见 test/week_view_initial_page_test.dart）。
int weekViewInitialPage(int displayWeek, int totalWeeks) =>
    WeekCalc.clampForPage(displayWeek, totalWeeks) - 1;

class _WeekViewPageState extends ConsumerState<WeekViewPage>
    with WidgetsBindingObserver {
  PageController? _pageController;

  /// 周数跳转条统一收起入口（WB_SPEC_223）：开关由 provider 持有
  /// （见 weekJumperOpenProvider），本页只读不自存；已关时 no-op。
  void _closeJumper() =>
      ref.read(weekJumperOpenProvider.notifier).setOpen(false);

  /// 跳转条展开时各入口的守卫（WB_SPEC_223 第 3.5 节）：这一下点只负责
  /// 收起，不走原本的操作。返回 true 表示已拦截、调用方直接 return。
  bool _guardJumper() {
    if (!ref.read(weekJumperOpenProvider)) return false;
    _closeJumper();
    return true;
  }

  /// 编辑模式：开启后才能点空白新建课程、长按课程编辑/删除；
  /// 关闭时点空白无反应、点课程只看详情，防止误触（用户真机反馈）
  bool _editMode = false;

  /// WB_SPEC_242 §1：编辑模式悬浮胶囊飘窗是否显示。进编辑模式时置
  /// true（飘窗滑入，3 秒后自动淡出或点 × 后由 EditModeToast 回调置
  /// false）；退出编辑模式时复位 false。
  bool _showEditModeToast = false;

  /// 网格纵向滚动锁：长按空白格拖动扩展节次期间锁定纵向滚动，避免手势打架
  bool _gridScrollLocked = false;

  /// §8：长按新建高亮活跃状态（长按出加号后 PageView 横向滑动被锁死）
  bool _highlightActive = false;

  /// §8：_WeekGrid 高亮状态上提回调；页面已 dispose 时不再 setState；
  /// 高亮残留时的复位由 _WeekGridState.dispose 触发（调 false）。
  void _onHighlightChanged(bool active) {
    if (!mounted || _highlightActive == active) return;
    setState(() => _highlightActive = active);
  }

  /// 本页面实例是否已做过「今天该不该弹周日弹窗」的判定（WB_SPEC_215 第 1 节）。
  ///
  /// 只用于避免一次 build 触发多次异步判定；**不再承担「弹过没弹过」的语义**——
  /// 那个语义已挪到 app_settings 的 `sunday_dialog_shown_date`（见 SundayDialogGate），
  /// 所以页面重建、切设置 Tab 再切回、杀进程重进都不会重弹。
  bool _sundayDialogChecked = false;

  /// 周日弹窗判定器（读/写 app_settings 里的已读日期）
  final SundayDialogGate _sundayDialogGate = SundayDialogGate();

  /// 上次刷新时的本地日期键（yyyy-M-d），用于前后台切换与定时跨午夜检测（C12）
  late String _lastDayKey = _currentDayKey();

  String _currentDayKey() {
    final now = DateTime.now();
    return '${now.year}-${now.month}-${now.day}';
  }

  /// 检测是否跨日；跨日时刷新 todayWeekProvider，并复位周日弹窗当日判定标记
  void _checkDayRollover({bool forceInvalidate = false}) {
    final todayKey = _currentDayKey();
    final crossed = todayKey != _lastDayKey;
    if (crossed) {
      _lastDayKey = todayKey;
      _sundayDialogChecked = false;
    }
    if (crossed || forceInvalidate) {
      ref.invalidate(todayWeekProvider);
    }
  }

  /// 仅做跨日检测的轻量定时器（H2：DeepSeek 264 复审）。
  /// C17 把 30 秒焦点定时器搬进只在「上课播报」开启时挂载的 _ClassFocusBar 后，
  /// 播报关闭时页面停留跨午夜不再重算今日周次；常驻通知本身由精确闹钟链
  /// （OngoingCourseReceiver）按边界刷新，不依赖这里。本定时器只调
  /// _checkDayRollover，不算焦点、不 setState，未跨日时零开销。
  Timer? _dayRolloverTimer;

  void _startDayRolloverTimer() {
    _dayRolloverTimer?.cancel();
    _dayRolloverTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) {
        if (mounted) _checkDayRollover();
      },
    );
  }

  /// 时间轴宽度
  static const double _timeAxisWidth = kTimeAxisWidth;

  // 公开通道（1.2.4）：静默检查更新 + 公告横幅/重要公告弹窗
  ChannelInfo? _channel;
  Set<String> _seenAnn = {};
  Set<String> _dismissedAnn = {};
  int _currentCode = 0;
  int _dismissedCode = 0;
  bool _importantShown = false;

  Future<void> _loadChannel() async {
    // 五项读取互不依赖（1.3.2 启动提速）：一次性发起再逐个收，
    // 原本串行 await 五次（每次都要走一遍 path_provider 通道读状态文件）。
    final cachedFuture = ChannelService.cached();
    final seenFuture = ChannelService.seenIds();
    final dismissedFuture = ChannelService.dismissedIds();
    final dismissedCodeFuture = ChannelService.dismissedVersionCode();
    // C23：PackageInfo 平台通道异常兜底，避免拖垮整段通道/公告加载
    final pkgFuture = PackageInfo.fromPlatform().then<PackageInfo?>(
      (info) => info,
      onError: (Object e) {
        debugPrint('读取应用版本信息失败：$e');
        return null;
      },
    );
    final cached = await cachedFuture;
    final seen = await seenFuture;
    final dismissed = await dismissedFuture;
    final dismissedCode = await dismissedCodeFuture;
    final pkg = await pkgFuture;
    if (!mounted) return;
    setState(() {
      _channel = cached;
      _seenAnn = seen;
      _dismissedAnn = dismissed;
      _dismissedCode = dismissedCode;
      _currentCode = pkg == null ? 0 : (int.tryParse(pkg.buildNumber) ?? 0);
    });
    _maybeShowImportant();
    if (await ChannelService.shouldSilentCheck()) {
      final fresh = await ChannelService.fetch();
      if (!mounted || fresh == null) return;
      setState(() => _channel = fresh);
      _maybeShowImportant();
    }
  }

  /// 重要公告：未读的第一条弹窗一次，看过不再打扰
  void _maybeShowImportant() {
    if (_importantShown || _channel == null) return;
    final pending = _channel!.announcements
        .where((a) => a.isImportant && !_seenAnn.contains(a.id))
        .toList();
    if (pending.isEmpty) return;
    _importantShown = true;
    final a = pending.first;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // 2.0.2（WB-202 第 4 项）：切全 App 统一弹窗组件
      showDialog<void>(
        context: context,
        builder: (ctx) => AppDialog(
          title: a.title,
          content: AppDialogText(a.body),
          actions: [
            // WB_SPEC_235 跟进 §1-15 / §4：外壳内手写按钮改走标准构造
            AppDialogAction(
              label: '知道了',
              primary: true,
              onPressed: () async {
                Navigator.pop(ctx);
                await ChannelService.markSeen([a.id]);
                if (mounted) setState(() => _seenAnn.add(a.id));
              },
            ),
          ],
        ),
      );
    });
  }

  /// 横幅展示的公告：最新一条未读、未关过、非重要（重要的走弹窗）
  Announcement? get _bannerAnnouncement {
    final ch = _channel;
    if (ch == null) return null;
    for (final a in ch.announcements) {
      if (!a.isImportant &&
          !_seenAnn.contains(a.id) &&
          !_dismissedAnn.contains(a.id)) {
        return a;
      }
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    // 监听 App 前后台切换：回前台重算 todayWeekProvider（跨日/改系统时间场景，C12）
    WidgetsBinding.instance.addObserver(this);
    // H2：播报关闭时 _ClassFocusBar 不挂载，跨日检测靠本页自己的轻量定时器
    _startDayRolloverTimer();
    // WB-202 第 3 项补充：PageController 不在这里创建了——initState 时刻
    // 学期通常还没加载完（todayWeek 读成 0、总周数读成 0），initialPage 只能
    // 瞎猜成 0；改为学期就绪后的首次 build 里按显示周懒创建（见 build）。
    // 1.3.2 启动提速：公告/更新检查要读本地状态文件 + 取包名（平台通道），
    // 挪到首帧之后再跑，别和课表首帧抢时间；横幅晚一帧出现对体验无影响。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_loadChannel());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      // 回前台重算 todayWeekProvider（覆盖跨日/改系统时间场景，C12），
      // 立刻重绘一次刷新表头与课表状态
      _startDayRolloverTimer();
      _checkDayRollover(forceInvalidate: true);
      if (mounted) setState(() {});
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      // 后台停表：回前台由 resumed 分支重起并强制重算一次
      _dayRolloverTimer?.cancel();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _dayRolloverTimer?.cancel();
    _pageController?.dispose();
    // §8：页面 dispose 时复位长按高亮活跃态，避免残留状态。
    _highlightActive = false;
    super.dispose();
  }

  void _jumpToWeek(int week) {
    // §8：程序化切周时若有残留的长按高亮框，顺手复位，防止 PageView
    // 处于 NeverScrollable 死锁状态。
    if (_highlightActive) {
      setState(() => _highlightActive = false);
    }
    final total = ref.read(currentSemesterProvider).value?.totalWeeks ?? 20;
    if (week < 1 || week > total) return;
    ref.read(displayWeekProvider.notifier).setWeek(week);
    _pageController?.animateToPage(
      week - 1,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOutCubic,
    );
  }

  void _goToday() {
    final todayWeek = ref.read(todayWeekProvider);
    if (todayWeek <= 0) return;
    // 今天超出总周数时钳到最后一周，避免「回到本周」点了没反应
    final totalWeeks = ref.read(currentSemesterProvider).value?.totalWeeks ?? 0;
    _jumpToWeek(WeekCalc.clampForPage(todayWeek, totalWeeks));
  }

  /// 右上角「新建或导入」弹出菜单（WB_SPEC_256 §3.1）：
  /// 与相邻 ⋮ 菜单统一形态（PopupMenuButton + buildAppPopupMenuItem），
  /// 仅保留标题与图标（不迁移旧弹层三行副标题）。
  Widget _buildCreateMenu(BuildContext context) {
    return PopupMenuButton<String>(
      tooltip: '新建或导入',
      icon: const Icon(Icons.add_outlined),
      offset: const Offset(-8, 48),
      onOpened: AppHaptics.tap,
      enableFeedback: false,
      popUpAnimationStyle: const AnimationStyle(
        duration: Duration(milliseconds: 180),
      ),
      onSelected: (action) {
        // WB_SPEC_256 复审优化：选中项补触感（原只有 onOpened 有，选中无）。
        AppHaptics.tap();
        if (action == 'course-edit') {
          Navigator.pushNamed(context, '/course-edit');
        } else if (action == 'import') {
          Navigator.pushNamed(context, '/import');
        } else if (action == 'new-semester') {
          _createSemesterFromMenu();
        }
      },
      itemBuilder: (ctx) => [
        buildAppPopupMenuItem<String>(
          value: 'course-edit',
          icon: Icons.edit_outlined,
          category: SettingsIconCategory.schedule,
          title: '手动新建课程',
        ),
        buildAppPopupMenuItem<String>(
          value: 'import',
          icon: Icons.upload_file_outlined,
          category: SettingsIconCategory.data,
          title: '导入课表',
        ),
        buildAppPopupMenuItem<String>(
          value: 'new-semester',
          icon: Icons.event_available_outlined,
          category: SettingsIconCategory.appearance,
          title: '新建课表',
        ),
      ],
    );
  }

  /// ＋ 菜单里的「新建课表」（WB_SPEC_224 第 3.1 节）
  ///
  /// 照导入页 `_createNewSemester` 的路子走，**不能照抄学期管理页**：那边只
  /// `addSemester` 然后提示「点击卡片可切换过去」，根本不切。这里依次
  /// `addSemester`（返回新 id）→ `switchTo`（内调 Dao.setCurrentSemester 并刷新
  /// 下游 Provider）→ 提示。切学期后回第 1 周由 `currentSemesterProvider` 的既有
  /// listen 联动完成，不另写。
  /// 入库与切换分开提示（复审 Bug 1）：入库失败才说「新建失败」，切换失败说
  /// 「已新建、请手动切换」——学期已入库时绝不能说新建失败，否则用户会重复创建。
  Future<void> _createSemesterFromMenu() async {
    final result = await showSemesterFormDialog(context);
    if (result == null || !mounted) return;
    final created = result.semester;
    final notifier = ref.read(semestersProvider.notifier);
    late final int id;
    try {
      id = await notifier.addSemester(created);
    } catch (e) {
      debugPrint('新建学期入库失败：$e');
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('新建学期失败，请重试')));
      return;
    }
    try {
      await notifier.switchTo(id);
    } catch (e) {
      debugPrint('新建学期后切换失败：$e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已新建「${created.name}」，但切换失败，请去学期管理里手动切换')),
      );
      return;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('已新建并切换到「${created.name}」')));
  }

  /// 右上角「更多」菜单（2.1.0 起抽为方法，2.1.2 菜单去重复用）。
  ///
  /// 弹出动画 180ms（2.1.0 返修定版）；[items] 为空时由调用方先兜底为
  /// 全部五项工具，绝不渲染空菜单。
  ///
  /// WB_SPEC_230 第 3.1/3.4 节：菜单项改走共用 [buildAppPopupMenuItem]（彩色
  /// 小底块 + 文字），外壳统一吃 `main.dart` 的 `popupMenuTheme`；offset 与
  /// 设置页顶栏同口径（-8, 48），菜单顶落在顶栏底之下。菜单项的显隐、顺序、
  /// 去向（item.route）全部沿用 [MenuItemSpec]，逻辑一字未改。
  Widget _buildMoreMenu(BuildContext context, List<MenuItemSpec> items) {
    return PopupMenuButton<String>(
      tooltip: '更多',
      icon: const Icon(Icons.more_vert),
      offset: const Offset(-8, 48),
      // WB_SPEC_235 §7：展开菜单 = 轻点档（菜单项自己的震动在
      // buildAppPopupMenuItem 里）；自带反馈关掉防双震
      onOpened: AppHaptics.tap,
      enableFeedback: false,
      // 2.1.0 返修：菜单弹出动画显式卡在 150–200ms（取 180ms），即点即出
      popUpAnimationStyle: const AnimationStyle(
        duration: Duration(milliseconds: 180),
      ),
      onSelected: (route) {
        if (route == '/share-image') {
          // WB_SPEC_237 §2：导出课表图片不再直跳分享页，
          // 先弹导出方式 BottomSheet（PDF 整学期 / PNG 当前周）。
          showExportBottomSheet(context, ref);
        } else {
          Navigator.pushNamed(context, route);
        }
      },
      itemBuilder: (ctx) => [
        for (final item in items)
          buildAppPopupMenuItem<String>(
            value: item.route,
            icon: item.icon,
            category: categoryForMenuId(item.id),
            title: item.title,
          ),
      ],
    );
  }

  /// 表头某天有考试时点开看详情（考试红点配套）
  void _showDayExams(
    BuildContext context,
    DateTime date,
    List<Course> dayCourses,
  ) {
    final ui = ref.read(uiSettingsProvider).valueOrNull ?? const UiSettings();
    showDialog<void>(
      context: context,
      // 2.0.2（WB-202 第 4 项）：切全 App 统一弹窗组件（自定义内容 + 标准按钮区）
      builder: (ctx) => AppDialog(
        title: '${date.month}月${date.day}日的考试',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final c in dayCourses)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: resolveCourseDisplayColor(
                          c.colorValue,
                          ui.colorScheme,
                          Theme.of(ctx).brightness,
                        ),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: Text('《${c.name}》')),
                    Text(
                      _examTimeText(c.examDate!),
                      style: TextStyle(
                        color: Theme.of(ctx).colorScheme.outline,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
        actions: [
          // WB_SPEC_235 跟进 §1-15 / §4：弹窗按钮改走标准构造
          AppDialogAction(
            label: '全部考试倒计时',
            // C23：先关闭弹窗再跳转，避免从考试倒计时返回时闪一下旧弹窗
            onPressed: () {
              Navigator.pop(ctx);
              Navigator.pushNamed(context, '/exam-countdown');
            },
          ),
          AppDialogAction(
            label: '好的',
            primary: true,
            onPressed: () => Navigator.pop(ctx),
          ),
        ],
      ),
    );
  }

  /// 考试时间文本：只设了日期（0 点）时不显示时间，否则带 HH:mm
  String _examTimeText(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    if (d.hour == 0 && d.minute == 0) return '全天';
    return '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }

  /// 周日收尾小弹窗（WB_SPEC_209 第 1 节）：文案「今日为周日，本周已结束」，
  /// 「知道了」关闭；未到最后一周时多一个「查看下周」跳到下周，最后一周不显示。
  /// 点弹窗外区域关闭与「知道了」等效（AlertDialog 默认可点外关闭）。
  /// 文案、按钮、「查看下周」跳周行为在 2.1.4 一律不变，只改「弹不弹」的判定。
  Future<void> _showSundayDialog(int week, int totalWeeks) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => AppDialog(
        title: '今日为周日，本周已结束',
        actions: [
          // WB_SPEC_235 跟进 §1-15 / §4：弹窗按钮改走标准构造
          AppDialogAction(label: '知道了', onPressed: () => Navigator.pop(ctx)),
          if (week < totalWeeks)
            AppDialogAction(
              label: '查看下周',
              primary: true,
              onPressed: () {
                Navigator.pop(ctx);
                _jumpToWeek(week + 1);
              },
            ),
        ],
      ),
    );
  }

  /// 判定并弹出周日收尾弹窗（WB_SPEC_215 第 1 节）。
  ///
  /// 判定依据是 app_settings 里持久化的「已读日期」（见 [SundayDialogGate]），
  /// 不再是页面 State 的布尔值：
  /// - 同一个周日只弹一次：点了「知道了」、点了「查看下周」、点了弹窗外区域关闭，
  ///   都算已读——已读是在弹窗弹出的那一刻写下的，不依赖任何一个按钮回调；
  /// - 当天内切设置再切回、页面重建、杀进程重进都不再弹；
  /// - 到了下一个周日，日期戳变了，重新弹一次。
  Future<void> _maybeShowSundayDialog({
    required int week,
    required int totalWeeks,
    required int todayWeek,
  }) async {
    if (_sundayDialogChecked) return;
    _sundayDialogChecked = true;
    try {
      final due = await _sundayDialogGate.shouldShow(
        displayWeek: week,
        todayWeek: todayWeek,
      );
      // 读库期间页面可能已被销毁（切走/退出），此时不弹
      if (!due || !mounted) return;
      final closed = _showSundayDialog(week, totalWeeks);
      // 弹出后立刻落库：即便用户点弹窗外关掉、或直接杀进程，也算已读
      await _sundayDialogGate.markShown();
      unawaited(closed);
    } catch (e) {
      // 读库/写库失败只打日志，绝不因为一个提示弹窗把主页搞崩
      debugPrint('周日弹窗判定失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final semesterAsync = ref.watch(currentSemesterProvider);
    if (semesterAsync.hasError && !semesterAsync.isLoading) {
      return Scaffold(
        body: EmptyState(
          icon: Icons.error_outline,
          title: '学期加载失败',
          message: '${semesterAsync.error}',
          actionLabel: '重试',
          onAction: () => ref.read(currentSemesterProvider.notifier).reload(),
        ),
      );
    }
    final semester = semesterAsync.valueOrNull;
    if (semester == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    // WB-202 第 3 项 冷启动门闩：课程 / 调课 / 作息数据未就绪时显示加载中，
    // 绝不把「加载中」渲染成「本周没有课程」空状态（根因与单测见 weekDataNotReady）
    final coursesAsync = ref.watch(coursesProvider);
    final overridesAsync = ref.watch(courseOverridesProvider);
    final slotsAsync = ref.watch(timeSlotsProvider);
    if (weekDataNotReady(coursesAsync) ||
        weekDataNotReady(overridesAsync) ||
        weekDataNotReady(slotsAsync)) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final dataError = coursesAsync.hasError
        ? coursesAsync.error
        : overridesAsync.hasError
            ? overridesAsync.error
            : slotsAsync.hasError
                ? slotsAsync.error
                : null;
    if (dataError != null &&
        !coursesAsync.isLoading &&
        !overridesAsync.isLoading &&
        !slotsAsync.isLoading) {
      return Scaffold(
        body: EmptyState(
          icon: Icons.error_outline,
          title: '课表加载失败',
          message: '$dataError',
          actionLabel: '重试',
          onAction: () {
            if (coursesAsync.hasError) {
              ref.read(coursesProvider.notifier).reload();
            }
            if (overridesAsync.hasError) {
              ref.read(courseOverridesProvider.notifier).reload();
            }
            if (slotsAsync.hasError) {
              ref.read(timeSlotsProvider.notifier).reload();
            }
          },
        ),
      );
    }
    final displayWeek = ref.watch(displayWeekProvider);
    // WB_SPEC_223：跳转条开关由 provider 持有（底部栏也要读它），本页只读。
    final jumperOpen = ref.watch(weekJumperOpenProvider);
    final todayWeek = ref.watch(todayWeekProvider);
    final ui = ref.watch(uiSettingsProvider).value ?? const UiSettings();
    // 2.1.0（WB_SPEC_212 第 2/4 节）：右上角「更多」菜单由配置驱动，
    // 设置页改完返回主页立即按新配置重建，无需重启 App
    final menuConfig =
        ref.watch(menuConfigProvider).value ?? MenuConfig.defaults();
    // 2.1.2（WB_SPEC_213 第 4 节）：右上角菜单运行时过滤掉「设置」项
    // （WB_SPEC_234 起底栏恒在，过滤永远生效，设置只从底部栏进）。
    final menuItems = homeMenuItems(menuConfig);
    // WB-202 第 3 项补充：学期就绪后才创建 PageController，初始页即当前显示周
    // （标题与网格首帧一致，不再出现「标题第 6 周、网格第 1 周」）。
    // 创建后本页生命周期内只此一个实例；dispose 里统一回收。
    _pageController ??= PageController(
      initialPage: weekViewInitialPage(displayWeek, semester.totalWeeks),
    );
    final courses = coursesAsync.value ?? [];
    final overrides = overridesAsync.value ?? [];
    final showOther = ref.watch(showOtherWeeksProvider);
    final autoCollapse = ref.watch(autoCollapseWeekendProvider);
    // 周末自适应收起也要看调课结果：某节课被单次调到周六/周日时不能收起
    final displayWeekCourses = effectiveCoursesForWeek(
      courses: courses,
      overrides: overrides,
      week: displayWeek,
    );
    final displayDays = computeDisplayDays(
      displayWeekCourses,
      displayWeek,
      showOther,
      autoCollapse,
    );
    final dates = WeekCalc.weekDatesOf(semester.startDateParsed, displayWeek);
    // 本周考试标记（1.2.0）：按日期聚合设置了考试日期的课程，表头打红点
    final examsByDay = <String, List<Course>>{};
    for (final c in courses) {
      if (c.examDate == null) continue;
      final d = DateTime.fromMillisecondsSinceEpoch(c.examDate!);
      examsByDay.putIfAbsent('${d.year}-${d.month}-${d.day}', () => []).add(c);
    }

    // 学期切换联动：semester 变化时把 PageController 跳到新学期的「本周」，
    // 并 clamp 防止旧学期残留的页码超出新学期总周数导致越界
    ref.listen(currentSemesterProvider, (prev, next) {
      final prevId = prev?.valueOrNull?.id;
      final nextSemester = next.valueOrNull;
      if (prevId == null || nextSemester == null || prevId == nextSemester.id) {
        return;
      }
      final w = ref.read(todayWeekProvider);
      final maxPage = nextSemester.totalWeeks - 1;
      final page = (w > 0 ? w - 1 : 0).clamp(0, maxPage < 0 ? 0 : maxPage);
      _pageController?.jumpToPage(page);
    });

    // 外部改周联动（1.2.0）：课程搜索 / 空闲时段页跳周时只改 displayWeekProvider，
    // 这里把 PageView 同步过去；用户自己滑动时页码已一致，监听自动空转不干预
    ref.listen(displayWeekProvider, (prev, next) {
      final pc = _pageController;
      if (pc != null && pc.hasClients && (pc.page?.round() ?? -1) != next - 1) {
        pc.jumpToPage(next - 1);
      }
    });

    // 周日收尾小弹窗（WB_SPEC_209 第 1 节；2.1.4 改为一天一次）：
    // 今天周日且正看本周时，进入主页判定一次「今天是否已读」（判定要读库，
    // 放首帧后异步跑）。是否已读记在 app_settings 的 sunday_dialog_shown_date，
    // 不再依赖页面 State——切设置再切回、页面重建都不会重弹。
    // 不影响「回到本周」悬浮按钮的显隐。
    // 时钟走 sundayDialogNow()：运行时等于 DateTime.now，测试可锁到某个周日
    final isSunday = sundayDialogNow().weekday == DateTime.sunday;
    if (isSunday && displayWeek == todayWeek && !_sundayDialogChecked) {
      final week = displayWeek;
      final total = semester.totalWeeks;
      final today = todayWeek;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(
          _maybeShowSundayDialog(
            week: week,
            totalWeeks: total,
            todayWeek: today,
          ),
        );
      });
    }

    return Scaffold(
      // WB_SPEC_242 §1 方案 A：编辑模式下课表区域背景微调为略深暖灰
      //（浅色 #F2F0EC，深色 surfaceContainer），全局「进入编辑态」氛围感。
      backgroundColor: _editMode
          ? (Theme.of(context).brightness == Brightness.dark
              ? Theme.of(context).colorScheme.surfaceContainer
              : const Color(0xFFF2F0EC))
          : null,
      appBar: AppBar(
        // 恒色（1.2.2）：默认 AppBar 在内容滚动/回弹时会自动切换表面着色，
        // 下拉瞬间顶部发白（用户实测对比图）。钉死背景色并关掉自动着色。
        backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        // 周数标题靠左上角（用户要求）；主页是根页面，显式关掉系统自动
        // 生成的返回箭头（首次使用经导入流程进入时曾出现无用返回按钮）
        automaticallyImplyLeading: false,
        centerTitle: false,
        // WB_SPEC_240 §3：进编辑模式后 AppBar 标题区换成「✏️ 编辑模式」胶囊，
        // 不再显示「第 X 周」；退出编辑模式后标题恢复「第 X 周」。
        title: _editMode
            ? const EditModeTitlePill()
            : Builder(
          builder: (context) {
            // WB_SPEC_221：展开态聚焦框——主题色 1.5dp 描边＋极淡同色底。
            // 收起态边框同样占 1.5 宽、颜色透明，切换时宽高不变、不抖动。
            final cs = Theme.of(context).colorScheme;
                  final isDark =
                      Theme.of(context).brightness == Brightness.dark;
            final radius = BorderRadius.circular(AppRadii.chip);
            final borderColor = jumperOpen
                ? cs.primary.withValues(alpha: isDark ? 0.85 : 0.75)
                : Colors.transparent;
            final bgColor = jumperOpen
                ? cs.primary.withValues(alpha: isDark ? 0.16 : 0.10)
                : Colors.transparent;
            final contentColor = jumperOpen ? cs.primary : cs.onSurface;
            // WB_SPEC_223：标题文案抽成变量，Semantics label 与显示共用同一份。
            final titleText = ui.showWeekParity
                ? WeekCalc.weekTitle(displayWeek)
                : '第 $displayWeek 周';
            return Semantics(
              button: true,
              expanded: jumperOpen,
              label: '$titleText，点击${jumperOpen ? '收起' : '选择'}周次',
              child: InkWell(
                // WB_SPEC_235 §7：标题（周跳转条）点击 = 轻点档
                onTap: () {
                  AppHaptics.tap();
                        ref
                            .read(weekJumperOpenProvider.notifier)
                            .setOpen(!jumperOpen);
                },
                enableFeedback: false,
                borderRadius: radius,
                splashColor: cs.primary.withValues(alpha: 0.12),
                highlightColor: cs.primary.withValues(alpha: 0.06),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                  decoration: BoxDecoration(
                    color: bgColor,
                    borderRadius: radius,
                    border: Border.all(color: borderColor, width: 1.5),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // WB_SPEC_209 第 4 节：左上角只显示周数，删掉日期范围行
                          AnimatedDefaultTextStyle(
                            duration: const Duration(milliseconds: 180),
                            curve: Curves.easeOutCubic,
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.bold,
                              color: contentColor,
                            ),
                            child: Text(titleText),
                          ),
                        ],
                      ),
                      Icon(
                              jumperOpen
                                  ? Icons.expand_less
                                  : Icons.expand_more,
                        // 展开态箭头跟框同色；收起态不显式设色，保持原默认。
                        color: jumperOpen ? cs.primary : null,
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
        actions: [
          // 编辑模式开关（右上角）：防误触——不开时点空白不新建、长按不出菜单
          // WB_SPEC_223：跳转条展开时这一下只收起，不切换编辑模式。
          if (_editMode)
            TextButton.icon(
              key: const ValueKey<String>('edit_mode_done_btn'),
              // WB_SPEC_235 跟进：编辑模式「完成」= 轻点档
              style: TextButton.styleFrom(enableFeedback: false),
              onPressed: () {
                if (_guardJumper()) return;
                AppHaptics.tap();
                // WB_SPEC_242 §1：退出编辑模式时飘窗一并复位。
                setState(() {
                  _editMode = false;
                  _showEditModeToast = false;
                });
              },
              icon: const Icon(Icons.check, size: 18),
              label: const Text('完成'),
            )
          else
            IconButton(
              key: const ValueKey<String>('edit_mode_entry_btn'),
              tooltip: '编辑模式（开启后可添加或修改课程）',
              icon: const Icon(Icons.edit_outlined),
              onPressed: () {
                if (_guardJumper()) return;
                // WB_SPEC_235 §7：存量 lightImpact 改走统一门控（轻点档）
                AppHaptics.tap();
                // WB_SPEC_242 §1：进编辑模式时挂载悬浮胶囊飘窗（3 秒
                // 自动淡出或点 × 关闭），不再弹 SnackBar。
                setState(() {
                  _editMode = true;
                  _showEditModeToast = true;
                });
              },
            ),
          // 「新建」入口（WB_SPEC_256 §3.1）：改为 PopupMenuButton + tooltip，
          // 与相邻 ⋮ 菜单统一形态；跳转条展开时仍只负责收起。
          if (jumperOpen)
            IconButton(
              // WB_SPEC_256 复审优化：跳转条展开时 + 号只收起跳转条，
              // tooltip 改为「收起」，避免误导（原「新建或导入」名不副实）。
              tooltip: '收起',
              icon: const Icon(Icons.add_outlined),
              onPressed: () {
                AppHaptics.tap();
                _closeJumper();
              },
            )
          else
            _buildCreateMenu(context),
          // 「更多」菜单（2.1.0 WB_SPEC_212 第 2/4 节；2.1.2 WB_SPEC_213 第 4 节）：
          // 按菜单配置动态生成，可见项在前、固定「设置」殿后但永远被过滤；
          // 五项工具全关时去重后为空，触发「更多工具」兜底——弹菜单列全部五项
          // 工具，不出现空菜单（WB_SPEC_234 起底栏恒在，已无齿轮直进设置的分支）。
          // WB_SPEC_223：PopupMenuButton 没有 onPressed 可守卫，展开时改渲染
          // 一个同图标的普通按钮（只收起）；收起时照常渲染菜单。
          if (jumperOpen)
            IconButton(
              tooltip: '更多',
              icon: const Icon(Icons.more_vert),
              // WB_SPEC_235 §7：展开态这一下只是收起跳转条，仍给轻点反馈
              onPressed: () {
                AppHaptics.tap();
                _closeJumper();
              },
            )
          else
            _buildMoreMenu(
              context,
              menuItems.isEmpty ? kCustomMenuItems : menuItems,
            ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: [
          // 当前/下一节课状态条（1.2.0；C17 拆为独立有状态子组件）：
          // 仅局部每 30 秒刷新自身；关闭「上课播报」时不挂载、不启动定时器。
          // WB_SPEC_223：横幅在跳转条上方，点按层盖不到，回调里守卫。
          if (ui.showClassBroadcast)
            _ClassFocusBar(
              semester: semester,
              courses: courses,
              timeSlots: slotsAsync.value ?? const [],
              overrides: overrides,
              onDayRollover: () => _checkDayRollover(),
              onTap: () {
                if (_guardJumper()) return;
                // WB_SPEC_235 §7：点状态条回本周 = 轻点档
                AppHaptics.tap();
                _goToday();
              },
            ),
          // 更新提示横幅（1.2.4）：有新版且这个版本没被关过
          if (_channel != null &&
              _currentCode > 0 &&
              hasNewerVersion(_channel!, _currentCode) &&
              _dismissedCode < _channel!.latest!.versionCode)
            _ChannelBanner(
              icon: Icons.system_update_outlined,
              text: '有新版本 ${_channel!.latest!.versionName} 可用',
              actionLabel: '去看看',
              onAction: () {
                if (_guardJumper()) return;
                Navigator.pushNamed(context, '/about');
              },
              onClose: () async {
                if (_guardJumper()) return;
                final code = _channel!.latest!.versionCode;
                await ChannelService.dismissVersion(code);
                if (mounted) setState(() => _dismissedCode = code);
              },
            ),
          // 公告横幅（1.2.4）：最新一条未读普通公告
          if (_bannerAnnouncement != null)
            _ChannelBanner(
              icon: Icons.campaign_outlined,
              text: '公告：${_bannerAnnouncement!.title}',
              actionLabel: '查看',
              onAction: () async {
                if (_guardJumper()) return;
                await Navigator.pushNamed(context, '/announcements');
                final seen = await ChannelService.seenIds();
                if (mounted) setState(() => _seenAnn = seen);
              },
              onClose: () async {
                if (_guardJumper()) return;
                final id = _bannerAnnouncement!.id;
                await ChannelService.dismiss(id);
                if (mounted) setState(() => _dismissedAnn.add(id));
              },
            ),
          // 周次快速跳转条
          // WB_SPEC_223：收起动画加 alignment topCenter（默认 center 会让内容
          // 往中间挤）＋ easeOutCubic；收起态占位用宽无限高 0（只做纯高度动画，
          // 宽度不再从屏宽缩到 0）。这两项是新增，不是「保留」——旧代码里都没有。
          AnimatedSize(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: jumperOpen
                ? _WeekJumper(
                    totalWeeks: semester.totalWeeks,
                    currentWeek: displayWeek,
                    todayWeek: todayWeek,
                    onTap: (w) {
                      // §7：选周后跳转条保持展开，选中周色块自动跟随当前周
                      _jumpToWeek(w);
                    },
                  )
                : const SizedBox(width: double.infinity, height: 0),
          ),
          // 跳转条以下区域（WB_SPEC_223 重组）：表头＋分割线＋网格收进同一个
          // Expanded 的 Stack 里，点按层才能一次盖住它们；重组前后网格高度
          // 一致（先扣表头＋分割线再把剩余分给网格，与原来 Column 里同口径）。
          Expanded(
            child: NotificationListener<ScrollStartNotification>(
              // 滚动收起：只认用户手指拖动（dragDetails != null），程序化
              // jumpToPage 的通知 dragDetails 为 null，不会误触发。
              // 返回 false 不打断滚动；用 ScrollStart 而不用 ScrollUpdate——
              // 拖动开始即触发，不用等位移攒到阈值。
              onNotification: (notification) {
                if (jumperOpen && notification.dragDetails != null) {
                  _closeJumper();
                }
                return false;
              },
              child: Stack(
                children: [
                  Column(
                    children: [
                      // 表头（列数由 displayDays 驱动）
                      _HeaderRow(
                        dates: dates,
                        displayDays: displayDays,
                        timeAxisWidth: _timeAxisWidth,
                        today: DateTime.now(),
                        examsByDay: examsByDay,
                        onDayTap: (date, dayCourses) =>
                            _showDayExams(context, date, dayCourses),
                      ),
                      const Divider(height: 1),
                      // 网格区
                      Expanded(
                        child: _GridArea(
                          pageController: _pageController!,
                          displayWeek: displayWeek,
                          displayDays: displayDays,
                          timeAxisWidth: _timeAxisWidth,
                          editMode: _editMode,
                          highlightActive: _highlightActive,
                          onHighlightChanged: _onHighlightChanged,
                          scrollLocked: _gridScrollLocked,
                          contentLocked: jumperOpen,
                          onScrollLockChanged: (locked) =>
                              setState(() => _gridScrollLocked = locked),
                          onWeekChanged: (page) => ref
                              .read(displayWeekProvider.notifier)
                              .setWeek(page + 1),
                        ),
                      ),
                    ],
                  ),
                  // 「回到本周」竖条悬浮按钮（WB_SPEC_209 第 2 节；C11）：
                  // 未开学（todayWeek <= 0）时隐藏；其余情况与钳制后的本周页码比对
                  if (todayWeek > 0 &&
                      displayWeek !=
                          WeekCalc.clampForPage(todayWeek, semester.totalWeeks))
                    Align(
                      alignment: Alignment.centerRight,
                      child: _BackToWeekRail(onTap: _goToday),
                    ),
                  // 透明点按层（WB_SPEC_223 主机制）：只在展开时存在。
                  // 必须放最后（Stack 里最后＝画在最上＝命中顺序最先），
                  // 抬手事件先到它，底下的课程点按／表头点按／回到本周一律被拒。
                  // 只能用 translucent——opaque 会截断命中测试，底下滚动体
                  // 的拖动识别器进不了竞技场，第一把滚动就被吞；
                  // translucent 让拖动照常参与，超 slop 后拖动赢、滚动继续。
                  if (jumperOpen)
                    Positioned.fill(
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onTap: _closeJumper,
                        child: const SizedBox.expand(),
                      ),
                    ),
                  // WB_SPEC_242 §1：编辑模式悬浮胶囊飘窗，叠在课表之上，
                  // 不参与布局（课表高度不变）。进编辑模式时滑入，3 秒后
                  // 自动淡出或点 × 关闭；放最后，画在最上层。
                  if (_editMode && _showEditModeToast)
                    Positioned(
                      top: 8,
                      left: 16,
                      right: 16,
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: EditModeToast(
                          onDismiss: () {
                            if (!mounted) return;
                            setState(() => _showEditModeToast = false);
                          },
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 通道横幅（1.2.4）：更新提示与公告共用的细横幅（图标+文案+动作+关闭）
class _ChannelBanner extends StatelessWidget {
  const _ChannelBanner({
    required this.icon,
    required this.text,
    required this.actionLabel,
    required this.onAction,
    required this.onClose,
  });

  final IconData icon;
  final String text;
  final String actionLabel;
  final VoidCallback onAction;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      color: scheme.tertiaryContainer,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        children: [
          Icon(icon, size: 18, color: scheme.onTertiaryContainer),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 13, color: scheme.onTertiaryContainer),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          TextButton(
            style: TextButton.styleFrom(enableFeedback: false),
            onPressed: () {
              AppHaptics.tap();
              onAction();
            },
            child: Text(actionLabel),
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 16),
            tooltip: '关闭',
            // WB_SPEC_235 §7：关闭横幅 = 轻点档
            onPressed: () {
              AppHaptics.tap();
              onClose();
            },
          ),
        ],
      ),
    );
  }
}

/// 「回到本周」竖条悬浮按钮（WB_SPEC_209 第 2 节）：
/// 非本周视图时贴主页右侧边缘中间，竖排文字 + 日历图标，宽约 30、
/// 圆角只在左侧；回到本周后（本周视图）不渲染，自动隐藏。
class _BackToWeekRail extends StatelessWidget {
  const _BackToWeekRail({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.secondaryContainer,
      // 圆角只在左侧（贴屏幕右缘，右侧不圆角）
      borderRadius: BorderRadius.only(
        topLeft: Radius.circular(AppRadii.card),
        bottomLeft: Radius.circular(AppRadii.card),
      ),
      elevation: 2,
      child: InkWell(
        // WB_SPEC_235 跟进：「回到本周」竖条 = 轻点档
        // WB_SPEC_261 §5：与父级 Material 同款左侧圆角，按压高亮与水波纹
        // 按竖条形状裁剪，不再是铺满竖条的直角矩形。
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(AppRadii.card),
          bottomLeft: Radius.circular(AppRadii.card),
        ),
        onTap: () {
          AppHaptics.tap();
          onTap();
        },
        enableFeedback: false,
        child: SizedBox(
          width: 30,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final ch in '回到本周'.split(''))
                  Text(
                    ch,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.2,
                      color: scheme.onSecondaryContainer,
                    ),
                  ),
                const SizedBox(height: 6),
                Icon(
                  Icons.event_available,
                  size: 18,
                  color: scheme.onSecondaryContainer,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 表头行：月份列 + 日期列（列数由 displayDays 驱动）
class _HeaderRow extends StatelessWidget {
  const _HeaderRow({
    required this.dates,
    required this.displayDays,
    required this.timeAxisWidth,
    required this.today,
    required this.examsByDay,
    required this.onDayTap,
  });

  final List<DateTime> dates;
  final List<int> displayDays;
  final double timeAxisWidth;
  final DateTime today;

  /// 考试标记：'年-月-日' → 当天有考试的课程（1.2.0）
  final Map<String, List<Course>> examsByDay;

  /// 点某天表头（当天有考试时才触发）
  final void Function(DateTime date, List<Course> courses) onDayTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      height: kGridHeaderHeight,
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        border: Border(
          bottom: BorderSide(color: colorScheme.outlineVariant, width: 0.5),
        ),
      ),
      child: Row(
        children: [
          // 月份列
          SizedBox(
            width: timeAxisWidth,
            child: Center(
              child: Text(
                '${dates.first.month}月',
                style: TextStyle(fontSize: 11, color: colorScheme.outline),
              ),
            ),
          ),
          // 日期列
          Expanded(
            child: Row(
              children: [
                for (final d in displayDays)
                  Expanded(
                    child: _DayCell(
                      date: dates[d - 1],
                      isToday: _isSameDay(dates[d - 1], today),
                      examCourses:
                          examsByDay['${dates[d - 1].year}-${dates[d - 1].month}-${dates[d - 1].day}'],
                      onTap: (dayCourses) => onDayTap(dates[d - 1], dayCourses),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;
}

class _DayCell extends StatelessWidget {
  const _DayCell({
    required this.date,
    required this.isToday,
    this.examCourses,
    this.onTap,
  });

  final DateTime date;
  final bool isToday;

  /// 当天的考试课程（为空/ null 表示当天没考试，不打红点）
  final List<Course>? examCourses;

  /// 点击回调（仅当天有考试时传入有意义）
  final void Function(List<Course> courses)? onTap;

  static const _weekNames = ['一', '二', '三', '四', '五', '六', '日'];

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final hasExam = examCourses != null && examCourses!.isNotEmpty;
    // 方案 B（独立软磁贴）：每天一格独立小卡；今天整卡实心主题色反白，
    // 其余天浅底。日期不再套实心圆豆，直接写在卡上。
    final tile = Container(
      margin: const EdgeInsets.symmetric(horizontal: 2, vertical: 3),
      decoration: BoxDecoration(
        color: isToday
            ? colorScheme.primary
            : colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(AppRadii.chip),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            // 表头只显示一~日，不带「周」字（用户要求）
            _weekNames[date.weekday - 1],
            style: TextStyle(
              fontSize: 10,
              color: isToday ? colorScheme.onPrimary : colorScheme.outline,
            ),
          ),
          const SizedBox(height: 2),
          Stack(
            clipBehavior: Clip.none,
            children: [
              Text(
                '${date.day}',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: isToday ? FontWeight.bold : FontWeight.normal,
                  color: isToday
                      ? colorScheme.onPrimary
                      : colorScheme.onSurfaceVariant,
                ),
              ),
              // 考试红点（1.2.0）：贴在日期右上角，不占表头高度
              if (hasExam)
                Positioned(
                  right: -2,
                  top: -2,
                  child: Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: colorScheme.error,
                      shape: BoxShape.circle,
                      border: Border.all(color: colorScheme.surface, width: 1),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
    if (!hasExam || onTap == null) return tile;
    return InkWell(
      onTap: () => onTap!(examCourses!),
      borderRadius: BorderRadius.circular(AppRadii.chip),
      child: tile,
    );
  }
}

/// 周次快速跳转条
class _WeekJumper extends StatelessWidget {
  const _WeekJumper({
    required this.totalWeeks,
    required this.currentWeek,
    required this.todayWeek,
    required this.onTap,
  });

  final int totalWeeks;
  final int currentWeek;
  final int todayWeek;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        border: Border(
          bottom: BorderSide(color: colorScheme.outlineVariant, width: 0.5),
        ),
      ),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (var w = 1; w <= totalWeeks; w++)
            Semantics(
              button: true,
              selected: w == currentWeek,
              label: '第 $w 周${w == todayWeek ? '，本周' : ''}',
              child: Material(
                color: w == currentWeek
                    ? colorScheme.primary
                    : (w == todayWeek
                        ? colorScheme.primaryContainer
                        : colorScheme.surfaceContainerHighest),
                borderRadius: BorderRadius.circular(AppRadii.chip),
                child: InkWell(
                  enableFeedback: false,
                  borderRadius: BorderRadius.circular(AppRadii.chip),
                  onTap: () {
                    AppHaptics.tap();
                    onTap(w);
                  },
                  child: SizedBox(
                    width: 44,
                    height: 36,
                    child: Center(
                      child: Text(
                        '$w',
                        style: TextStyle(
                          fontSize: 12,
                          color: w == currentWeek
                              ? colorScheme.onPrimary
                              : colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 网格区：左侧时间轴 + PageView 承载每周网格
///
/// 1.1.1 布局变更：行高不再按屏均分，改用「界面设置」的固定格子高度（px）；
/// 总高超过可视区时整块（时间轴 + 网格）可纵向滚动，两者共用同一滚动体
/// 保证分隔带两侧严格对齐。高亮拖动建课期间经 [scrollLocked] 锁住纵向滚动。
/// 左右滑切周降灵敏（两层）：手势触发距离（touchSlop）30  管「拖动何时开始」；
/// 翻页结算由 DeliberatePagePhysics 管「松手后翻不翻页」——框架默认物理在
/// 松手速度超过约 7px/s 时就把目标页偏半页，是 1.1.1 只调 touchSlop 没治好的根因。
class _GridArea extends ConsumerWidget {
  const _GridArea({
    required this.pageController,
    required this.displayWeek,
    required this.displayDays,
    required this.timeAxisWidth,
    required this.onWeekChanged,
    required this.editMode,
    required this.highlightActive,
    required this.onHighlightChanged,
    required this.scrollLocked,
    required this.onScrollLockChanged,
    required this.contentLocked,
  });

  final PageController pageController;
  final int displayWeek;
  final List<int> displayDays;
  final double timeAxisWidth;
  final ValueChanged<int> onWeekChanged;
  final bool editMode;
  final bool highlightActive;
  final ValueChanged<bool> onHighlightChanged;
  final bool scrollLocked;
  final ValueChanged<bool> onScrollLockChanged;

  /// WB_SPEC_223：跳转条展开时锁住网格内容的手势（点按＋长按）。
  /// 点按层拦不住长按（长按识别器在约 500ms 超时时就赢得竞技场，
  /// 比点按层的抬手裁决早）——展开时在空白格长按会照常起高亮、
  /// 在课程卡片长按会照常弹菜单，所以这里要整层锁死。
  /// 只包 _WeekGrid，不包 SingleChildScrollView／PageView 本身
  /// （它俩是 _WeekGrid 的祖先，不受影响）——滚动照常。
  final bool contentLocked;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final semester = ref.watch(currentSemesterProvider).value;
    final slots = ref.watch(timeSlotsProvider).value ?? [];
    if (semester == null || slots.isEmpty) return const SizedBox.shrink();
    // WB_SPEC_270 §2.1：行数按当前学期所有课程的最晚结束节次收起尾部空行
    final sectionCount = TimeSlotsChecker.effectiveSectionCount(
      slots: slots,
      courses: ref.watch(coursesProvider).value ?? const [],
    );
    final ui = ref.watch(uiSettingsProvider).value ?? const UiSettings();
    // 分隔带位置由「作息分段设置」驱动；provider 未加载完成时回退默认值（午间 5 / 晚间 9）
    // 今天列高亮：正在看的就是本周且今天在显示列里时才算（开关 1.2.6）
    final nowDate = DateTime.now();
    final thisWeekNo = WeekCalc.currentWeek(semester.startDateParsed, nowDate);
    final highlightDay =
        (ui.highlightTodayColumn &&
            displayWeek == thisWeekNo &&
            displayDays.contains(nowDate.weekday))
        ? nowDate.weekday
        : null;
    final seg = ref.watch(segmentSettingsProvider).value;
    final bandSettings =
        ref.watch(bandSettingsProvider).value ?? const BandSettings();
    // 生效的分隔带（WB_SPEC_209 第 6 节）：位置来自分段设置，显隐与标注时间
    // 来自休息时段设置，与导出图共用 computeActiveBands 同一份口径。
    final activeBands = computeActiveBands(
      lunchAfter: seg?.lunchAfterSection ?? 5,
      dinnerAfter: seg?.dinnerAfterSection ?? 9,
      sectionCount: sectionCount,
      settings: bandSettings,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final columnCount = displayDays.length;
        final cellWidth =
            (constraints.maxWidth - timeAxisWidth - 1) / columnCount;
        // 底部安全留白（WB_SPEC_213 网格处理；2.1.5 按栏高分档）：
        // 只加在滚动视图底部，不改外框高度、不改外层 Column/Expanded 约束、
        // 不因读取底部栏状态导致课表组件 Key 变化或 ScrollController 重建。
        // 口径统一在 ui/bottom_bar_metrics.dart：栏高 48（栏体实测高度）另加
        // 底部安全区——既不会让内容被栏遮住，也不会留白过大
        // （WB_SPEC_216 第 2 节：滚动到底最后一节必须完整露出）。
        final bottomInset = bottomBarGridBottomPadding(
          MediaQuery.paddingOf(context).bottom,
        );
        // 行高：默认用界面设置的固定格子高度；开启「自适应一屏」（B1）时
        // 按可用高度均分——先扣掉底部留白与分隔带高度再均分，整表恰好一屏。
        // 2.1.7 同版本修复：以前按整高均分、再在滚动视图底部加留白，总高
        // 超出视口约 64px，最后一行总要滚一下才看得到（用户反馈「不能一次
        // 性显示完整课表」）。
        var rowHeight = ui.cellHeight;
        if (ui.autoFitHeight && constraints.maxHeight.isFinite) {
          final fit =
              (constraints.maxHeight -
                      bottomInset -
                      activeBands.length * kBandHeight) /
                  sectionCount;
          rowHeight = fit < 24 ? 24 : fit;
        }
        final totalHeight =
            sectionCount * rowHeight + activeBands.length * kBandHeight;
        // 内容不足一屏时按「可视高 - 底部留白」撑满（格子保持设定高度，空白留在底部）。
        // 2.1.7 同版本修复：以前按可视高整高撑满，滚动视图底部再加留白，总高
        // 超出视口恰好一个留白（开栏 64px）——即使整表本已一屏，仍多出 64px
        // 幽灵滚动，最后一行总要滚一下才看得到。撑满口径改成
        // maxHeight - bottomInset 后，总高 + 留白 == 视口高，不再多滚。
        final contentHeight = totalHeight < constraints.maxHeight - bottomInset
                ? constraints.maxHeight - bottomInset
                : totalHeight;
        return MediaQuery(
          // 降灵敏：子树手势触发距离 18 → 30，静置手指不再拖动课表
          data: MediaQuery.of(context).copyWith(
            gestureSettings: const DeviceGestureSettings(touchSlop: 30),
          ),
          child: SingleChildScrollView(
            // WB_SPEC_209 第 5 节：编辑模式同样锁死纵向滚动，退出后恢复；
            // 长按空白拖动扩展节次期间仍由 scrollLocked 锁定，二者取并集
            physics: (scrollLocked || editMode)
                ? const NeverScrollableScrollPhysics()
                : const ClampingScrollPhysics(),
            padding: EdgeInsets.only(bottom: bottomInset),
            child: SizedBox(
              height: contentHeight,
              child: Stack(
                children: [
                  // 分隔带已不在这里画：旧实现在 PageView 外层 Stack 画单条通栏，
                  // 滑屏切周时带子静止不动、与网格脱节（Argon 方案 Q5）。
                  // 现在带子画在 PageView 每一页内部（见 _WeekGrid），随页一起滑动；
                  // 时间轴侧只留同色底 + 名称占位（见 _TimeAxis）。
                  // 中层：全宽横线（1.2.3 统一绘制，见 _FullWidthLinesPainter；
                  // 1.2.5 起受「显示网格线」开关控制；F35：编辑模式下与 _GridLines
                  // 同步临时开启横线并加深一档，避免编辑态只见竖线不见横线）
                  if (ui.showGridLines || editMode)
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      height: totalHeight,
                      child: IgnorePointer(
                        child: CustomPaint(
                          painter: _FullWidthLinesPainter(
                            rowHeight: rowHeight,
                            sectionCount: sectionCount,
                            activeBands: activeBands,
                            color: editMode
                                ? Theme.of(context)
                                    .colorScheme
                                    .outline
                                    .withValues(alpha: 0.28)
                                : Theme.of(context)
                                    .colorScheme
                                    .outlineVariant,
                          ),
                        ),
                      ),
                    ),
                  // 最上层：时间轴 + 课表
                  Row(
                    children: [
                      // 左侧时间轴（与网格共用行高 + 分隔带占位，随网格一起滚动）
                      _TimeAxis(
                        // 与网格同行数：时间轴只画到有效节次（行数收起时轴也收起）
                        slots: slots.take(sectionCount).toList(),
                        width: timeAxisWidth,
                        rowHeight: rowHeight,
                        activeBands: activeBands,
                        showTime: ui.axisShowTime,
                      ),
                      const VerticalDivider(width: 1),
                      // 右侧周网格（可左右滑动）
                      Expanded(
                        child: PageView.builder(
                          controller: pageController,
                          // 翻页判定（1.2.1）：默认物理在松手速度 >约7px/s 时就翻页，
                          // 改用明确滑动才翻周的自定义物理（见 deliberate_page_physics）
                          // WB_SPEC_209 第 5 节：编辑模式锁左右滑切周，退出后恢复
                          // §8：长按加号高亮活跃时同样锁死横向滑切周
                          physics: (editMode || highlightActive)
                              ? const NeverScrollableScrollPhysics()
                              : const DeliberatePagePhysics(),
                          onPageChanged: (page) {
                            // 切周成功的轻触感反馈（WB_SPEC_235 §7：改走门控）
                            AppHaptics.tap();
                            onWeekChanged(page);
                          },
                          itemCount: semester.totalWeeks,
                          itemBuilder: (context, index) {
                            final week = index + 1;
                            return IgnorePointer(
                              ignoring: contentLocked,
                              child: _WeekGrid(
                                key: ValueKey(week),
                                week: week,
                                sectionCount: sectionCount,
                                displayDays: displayDays,
                                cellWidth: cellWidth,
                                rowHeight: rowHeight,
                                activeBands: activeBands,
                                editMode: editMode,
                                highlightActive: highlightActive,
                                onHighlightChanged: onHighlightChanged,
                                onScrollLockChanged: onScrollLockChanged,
                                highlightDay: week == thisWeekNo
                                    ? highlightDay
                                    : null,
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 单条通栏分隔带（1.2.2）：时间轴外（axisWidth > 0，如导出图）左侧时间轴段
/// 写名称，右侧居中显示名称 + 时间段；页内（axisWidth == 0）只留同色底，
/// 名称由固定时间轴占位画（复查 Bug 5，去重影）。整行同一个容器绘制，
/// 与网格/时间轴之间不存在接缝。
class _FullBand extends StatelessWidget {
  const _FullBand({required this.band, required this.axisWidth});

  final GridBand band;
  final double axisWidth;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = scheme.surfaceContainerHighest.withValues(alpha: 0.6);
    // 页内带子（axisWidth == 0）只留同色底，不画任何文字（复查 Bug 5）：
    // 名称已由固定时间轴占位画，再在每页里画一份居中「午间 12:00–14:00」，
    // 切周滑到中途会出现双份重影。时间轴外（axisWidth > 0，如导出图）
    // 仍画时间轴段名称 + 居中名称与时间段。
    // WB_SPEC_285：分隔带做圆角并左右留缝，与节次格/课程卡的圆角语言
    // 一致（此前通栏直角贴边，与全屏圆角格格不入）。
    final decoration = BoxDecoration(
      color: bg,
      borderRadius: BorderRadius.circular(AppRadii.chip),
    );
    if (axisWidth == 0) {
      return Container(
        height: kBandHeight,
        margin: const EdgeInsets.symmetric(horizontal: 3),
        decoration: decoration,
      );
    }
    final divider = scheme.outlineVariant.withValues(alpha: 0.6);
    return Container(
      height: kBandHeight,
      margin: const EdgeInsets.symmetric(horizontal: 3),
      decoration: decoration,
      child: Row(
        children: [
          SizedBox(
            width: axisWidth,
            child: Center(
              child: Text(
                band.label,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  color: scheme.outline.withValues(alpha: 0.9),
                ),
              ),
            ),
          ),
          Container(width: 1, color: divider),
          Expanded(
            child: Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    band.label,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: scheme.outline.withValues(alpha: 0.8),
                      letterSpacing: 4,
                    ),
                  ),
                  if (band.interval.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Text(
                      band.interval,
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.outline.withValues(alpha: 0.8),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 左侧时间轴：节次号 + 起止时间（固定高度，与右侧网格严格对齐）
/// 时间轴三行（节次号 12sp + 起 8sp + 止 8sp，行高 lineFactor）的显示阈值。
/// 每行文字高 = 字号 × 行高，另加磁贴上下各 1px 边距（共 2px）；阈值 = 文字
/// 总高 + 2，与三处 TextStyle 的 height 一致——公式里乘的是字号之和，等于
/// 逐项相乘之和，不是漏乘（2.14.2 复审 Bug 8 核实：公式本身没错，抽出来供
/// 测试直接断言边界）。
@visibleForTesting
bool timeAxisShowsStart(double rowHeight, {double lineFactor = 1.15}) =>
    rowHeight >= (12 + 8) * lineFactor + 2;

/// 同上，三行全显的阈值。
@visibleForTesting
bool timeAxisShowsEnd(double rowHeight, {double lineFactor = 1.15}) =>
    rowHeight >= (12 + 8 + 8) * lineFactor + 2;

class _TimeAxis extends StatelessWidget {
  const _TimeAxis({
    required this.slots,
    required this.width,
    required this.rowHeight,
    required this.activeBands,
    required this.showTime,
  });

  final List<dynamic> slots;
  final double width;
  final double rowHeight;
  final List<GridBand> activeBands;

  /// 是否显示每节起止时间（界面设置）；关时只显示节次数字
  final bool showTime;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    // 2.14.1 修：时间轴三行（节次号＋起＋止）之前跟随主题 bodyMedium 行高
    // （1.4），13 节时 autoFit 行高约 39.3dp，止时间阈值 41.2dp 够不着，左侧
    // 只显示开始时间。时间轴三行改固定紧行高 1.15（数字与冒号无下行字母，
    // 挤一点不糊），三行共 34.2dp，39.3dp 的行也放得下；行高再矮时逐级降级。
    // 节次号单行约 17px，行高下限 24 恒放得下。
    const lineFactor = 1.15;
    final showStart = showTime && timeAxisShowsStart(
      rowHeight,
      lineFactor: lineFactor,
    );
    final showEnd = showTime && timeAxisShowsEnd(
      rowHeight,
      lineFactor: lineFactor,
    );
    return SizedBox(
      width: width,
      child: Column(
        children: [
          for (var i = 0; i < slots.length; i++) ...[
            SizedBox(
              height: rowHeight,
              // 方案 B（独立软磁贴）：每节一个 9dp 圆角磁贴；上下各留 1px，
              // 总高仍是 rowHeight，网格对齐不变。
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerHighest.withValues(
                    alpha: 0.45,
                  ),
                  // WB_SPEC_230 第 7 节 d：9→10 收进 token（1px 之差，视觉无感）
                  borderRadius: BorderRadius.circular(AppRadii.chip),
                ),
                alignment: Alignment.center,
                // 底边横线由全宽线网层统一绘制（1.2.3），单元格不再自带边框
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      '${slots[i].section}',
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.15,
                        fontWeight: FontWeight.w600,
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (showStart) ...[
                      Text(
                        slots[i].startTime,
                        style: TextStyle(
                          fontSize: 8,
                          height: 1.15,
                          color: colorScheme.outline,
                        ),
                      ),
                      if (showEnd)
                        Text(
                          slots[i].endTime,
                          style: TextStyle(
                            fontSize: 8,
                            height: 1.15,
                            color: colorScheme.outline,
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ),
            // 分隔带占位（高度与网格一致即可）：带子本体在 PageView 每一页内
            // 随页滑动（Argon 方案 Q5），时间轴侧只留同色底 + 名称，不随页动。
            for (final b in activeBands)
              if (b.after == slots[i].section)
                Container(
                  height: kBandHeight,
                  margin: const EdgeInsets.symmetric(horizontal: 3),
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerHighest.withValues(
                      alpha: 0.6,
                    ),
                    borderRadius: BorderRadius.circular(AppRadii.chip),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    b.label,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: colorScheme.outline.withValues(alpha: 0.9),
                    ),
                  ),
                ),
          ],
        ],
      ),
    );
  }
}

/// 某一周的网格：N 列 × M 节次，课程按三态布局段绝对定位
///
/// 1.1.1 新增「长按空白格高亮建课」：未点铅笔时（编辑模式亦可）长按空白格，
/// 该格高亮并出现加号；保持长按上下拖动可按整节扩展/收缩节次（吸附节次、
/// 遇已有课程止步）；松手后高亮保留，再单击高亮区进新建页（预填起止节次），
/// 单击别处取消高亮。高亮状态保存在本页 State 里；高亮活跃时 PageView
/// 横向滑动被锁死（§8，见 onHighlightChanged），滑走已不可能，确认/取消后恢复。
class _WeekGrid extends ConsumerStatefulWidget {
  const _WeekGrid({
    super.key,
    required this.week,
    required this.sectionCount,
    required this.displayDays,
    required this.cellWidth,
    required this.rowHeight,
    required this.activeBands,
    required this.editMode,
    required this.highlightActive,
    required this.onHighlightChanged,
    required this.onScrollLockChanged,
    required this.highlightDay,
  });

  final int week;
  final int sectionCount;
  final List<int> displayDays;
  final double cellWidth;
  final double rowHeight;
  final List<GridBand> activeBands;
  final bool editMode;
  final bool highlightActive;
  final ValueChanged<bool> onHighlightChanged;
  final ValueChanged<bool> onScrollLockChanged;

  /// 今天所在的星期列（B2 整列淡色高亮）；非本周或今天不在显示列时为 null
  final int? highlightDay;

  @override
  ConsumerState<_WeekGrid> createState() => _WeekGridState();
}

class _WeekGridState extends ConsumerState<_WeekGrid> {
  /// 长按高亮选区（星期 + 起止节次）；为空表示无高亮
  ({int day, int start, int end})? _highlight;

  /// 长按起始节次（拖动扩展以它为锚点上下伸缩）
  int? _anchorRow;

  @override
  void didUpdateWidget(covariant _WeekGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    // F36③：父级程序化切周复位 highlightActive=false 时，同步清空子页残留高亮，
    // 防止切回该周时高亮框仍绘制但 PageView 已解锁造成状态失步。
    if (oldWidget.highlightActive &&
        !widget.highlightActive &&
        _highlight != null) {
      _highlight = null;
      _anchorRow = null;
      _dragAccumDy = 0;
    }
  }

  @override
  void dispose() {
    // §8：防死锁复位——若当前页在 dispose 时仍带有未确认的长按高亮，
    // 必须通知页面将 _highlightActive 复位为 false，避免 PageView 永久死锁。
    if (_highlight != null) {
      widget.onHighlightChanged(false);
    }
    super.dispose();
  }

  /// 统一的高亮状态更新入口：只在 null↔非 null 之间变化时回调页面，
  /// 拖动扩展只改范围不重复回调（§8 规格：变化时各调一次）。
  void _updateHighlight(({int day, int start, int end})? newHighlight) {
    if (_highlight == newHighlight) return;
    final wasActive = _highlight != null;
    setState(() => _highlight = newHighlight);
    if (wasActive != (newHighlight != null)) {
      widget.onHighlightChanged(newHighlight != null);
    }
  }

  /// WB_SPEC_242 §2(b)：把手热区拖动累计位移（dp）。手指在选区框底部
  /// 热区内上下拖时，按整节吸附扩展/收缩选区；累计满一节行高才动一格。
  double _dragAccumDy = 0;

  /// WB_SPEC_242 §2(b)：把手热区拖动扩展选区。
  ///
  /// 与 onLongPressMoveUpdate 同款规则：以 _anchorRow 为中心、按整节
  /// 吸附、遇已有课程止步（_freeRange）。deltaDy 是本次拖动的纵向位移
  /// （下正上负），累计满一节行高才扩展/收缩一格，不足一格先攒着。
  void _updateHighlightByDrag(
    double deltaDy,
    Map<int, List<DisplaySlot>> daySlots,
  ) {
    final hl = _highlight;
    final anchor = _anchorRow;
    if (hl == null || anchor == null) return;
    _dragAccumDy += deltaDy;
    final rowHeight = widget.rowHeight;
    if (_dragAccumDy.abs() < rowHeight) return;
    final steps = (_dragAccumDy / rowHeight).truncate();
    _dragAccumDy -= steps * rowHeight;
    final range = _freeRange(daySlots, hl.day, hl.start);
    // F36①：把手只拖动选区下沿；下界取 hl.start（而非 anchor），
    // 兼容长按先向上拖出 start < anchor 选区后再向下/向上调整下沿。
    final minEnd = hl.start.clamp(range.lo, range.hi);
    final newEnd = (hl.end + steps).clamp(minEnd, range.hi);
    if (newEnd == hl.end) return;
    _updateHighlight((day: hl.day, start: hl.start, end: newEnd));
  }

  double _topOf(int section) => yOffsetTop(
    section,
    widget.rowHeight,
    bandsBefore(section, widget.activeBands),
  );

  /// 坐标 → （星期， 节次）；点在分隔带上或越界返回 null
  ({int day, int row})? _cellAt(
    Offset pos,
    Map<int, List<DisplaySlot>> daySlots,
  ) {
    final col = (pos.dx / widget.cellWidth).floor();
    if (col < 0 || col >= widget.displayDays.length) return null;
    for (var s = 1; s <= widget.sectionCount; s++) {
      final top = _topOf(s);
      if (pos.dy >= top && pos.dy < top + widget.rowHeight) {
        return (day: widget.displayDays[col], row: s);
      }
    }
    return null;
  }

  /// 某格是否无课（可高亮/新建）
  bool _isEmptyCell(Map<int, List<DisplaySlot>> daySlots, int day, int row) {
    for (final slot in daySlots[day] ?? const <DisplaySlot>[]) {
      if (!slot.isEmpty && row >= slot.startSection && row <= slot.endSection) {
        return false;
      }
    }
    return true;
  }

  /// 锚点所在「连续无课区间」：从锚点上下扩展，遇已有课程或边界止步
  ({int lo, int hi}) _freeRange(
    Map<int, List<DisplaySlot>> daySlots,
    int day,
    int anchor,
  ) {
    final occupied = <int>{};
    for (final slot in daySlots[day] ?? const <DisplaySlot>[]) {
      if (slot.isEmpty) continue;
      for (var s = slot.startSection; s <= slot.endSection; s++) {
        occupied.add(s);
      }
    }
    var lo = anchor;
    while (lo > 1 && !occupied.contains(lo - 1)) {
      lo--;
    }
    var hi = anchor;
    while (hi < widget.sectionCount && !occupied.contains(hi + 1)) {
      hi++;
    }
    return (lo: lo, hi: hi);
  }

  @override
  Widget build(BuildContext context) {
    final week = widget.week;
    final sectionCount = widget.sectionCount;
    final displayDays = widget.displayDays;
    final cellWidth = widget.cellWidth;
    final rowHeight = widget.rowHeight;
    final activeBands = widget.activeBands;
    final editMode = widget.editMode;
    final allCourses = ref.watch(coursesProvider).value ?? [];
    final overrides = ref.watch(courseOverridesProvider).value ?? [];
    final showOther = ref.watch(showOtherWeeksProvider);
    final ui = ref.watch(uiSettingsProvider).value ?? const UiSettings();
    // WB_SPEC_253 §3：格子内时间取目标学期作息，透传给 _PositionedCourseCard。
    final slots = ref.watch(timeSlotsProvider).value ?? [];
    // 应用单次调课（阶段五）：停课的本次不显示，调课的按新时间/教室显示。
    // 调课副本保留原 course id 与 weeks，三态布局与详情页无需感知差异。
    final effective = effectiveCoursesForWeek(
      courses: allCourses,
      overrides: overrides,
      week: week,
    );
    // 需显示的课程：本周课 +（开关开时）非本周课
    final visible = showOther
        ? effective
        : effective.where((c) => c.isActiveInWeek(week)).toList();
    // 该周每门课的单次调课记录（长按菜单 / 「调」角标用）
    final overrideMap = overridesForWeek(overrides, week);

    // 按天分组，每一天做三态布局
    final byDay = <int, List<Course>>{};
    for (final c in visible) {
      (byDay[c.dayOfWeek] ??= []).add(c);
    }
    final daySlots = <int, List<DisplaySlot>>{
      for (final d in displayDays)
        d: SlotLayout.layoutDay(
          dayCourses: byDay[d] ?? const [],
          week: week,
          showDimmed: showOther,
          maxSection: sectionCount,
        ),
    };

    // 分隔带顶部坐标

    final totalHeight =
        sectionCount * rowHeight + activeBands.length * kBandHeight;
    final scheme = Theme.of(context).colorScheme;

    return GestureDetector(
      // WB_SPEC_209 第 5 节：空白格区域必须可命中测试——默认 deferToChild 下，
      // Stack 无背景子层时空白处不产生命中，点/长按空白进不了下面的处理函数；
      // 改为 opaque 让整个网格区域（含空白格）都能命中，课程卡片本身仍优先命中。
      behavior: HitTestBehavior.opaque,
      // 点击处理：高亮存在时优先处理高亮（单击确认/单击别处取消）；
      // 否则编辑模式下点空白格新建（自动带入星期与节次）；非编辑模式忽略，防误触
      onTapUp: (details) {
        final cell = _cellAt(details.localPosition, daySlots);
        if (cell == null) return;
        final hl = _highlight;
        if (hl != null) {
          if (cell.day == hl.day &&
              cell.row >= hl.start &&
              cell.row <= hl.end) {
            _updateHighlight(null);
            // WB_SPEC_235 §7：点高亮区确认 → 新建课程，轻点档
            AppHaptics.tap();
            Navigator.pushNamed(
              context,
              '/course-edit',
              arguments: {
                'dayOfWeek': hl.day,
                'startSection': hl.start,
                'endSection': hl.end,
              },
            );
          } else {
            _updateHighlight(null);
          }
          return;
        }
        if (!editMode) return;
        if (!_isEmptyCell(daySlots, cell.day, cell.row)) return;
        // WB_SPEC_235 §7：编辑模式点空白格新建，轻点档
        AppHaptics.tap();
        Navigator.pushNamed(
          context,
          '/course-edit',
          arguments: {'dayOfWeek': cell.day, 'startSection': cell.row},
        );
      },
      // 长按空白格：起高亮（编辑模式开不开都行，这是防误触之外的第二入口）
      // WB_SPEC_242 §2(b) P0 修复：选区框已存在且长按点落在当前选区内时
      // （如按住底部把手想拖动扩展），不要重置选区——否则长按会把选区
      // 缩成单格（_anchorRow 被重设），再拖就丢了原来的范围。此时只让
      // onLongPressMoveUpdate 按原锚点扩展，或走把手的 verticalDrag。
      onLongPressStart: (details) {
        final cell = _cellAt(details.localPosition, daySlots);
        if (cell == null) return;
        final hl = _highlight;
        if (hl != null &&
            cell.day == hl.day &&
            cell.row >= hl.start &&
            cell.row <= hl.end) {
          // 按在当前选区内：不重置选区与锚点，拖动由 onLongPressMoveUpdate
          // 或把手热区接管；同时复位把手拖动累计，避免串味。
          _dragAccumDy = 0;
          widget.onScrollLockChanged(true);
          return;
        }
        if (!_isEmptyCell(daySlots, cell.day, cell.row)) return;
        // 长按空白格起高亮：中档（WB_SPEC_235 §7：改走门控）
        AppHaptics.medium();
        _anchorRow = cell.row;
        _dragAccumDy = 0;
        _updateHighlight((day: cell.day, start: cell.row, end: cell.row));
        widget.onScrollLockChanged(true);
      },
      // 保持长按上下拖：以锚点为中心、按整节吸附扩展/收缩，遇已有课程止步
      onLongPressMoveUpdate: (details) {
        final hl = _highlight;
        final anchor = _anchorRow;
        if (hl == null || anchor == null) return;
        final cell = _cellAt(details.localPosition, daySlots);
        if (cell == null || cell.day != hl.day) return;
        final range = _freeRange(daySlots, hl.day, anchor);
        final target = cell.row.clamp(range.lo, range.hi);
        final ns = target < anchor ? target : anchor;
        final ne = target > anchor ? target : anchor;
        if (ns != hl.start || ne != hl.end) {
          _updateHighlight((day: hl.day, start: ns, end: ne));
        }
      },
      onLongPressEnd: (_) {
        _dragAccumDy = 0;
        widget.onScrollLockChanged(false);
      },
      onLongPressCancel: () {
        _dragAccumDy = 0;
        widget.onScrollLockChanged(false);
      },
      child: Stack(
        children: [
          // 网格背景线（界面设置可关）
          // WB_SPEC_240 §3：编辑模式下临时开启 0.5dp 浅灰网格线（平时无框
          // 时也能看见格子），退出编辑模式后恢复原设置。
          if (ui.showGridLines || editMode)
            _GridLines(
              cellWidth: cellWidth,
              rowHeight: rowHeight,
              sectionCount: sectionCount,
              columnCount: displayDays.length,
              activeBands: activeBands,
              totalHeight: totalHeight,
              editMode: editMode,
            ),
          // 分隔带（午间/晚间）：画在每一页内部，随页一起滑动（Argon 方案 Q5）。
          // 旧实现在 PageView 外层画单条通栏，滑屏切周时带子静止不动、与网格
          // 脱节。坐标与旧公式一致：b.after 节后 + 之前带子的高度。跨带长卡
          // 仍完整压住带子（卡片在 Stack 里画在带子之后，见 A2）。
          for (final b in activeBands)
            Positioned(
              // 复查优化 1：top 公式与 _topOf/bandsBefore 同口径，不再手写 where 计数
              top: yOffsetTop(
                b.after + 1,
                rowHeight,
                bandsBefore(b.after, activeBands),
              ),
              left: 0,
              right: 0,
              height: kBandHeight,
              child: IgnorePointer(child: _FullBand(band: b, axisWidth: 0)),
            ),
          // 长按高亮选区：主题色描边 + 浅填充 + 中央加号（再次单击进新建页）
          // WB_SPEC_242 §2：底部加小把手（首次出现浮动 2 次提示可下拉）
          // + 28dp 透明拖动热区 + 底部 1/3 全可拖（拇指好按）。
          if (_highlight != null && displayDays.contains(_highlight!.day))
            Positioned(
              left: displayDays.indexOf(_highlight!.day) * cellWidth + 1.5,
              top: _topOf(_highlight!.start) + 1.5,
              width: cellWidth - 3,
              height: _topOf(_highlight!.end) +
                  rowHeight -
                  _topOf(_highlight!.start) -
                  3,
              child: Stack(
                children: [
                  // 选区高亮本体（不拦截手势，交给下方热区）
                  IgnorePointer(
                    child: Container(
                      decoration: BoxDecoration(
                        color: scheme.primary.withValues(alpha: 0.13),
                        border: Border.all(color: scheme.primary, width: 1.6),
                        borderRadius: BorderRadius.circular(ui.cornerRadius),
                      ),
                      child: Center(
                        child: Container(
                          width: 22,
                          height: 22,
                          decoration: BoxDecoration(
                            color: scheme.primary,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(Icons.add, size: 16, color: scheme.onPrimary),
                        ),
                      ),
                    ),
                  ),
                  // WB_SPEC_242 §2(b)：底部 1/3 全可拖 + 28dp 透明热区
                  // （以把手为中心）。拇指按这条带子任意位置都能拖，不用
                  // 精准按住下边缘；拖动复用 _updateHighlightByDrag
                  // （F36②：开始/结束/取消时联动锁定外层纵向滚动）。
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: 28,
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onVerticalDragStart: (_) {
                        _dragAccumDy = 0;
                        widget.onScrollLockChanged(true);
                      },
                      onVerticalDragUpdate: (details) {
                        _updateHighlightByDrag(details.delta.dy, daySlots);
                      },
                      onVerticalDragEnd: (_) {
                        _dragAccumDy = 0;
                        widget.onScrollLockChanged(false);
                      },
                      onVerticalDragCancel: () {
                        _dragAccumDy = 0;
                        widget.onScrollLockChanged(false);
                      },
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: _SelectionHandle(
                            color: scheme.primary.withValues(alpha: 0.6),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          // 课程卡片（按三态布局段绝对定位）
          for (var dayIndex = 0; dayIndex < displayDays.length; dayIndex++)
            for (final slot in daySlots[displayDays[dayIndex]]!)
              if (!slot.isEmpty)
                _PositionedCourseCard(
                  slot: slot,
                  week: week,
                  overrideMap: overrideMap,
                  left: dayIndex * cellWidth,
                  top: _topOf(slot.startSection),
                  width: cellWidth,
                  // P1-3 同款：卡高 = 末节下一节顶 − 首节顶（含跨过的午间/晚间
                  // 分隔带）。旧公式 span × 行高漏了带子：5–6 节跨午间带时
                  // 短 24dp，卡底留空、与下一节错位。不跨带时与旧公式等价
                  //（topOf 差值 = span × 行高）。
                  height:
                      _topOf(slot.endSection) +
                          rowHeight -
                          _topOf(slot.startSection),
                  editMode: editMode,
                  ui: ui,
                  timeSlots: slots,
                ),
          // 空周占位提示（阶段五·视觉打磨）：网格全空时给中文引导。
          // WB_SPEC_231 第 3.3 节起分两种情况：
          // - 情况 A（当前学期一门课都没有，纯新用户/空白学期）：文字 + 两个
          //   按钮（导入课表 / 手动加课），按钮可点，其余区域仍穿透到空白格；
          // - 情况 B（学期有课、只是这一周没课）：保持原样纯文本，不放任何按钮
          //   （否则用户在第 18 周会以为要重新导入，把整学期弄乱）。
          if (visible.isEmpty)
            if (allCourses.isEmpty)
              Positioned.fill(
                // 只让按钮可点：文字区套 IgnorePointer，空白格点按新建手势不受影响
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IgnorePointer(
                        child: EmptyState(
                          icon: Icons.wb_sunny_outlined,
                          title: '本周没有课程',
                          message: editMode
                              ? '点击空白格子新建，或点右上角「+」导入课表'
                              : '开启右上角编辑模式后，可添加课程',
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(top: AppSpacing.m),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            FilledButton.icon(
                              // WB_SPEC_235 跟进：空周占位「导入课表」= 轻点档
                              style: FilledButton.styleFrom(
                                enableFeedback: false,
                              ),
                              onPressed: () {
                                AppHaptics.tap();
                                Navigator.pushNamed(context, '/import');
                              },
                              icon: const Icon(Icons.upload_file_outlined),
                              label: const Text('导入课表'),
                            ),
                            const SizedBox(width: AppSpacing.m),
                            OutlinedButton.icon(
                              // WB_SPEC_235 跟进：空周占位「手动加课」= 轻点档
                              style: OutlinedButton.styleFrom(
                                enableFeedback: false,
                              ),
                              onPressed: () {
                                AppHaptics.tap();
                                Navigator.pushNamed(context, '/course-edit');
                              },
                              icon: const Icon(Icons.edit_outlined),
                              label: const Text('手动加课'),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              )
            else
              Positioned.fill(
                child: IgnorePointer(
                  child: EmptyState(
                    icon: Icons.wb_sunny_outlined,
                    title: '本周没有课程',
                    message: editMode
                        ? '点击空白格子新建，或点右上角「+」导入课表'
                        : '开启右上角编辑模式后，可添加课程',
                  ),
                ),
              ),
          // 今天整列边框（1.2.5，替代 1.2.3 的淡色底——用户反馈太淡看不见）：
          // 给今天这一整天画一圈主题色框，压在最上层保证边框连续
          if (widget.highlightDay != null &&
              displayDays.contains(widget.highlightDay))
            Positioned(
              left: displayDays.indexOf(widget.highlightDay!) * cellWidth,
              top: 0,
              width: cellWidth,
              height: totalHeight,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.all(color: scheme.primary, width: 1.5),
                    borderRadius: BorderRadius.circular(AppRadii.chip),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 网格线背景（竖线按节次段分段、跳过休息带；横线由 _FullWidthLinesPainter 统一绘制）
class _GridLines extends StatelessWidget {
  const _GridLines({
    required this.cellWidth,
    required this.rowHeight,
    required this.sectionCount,
    required this.columnCount,
    required this.activeBands,
    required this.totalHeight,
    this.editMode = false,
  });

  final double cellWidth;
  final double rowHeight;
  final int sectionCount;
  final int columnCount;
  final List<GridBand> activeBands;
  final double totalHeight;

  /// WB_SPEC_242 §1 方案 A：编辑模式下网格线加深一档。
  final bool editMode;

  @override
  Widget build(BuildContext context) {
    // WB_SPEC_242 §1 方案 A：编辑模式下网格线加深一档。
    final color = editMode
        ? Theme.of(context).colorScheme.outline.withValues(alpha: 0.28)
        : Theme.of(context).colorScheme.outlineVariant;
    return CustomPaint(
      size: Size(cellWidth * columnCount, totalHeight),
      painter: _GridPainter(
        cellWidth: cellWidth,
        rowHeight: rowHeight,
        sectionCount: sectionCount,
        columnCount: columnCount,
        activeBands: activeBands,
        color: color,
      ),
    );
  }
}

/// 全宽横线层（1.2.3）：整张课表的行界线（含分隔带上下边）由这一位画笔
/// 统一绘制——此前时间轴用控件边框（实心、偏粗偏深）、网格用画布描线
/// （抗锯齿、偏虚），标称同宽却看着粗细不一，接缝处像没对齐（用户反馈）。
/// 现在全表横线同宽、同色、同画法；竖线仍由 _GridPainter 绘制（同一参数）。
class _FullWidthLinesPainter extends CustomPainter {
  const _FullWidthLinesPainter({
    required this.rowHeight,
    required this.sectionCount,
    required this.activeBands,
    required this.color,
  });

  final double rowHeight;
  final int sectionCount;
  final List<GridBand> activeBands;
  final Color color;

  double _topOf(int section) =>
      yOffsetTop(section, rowHeight, bandsBefore(section, activeBands));

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 0.5;
    // 每节底边（最后一节即整表底边）；第 after 节的底边正是分隔带顶边
    for (var r = 1; r <= sectionCount; r++) {
      final y = _topOf(r) + rowHeight;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
    // 分隔带底边
    for (final b in activeBands) {
      final y = _topOf(b.after + 1);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(_FullWidthLinesPainter old) =>
      old.rowHeight != rowHeight ||
      old.sectionCount != sectionCount ||
      old.activeBands != activeBands ||
      old.color != color;
}

class _GridPainter extends CustomPainter {
  _GridPainter({
    required this.cellWidth,
    required this.rowHeight,
    required this.sectionCount,
    required this.columnCount,
    required this.activeBands,
    required this.color,
  });

  final double cellWidth;
  final double rowHeight;
  final int sectionCount;
  final int columnCount;
  final List<GridBand> activeBands;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 0.5;
    // 横线已改由 _FullWidthLinesPainter 全宽统一绘制（1.2.3），此处只画竖线。
    // 竖线（列分隔）按节次段分段绘制，遇到休息带跳过带子高度（WB_SPEC_210 第 2 节）
    // ——带子内部不再有竖线穿过，分段口径与导出图共用 verticalLineSegments。
    final segments = verticalLineSegments(
      rowHeight: rowHeight,
      sectionCount: sectionCount,
      activeBands: activeBands,
    );
    for (var c = 1; c < columnCount; c++) {
      final x = c * cellWidth;
      for (final seg in segments) {
        canvas.drawLine(Offset(x, seg.start), Offset(x, seg.end), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_GridPainter old) =>
      old.cellWidth != cellWidth ||
      old.rowHeight != rowHeight ||
      old.sectionCount != sectionCount ||
      old.columnCount != columnCount ||
      old.activeBands != activeBands ||
      old.color != color;
}

/// 绝对定位的课程卡片（一段 = 一张卡片）
///
/// multi（同格多课）时只渲染最上层一张 + 「+N」角标，
/// 点击先弹出该格子的课程选择列表，再进入所选课程详情。
/// 该课在该周有单次调整时右上角显示「调」角标（停课的课根本不会渲染到这里）。
class _PositionedCourseCard extends StatelessWidget {
  const _PositionedCourseCard({
    required this.slot,
    required this.week,
    required this.overrideMap,
    required this.left,
    required this.top,
    required this.width,
    required this.height,
    required this.editMode,
    required this.ui,
    required this.timeSlots,
  });

  final DisplaySlot slot;
  final int week;
  final bool editMode;

  /// 界面设置（配色方案/圆角/边框/字号/显示项），渲染卡片时用
  final UiSettings ui;

  /// 目标学期作息（WB_SPEC_253 §3：格子内时间用）
  final List<TimeSlot> timeSlots;

  /// 该周每门课的单次调课记录（按课程 id 索引；长按菜单 / 「调」角标 /
  /// 冲突块降级都按目标课程单独查，不再共用 slot 首课的那一条）。
  final Map<int, CourseOverride> overrideMap;
  final double left;
  final double top;
  final double width;
  final double height;

  /// 该课程在本周的单次调课记录（无则 null）。
  ///
  /// 与 effectiveCoursesForWeek 同口径：课程本周本就不上课时 override
  /// 无效，忽略。
  CourseOverride? _overrideForCourse(Course course) {
    if (course.id == null || !course.isActiveInWeek(week)) return null;
    return overrideMap[course.id];
  }

  /// 该课程是否被单次调课调走了位置（非停课的调整）。
  ///
  /// 冲突块的分组是按原始 weeks 算的；调走的课只在本周临时落在这个
  /// 时段，「前半/后半学期」的半学期口径对它不成立。
  /// 注：只改教室（不改星期/节次）的调整也会命中这里，冲突块会被
  /// 降级成普通多课卡——是可接受的保守处理（两门课都还在，点开能选），
  /// 比画一个误导的半学期块安全。
  bool _isMovedThisWeek(Course course) {
    final o = _overrideForCourse(course);
    return o != null && !o.isCancellation;
  }

  @override
  Widget build(BuildContext context) {
    const pad = 1.5;
    final isMulti = slot.kind == SlotKind.multi;
    // 「调」角标：仅单课时段显示；multi 时让位给「+N」（调整信息在详情里仍可见）
    final firstOverride = _overrideForCourse(slot.courses.first);
    final isMoved = firstOverride != null && !firstOverride.isCancellation;
    // WB_SPEC_237 §8：双课冲突且按 §4.1 分组时，画冲突块（不复用 ConflictDetector）。
    // 半区点按：点上半进上半那门详情、点下半进下半那门；长按（仅编辑模式）
    // 按半区进对应课程的菜单。
    // P1-5：三门及以上同格不画冲突块（只画两门）——已统计，测试学期
    // 数据（8 门课，18 周）逐周数过，最大同格 2 门，≥3 同格 0 处，
    // 所以这个 fallback 目前走不到；真出现三门同格时按规格 §14 报他定，
    // 不擅自改（见 wb237 测试 §4.1 的统计用例）。
    if (isMulti && slot.courses.length == 2) {
      final conflictPair = SemesterExportHelper.checkConflict(
        slot.courses[0],
        slot.courses[1],
        week,
      );
      // P1-7：本周被单次调课调进这个时段的课，只临时落在这里，
      // 「前半/后半学期」的半学期口径对它不成立——不画冲突块，
      // 退回普通多课卡（+N），两门课都还在，点开能选。
      // 被取消的课不会进这个分支（effectiveCoursesForWeek 已把它移除）。
      if (conflictPair != null &&
          !_isMovedThisWeek(conflictPair.topCourse) &&
          !_isMovedThisWeek(conflictPair.bottomCourse)) {
        final blockHeight = height - pad * 2;
        return Positioned(
          left: left + pad,
          top: top + pad,
          width: width - pad * 2,
          height: blockHeight,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (details) {
              AppHaptics.tap();
              final targetCourse = details.localPosition.dy < blockHeight / 2
                  ? conflictPair.topCourse
                  : conflictPair.bottomCourse;
              CourseDetailSheet.show(context, targetCourse);
            },
            onLongPressStart: (details) {
              if (editMode) {
                final targetCourse = details.localPosition.dy < blockHeight / 2
                    ? conflictPair.topCourse
                    : conflictPair.bottomCourse;
                // P1-7：按目标课程取它自己的 override（之前把 slot 首课的
                // 那一条同时传给上/下半，点下半会拿到上半课的调整记录，
                // 菜单可能对错课做操作）。
                _showMenu(
                  context,
                  targetCourse,
                  week,
                  _overrideForCourse(targetCourse),
                );
              }
            },
            child: ConflictBlock(
              topCourse: conflictPair.topCourse,
              bottomCourse: conflictPair.bottomCourse,
              height: blockHeight,
              width: width - pad * 2,
              colorId: ui.conflictBlockColorId,
              intensity: ui.conflictGradientIntensity,
              blurEnabled: ui.conflictBlurEnabled,
            ),
          ),
        );
      }
    }
    return Positioned(
      left: left + pad,
      top: top + pad,
      width: width - pad * 2,
      height: height - pad * 2,
      child: CourseCard(
        course: slot.courses.first,
        dimmed: slot.dimmed,
        badgeText: isMulti ? '+${slot.extraCount}' : (isMoved ? '调' : null),
        displayColorValue: mapCourseColor(
          slot.courses.first.colorValue,
          ui.colorScheme,
        ),
        cornerRadius: ui.cornerRadius,
        // WB_SPEC_240 §5：编辑模式下课程卡外圈描边至少 1.0dp（样品口径）；
        // WB_SPEC_242 §1 方案 A：编辑模式下描边提到 1.5dp 并带极淡投影。
        // 非编辑模式沿用界面设置。铅笔角标：CourseCard 本就没有铅笔角标
        // （只有「+N」/「调」文字角标），§2 的删除项已满足，无代码可删。
        borderWidth: (editMode && ui.borderWidth < 1.5) ? 1.5 : ui.borderWidth,
        textScale: ui.cardTextScale,
        showClassroom: ui.showClassroom,
        showTeacher: ui.showTeacher,
        showNote: ui.showNote,
        // WB_SPEC_253 §2/§3：导入后可编辑是否隐藏
        hideNameMarks: ui.hideNameMarks,
        hideCampus: ui.hideCampus,
        showCellTime: ui.showCellTime,
        showLocationAt: ui.showLocationAt,
        timeSlots: timeSlots,
        // WB_SPEC_235 §7：点课程卡片 = 轻点档（多时段弹层 / 课程详情）
        onTap: () {
          AppHaptics.tap();
          if (isMulti) {
            _showSlotPicker(context, slot);
          } else {
            CourseDetailSheet.show(context, slot.courses.first);
          }
        },
        // 非编辑模式长按无反应，防止误触进修改菜单
        onLongPress: () {
          if (editMode) {
            _showMenu(context, slot.courses.first, week, firstOverride);
          }
        },
      ),
    );
  }

  /// 同格多课时的迷你选择列表
  void _showSlotPicker(BuildContext context, DisplaySlot slot) {
    final colorScheme = Theme.of(context).colorScheme;
    showModalBottomSheet(
      isScrollControlled: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.75,
      ),
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Text(
                '该时段有 ${slot.courses.length} 门课程',
                style: Theme.of(context).textTheme.titleSmall
                    ?.copyWith(color: colorScheme.onSurfaceVariant),
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final c in slot.courses)
                      ListTile(
                        leading: Container(
                          width: 14,
                          height: 42,
                          decoration: BoxDecoration(
                            color: resolveCourseDisplayColor(
                              c.colorValue,
                              ui.colorScheme,
                              Theme.of(ctx).brightness,
                            ),
                            // 色条是微小装饰元素，4px 微圆角不便归入 AppRadii 体系
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                        title: Text(c.name),
                        subtitle: Text(
                          '第${c.startSection}'
                          '${c.endSection > c.startSection ? "-${c.endSection}" : ""}节'
                          ' · ${c.classroom?.isNotEmpty == true ? c.classroom : "未填教室"}'
                          '${slot.dimmed ? " · 非本周" : ""}',
                          style: const TextStyle(fontSize: 12),
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        // WB_SPEC_235 跟进：弹窗内课程行 = 轻点档
                        onTap: () {
                          AppHaptics.tap();
                          Navigator.pop(ctx);
                          CourseDetailSheet.show(context, c);
                        },
                        enableFeedback: false,
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  /// 长按菜单：单次调整（阶段五）+ 编辑 / 删除
  ///
  /// [courseOverride] 非空表示该课在 [week] 周已有单次调整，
  /// 菜单项变为「查看/撤销本次调整」；否则为「调整本次」。
  void _showMenu(
    BuildContext context,
    Course course,
    int week,
    CourseOverride? courseOverride,
  ) {
    // 长按弹出菜单的中触感反馈（WB_SPEC_235 §7：改走门控，中档）
    AppHaptics.medium();
    // 草稿课程（id 为空）没有落库，无法建立调课关联
    final canOverride = course.id != null;
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (canOverride)
              ListTile(
                // WB_SPEC_230 第 7 节 b：只换 leading 容器，条件图标与文案不动
                leading: SettingsIconBox(
                  icon: courseOverride == null
                      ? Icons.event_repeat_outlined
                      : Icons.visibility_outlined,
                  category: SettingsIconCategory.reminder,
                ),
                title: Text(courseOverride == null ? '调整本次' : '查看/撤销本次调整'),
                subtitle: Text(
                  courseOverride == null
                      ? '仅修改本节课的时间与教室，不影响其他周次'
                      : describeOverride(courseOverride),
                ),
                onTap: () {
                  // WB_SPEC_235 §7：菜单项 = 轻点档
                  AppHaptics.tap();
                  Navigator.pop(ctx);
                  Navigator.pushNamed(
                    context,
                    '/course-override',
                    arguments: {'courseId': course.id, 'week': week},
                  );
                },
              ),
            ListTile(
              leading: const SettingsIconBox(
                icon: Icons.edit_outlined,
                category: SettingsIconCategory.schedule,
              ),
              title: const Text('编辑课程'),
              onTap: () {
                AppHaptics.tap();
                Navigator.pop(ctx);
                Navigator.pushNamed(
                  context,
                  '/course-edit',
                  arguments: course.id,
                );
              },
            ),
            if (canOverride)
              Consumer(
              builder: (ctx2, ref, _) => ListTile(
                // 删除是高危不可逆操作：走 destructive 红（WB_SPEC_230 第 3.3 节）
                leading: const SettingsIconBox(
                  icon: Icons.delete_outline,
                  category: SettingsIconCategory.destructive,
                ),
                title: const Text('删除课程'),
                onTap: () async {
                  final courseId = course.id;
                  if (courseId == null) return;
                  // WB_SPEC_235 §7：菜单项 = 轻点档（后面确认框的删除键另算中档）
                  AppHaptics.tap();
                  Navigator.pop(ctx);
                  // 2.0.2（WB-202 第 4 项）：切统一确认弹窗（破坏性标红）
                  final ok = await showAppConfirmDialog(
                    context,
                    title: '删除课程',
                    message: '确定删除《${course.name}》吗？',
                    confirmLabel: '删除',
                    destructive: true,
                  );
                  if (ok == true && context.mounted) {
                    try {
                      await ref
                          .read(coursesProvider.notifier)
                          .deleteCourse(courseId);
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('已删除《${course.name}》')),
                      );
                    } catch (e) {
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context)
                          .showSnackBar(SnackBar(content: Text('删除失败：$e')));
                    }
                  }
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 当前 / 下一节课状态条（1.2.0）：数据与常驻通知共用 [computeClassFocus]，
/// 每 30 秒由页面计时器触发重算，倒计时与上下课切换自动推进。
/// - 上课中：「正在上课 · 摘要 ｜ 下一节 X HH:MM」（摘要自带时间段，不再重复下课时间）
/// - 课前/课间：「下一节 · 摘要 · 还有多久」（未来的课带日期标签）
/// - 无课：「暂无课程」
/// 点击回到本周。
/// 当前 / 下一节课状态条（1.2.0；C17 拆为独立有状态子组件）：
/// 数据与常驻通知共用 [computeClassFocus]，每 30 秒仅局部刷新本状态条，
/// 不再触发整页周视图重建；App 切后台自动停表、回前台立即刷新并起表。
/// - 上课中：「正在上课 · 摘要 ｜ 下一节 X HH:MM」（摘要自带时间段，不再重复下课时间）
/// - 课前/课间：「下一节 · 摘要 · 还有多久」（未来的课带日期标签）
/// - 无课：「暂无课程」
/// 点击回到本周。
class _ClassFocusBar extends StatefulWidget {
  const _ClassFocusBar({
    required this.semester,
    required this.courses,
    required this.timeSlots,
    required this.overrides,
    required this.onDayRollover,
    required this.onTap,
  });

  final Semester semester;
  final List<Course> courses;
  final List<TimeSlot> timeSlots;
  final List<CourseOverride> overrides;
  final VoidCallback onDayRollover;
  final VoidCallback onTap;

  @override
  State<_ClassFocusBar> createState() => _ClassFocusBarState();
}

class _ClassFocusBarState extends State<_ClassFocusBar>
    with WidgetsBindingObserver {
  Timer? _timer;
  String _focusSig = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startTimer();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _stopTimer();
    } else if (state == AppLifecycleState.resumed) {
      _startTimer();
      if (mounted) setState(() {});
    }
  }

  void _startTimer() {
    if (_timer != null) return;
    _timer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted) return;
      widget.onDayRollover();
      setState(() {});
    });
    debugPrint('周视图状态条刷新已启动（30 秒一次）');
  }

  void _stopTimer() {
    if (_timer == null) return;
    _timer?.cancel();
    _timer = null;
    debugPrint('周视图状态条刷新已暂停（App 进入后台）');
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  String _untilText(DateTime start, DateTime now) {
    final diff = start.difference(now);
    if (diff.inMinutes < 1) return '马上开始';
    if (diff.inMinutes < 60) return '还有 ${diff.inMinutes} 分钟';
    final h = diff.inHours;
    final m = diff.inMinutes % 60;
    return m == 0 ? '还有 $h 小时' : '还有 $h 小时 $m 分钟';
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final focus = computeClassFocus(
      now: now,
      semester: widget.semester,
      courses: widget.courses,
      timeSlots: widget.timeSlots,
      overrides: widget.overrides,
    );
    final focusSig =
        '${focus.current?.course.id}@${focus.current?.start}|${focus.next?.course.id}@${focus.next?.start}';
    if (focusSig != _focusSig) {
      _focusSig = focusSig;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => OngoingNoticeService.instance.refresh(),
      );
    }

    final scheme = Theme.of(context).colorScheme;
    final cur = focus.current;
    final nxt = focus.next;
    final IconData icon;
    final String text;
    if (cur != null) {
      icon = Icons.play_circle_outline;
      var t = '正在上课 · ${cur.summary}';
      if (nxt != null) {
        final dl = dayLabel(nxt.date, now);
        t += ' ｜ 下一节 ${nxt.course.name} '
            '${dl == '今天' ? '' : '$dl '}${fmtHhmm(nxt.start)}';
      }
      text = t;
    } else if (nxt != null) {
      icon = Icons.schedule_outlined;
      final dl = dayLabel(nxt.date, now);
      text = dl == '今天'
          ? '下一节 · ${nxt.summary} · ${_untilText(nxt.start, now)}'
          : '下一节 · $dl ${nxt.summary}';
    } else {
      icon = Icons.event_available_outlined;
      text = '暂无课程';
    }
    return Material(
      color: scheme.surfaceContainerHighest,
      child: InkWell(
        onTap: widget.onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
          child: Row(
            children: [
              Icon(icon, size: 16, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: MarqueeText(
                  text,
                  style: TextStyle(
                    fontSize: 13,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 导出方式 BottomSheet 入口（WB_SPEC_239 §2）：从 ⋮ 菜单「导出课表图片」进。
///
/// 只弹选择器，不直接生成；单图行点后才生成（生成中 sheet 保持打开、
/// 按钮置灰 + 文案切「生成中…」），生成完收起 sheet 再分享。
void showExportBottomSheet(BuildContext context, WidgetRef ref) {
  final displayWeek = ref.read(displayWeekProvider);
  showModalBottomSheet<void>(
    context: context,
    builder: (ctx) => SafeArea(
      child: ExportBottomSheetContent(
        displayWeek: displayWeek,
        parentContext: context,
      ),
    ),
  );
}

/// 导出 BottomSheet 内容（WB_SPEC_239 §2）：
/// 单图行「导出整学期课表（图片）」/ PNG 行「导出当前第 X 周课表（高清图片）」/
/// 取消行「取消」。
///
/// 用 ConsumerStatefulWidget 承载 exportingSemester 状态（StatefulBuilder 的
/// builder 回调内声明会被重建重置，加载态不生效）。
/// [parentContext] 是周视图页的 context：sheet 收起后弹 SnackBar / 失败
/// 弹窗要用它（sheet 自身的 context 收起后就失效了）。
class ExportBottomSheetContent extends ConsumerStatefulWidget {
  const ExportBottomSheetContent({
    super.key,
    required this.displayWeek,
    required this.parentContext,
  });

  final int displayWeek;
  final BuildContext parentContext;

  @override
  ConsumerState<ExportBottomSheetContent> createState() =>
      _ExportBottomSheetContentState();
}

class _ExportBottomSheetContentState
    extends ConsumerState<ExportBottomSheetContent> {
  bool _exportingSemester = false;
  bool _savingSemester = false;

  /// WB_SPEC_243 §2：生成期间两行 + 取消全禁（与 P1-6 同款口径）。
  bool get _busy => _exportingSemester || _savingSemester;

  void _showEmptySemesterSnackBar() {
    Navigator.pop(context);
    if (!widget.parentContext.mounted) return;
    ScaffoldMessenger.of(widget.parentContext)
        .showSnackBar(const SnackBar(content: Text('本学期暂无课程')));
  }

  /// WB_SPEC_243 §2：分享与保存共用的整学期单图生成核心（P1-1：关键数据
  /// 等 provider 就绪再读（.future），不要用 .value ?? 默认值静默兜底）。
  /// 只返回字节与学期，不碰 UI 状态与 sheet 收起，由调用方决定后续动作。
  Future<({Uint8List bytes, Semester semester})> _renderSemesterBytes(
    List<Course> courses,
  ) async {
    final uiSettings = await ref.read(uiSettingsProvider.future);
    final slots = await ref.read(timeSlotsProvider.future);
    final seg = await ref.read(segmentSettingsProvider.future);
    final bandSettings = await ref.read(bandSettingsProvider.future);
    final bands = computeActiveBands(
      lunchAfter: seg.lunchAfterSection,
      dinnerAfter: seg.dinnerAfterSection,
      sectionCount: slots.length,
      settings: bandSettings,
    );
    final semester = await ref.read(currentSemesterProvider.future);
    if (SemesterExportHelper.calculateMaxWeek(courses) <= 0) {
      throw StateError('当前学期无有效课程数据');
    }
    // 生成放 sheet 里（保持打开，显示「生成中…」）；生成完再收起。
    // invokeShare: false——先只拿字节，由调用方决定分享还是保存。
    final bytes = await generateAndShareSemesterSinglePng(
      context: widget.parentContext,
      semester: semester,
      courses: courses,
      slots: slots,
      bands: bands,
      uiSettings: uiSettings,
      invokeShare: false,
    );
    return (bytes: bytes, semester: semester);
  }

  Future<void> _exportSemesterSinglePng() async {
    // P1-1：关键数据等 provider 就绪再读（.future），不要用 .value ?? 默认值
    // 静默兜底——provider 还在 loading 时 .value 是 null，会误判空学期、
    // 丢用户设置、或报「没有可用的节次时间表」。
    late final List<Course> courses;
    try {
      courses = await ref.read(coursesProvider.future);
    } catch (e) {
      if (!mounted) return;
      // WB_SPEC_256 §3.5：先关闭底部弹层再弹出错误 AppDialog
      Navigator.pop(context);
      if (widget.parentContext.mounted) {
        showAppInfoDialog(widget.parentContext, title: '导出失败', message: '$e');
      }
      return;
    }
    if (courses.isEmpty) {
      _showEmptySemesterSnackBar();
      return;
    }
    if (!mounted) return;
    setState(() => _exportingSemester = true);
    // 让「生成中…」先画一帧再开始重活（离屏渲染 + 编码是真异步，
    // 直接做会把这一帧也拖住、加载态闪不出来）。
    await Future<void>.delayed(Duration.zero);
    // P1-6：这一帧内用户可能已关掉 sheet，继续操作前先确认还挂着。
    if (!mounted) return;
    // sheet 是否已收起（分享阶段失败时 State 已 dispose，不 setState）
    var popped = false;
    try {
      final res = await _renderSemesterBytes(courses);
      if (!mounted) return;
      Navigator.pop(context);
      popped = true;
      // P1-2 / C13：分享面板打开前先弹提示，并校验 parentContext 仍挂载
      if (widget.parentContext.mounted) {
        ScaffoldMessenger.of(widget.parentContext).showSnackBar(
          const SnackBar(content: Text('已生成整学期课表图片，正在打开分享面板…')),
        );
      }
      await SharePlus.instance.share(
        ShareParams(
          files: [
            XFile.fromData(
              res.bytes,
              name: '${res.semester.name}课表.png',
              mimeType: 'image/png',
            ),
          ],
          text: '这是${res.semester.name}完整课表',
        ),
      );
    } catch (e) {
      if (popped) {
        // 分享阶段失败：sheet 已收起，用外层 context 弹失败弹窗。
        if (widget.parentContext.mounted) {
          showAppInfoDialog(widget.parentContext, title: '导出失败', message: '$e');
        }
        return;
      }
      if (!mounted) return;
      // WB_SPEC_256 §3.5：生成阶段失败同样先关闭底部弹层再弹出错误 AppDialog
      Navigator.pop(context);
      if (widget.parentContext.mounted) {
        showAppInfoDialog(widget.parentContext, title: '导出失败', message: '$e');
      }
    }
  }

  /// WB_SPEC_243 §2：生成整学期单图并直接保存到系统相册（不打开分享面板）。
  /// 流程与 _exportSemesterSinglePng 同款（.future 读数、popped 时序、
  /// 生成/保存两阶段失败口径），只把最后一步分享换成保存。
  Future<void> _saveSemesterSinglePngToLocal() async {
    late final List<Course> courses;
    try {
      courses = await ref.read(coursesProvider.future);
    } catch (e) {
      if (!mounted) return;
      // WB_SPEC_256 §3.5：先关闭底部弹层再弹出错误 AppDialog
      Navigator.pop(context);
      if (widget.parentContext.mounted) {
        showAppInfoDialog(widget.parentContext, title: '保存失败', message: '$e');
      }
      return;
    }
    if (courses.isEmpty) {
      _showEmptySemesterSnackBar();
      return;
    }
    if (!mounted) return;
    setState(() => _savingSemester = true);
    await Future<void>.delayed(Duration.zero);
    if (!mounted) return;
    var popped = false;
    try {
      final res = await _renderSemesterBytes(courses);
      if (!mounted) return;
      Navigator.pop(context);
      popped = true;
      final fileName = '${res.semester.name}课表.png';
      // gal 3.x 会按字节自行识别扩展名并拼到 name 后面（见 gal 源码
      // getUniqueFileUri），name 里不要带 .png，否则存成「.png.png」。
      await saveImageToGalleryHandler(res.bytes, name: '${res.semester.name}课表');
      if (widget.parentContext.mounted) {
        ScaffoldMessenger.of(widget.parentContext).showSnackBar(
          SnackBar(content: Text('已保存到相册：$fileName')),
        );
      }
    } catch (e) {
      if (popped) {
        // 保存阶段失败：sheet 已收起，用外层 context 弹失败弹窗。
        if (widget.parentContext.mounted) {
          showAppInfoDialog(widget.parentContext, title: '保存失败', message: '$e');
        }
        return;
      }
      if (!mounted) return;
      // WB_SPEC_256 §3.5：生成阶段失败同样先关闭底部弹层再弹出错误 AppDialog
      Navigator.pop(context);
      if (widget.parentContext.mounted) {
        showAppInfoDialog(widget.parentContext, title: '保存失败', message: '$e');
      }
    }
  }

  /// 当前周导出：同样等待 coursesProvider.future 就绪后再判断空学期（C13）
  Future<void> _exportCurrentWeekPng() async {
    late final List<Course> courses;
    try {
      courses = await ref.read(coursesProvider.future);
    } catch (e) {
      if (!mounted) return;
      Navigator.pop(context);
      if (widget.parentContext.mounted) {
        showAppInfoDialog(widget.parentContext, title: '导出失败', message: '$e');
      }
      return;
    }
    if (!mounted) return;
    if (courses.isEmpty) {
      _showEmptySemesterSnackBar();
      return;
    }
    Navigator.pop(context); // 先收起 BottomSheet，避免遮挡分享页
    if (!widget.parentContext.mounted) return;
    Navigator.pushNamed(widget.parentContext, '/share-image');
  }

  @override
  Widget build(BuildContext context) {
    // F38：生成/保存整学期图片期间拦截返回键关闭，避免渲染结果被静默丢弃
    return PopScope(
      canPop: !_busy,
      child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Text(
            '导出课表',
            style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.bold),
          ),
        ),
        ListTile(
          key: const ValueKey<String>('export_semester_single_png'),
          leading: const Icon(Icons.image_outlined),
          title: Text(_exportingSemester ? '生成中…' : '导出整学期课表（图片）'),
          subtitle: const Text('整学期一张图，可分享或存档'),
          trailing: _exportingSemester
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : null,
          enabled: !_busy,
          onTap: _busy
              ? null
              : () {
                  AppHaptics.tap();
                  _exportSemesterSinglePng();
                },
          enableFeedback: false,
        ),
        // WB_SPEC_243 §2：保存整学期课表到本地（系统相册，不打开分享面板）。
        ListTile(
          key: const ValueKey<String>('save_semester_single_png'),
          leading: const Icon(Icons.save_alt_outlined),
          title: Text(_savingSemester ? '保存中…' : '保存整学期课表到本地'),
          subtitle: const Text('保存至手机相册，随时查看'),
          trailing: _savingSemester
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : null,
          enabled: !_busy,
          onTap: _busy
              ? null
              : () {
                  AppHaptics.tap();
                  _saveSemesterSinglePngToLocal();
                },
          enableFeedback: false,
        ),
        ListTile(
          key: const ValueKey<String>('export_current_week_png'),
          leading: const Icon(Icons.image_outlined),
          title: Text('导出当前第 ${widget.displayWeek} 周课表（图片）'),
          subtitle: const Text('可分享或设为锁屏壁纸'),
          // P1-6：生成期间两行全禁（之前只禁 PDF 行，点 PNG/取消会
          // 一边跑生成一边跳页/关 sheet，生成白算还可能对已 dispose 的
          // State 操作）。取消要等生成结束，不另做中止逻辑。
          enabled: !_busy,
          onTap: _busy
              ? null
              : () {
                  AppHaptics.tap();
                  _exportCurrentWeekPng();
                },
          enableFeedback: false,
        ),
        const Divider(height: 1),
        ListTile(
          key: const ValueKey<String>('export_cancel'),
          title: Center(
            child: Text(
              '取消',
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          enabled: !_busy,
          onTap: _busy
              ? null
              : () {
                  AppHaptics.tap();
                  Navigator.pop(context);
                },
          enableFeedback: false,
        ),
      ],
      ),
    );
  }
}

/// WB_SPEC_240 §3：AppBar 编辑模式标题胶囊组件（只写「✏️ 编辑模式」）
/// WB_SPEC_240 §3：进编辑模式后 AppBar 标题区换成「✏️ 编辑模式」胶囊。
/// WB_SPEC_242 §1 方案 B：入场时做一次呼吸动画（缩放 1.0→1.05→1.0，
/// 仅一次，不循环），配合飘窗出现。
class EditModeTitlePill extends StatefulWidget {
  const EditModeTitlePill({super.key});

  @override
  State<EditModeTitlePill> createState() => _EditModeTitlePillState();
}

class _EditModeTitlePillState extends State<EditModeTitlePill>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _scale;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    );
    // 1.0 → 1.05 → 1.0，仅入场播一次
    _scale = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween<double>(begin: 1.0, end: 1.05)
            .chain(CurveTween(curve: Curves.easeOut)),
        weight: 50,
      ),
      TweenSequenceItem(
        tween: Tween<double>(begin: 1.05, end: 1.0)
            .chain(CurveTween(curve: Curves.easeIn)),
        weight: 50,
      ),
    ]).animate(_controller);
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return ScaleTransition(
      scale: _scale,
      child: Container(
        key: const ValueKey<String>('appbar_edit_mode_pill'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: scheme.primary.withValues(alpha: isDark ? 0.22 : 0.12),
          borderRadius: BorderRadius.circular(99),
          border: Border.all(
            color: scheme.primary.withValues(alpha: 0.35),
            width: 1.0,
          ),
        ),
        child: Text(
          '✏️ 编辑模式',
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            color: scheme.primary,
            height: 1.1,
          ),
        ),
      ),
    );
  }
}

/// WB_SPEC_242 §2(a)：选区框底部小把手（24×4dp 圆角横条）。
///
/// 选区框首次出现时上下浮动 ±3dp、周期 600ms、重复 2 次后静止
/// （不无限循环），提示这个框可以往下拉。
class _SelectionHandle extends StatefulWidget {
  const _SelectionHandle({required this.color});

  final Color color;

  @override
  State<_SelectionHandle> createState() => _SelectionHandleState();
}

class _SelectionHandleState extends State<_SelectionHandle>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _offset;

  @override
  void initState() {
    super.initState();
    // 周期 600ms，重复 2 次后静止（不无限循环）
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    );
    _offset = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween<double>(begin: 0, end: -3)
            .chain(CurveTween(curve: Curves.easeInOut)),
        weight: 50,
      ),
      TweenSequenceItem(
        tween: Tween<double>(begin: -3, end: 0)
            .chain(CurveTween(curve: Curves.easeInOut)),
        weight: 50,
      ),
    ]).animate(_controller);
    // 周期 600ms（上下各 300ms），重复 2 次后自动停止（repeat 自带停止，
    // 不用再 whenComplete 里 stop）。
    _controller.repeat(count: 2);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _offset,
      builder: (context, child) {
        return Transform.translate(
          offset: Offset(0, _offset.value),
          child: child,
        );
      },
      child: Container(
        key: const ValueKey<String>('selection_drag_handle'),
        width: 24,
        height: 4,
        decoration: BoxDecoration(
          color: widget.color,
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );
  }
}
///
/// 悬浮在顶栏正下方、水平居中，不参与布局（课表高度不变）；进编辑模式
/// 时下滑淡入（200ms easeOut），停留 3 秒后淡出（250ms），右侧 × 可
/// 手动关闭。不常驻，不用 SnackBar（挡第 13–14 节）。
class EditModeToast extends StatefulWidget {
  const EditModeToast({super.key, required this.onDismiss});

  /// 手动关闭（点右侧 ×）或自动淡出完成后的回调，由父级把可见状态置 false。
  final VoidCallback onDismiss;

  @override
  State<EditModeToast> createState() => _EditModeToastState();
}

class _EditModeToastState extends State<EditModeToast>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _fade;
  late final Animation<Offset> _slide;

  /// WB_SPEC_242 §1 P1 修复：3 秒自动淡出用 Timer 存句柄，dispose 与
  /// 手动关闭时 cancel，避免「手动关 + 自动关」双触发、dispose 后调
  /// reverse。原 Future.delayed 无 cancel，手动点 × 后计时器到点还
  /// 会再 reverse 一次。
  Timer? _autoDismissTimer;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
      reverseDuration: const Duration(milliseconds: 250),
    );
    _fade = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOut,
      reverseCurve: Curves.easeIn,
    );
    _slide = Tween<Offset>(
      begin: const Offset(0, -0.6),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOut));
    _controller.forward();
    // 停留 3 秒后自动淡出
    _autoDismissTimer = Timer(const Duration(seconds: 3), () async {
      if (!mounted || _controller.isAnimating) return;
      await _controller.reverse();
      if (!mounted) return;
      widget.onDismiss();
    });
  }

  @override
  void dispose() {
    _autoDismissTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  Future<void> _handleClose() async {
    _autoDismissTimer?.cancel();
    if (!mounted) return;
    await _controller.reverse();
    if (!mounted) return;
    widget.onDismiss();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SlideTransition(
      position: _slide,
      child: FadeTransition(
        opacity: _fade,
        child: Material(
          color: Colors.transparent,
          child: Container(
            key: const ValueKey<String>('edit_mode_toast'),
            height: 38,
            padding: const EdgeInsets.only(left: 16, right: 6),
            decoration: BoxDecoration(
              color: scheme.primary,
              borderRadius: BorderRadius.circular(20),
              boxShadow: [
                BoxShadow(
                  color: scheme.primary.withValues(alpha: 0.20),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    '点空格加课 · 长按课程编辑',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: scheme.onPrimary,
                      height: 1.1,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                InkResponse(
                  onTap: _handleClose,
                  radius: 18,
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: Icon(
                      Icons.close,
                      size: 16,
                      color: scheme.onPrimary.withValues(alpha: 0.9),
                    ),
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
