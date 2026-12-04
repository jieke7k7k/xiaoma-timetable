import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:xiaoma_timetable/models/course.dart';
import 'package:xiaoma_timetable/models/course_override.dart';
import 'package:xiaoma_timetable/models/semester.dart';
import 'package:xiaoma_timetable/models/time_slot.dart';
import 'package:xiaoma_timetable/models/ui_settings.dart';
import 'package:xiaoma_timetable/pages/week_view_page.dart';
import 'package:xiaoma_timetable/providers/providers.dart';
import 'package:xiaoma_timetable/ui/grid_metrics.dart';
import 'package:xiaoma_timetable/utils/sunday_dialog.dart';
import 'package:xiaoma_timetable/utils/time_slots_checker.dart';
import 'package:xiaoma_timetable/widgets/course_card.dart';

/// WB_SPEC_271 §1：2.18.0 真机 14 行复现（用户场景：作息 14 条、课程最多 12 节）。
///
/// 真机事实（2026-12-04 他确认）：《Whm》28 门课、最多 12 节；作息表 14 条
/// （大连 12 节 + 浙师大 13/14 节残留）；重启后仍显示 14 行。
/// 按 270 口径 effectiveSectionCount(slots=14, maxEnd=12) 应得 12 行。
/// 本测试把周视图真泵起来，断言时间轴只到 12 节（无 13/14 号）。
void main() {
  setUp(() {
    PackageInfo.setMockInitialValues(
      appName: '小马课表',
      packageName: 'com.example.simple_timetable',
      version: '2.18.0',
      buildNumber: '58',
      buildSignature: '',
    );
    final now = DateTime.now();
    final monday = now.subtract(Duration(days: now.weekday - 1));
    sundayDialogNow = () => monday;
  });

  tearDown(() {
    sundayDialogNow = DateTime.now;
  });

  Course course({
    required String name,
    required int day,
    required int start,
    required int end,
    required List<int> weeks,
  }) =>
      Course(
        semesterId: 1,
        name: name,
        colorValue: 0xFF6B8E7B,
        dayOfWeek: day,
        startSection: start,
        endSection: end,
        weeks: weeks,
      );

  Semester semester() => const Semester(
        name: 'Whm',
        startDate: '2026-09-01',
        totalWeeks: 20,
        isCurrent: true,
      );

  /// 真机作息 14 条：大连 12 节 + 浙师大 13/14 节残留。
  List<TimeSlot> slots14() => const [
        TimeSlot(section: 1, startTime: '08:00', endTime: '08:45'),
        TimeSlot(section: 2, startTime: '08:50', endTime: '09:35'),
        TimeSlot(section: 3, startTime: '09:50', endTime: '10:35'),
        TimeSlot(section: 4, startTime: '10:40', endTime: '11:25'),
        TimeSlot(section: 5, startTime: '11:30', endTime: '12:15'),
        TimeSlot(section: 6, startTime: '13:30', endTime: '14:15'),
        TimeSlot(section: 7, startTime: '14:20', endTime: '15:05'),
        TimeSlot(section: 8, startTime: '15:15', endTime: '16:00'),
        TimeSlot(section: 9, startTime: '16:10', endTime: '16:55'),
        TimeSlot(section: 10, startTime: '18:00', endTime: '18:45'),
        TimeSlot(section: 11, startTime: '18:50', endTime: '19:35'),
        TimeSlot(section: 12, startTime: '19:45', endTime: '20:30'),
        TimeSlot(section: 13, startTime: '20:30', endTime: '21:10'),
        TimeSlot(section: 14, startTime: '21:20', endTime: '22:00'),
      ];

  /// 按他核对页建模：最多 12 节（周三 10-12 节晚课），第 5 周有课。
  List<Course> courses() => [
        course(
          name: '水分分析化学',
          day: 1,
          start: 1,
          end: 2,
          weeks: [1, 2, 3, 5, 6, 7],
        ),
        course(
          name: '水资源利用与保护',
          day: 2,
          start: 1,
          end: 2,
          weeks: [2, 3, 5, 6, 7, 8],
        ),
        course(
          name: '泵与泵站',
          day: 5,
          start: 1,
          end: 2,
          weeks: [3, 5, 6, 7, 8, 9, 10, 11],
        ),
        course(
          name: '流体力学基础与水力学A',
          day: 1,
          start: 3,
          end: 4,
          weeks: [1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 14, 15],
        ),
        course(
          name: '环境保护概论',
          day: 2,
          start: 3,
          end: 4,
          weeks: [7, 8, 9, 10, 11],
        ),
        course(
          name: '给排水专业基础实验',
          day: 2,
          start: 8,
          end: 11,
          weeks: [1, 2, 3, 5],
        ),
        course(
          name: '晚课',
          day: 3,
          start: 10,
          end: 12,
          weeks: [2, 3, 4, 5, 6, 7, 8, 9],
        ),
        course(
          name: '午后课',
          day: 4,
          start: 6,
          end: 7,
          weeks: [1, 2, 3, 4, 5],
        ),
      ];

  List<Override> overrides(List<Course> list) => [
        currentSemesterProvider.overrideWith(
          () => _FakeSemesterNotifier(semester()),
        ),
        coursesProvider.overrideWith(() => _FakeCoursesNotifier(list)),
        courseOverridesProvider.overrideWith(() => _FakeOverridesNotifier()),
        timeSlotsProvider.overrideWith(() => _FakeSlotsNotifier(slots14())),
        uiSettingsProvider.overrideWith(
          () => _FakeUiNotifier(const UiSettings(autoFitHeight: false)),
        ),
        displayWeekProvider.overrideWith(() => _FixedWeek(5)),
        showOtherWeeksProvider.overrideWith(() => _FixedShowOther(false)),
        autoCollapseWeekendProvider.overrideWith(
          () => _FixedAutoCollapse(false),
        ),
        segmentSettingsProvider.overrideWith(
          () => _FakeSegmentNotifier(5, 9),
        ),
        bandSettingsProvider.overrideWith(() => _FakeBandNotifier()),
      ];

  Future<void> pumpWeekView(
    WidgetTester tester, {
    required List<Course> list,
  }) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await HttpOverrides.runZoned(
        () async {
          await tester.pumpWidget(
            ProviderScope(
              overrides: overrides(list),
              child: const MaterialApp(home: WeekViewPage()),
            ),
          );
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 500));
        },
        createHttpClient: (_) => throw const SocketException('测试环境阻断网络'),
      );
    });
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    for (var i = 0; i < 25; i++) {
      if (find.byType(CourseCard).evaluate().isNotEmpty) return;
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> finishWeekView(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(seconds: 11));
  }

  group('WB_SPEC_271 §1 真机 14 行复现', () {
    testWidgets('作息 14 条、课程最多 12 节：第 5 周只显示到 12 节', (tester) async {
      await pumpWeekView(tester, list: courses());
      expect(find.byType(CourseCard), findsWidgets);
      // 时间轴节次号只到 12：13/14 号不存在
      expect(find.text('12'), findsWidgets);
      expect(find.text('13'), findsNothing);
      expect(find.text('14'), findsNothing);
      await finishWeekView(tester);
    });

    testWidgets('对照：无课程时沿用全部作息，显示 14 行', (tester) async {
      await pumpWeekView(tester, list: const []);
      expect(find.text('14'), findsWidgets);
      await finishWeekView(tester);
    });
  });

  group('WB_SPEC_271 SS1(B) 行数忽略超出作息的课', () {
    test('作息 14 条、真课最多 12 节、幽灵课在 15 节：行数 12', () {
      final phantom = course(
        name: '实践课程：泵与泵站课程设计',
        day: 1,
        start: 15,
        end: 15,
        weeks: const [1, 16],
      );
      expect(
        TimeSlotsChecker.effectiveSectionCount(
          slots: slots14(),
          courses: [...courses(), phantom],
        ),
        12,
      );
    });

    test('只有幽灵课：回落到全部作息', () {
      final phantom = course(
        name: '实践课程：泵与泵站课程设计',
        day: 1,
        start: 15,
        end: 15,
        weeks: const [1, 16],
      );
      expect(
        TimeSlotsChecker.effectiveSectionCount(
          slots: slots14(),
          courses: [phantom],
        ),
        14,
      );
    });
  });
}

