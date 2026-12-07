import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

import '../database/dao.dart';
import '../utils/note_notice.dart';
import '../utils/reminder_plan.dart';

/// 上课提醒通知渠道 ID（高优先级，中文名「课程提醒」）。
/// 注意：「今日课程常驻通知栏」渠道是 ongoing_course_channel_v2（WB_SPEC_267 从 v1 换新 ID 而来），勿与课程提醒渠道混用。
const String kCourseReminderChannelId = 'course_reminder_channel';
const String kCourseReminderChannelName = '课程提醒';

/// 备注常驻通知专用渠道 ID / 名称与通知 ID。
///
/// 与课程提醒各占一个 id / 一个渠道，互不干扰：
/// - id 取 int 最大值减 1 的量级（远离滚动窗口的 1~几百）；
/// - 渠道重要性 default（锁屏直接显示内容）且不响铃不震动，备注是「瞥一眼」的常驻信息，不是打扰；
/// - 常驻（ongoing=true）由 AndroidNotificationDetails 控制，用户不能滑掉，
///   只能在备注页删到「今天明天都没有」时由 [NotificationService.refreshNoteNotice] 取消。
/// 旧渠道 ID（WB_SPEC_267 迁移用）：Android 同 ID 删了重建会直接恢复旧设置，
/// 所以必须换新 ID；老用户升级后由 _migrateChannelImportance() 删掉旧渠道。
const String kLegacyNoteChannelId = 'note_ongoing_channel';
const String kNoteChannelId = 'note_ongoing_channel_v2';
const String kNoteChannelName = '备注';
const int kNoteNotificationId = 0x7FFFFFFE;

/// 今日课程常驻通知的渠道 / 通知 id（WB_SPEC_229 起由 flutter_local_notifications
/// 与原生 OngoingCourseReceiver 共用）。
///
/// 三个值必须与原生侧 OngoingCourseReceiver.kt 的同名常量逐字一致：两个更新通道
/// （App 活着时这里 show()、App 被杀时 Receiver notify()）靠「同渠道 + 同 id」互相覆盖，
/// 用户才只看到一条通知在翻页。渠道名会出现在系统通知设置里，改名等于改用户可见行为。
/// id 取 1001：远离提醒滚动窗口的 1~360，也远离备注常驻通知的 0x7FFFFFFE。
const String kLegacyOngoingCourseChannelId = 'ongoing_course_channel';
const String kOngoingCourseChannelId = 'ongoing_course_channel_v2';
const String kOngoingCourseChannelName = '今日课程';
const String kOngoingCourseChannelDesc = '今日剩余 / 明日课程常驻通知';
const int kOngoingCourseNotificationId = 1001;

/// 渠道重要性迁移的判定（纯函数，可单测；WB_SPEC_267）：
/// 小米锁屏会把低重要性通知折叠成「更多通知」，只有 DEFAULT 及以上才直接显示内容；
/// 但 Android 不允许直接改已建渠道的重要性，只能删了重建，所以老用户要走一次迁移。
/// - 渠道不存在（新装）：不用删，ensure() 直接建 DEFAULT。
/// - 渠道被用户关掉（NONE）：不动，尊重用户的关闭决定。
/// - 已是 DEFAULT 及以上：不用动。
/// - MIN/LOW 且开着：删了重建。
/// - 已迁移过：不再重复删。
bool shouldMigrateChannelImportance({
  required Importance? existing,
  required bool alreadyMigrated,
}) {
  if (alreadyMigrated) return false;
  if (existing == null) return false;
  if (existing == Importance.none) return false;
  return existing == Importance.min || existing == Importance.low;
}

