import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoma_timetable/database/db_helper.dart';
import 'package:xiaoma_timetable/models/course.dart';
import 'package:xiaoma_timetable/models/course_override.dart';
import 'package:xiaoma_timetable/models/note.dart';
import 'package:xiaoma_timetable/models/semester.dart';
import 'package:xiaoma_timetable/models/time_slot.dart';
import 'package:xiaoma_timetable/utils/backup_codec.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// JSON 备份编解码 + 恢复入库测试
///
/// encode/decode 为纯逻辑测试；restore 用 sqflite_common_ffi 内存库跑真实 SQL，
/// 验证「清空旧数据、外键重映射、设置覆盖」三条核心语义。
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  /// 一份覆盖全部字段的标准备份（字段故意各不相同，便于往返断言）
  Map<String, dynamic> backupJson() => BackupCodec.encode(
        semesters: const [
          Semester(
              id: 1,
              name: '大三上',
              startDate: '2026-09-07',
              totalWeeks: 20,
              isCurrent: true),
          Semester(id: 2, name: '大三下', startDate: '2027-03-01', totalWeeks: 18),
        ],
        timeSlots: const [
          (
            semesterId: 1,
            slot: TimeSlot(section: 1, startTime: '08:00', endTime: '08:45'),
          ),
          (
            semesterId: 1,
            slot: TimeSlot(section: 2, startTime: '08:55', endTime: '09:40'),
          ),
        ],
        courses: const [
          Course(
            id: 11,
            semesterId: 1,
            name: '高等数学',
            teacher: '张老师',
            classroom: 'A101',
            colorValue: 0xFF6B8E7B,
            dayOfWeek: 1,
            startSection: 1,
            endSection: 2,
            weeks: [1, 2, 3],
            weekType: 0,
            note: '带教材',
            examDate: 1790000000000,
          ),
        ],
        overrides: const [
          CourseOverride(
              id: 21,
              courseId: 11,
              originalWeek: 2,
              targetWeek: CourseOverride.cancelFlag),
        ],
        settings: const {'theme_mode': 'dark', 'reminder_advance_minutes': '15'},
        now: DateTime(2026, 10, 15, 12, 0),
      );

  group('encode/decode 往返', () {
    test('往返后各模型字段完整保留', () {
      final data = BackupCodec.decode(jsonEncode(backupJson()));

      expect(data.semesters.length, 2);
      final s1 = data.semesters.first;
      expect(s1.name, '大三上');
      expect(s1.startDate, '2026-09-07');
      expect(s1.totalWeeks, 20);
      expect(s1.isCurrent, isTrue);

      expect(data.timeSlots.length, 2);
      expect(data.timeSlots.first.slot.startTime, '08:00');

      final c = data.courses.single;
      expect(c.name, '高等数学');
      expect(c.teacher, '张老师');
      expect(c.classroom, 'A101');
      expect(c.colorValue, 0xFF6B8E7B);
      expect(c.weeks, [1, 2, 3]);
      expect(c.note, '带教材');
      expect(c.examDate, 1790000000000);

      final o = data.courseOverrides.single;
      expect(o.originalWeek, 2);
      expect(o.isCancellation, isTrue);

      expect(data.appSettings['theme_mode'], 'dark');
      expect(data.appSettings['reminder_advance_minutes'], '15');
    });

    test('导出 JSON 带版本号与归属标记', () {
      final j = backupJson();
      expect(j['version'], BackupCodec.backupVersion);
      expect(j['app'], BackupCodec.appTag);
    });
  });

  group('decode 校验（坏文件必须在碰数据库前被拦下）', () {
    test('非 JSON 文本给出中文错误', () {
      expect(
        () => BackupCodec.decode('这不是JSON{'),
        throwsA(isA<BackupFormatException>()),
      );
    });

    test('版本过新拒绝导入并提示升级', () {
      final j = backupJson();
      j['version'] = 99;
      expect(
        () => BackupCodec.decode(jsonEncode(j)),
        throwsA(predicate((e) =>
            e is BackupFormatException && e.message.contains('版本过新'))),
      );
    });

    test('缺少学期数据拒绝（不像本 App 的备份）', () {
      final j = backupJson();
      j.remove('semesters');
      expect(
        () => BackupCodec.decode(jsonEncode(j)),
        throwsA(predicate((e) =>
            e is BackupFormatException && e.message.contains('没有学期数据'))),
      );
    });

    test('课程指向不存在的学期时报错并点名课程', () {
      final j = backupJson();
      (j['courses'] as List).first['semesterId'] = 999;
      expect(
        () => BackupCodec.decode(jsonEncode(j)),
        throwsA(predicate(
            (e) => e is BackupFormatException && e.message.contains('高等数学'))),
      );
    });

    test('两个学期都标 isCurrent 时归一为恰好一个（保留第一个）', () {
      final j = backupJson();
      (j['semesters'] as List)[1]['isCurrent'] = 1;
      final data = BackupCodec.decode(jsonEncode(j));
      expect(data.semesters.where((s) => s.isCurrent).length, 1);
      expect(data.semesters.first.isCurrent, isTrue);
      expect(data.semesters.last.isCurrent, isFalse);
    });

    test('完全没有 isCurrent 时回退第一个学期（保证恢复后有当前学期）', () {
      final j = backupJson();
      (j['semesters'] as List)[0]['isCurrent'] = 0;
      final data = BackupCodec.decode(jsonEncode(j));
      expect(data.semesters.first.isCurrent, isTrue);
      expect(data.semesters.last.isCurrent, isFalse);
    });
  });

  group('restore 恢复入库（ffi 内存库跑真实 SQL）', () {
    late Database db;

    setUp(() async {
      db = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: 2,
          onCreate: (d, v) => DbHelper.instance.createSchema(d),
        ),
      );
      // createSchema 自带「旧数据」：默认学期 + 默认节次时间，正好用来验证被清空
    });

    tearDown(() => db.close());

    test('清空旧数据、重映射外键、覆盖设置', () async {
      // 旧数据确实存在
      expect(await db.query('semesters'), isNotEmpty);
      expect((await db.query('time_slots')).length, defaultTimeSlots.length);

      final data = BackupCodec.decode(jsonEncode(backupJson()));
      final summary = await BackupCodec.restore(db, data);
      expect(summary.semesters, 2);
      expect(summary.courses, 1);
      expect(summary.courseOverrides, 1);
      expect(summary.timeSlots, 2);

      // 旧默认学期被清掉，新学期按备份顺序重建，isCurrent 唯一
      final semesters = await db.query('semesters', orderBy: 'id ASC');
      expect(semesters.length, 2);
      expect(semesters.first['name'], '大三上');
      expect(semesters.first['isCurrent'], 1);
      expect(semesters.last['isCurrent'], 0);
      final newFirstId = semesters.first['id'] as int;

      // 课程 semesterId 重映射到新学期 id（不能照抄备份里的旧 id=1 之外乱指）
      final courses = await db.query('courses');
      expect(courses.single['semesterId'], newFirstId);
      expect(courses.single['name'], '高等数学');
      expect(courses.single['examDate'], 1790000000000);
      expect(courses.single['weeksJson'], '[1,2,3]');

      // 调课记录 courseId 重映射到新课程 id
      final overrides = await db.query('course_overrides');
      expect(overrides.single['courseId'], courses.single['id']);
      expect(overrides.single['targetWeek'], CourseOverride.cancelFlag);

      // 节次时间被备份覆盖（12 条 → 2 条）
      expect((await db.query('time_slots')).length, 2);

      // app_settings 被备份覆盖
      final settings = {
        for (final r in await db.query('app_settings'))
          r['key'] as String: r['value'] as String,
      };
      expect(settings['theme_mode'], 'dark');
    });

    test('恢复后全局有且仅有一个当前学期', () async {
      final data = BackupCodec.decode(jsonEncode(backupJson()));
      await BackupCodec.restore(db, data);
      final currents =
          await db.query('semesters', where: 'isCurrent = 1');
      expect(currents.length, 1);
      expect(currents.first['name'], '大三上');
    });
  });

  group('2.0.0 复审 B1/B2 与 2.1.3 调整：备注进备份 + 设置原样进备份', () {
    test('encode 带 notes 段，decode 往返一致', () {
      final json = BackupCodec.encode(
        semesters: const [
          Semester(
              id: 1,
              name: '大三上',
              startDate: '2026-09-07',
              totalWeeks: 20,
              isCurrent: true),
        ],
        timeSlots: const [],
        courses: const [],
        overrides: const [],
        settings: const {},
        notes: const [
          Note(id: 5, date: '2026-10-23', content: '交作业', createdAt: 123),
        ],
      );
      expect(json['version'], 4);
      final data = BackupCodec.decode(jsonEncode(json));
      expect(data.notes.length, 1);
      expect(data.notes.single.date, '2026-10-23');
      expect(data.notes.single.content, '交作业');
    });

    test('旧版 v2 备份（无 notes 段）decode 按空列表兼容', () {
      final json = backupJson();
      json['version'] = 2;
      json.remove('notes');
      final data = BackupCodec.decode(jsonEncode(json));
      expect(data.notes, isEmpty);
    });

    // g 274/275 第一轮建议 (d)：v3 备份的作息没有 semesterId 字段，
    // decode 应全部归到备份里的当前学期名下，不丢、不报错。
    test('旧版 v3 备份（作息无 semesterId）decode 归到当前学期', () {
      final json = backupJson();
      json['version'] = 3;
      json['timeSlots'] = [
        {'section': 1, 'startTime': '08:00', 'endTime': '08:45'},
        {'section': 2, 'startTime': '08:55', 'endTime': '09:40'},
      ];
      final data = BackupCodec.decode(jsonEncode(json));
      expect(data.timeSlots.length, 2);
      expect(data.timeSlots.first.semesterId, 1);
      expect(data.timeSlots.first.slot.startTime, '08:00');
      expect(data.timeSlots.last.semesterId, 1);
    });

    test('encode 原样带入设置键（2.1.3：App 内已无凭据类设置需剔除）', () {
      final json = BackupCodec.encode(
        semesters: const [],
        timeSlots: const [],
        courses: const [],
        overrides: const [],
        settings: const {
          'theme_mode': 'dark',
          'reminder_enabled': '1',
          'ui_settings': '{"fontSize":2}',
        },
      );
      final settings = json['appSettings'] as Map<String, dynamic>;
      expect(settings.length, 3);
      expect(settings['theme_mode'], 'dark');
      expect(settings['reminder_enabled'], '1');
      expect(settings['ui_settings'], '{"fontSize":2}');
    });

    test('restore 全量覆盖设置与备注', () async {
      final db = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: 3,
          onCreate: (d, v) => DbHelper.instance.createSchema(d),
        ),
      );
      try {
        // 本机既有状态：一个设置键 + 一条旧备注
        await db.insert('app_settings', {'key': 'theme_mode', 'value': 'light'});
        await db.insert('notes', {
          'date': '2026-01-01',
          'content': '本机旧备注',
          'createdAt': 1,
        });
        // 备份里带一条新备注与一份完整设置
        final json = BackupCodec.encode(
          semesters: const [
            Semester(
                id: 1,
                name: '大三上',
                startDate: '2026-09-07',
                totalWeeks: 20,
                isCurrent: true),
          ],
          timeSlots: const [],
          courses: const [],
          overrides: const [],
          settings: const {'theme_mode': 'dark'},
          notes: const [
            Note(id: 9, date: '2026-10-23', content: '备份里的备注', createdAt: 2),
          ],
        );
        await BackupCodec.restore(db, BackupCodec.decode(jsonEncode(json)));
        final notes = await db.query('notes');
        expect(notes.length, 1);
        expect(notes.single['content'], '备份里的备注');
        final settingRows = await db.query('app_settings',
            where: 'key = ?', whereArgs: ['theme_mode']);
        expect(settingRows.single['value'], 'dark');
      } finally {
        await db.close();
      }
    });

    test('旧备份里带遗留设置键：按普通设置落库，不影响其它数据', () async {
      // 2.1.3 起不再有「凭据键不进备份」的剔除名单，老备份里的遗留键会照常恢复。
      // 这里锁住这个行为：它们只是惰性数据（App 里没有任何读取方），
      // 但不能因此让整份备份恢复失败，也不能吞掉同批次里的正常设置。
      final db = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: 3,
          onCreate: (d, v) => DbHelper.instance.createSchema(d),
        ),
      );
      try {
        final json = backupJson();
        // encode 出来的 appSettings 可能来自 const 字面量（不可修改），先拷一份
        final settings = Map<String, dynamic>.from(
          json['appSettings'] as Map,
        );
        settings['legacy_retired_key'] = 'stale-value';
        settings['theme_mode'] = 'dark';
        json['appSettings'] = settings;
        final summary = await BackupCodec.restore(
          db,
          BackupCodec.decode(jsonEncode(json)),
        );
        expect(summary.semesters, 2);
        final rows = await db.query('app_settings',
            where: 'key = ?', whereArgs: ['legacy_retired_key']);
        expect(rows.single['value'], 'stale-value');
        final themeRows = await db.query('app_settings',
            where: 'key = ?', whereArgs: ['theme_mode']);
        expect(themeRows.single['value'], 'dark');
      } finally {
        await db.close();
      }
    });
  });

  group('P0-5 恢复补 updatedAt（遗留同步键按普通设置原样恢复）', () {
    late Database db;

    setUp(() async {
      db = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: 5,
          onCreate: (d, v) => DbHelper.instance.createSchema(d),
        ),
      );
    });

    tearDown(() => db.close());

    test('恢复后 courses/notes 补 updatedAt，遗留同步键不再强制归零', () async {
      // 备份里故意带一个旧同步水位键，验证 2.1.7 起不再强制归零、
      // 而是作为普通惰性设置原样恢复（云同步整线已删除）
      final json = BackupCodec.encode(
        semesters: const [
          Semester(
              id: 1,
              name: '大三上',
              startDate: '2026-09-07',
              totalWeeks: 20,
              isCurrent: true),
        ],
        timeSlots: const [],
        courses: const [
          Course(
            id: 11,
            semesterId: 1,
            name: '高等数学',
            colorValue: 0xFF6B8E7B,
            dayOfWeek: 1,
            startSection: 1,
            endSection: 2,
            weeks: [1, 2, 3],
          ),
        ],
        overrides: const [],
        settings: const {'supabase_last_sync_at': '999999999'},
        notes: const [
          Note(id: 9, date: '2026-10-23', content: '交作业', createdAt: 2),
        ],
      );
      await BackupCodec.restore(db, BackupCodec.decode(jsonEncode(json)));

      final course = (await db.query('courses')).single;
      expect(course['updatedAt'], isA<int>());

      final note = (await db.query('notes')).single;
      expect(note['updatedAt'], isA<int>());

      final watermark = await db.query('app_settings',
          where: 'key = ?', whereArgs: ['supabase_last_sync_at']);
      expect(watermark.single['value'], '999999999');
    });
  });
}
