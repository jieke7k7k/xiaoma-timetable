import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:xiaoma_timetable/database/dao.dart';
import 'package:xiaoma_timetable/database/db_helper.dart';
import 'package:xiaoma_timetable/models/semester.dart';
import 'package:xiaoma_timetable/pages/import_page.dart';

import 'helpers/pump_helpers.dart';

/// WB_SPEC_268 复审 T-2：_guardedImport 的 confirmStartDate 分流。
///
/// 只有 ICS 解析依赖开学日期才前置确认（网页/图片/PDF 不弹确认，直接放行）。
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Database db;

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
    final currentId = await Dao.instance.insertSemester(
      const Semester(
        name: '大三上学期',
        startDate: '2026-09-07',
        totalWeeks: 20,
      ),
    );
    await Dao.instance.setCurrentSemester(currentId);
  });

  tearDown(() async {
    await TestWidgetsFlutterBinding.ensureInitialized().runAsync(
      () => db.close(),
    );
  });

  Future<void> pumpImportPage(WidgetTester tester) async {
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          locale: Locale('zh', 'CN'),
          supportedLocales: [Locale('zh', 'CN')],
          localizationsDelegates: [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: ImportPage(),
        ),
      ),
    );
    await pumpUntil(tester, find.text('更改'));
  }

  /// 等某个文案从树上消失（弹窗退出动画要几帧，单次 pump 可能还找得到）
  Future<void> waitForGone(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (finder.evaluate().isEmpty) return;
    }
    fail('等不到消失：$finder');
  }

  Future<void> tapAndSettle(
    WidgetTester tester,
    Finder finder, {
    Finder? waitFor,
  }) async {
    await tester.tap(finder);
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (waitFor != null && waitFor.evaluate().isNotEmpty) break;
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
    }
    await tester.pump(const Duration(milliseconds: 500));
  }

  testWidgets('ICS 入口：先弹开学日期确认，取消后停留在导入页', (tester) async {
    await pumpImportPage(tester);

    await tapAndSettle(
      tester,
      find.text('导入 ICS 日历文件'),
      waitFor: find.text('确认开学日期'),
    );
    expect(find.text('确认开学日期'), findsOneWidget);
    expect(find.text('2026年9月7日'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await waitForGone(tester, find.text('确认开学日期'));
    expect(find.text('确认开学日期'), findsNothing);
    expect(find.text('导入 ICS 日历文件'), findsOneWidget);
    await tester.pump(const Duration(seconds: 11));
  });

  testWidgets('网页入口：不弹开学日期确认，直接进选校器', (tester) async {
    await pumpImportPage(tester);

    await tapAndSettle(
      tester,
      find.text('从教务官网导入'),
      waitFor: find.text('选择学校'),
    );
    expect(find.text('选择学校'), findsOneWidget);
    expect(find.text('确认开学日期'), findsNothing);

    final pickerContext = tester.element(find.text('选择学校'));
    Navigator.of(pickerContext).pop();
    await waitForGone(tester, find.text('选择学校'));
    expect(find.text('从教务官网导入'), findsOneWidget);
    await tester.pump(const Duration(seconds: 11));
  });

  testWidgets('图片入口：不弹开学日期确认，弹出拍照/相册选择', (tester) async {
    await pumpImportPage(tester);

    await tapAndSettle(
      tester,
      find.text('拍照 / 相册识别课表'),
      waitFor: find.text('拍照'),
    );
    expect(find.text('拍照'), findsOneWidget);
    expect(find.text('从相册选择'), findsOneWidget);
    expect(find.text('确认开学日期'), findsNothing);
    await tester.pump(const Duration(seconds: 11));
  });

  testWidgets('PDF 入口：不弹开学日期确认（无插件时走导入失败）', (tester) async {
    await pumpImportPage(tester);

    await tapAndSettle(
      tester,
      find.text('导入 PDF 课表文件'),
      waitFor: find.text('导入失败'),
    );
    expect(find.text('导入失败'), findsOneWidget);
    expect(find.text('确认开学日期'), findsNothing);
    await tester.pump(const Duration(seconds: 11));
  });
}