/// 迁移计划（纯函数，可单测；WB_SPEC_267 第二轮 BLOCK 后补）：
/// 给定两个旧渠道的现有重要性，算出要删的旧渠道、是否把 ongoing 开关同步关掉、
/// 备注是否保持禁用、是否写 flag。
/// - 旧渠道不存在：不管（新装或已删）。
/// - 旧渠道是 NONE（用户在系统设置里关掉了它）：
///   今日课程通道：把 App 内 ongoing 开关同步关掉（`ongoing_enabled = '0'`，与用户
///   的选择保持一致；原生闹钟链读库看到开关关了也会停链），再删旧渠道；
///   备注通道：保持禁用（不删旧渠道、不建新渠道、不写 flag，下次启动再看——
///   若用户日后重新打开旧渠道，再走迁移；备注没有 App 内开关，不能删了就找不回来）。
/// - 旧渠道是 MIN/LOW 且开着：删。
/// - 已是 DEFAULT 及以上：不管。
/// flag 只在「没有备注通道保持禁用」时写；迁移抛异常也不写 flag，下次启动重试。
({
  List<String> deleteIds,
  bool disableOngoing,
  bool keepNoteDisabled,
  bool writeFlag,
})
planChannelMigration({
  required Importance? ongoingExisting,
  required Importance? noteExisting,
}) {
  final deleteIds = <String>[];
  var disableOngoing = false;
  var keepNoteDisabled = false;
  var writeFlag = true;
  if (ongoingExisting == Importance.none) {
    disableOngoing = true;
    deleteIds.add(kLegacyOngoingCourseChannelId);
  } else if (shouldMigrateChannelImportance(
    existing: ongoingExisting,
    alreadyMigrated: false,
  )) {
    deleteIds.add(kLegacyOngoingCourseChannelId);
  }
  if (noteExisting == Importance.none) {
    keepNoteDisabled = true;
    writeFlag = false;
  } else if (shouldMigrateChannelImportance(
    existing: noteExisting,
    alreadyMigrated: false,
  )) {
    deleteIds.add(kLegacyNoteChannelId);
  }
  return (
    deleteIds: deleteIds,
    disableOngoing: disableOngoing,
    keepNoteDisabled: keepNoteDisabled,
    writeFlag: writeFlag,
  );
}

/// 上课本地通知提醒服务（阶段四·第 1 项）
///
/// 设计说明（精确闹钟「每日重排」模型的落地方式）：
/// flutter_local_notifications 只提供「通知点按」回调，没有「通知触发瞬间」回调，
/// 因此「每天 0 点由后台任务自动重排」无法用纯本地通知实现。
/// 这里改用「滚动窗口」方案，达到等价效果：
///   1. [rescheduleAll] 一次性排好「今天 + 未来 N 天」的课程提醒（exactAllowWhileIdle
///      精确闹钟，App 被杀后台也能准时响）；（2.0.0 起不再排 0 点自举标记通知：
///      它没有任何触发回调、只会在通知栏白占一条，复审 C6 已删除。）
///   2. 触发点：App 启动、切换学期、增删改课程、改提醒设置（见 providers.dart 挂点）；
///   3. 重启手机：插件内置的 ScheduledNotificationBootReceiver 会把已排的通知重新注册
///      到 AlarmManager，滚动窗口内的提醒照常触发；本项目的 BootReceiver 作为第二道保险。
/// 这样即便长时间不打开 App，窗口内的提醒也不会丢失。
class NotificationService {
  NotificationService._();
  static final NotificationService instance = NotificationService._();

  /// 测试替身（WB_SPEC_231 第 8 节）：设置后 [ensureNotificationPermission]
  /// 直接用它返回，不走插件平台通道。测试结束要置回 null。
  /// 生产调用链一字不动——只有这一处读取它。
  static Future<bool> Function()? debugEnsurePermissionOverride;

  /// 测试替身：设置后 [canScheduleExact] 直接用它返回，不走平台通道。
  static Future<bool> Function()? debugCanScheduleExactOverride;

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  /// 滚动窗口天数：今天 + 未来 29 天，共 30 天（1.3.4 长假期间不开 App 也要有提醒）。
  ///
  /// ID 分配安全性：每次 [rescheduleAll] 先 cancelAll，再从 1 起单调递增，
  /// 上限是「30 天 × 每天节次数」（按最大 12 节算约 360），
  /// 与备注常驻通知的 [kNoteNotificationId]（0x7FFFFFFE ≈ 21.4 亿）相距 6 个数量级，
  /// 既不会 int 溢出也不会撞号；同一窗口内 id 唯一、无重复。
  /// 另注：Android AlarmManager 同时活跃闹钟上限约 500，360 仍在安全区内。
  static const int _windowDays = 30;

  /// 单次滚动窗口最多排期的课程提醒条数（C16）：
  /// 低于 Android AlarmManager 约 500 条活跃闹钟上限，且保证 id 永远小于
  /// [kOngoingCourseNotificationId]（1001），绝不撞号。
  static const int _maxScheduledReminders = 400;