// ---------------------------------------------------------------------------
// 假 notifier（沿用 wb240 的模式：build 直接返回固定值）
// ---------------------------------------------------------------------------

class _FakeUiNotifier extends UiSettingsNotifier {
  _FakeUiNotifier(this.value);

  UiSettings value;

  @override
  Future<UiSettings> build() async => value;
}

class _FakeCoursesNotifier extends CoursesNotifier {
  _FakeCoursesNotifier(this.courses);

  final List<Course> courses;

  @override
  Future<List<Course>> build() async => courses;
}

class _FakeSemesterNotifier extends CurrentSemesterNotifier {
  _FakeSemesterNotifier(this.semester);

  final Semester semester;

  @override
  Future<Semester> build() async => semester;
}

class _FakeOverridesNotifier extends CourseOverridesNotifier {
  @override
  Future<List<CourseOverride>> build() async => const [];
}

class _FakeSlotsNotifier extends TimeSlotsNotifier {
  _FakeSlotsNotifier(this.slots);

  final List<TimeSlot> slots;

  @override
  Future<List<TimeSlot>> build() async => slots;
}

class _FakeSegmentNotifier extends SegmentSettingsNotifier {
  _FakeSegmentNotifier(this.lunch, this.dinner);

  final int lunch;
  final int dinner;

  @override
  Future<SegmentSettings> build() async =>
      SegmentSettings(lunchAfterSection: lunch, dinnerAfterSection: dinner);
}

class _FakeBandNotifier extends BandSettingsNotifier {
  @override
  Future<BandSettings> build() async => const BandSettings();
}

class _FixedWeek extends DisplayWeekNotifier {
  _FixedWeek(this.week);

  final int week;

  @override
  int build() => week;
}

class _FixedShowOther extends ShowOtherWeeksNotifier {
  _FixedShowOther(this.value);

  final bool value;

  @override
  bool build() => value;
}

class _FixedAutoCollapse extends AutoCollapseWeekendNotifier {
  _FixedAutoCollapse(this.value);

  final bool value;

  @override
  bool build() => value;
}
