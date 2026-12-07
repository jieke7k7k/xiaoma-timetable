import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:timezone/timezone.dart' as tz;

import '../database/dao.dart';
import '../utils/next_class.dart';
import '../utils/ongoing_boundary.dart';
import '../utils/ongoing_notice.dart';
import 'notification_service.dart';

/// B2 队列里的待办操作：只记最新一次，后到的覆盖先到的（与 B29/B15/B36
/// 同一套单飞合并串行队列机制，全链统一，禁止代际计数器与队列并存）。
enum _OngoingOp { refresh, stop }

/// 今日课程常驻通知栏服务（阶段四·第 3 项，Android only）
///
/// 2.2.0（WB_SPEC_229）起的架构：**一条通知、两个更新通道**，不再有前台 Service。
/// - 通道 A（App 活着）：Dart 算文案（[buildOngoingNotice] 一字未动），经
///   flutter_local_notifications 直接发 ongoing 通知（见 [NotificationService.showOngoingCourseNotice]）；
/// - 通道 B（App 被杀 / 在后台）：精确闹钟唤醒原生 OngoingCourseReceiver，它自己读库、
///   自己算焦点、自己 notify 同一条通知，刷完立即预约下一个边界点。
///
/// 两个通道用同一个渠道（ongoing_course_channel_v2「今日课程」）+ 同一个通知 id（1001），
/// 后到的覆盖先到的，用户始终只看到一条通知在翻页。
///
/// 本类只做「读库 + 组装 + 派发」三件事；文案纯逻辑在 ongoing_notice.dart，
/// 边界点纯逻辑在 ongoing_boundary.dart，原生渲染在 OngoingCourseReceiver.kt。
/// 全部异常 try/catch 打中文日志，绝不闪退。
class OngoingNoticeService {
  OngoingNoticeService._();
  static final OngoingNoticeService instance = OngoingNoticeService._();

  /// 与原生通信的通道。名字沿用旧名（调用方不用改），但语义变了：
  /// 它现在**只负责排链 / 停链**，不再负责渲染通知。
  static const MethodChannel _channel =
      MethodChannel('com.jieke.xiaomakebiao/ongoing_course');

  /// 测试钩子：refresh() 被调次数（264 C7 回归用）。生产代码只递增不读取；
  /// 计数放在 try 块入口之前，测试环境插件失败也不影响计数。
  @visibleForTesting
  static int debugRefreshCalls = 0;

  /// B2（选项 b）：refresh()/stop() 互斥串行——运行中收到新请求只记最新
  /// 的一次，本轮结束后再补跑一轮；后到的 stop 不会被在途的 refresh 盖掉，
  /// 后到的 refresh 也不会被在途的 stop 盖掉，最终状态与最后一次请求一致。
  /// 调用方 await 到的 Future 在本轮排空后完成；合并掉的请求共用同一 Future。
  bool _opRunning = false;
  _OngoingOp? _pendingOp;
  Future<void>? _opFuture;

  Future<void> refresh() => _enqueue(_OngoingOp.refresh);

  Future<void> stop() => _enqueue(_OngoingOp.stop);

  Future<void> _enqueue(_OngoingOp op) {
    _pendingOp = op;
    if (_opRunning) return _opFuture ?? Future.value();
    _opRunning = true;
    final future = _drainOps();
    _opFuture = future;
    return future;
  }

  Future<void> _drainOps() async {
    try {
      while (_pendingOp != null) {
        final op = _pendingOp;
        _pendingOp = null;
        if (op == _OngoingOp.refresh) {
          await _doRefresh();
        } else {
          await _doStop();
        }
      }
    } finally {
      _opRunning = false;
      _opFuture = null;
    }
  }