  /// 初始化只跑一次的未来：并发调用（App 启动 + rescheduleAll 兜底）共享它。
  ///
  /// 1.3.2 起通知初始化挪到首帧之后，rescheduleAll 可能比它先跑到，
  /// 共享 Future 保证排期前一定等到真正的初始化完成（旧写法只靠 bool 标记，
  /// 会出现「标记已初始化但插件还没就绪就去排期」的竞态）。
  Future<void>? _initFuture;

  /// 备注通道是否被用户在系统设置里关掉了（WB_SPEC_267）：旧备注渠道为 NONE 时
  /// 置 true，本进程内 _ensureNoteChannel() 与 refreshNoteNotice() 都跳过；
  /// 每次启动迁移时重新判定（旧渠道仍在就一直保持禁用）。
  bool _noteChannelDisabledByUser = false;

  /// B15①：单飞合并串行队列，防止两次 rescheduleAll 并发交错导致 cancelAll/撞号
  bool _rescheduling = false;
  bool _needsReschedule = false;
  Future<void>? _rescheduleFuture;

  /// 初始化：时区 + 插件 + 通知渠道（幂等，App 启动时调用一次）。
  ///
  /// 所有异常内部捕获并打日志，保证初始化失败不拖垮 App 启动。
  Future<void> initialize() => _initFuture ??= _initialize();

  Future<void> _initialize() async {
    // 全 App 定时通知与排链统一采用「固定东八区（Asia/Shanghai）」墙上时间口径
    // （与原生 OngoingCourseReceiver.SHANGHAI 同源，且不引入额外时区探测依赖）。
    tz.initializeTimeZones();
    try {
      tz.setLocalLocation(tz.getLocation('Asia/Shanghai'));
    } catch (e) {
      debugPrint('设置本地时区失败：$e');
    }

    try {
      // 仅做 Android（本项目不写 iOS 代码，Darwin 初始化分支略过，留待后续）
      // 小图标用纯白日历剪影：mipmap 彩色应用图标在状态栏会被压成白块/模糊
      const settings = InitializationSettings(
        android: AndroidInitializationSettings('@drawable/ic_stat_course'),
      );
      await _plugin.initialize(settings: settings);
      await _migrateChannelImportance();
      await _ensureChannel();
      await _ensureNoteChannel();
      await _ensureOngoingCourseChannel();
    } catch (e) {
      debugPrint('通知插件初始化失败：$e');
    }
  }

  /// 一次性迁移（WB_SPEC_267；第二轮 BLOCK 后按 planChannelMigration 闭环）：
  /// 把已建好的两个常驻渠道从 LOW 升到 DEFAULT。Android 同 ID 删了重建会直接
  /// 恢复旧设置（删渠道是软删除），所以必须换新 ID，删旧渠道、建新渠道。
  ///
  /// 只在启动初始化里跑一次（`initialize()` 全 App 只跑一次），决策见
  /// [planChannelMigration]（纯函数，可单测）：今日课程旧渠道被关掉时把 App 内
  /// ongoing 开关同步关掉再删旧渠道；备注旧渠道被关掉时保持禁用（不删、不建新
  /// 渠道、不写 flag，下次启动再看）。删渠道会连带取消该渠道的常驻通知，下一轮
  /// refresh() 会在新渠道上重发；迁移失败（异常）最多是旧渠道维持 LOW，
  /// 绝不拖垮启动。
  Future<void> _migrateChannelImportance() async {
    try {
      if (await Dao.instance.getSettingBool(
        'notification_channel_importance_migrated',
        false,
      )) {
        return;
      }
      final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
      if (android == null) return;
      final channels = await android.getNotificationChannels();
      Importance? importanceOf(String id) => channels
          ?.where((c) => c.id == id)
          .firstOrNull
          ?.importance;
      final plan = planChannelMigration(
        ongoingExisting: importanceOf(kLegacyOngoingCourseChannelId),
        noteExisting: importanceOf(kLegacyNoteChannelId),
      );
      _noteChannelDisabledByUser = plan.keepNoteDisabled;
      if (plan.disableOngoing) {
        await Dao.instance.setSetting('ongoing_enabled', '0');
      }
      for (final id in plan.deleteIds) {
        await android.deleteNotificationChannel(channelId: id);
      }
      if (!plan.writeFlag) return;
      await Dao.instance.setSetting(
        'notification_channel_importance_migrated',
        '1',
      );
    } catch (e) {
      debugPrint('迁移常驻通知渠道重要性失败：$e');
    }
  }

