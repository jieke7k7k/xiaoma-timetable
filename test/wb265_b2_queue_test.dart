import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:xiaoma_timetable/database/db_helper.dart';
import 'package:xiaoma_timetable/services/ongoing_notice_service.dart';

/// WB_SPEC_265 B2（选项 b）：refresh()/stop() 走单飞合并串行队列，
/// 与 B29/B15/B36 同一套机制，不用代际计数器。
/// 断言：并发请求合并、不死锁、后到的 stop 不被在途 refresh 盖掉。
/// debugRefreshCalls 只在 _doRefresh 真正执行时 +1，是队列行为的可观测口径。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    final db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 1,
        onConfigure: (d) => d.execute('PRAGMA foreign_keys = ON'),
        onCreate: (d, v) => DbHelper.instance.createSchema(d),
      ),
    );
    DbHelper.instance.useDatabaseForTest(db);
  });

  test('连续 3 次 refresh() 同步发出只执行 2 轮（首轮 + 1 次合并补跑）', () async {
    final before = OngoingNoticeService.debugRefreshCalls;
    final f1 = OngoingNoticeService.instance.refresh();
    final f2 = OngoingNoticeService.instance.refresh();
    final f3 = OngoingNoticeService.instance.refresh();
    await Future.wait([f1, f2, f3]).timeout(const Duration(seconds: 10));
    expect(
      OngoingNoticeService.debugRefreshCalls - before,
      2,
      reason: '第 2、3 次请求在首轮运行中到达，应合并为一次补跑',
    );
  });

  test('refresh() 运行中调 stop() 不死锁、stop 在 refresh 之后执行', () async {
    final before = OngoingNoticeService.debugRefreshCalls;
    final fRefresh = OngoingNoticeService.instance.refresh();
    final fStop = OngoingNoticeService.instance.stop();
    await Future.wait([fRefresh, fStop]).timeout(const Duration(seconds: 10));
    // stop 是最新请求，覆盖待办 refresh，不会多补一轮 refresh
    expect(OngoingNoticeService.debugRefreshCalls - before, 1);
  });

  test('stop() 之后再 refresh() 按序执行，两轮都完成', () async {
    final before = OngoingNoticeService.debugRefreshCalls;
    await OngoingNoticeService.instance.stop();
    await OngoingNoticeService.instance.refresh();
    expect(OngoingNoticeService.debugRefreshCalls - before, 1);
  });
}
