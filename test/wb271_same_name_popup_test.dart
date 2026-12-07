import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:xiaoma_timetable/database/dao.dart';
import 'package:xiaoma_timetable/database/db_helper.dart';
import 'package:xiaoma_timetable/models/course.dart';
import 'package:xiaoma_timetable/models/semester.dart';
import 'package:xiaoma_timetable/models/time_slot.dart';
import 'package:xiaoma_timetable/pages/import_review_page.dart';
import 'package:xiaoma_timetable/widgets/app_dialog.dart';

/// WB_SPEC_271 SS3：同名周数弹窗换主次——「保持不变」做实色主按钮，
/// 「自动统一」降成文字按钮，文案讲清自动统一的风险。
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Database db;
  late Semester target;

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
    await db.delete('semesters');
    await db.delete('time_slots');
    final id = await Dao.instance.insertSemester(const Semester(
      name: '测试学期',
      startDate: '2026-08-31',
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
            locale: const Locale('zh', 'CN'),
            supportedLocales: const [Locale('zh', 'CN')],
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: ImportReviewPage(
              drafts: [
                Course(
                  semesterId: target.id!,
                  name: '水处理生物学',
                  colorValue: 0xFF8FA3B0,
                  dayOfWeek: 1,
                  startSection: 1,
                  endSection: 2,
                  weeks: const [1, 2, 3],
                ),
                Course(
                  semesterId: target.id!,
                  name: '水处理生物学',
                  colorValue: 0xFF8FA3B0,
                  dayOfWeek: 2,
                  startSection: 1,
                  endSection: 2,
                  weeks: const [1, 2, 3, 5],
                ),
              ],
              targetSemester: target,
              webTimeSlots: baseSlots,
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

  /// 确认导入 → 导入完成 → 好的 → 同名周数弹窗出现
  Future<void> importToSameNameDialog(WidgetTester tester) async {
    await tester.tap(find.text('确认导入'));
    await waitForText(tester, '导入完成');
    await tester.tap(find.text('好的'));
    await waitForText(tester, '同名课程周数不一致');
  }

  AppDialogAction dialogAction(String label) =>
      find
          .byWidgetPredicate(
            (w) => w is AppDialogAction && w.label == label,
          )
          .evaluate()
          .single
          .widget as AppDialogAction;

  Future<List<Course>> dbCourses() async {
    late List<Course> courses;
    await TestWidgetsFlutterBinding.ensureInitialized().runAsync(() async {
      courses = await Dao.instance.getCoursesBySemester(target.id!);
    });
    return courses;
  }

  testWidgets('保持不变是主按钮，自动统一是文字按钮，文案有风险提醒', (tester) async {
    await pumpReview(tester);
    await importToSameNameDialog(tester);

    expect(dialogAction('保持不变').primary, isTrue);
    expect(dialogAction('自动统一').primary, isFalse);
    expect(find.textContaining('没课的周也会出现这门课'), findsOneWidget);

    // 点保持不变：什么都不改
    await tester.tap(find.text('保持不变'));
    await waitForText(tester, '作息时间一致');
    await tester.tap(find.text('确认无误'));
    await tester.pump(const Duration(seconds: 11));

    final courses = await dbCourses();
    expect(courses.length, 2);
    // List 的 == 是同一对象比较，拼成字符串再比
    final weeks = courses.map((c) => c.weeks.join(',')).toList()..sort();
    expect(weeks, ['1,2,3', '1,2,3,5']);
    // 收尾再泵一次：DB 读操作后可能还有待跑的定时器
    await tester.pump(const Duration(seconds: 11));
  });

  testWidgets('点遮罩关闭弹窗：返回 null 时不并周，库里周次原样', (tester) async {
    await pumpReview(tester);
    await importToSameNameDialog(tester);

    // g 271 第一轮 BLOCK：showAppConfirmDialog 点遮罩/返回键关闭时返回 null，
    // 必须当作「保持不变」处理，绝不能穿透进统一写库。
    await tester.tapAt(const Offset(10, 10));
    await waitForText(tester, '作息时间一致');
    await tester.tap(find.text('确认无误'));
    await tester.pump(const Duration(seconds: 11));

    final courses = await dbCourses();
    expect(courses.length, 2);
    final weeks = courses.map((c) => c.weeks.join(',')).toList()..sort();
    expect(weeks, ['1,2,3', '1,2,3,5']);
    await tester.pump(const Duration(seconds: 11));
  });

  testWidgets('点自动统一：两门课周次并成最长集合', (tester) async {
    await pumpReview(tester);
    await importToSameNameDialog(tester);

    await tester.tap(find.text('自动统一'));
    await waitForText(tester, '作息时间一致');
    await tester.tap(find.text('确认无误'));
    await tester.pump(const Duration(seconds: 11));

    final courses = await dbCourses();
    expect(courses.length, 2);
    for (final c in courses) {
      expect(c.weeks, [1, 2, 3, 5]);
    }
    await tester.pump(const Duration(seconds: 11));
  });
}