  /// 确保「课程提醒」高优先级渠道已创建
  Future<void> _ensureChannel() async {
    const channel = AndroidNotificationChannel(
      kCourseReminderChannelId,
      kCourseReminderChannelName,
      description: '上课提前提醒',
      importance: Importance.high,
    );
    await _plugin
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(channel);
  }

  /// 确保「备注」默认重要性渠道已创建（常驻展示当天/明天备注，不响铃不震动；WB_SPEC_267：LOW 会被小米锁屏折叠成「更多通知」）。
  Future<void> _ensureNoteChannel() async {
    if (_noteChannelDisabledByUser) return; // 用户关掉了旧备注渠道：不建新渠道
    const channel = AndroidNotificationChannel(
      kNoteChannelId,
      kNoteChannelName,
      description: '当天与明天的备注，常驻显示',
      importance: Importance.defaultImportance,
      playSound: false,
      enableVibration: false,
      showBadge: false,
    );
    await _plugin
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(channel);
  }

  /// 确保「今日课程」默认重要性渠道已创建（WB_SPEC_229；WB_SPEC_267：LOW 会被小米锁屏折叠成「更多通知」，改 DEFAULT）。
  ///
  /// 与原生侧 ensureChannel() 同名同参：哪个通道先到都能把渠道建好，
  /// 渠道已存在时 createNotificationChannel 是幂等的，不会重置用户改过的设置。
  Future<void> _ensureOngoingCourseChannel() async {
    const channel = AndroidNotificationChannel(
      kOngoingCourseChannelId,
      kOngoingCourseChannelName,
      description: kOngoingCourseChannelDesc,
      importance: Importance.defaultImportance,
      playSound: false,
      enableVibration: false,
      showBadge: false,
    );
    await _plugin
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(channel);
  }

  /// 刷新「今日课程」常驻通知（通道 A：App 活着时由 Dart 直接下发）。
  ///
  /// 文案由纯逻辑 [buildOngoingNotice] 算好传进来，本方法只负责画：
  /// 默认重要性（锁屏直接显示内容）、不响铃不震动、ongoing（不可滑掉）、InboxStyle 可折叠多行。
  /// 通知 id 与原生通道共用 [kOngoingCourseNotificationId]，两边互相覆盖。
  Future<void> showOngoingCourseNotice({
    required String title,
    required List<String> lines,
  }) async {
    try {
      await initialize();
      await _plugin.show(
        id: kOngoingCourseNotificationId,
        title: title,
        body: lines.isEmpty ? '暂无课程' : lines.first,
        notificationDetails: _ongoingCourseDetails(title, lines),
      );
    } catch (e) {
      debugPrint('下发今日课程常驻通知失败：$e');
    }
  }

  /// 取消「今日课程」常驻通知（开关关闭 / 无当前学期时用）。
  Future<void> cancelOngoingCourseNotice() async {
    try {
      await initialize();
      await _plugin.cancel(id: kOngoingCourseNotificationId);
    } catch (e) {
      debugPrint('取消今日课程常驻通知失败：$e');
    }
  }

  /// 今日课程常驻通知样式：与退役前的前台 Service 保持一致的 InboxStyle。
  ///
  /// 收起时正文是第一行，展开后每行一条——与旧 Service 的 InboxStyle 逐字一致；
  /// 原生通道（OngoingCourseReceiver）同样用 InboxStyle，两边展开后长相一致。
  /// 点按行为、不可滑掉、静默更新也逐项对齐。
  NotificationDetails _ongoingCourseDetails(String title, List<String> lines) =>
      NotificationDetails(
        android: AndroidNotificationDetails(
          kOngoingCourseChannelId,
          kOngoingCourseChannelName,
          channelDescription: kOngoingCourseChannelDesc,
          importance: Importance.defaultImportance,
          priority: Priority.defaultPriority,
          playSound: false,
          enableVibration: false,
          channelShowBadge: false,
          ongoing: true,
          autoCancel: false,
          onlyAlertOnce: true,
          silent: true,
          styleInformation: InboxStyleInformation(
            lines.isEmpty ? const ['暂无课程'] : lines,
            contentTitle: title,
          ),
        ),
      );