  /// 重算并下发常驻通知，同时把闹钟链接上。
  ///
  /// 这就是「刷新常驻通知」的唯一入口：App 启动、改课、切学期、改开关、周视图
  /// 焦点变化都调它（调用点一字未动）。内部两件事都是幂等的：
  /// 1. 重建通知（通道 A）；
  /// 2. 按下一个边界点重排闹钟（通道 B）——排链前先撤旧闹钟，改课后不留旧链。
  ///
  /// 读 app_settings 键 ongoing_enabled（默认开启）：关闭即 [_doStop]（两个通道都停）。
  /// 注意：本方法在队列里跑，提前返回必须直接调 [_doStop]，不许调公开的
  /// [stop]（重进队列会等自己的排空 Future，死锁）。
  Future<void> _doRefresh() async {
    debugRefreshCalls++;
    try {
      // B3：确保 tz.local 已初始化为固定东八区（Asia/Shanghai）
      await NotificationService.instance.initialize();
      final enabled =
          await Dao.instance.getSettingBool('ongoing_enabled', true);
      if (!enabled) {
        await _doStop();
        return;
      }
      final semester = await Dao.instance.getCurrentSemester();
      if (semester == null) {
        // 无当前学期（理论上不会发生）：清空常驻通知 + 停链兜底
        await _doStop();
        return;
      }
      final courses = await Dao.instance.getCoursesBySemester(semester.id!);
      final slots = await Dao.instance.getTimeSlotsOrDefault(
        semesterId: semester.id!,
      );
      // 单次调课（阶段五）：停课的本次不展示，调课的按新时间/教室展示
      final overrides = await Dao.instance.getOverridesBySemester(semester.id!);
      // B3：统一按东八区（tz.local）墙上时间计算焦点与边界点，与原生
      // OngoingCourseReceiver.SHANGHAI 及提醒排期保持一致
      final tzNow = tz.TZDateTime.now(tz.local);
      final now = DateTime(
        tzNow.year,
        tzNow.month,
        tzNow.day,
        tzNow.hour,
        tzNow.minute,
        tzNow.second,
        tzNow.millisecond,
      );

      // 通道 A：文案仍是同一套纯逻辑，换的只是下发方式（旧：MethodChannel update；
      // 新：flutter_local_notifications show，与备注常驻通知同一种做法）
      final notice = buildOngoingNotice(
        now: now,
        semester: semester,
        courses: courses,
        timeSlots: slots,
        overrides: overrides,
      );
      await NotificationService.instance.showOngoingCourseNotice(
        title: notice.title,
        lines: notice.lines,
      );

      // 通道 B：边界点交给原生精确闹钟。焦点与上面文案用的是同一时刻的同一套输入，
      // 这里再算一次只是为了拿 current/next 的起止时刻（纯内存计算，开销可忽略）
      final focus = computeClassFocus(
        now: now,
        semester: semester,
        courses: courses,
        timeSlots: slots,
        overrides: overrides,
      );
      await _scheduleNext(computeNextBoundary(now: now, focus: focus));
    } catch (e) {
      debugPrint('更新常驻通知失败：$e');
    }
  }

  /// 停止常驻通知：取消通知 + 取消已排的链闹钟
  Future<void> _doStop() async {
    try {
      await NotificationService.instance.cancelOngoingCourseNotice();
    } catch (e) {
      debugPrint('停止常驻通知失败：$e');
    }
    try {
      await _channel.invokeMethod('cancelScheduled');
    } catch (e) {
      debugPrint('取消常驻通知链失败：$e');
    }
  }

  /// 把下一个边界点（东八区墙上时间）按 tz.local 转为绝对时间戳交给原生排精确闹钟（B3）
  Future<void> _scheduleNext(DateTime boundary) async {
    try {
      final shanghaiBoundary = tz.TZDateTime(
        tz.local,
        boundary.year,
        boundary.month,
        boundary.day,
        boundary.hour,
        boundary.minute,
        boundary.second,
        boundary.millisecond,
      );
      await _channel.invokeMethod('scheduleNext', {
        'triggerAtMillis': shanghaiBoundary.millisecondsSinceEpoch,
      });
    } catch (e) {
      // 排链失败不影响已经刷新的通知，下次 App 打开会重排，不静默失败也不弹错
      debugPrint('预约常驻通知链失败：$e');
    }
  }
}
