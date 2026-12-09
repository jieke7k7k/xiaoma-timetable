import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:xiaoma_timetable/database/dao.dart';
import 'package:xiaoma_timetable/database/db_helper.dart';
import 'package:xiaoma_timetable/models/course.dart';
import 'package:xiaoma_timetable/models/semester.dart';
import 'package:xiaoma_timetable/models/time_slot.dart';
import 'package:xiaoma_timetable/pages/import_review_page.dart';

/// WB_SPEC_266 §5 S5：三个来源都没读到作息时间时，核对页弹窗问要不要
/// 选学校看预设、或直接用浙师大默认作息（WB_SPEC_276 §2：兜底已从 45 分钟
/// 通用作息改回浙师大默认作息 14 节）；选完继续走同一套确认流程。
/// （选学校那路要走真实选校器，widget 测试里不点，只测「用默认」一路；
/// 选校器 pickOnly 模式见 test/pages/school_picker_page_test.dart。）
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Database db;
  late Semester target;

  /// 库里现有的作息（浙师大式前两节）
  const baseSlots = <TimeSlot>[
    TimeSlot(section: 1, startTime: '08:00', endTime: '08:40'),
    TimeSlot(section: 2, startTime: '08:50', endTime: '09:30'),
  ];

  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (d, v) => DbHelper.instance.createSchema(d),
      ),
    );
    DbHelper.instance.useDatabaseForTest(db);
    // createSchema 自带默认学期与默认作息；清掉换成可控的固定数据
    await db.delete('semesters');
    await db.delete('time_slots');
    final id = await Dao.instance.insertSemester(const Semester(
      name: '测试学期',
      startDate: '2026-09-07',
      totalWeeks: 20,
    ));
    await Dao.instance.setCurrentSemester(id);
    target = (await Dao.instance.getCurrentSemester())!;
    for (final s in baseSlots) {
      await Dao.instance.updateTimeSlot(s, semesterId: id);
    }
  });

  tearDown(() async {
    await TestWidgetsFlutterBinding.ensureInitialized().runAsync(
      () => db.close(),
    );
  });

  Future<void> pumpReview(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            routes: {
              '/time-settings': (_) =>
                  const Scaffold(body: Text('作息时间页')),
            },
            // 注意：不传任何作息来源，触发 S5 兜底弹窗
            home: ImportReviewPage(
              drafts: [
                Course(
                  semesterId: target.id!,
                  name: '导入课程A',
                  colorValue: 0xFF8FA3B0,
                  dayOfWeek: 1,
                  startSection: 1,
                  endSection: 2,
                  weeks: const [1, 2, 3],
                ),
              ],
              targetSemester: target,
            ),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 1500));
    });
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// 点「确认导入」并等到「导入完成」弹窗出现
  Future<void> tapImportAndWaitDialog(WidgetTester tester) async {
    await tester.tap(find.text('确认导入'));
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('导入完成').evaluate().isNotEmpty) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
    }
    await tester.pump(const Duration(milliseconds: 300));
  }

  /// 等某个文案出现（弹窗/跳转都靠 runAsync 推进真实异步）
  Future<void> waitForText(WidgetTester tester, String text) async {
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text(text).evaluate().isNotEmpty) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
    }
    fail('等不到文案：$text');
  }

  testWidgets('没读到时间：弹窗问选学校/用默认，选默认后按浙师大默认作息写库',
      (tester) async {
    await pumpReview(tester);

    await tapImportAndWaitDialog(tester);
    expect(find.text('导入完成'), findsOneWidget);

    await tester.tap(find.text('好的'));
    await waitForText(tester, '未读到该校作息时间');

    // S5 弹窗：两个按钮都在
    expect(find.text('选择学校'), findsOneWidget);
    expect(find.text('用浙师大默认作息'), findsOneWidget);

    await tester.tap(find.text('用浙师大默认作息'));
    await waitForText(tester, '发现作息时间不同');

    await tester.tap(find.text('切换为该校作息'));
    // WB_SPEC_275：写库是异步的（弹窗关闭后才落库），轮询等第一节写成
    // 浙师大默认作息再断言，避免点完立刻读库读到旧值（原测试的时序竞态）。
    List<TimeSlot>? after;
    for (var i = 0; i < 50; i++) {
      after = await tester.runAsync(
        () => Dao.instance.getTimeSlots(semesterId: target.id!),
      );
      if (after!.length == 14) break;
      await tester.pump(const Duration(milliseconds: 100));
    }

    // 浙师大默认作息已写库（14 节，每节 40 分钟）
    expect(after!.length, 14);
    final first = after.firstWhere((s) => s.section == 1);
    expect(first.endTime, '08:40');
    final second = after.firstWhere((s) => s.section == 2);
    expect(second.endTime, '09:30');
    final twelfth = after.firstWhere((s) => s.section == 12);
    expect(twelfth.startTime, '19:40');
    expect(twelfth.endTime, '20:20');
    final thirteenth = after.firstWhere((s) => s.section == 13);
    expect(thirteenth.startTime, '20:30');
    expect(thirteenth.endTime, '21:10');
    final fourteenth = after.firstWhere((s) => s.section == 14);
    expect(fourteenth.startTime, '21:20');
    expect(fourteenth.endTime, '22:00');

    // 收尾：让 fire-and-forget 的服务 FFI 操作在真实时间里跑完，
    // 再走完 fake clock 里挂着的数据库锁定时器
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 400)),
    );
    await tester.pump(const Duration(seconds: 60));
  });
}