  /// 刷新备注常驻通知（有今天/明天备注就常驻显示，都没有就取消）。
  ///
  /// 为什么总是紧跟 [rescheduleAll]：那条流程第一步就是 `_plugin.cancelAll()`，
  /// 会把备注通知一起清掉，所以两条出口（提醒关闭提前返回 / 排期完成）都补一次
  /// 重建，保证「改提醒设置」不会顺手弄丢备注通知。
  ///
  /// 挂载时机：备注增删改（providers 的 NotesNotifier）、App 启动
  /// （HomeShell 首帧任务里的 rescheduleAll 内部调用）。跨天仍需打开一次
  /// App 才刷新——与今日课程常驻通知、桌面小部件是同一条已知限制
  /// （本地通知没有「触发瞬间回调」）。
  Future<void> refreshNoteNotice() async {
    try {
      await initialize();
      if (_noteChannelDisabledByUser) {
        // 用户关掉了旧备注渠道：不建新渠道、不发通知，顺手清掉可能残留的一条
        await _plugin.cancel(id: kNoteNotificationId);
        return;
      }
      final notes = await Dao.instance.getAllNotes();
      final notice = buildNoteNotice(now: DateTime.now(), notes: notes);
      if (notice == null) {
        await _plugin.cancel(id: kNoteNotificationId);
        return;
      }
      await _plugin.show(
        id: kNoteNotificationId,
        title: notice.title,
        body: notice.text,
        notificationDetails: _noteDetails(notice),
      );
    } catch (e) {
      debugPrint('刷新备注常驻通知失败：$e');
    }
  }

  /// 备注常驻通知样式：默认重要性 + ongoing（不可滑掉）+ 大文本展开多行。
  NotificationDetails _noteDetails(NoteNotice notice) => NotificationDetails(
        android: AndroidNotificationDetails(
          kNoteChannelId,
          kNoteChannelName,
          channelDescription: '当天与明天的备注，常驻显示',
          importance: Importance.defaultImportance,
          priority: Priority.defaultPriority,
          playSound: false,
          enableVibration: false,
          channelShowBadge: false,
          ongoing: true,
          autoCancel: false,
          onlyAlertOnce: true,
          silent: true,
          styleInformation: BigTextStyleInformation(
            notice.text,
            contentTitle: notice.title,
            summaryText: '备注',
          ),
        ),
      );

  /// 申请 Android 13+ 通知权限（POST_NOTIFICATIONS）。
  /// 返回 true 表示已授权或系统版本无需授权；被拒返回 false（不抛异常）。
  Future<bool> ensureNotificationPermission() async {
    final override = debugEnsurePermissionOverride;
    if (override != null) return override();
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    if (android == null) return true;
    return (await android.requestNotificationsPermission()) ?? false;
  }

  /// 是否可精确排期（SCHEDULE_EXACT_ALARM）。
  /// 返回 false 表示需降级为非精确排期，并由 UI 引导用户去系统设置授权。
  Future<bool> canScheduleExact() async {
    final override = debugCanScheduleExactOverride;
    if (override != null) return override();
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    if (android == null) return false;
    return (await android.canScheduleExactNotifications()) ?? false;
  }

  /// 请求精确闹钟权限（Android 12+ 会跳系统「闹钟和提醒」设置页）。
  /// 返回是否已授权；用户拒绝时由 UI 提示，绝不闪退。
  Future<bool> requestExactAlarmPermission() async {
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    if (android == null) return false;
    return (await android.requestExactAlarmsPermission()) ?? false;
  }

  /// 重排全部课程提醒（30 天滚动窗口）。
  ///
  /// 流程：cancelAll 清空旧提醒 → 读当前学期/课程/节次/设置 → 逐条排期。
  /// B15①：采用单飞合并串行队列，运行中收到新请求仅置 [_needsReschedule]，
  /// 本轮完成后按最新数据补跑一轮；全部异常捕获，保证不会闪退。
  Future<void> rescheduleAll() {
    if (_rescheduling) {
      _needsReschedule = true;
      return _rescheduleFuture ?? Future.value();
    }
    _rescheduling = true;
    final future = _drainRescheduleAll();
    _rescheduleFuture = future;
    return future;
  }

  Future<void> _drainRescheduleAll() async {
    try {
      do {
        _needsReschedule = false;
        await _rescheduleOnce();
      } while (_needsReschedule);
    } finally {
      _rescheduling = false;
      _rescheduleFuture = null;
    }
  }

  Future<void> _rescheduleOnce() async {
    try {
      await initialize();

      final semester = await Dao.instance.getCurrentSemester();
      if (semester == null) {
        // B15②：无当前学期时也要清空旧课程提醒，并补回备注常驻通知
        await _plugin.cancelAll();
        await refreshNoteNotice();
        return;
      }

      // 先清空旧提醒，避免重复/残留
      await _plugin.cancelAll();

      // 提醒开关关闭时，清空即返回。cancelAll 会连带清掉备注常驻通知，
      // 必须在这里补一次重建（开关提醒不该弄丢备注通知）
      final enabled =
          await Dao.instance.getSettingBool('reminder_enabled', false);
      if (!enabled) {
        await refreshNoteNotice();
        return;
      }

      final courses = await Dao.instance.getCoursesBySemester(semester.id!);
      final slots = await Dao.instance.getTimeSlotsOrDefault(
        semesterId: semester.id!,
      );
      // 单次调课（阶段五）：停课的本次不排提醒，调课的按新时间排
      final overrides = await Dao.instance.getOverridesBySemester(semester.id!);
      final advance =
          await Dao.instance.getSettingInt('reminder_advance_minutes', 15);

      // 精确闹钟授权检查：无权限时降级为非精确排期（仍能提醒，可能略有延迟）
      final exact = await canScheduleExact();
      final mode = exact
          ? AndroidScheduleMode.exactAllowWhileIdle
          : AndroidScheduleMode.inexactAllowWhileIdle;

      final now = tz.TZDateTime.now(tz.local);
      // B9①：在 30 天循环外按今日基准一次性解析开学日期并复用
      final semesterStart = semester.parseStartDate(
        reference: DateTime(now.year, now.month, now.day),
      );
      int nextId = 1;
      var truncated = false;
      for (int offset = 0; offset < _windowDays && !truncated; offset++) {
        // 按日历天进位构造前瞻日期，避免 Duration(days:) 在非固定偏移时区下受夏令时影响
        final day = tz.TZDateTime(tz.local, now.year, now.month, now.day + offset);
        final plans = buildDailyReminderPlan(
          date: DateTime(day.year, day.month, day.day),
          semester: semester,
          courses: courses,
          timeSlots: slots,
          advanceMinutes: advance,
          overrides: overrides,
          semesterStart: semesterStart,
        );
        for (final plan in plans) {
          if (nextId > _maxScheduledReminders) {
            truncated = true;
            debugPrint(
              '课程提醒数量超过安全上限（$_maxScheduledReminders 条），已截断后续排期',
            );
            break;
          }
          // 按墙上时间直接构造 tz.local（Asia/Shanghai）时刻，
          // 避免 tz.TZDateTime.from 把设备本地时区时刻二次换算导致跨时区偏移（C9）
          final rt = plan.reminderTime;
          final fireAt = tz.TZDateTime(
            tz.local,
            rt.year,
            rt.month,
            rt.day,
            rt.hour,
            rt.minute,
          );
          // 已过时刻不再排，避免一打开 App 就补响一堆过期提醒
          if (!fireAt.isAfter(now)) continue;
          await _plugin.zonedSchedule(
            id: nextId++,
            title: '上课提醒',
            body: buildReminderBody(plan.course, advance),
            scheduledDate: fireAt,
            notificationDetails: _courseDetails(),
            androidScheduleMode: mode,
          );
        }
      }

      // cancelAll 把备注常驻通知也清了，排完后面顺手重建
      await refreshNoteNotice();
    } catch (e) {
      debugPrint('通知重排失败：$e');
    }
  }

  /// 课程提醒通知样式：高优先级 + 高重要性，走「课程提醒」渠道
  NotificationDetails _courseDetails() => const NotificationDetails(
        android: AndroidNotificationDetails(
          kCourseReminderChannelId,
          kCourseReminderChannelName,
          channelDescription: '上课提前提醒',
          importance: Importance.high,
          priority: Priority.high,
        ),
      );

}
