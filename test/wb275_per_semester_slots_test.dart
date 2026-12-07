import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:xiaoma_timetable/database/dao.dart';
import 'package:xiaoma_timetable/database/db_helper.dart';
import 'package:xiaoma_timetable/models/semester.dart';
import 'package:xiaoma_timetable/models/time_slot.dart';

/// WB_SPEC_275：一个课表一个作息，不要全局。
///
/// 覆盖：
/// 1. v7 → v8 迁移：旧全局作息（大连 14 节）复制给"最近更新过课程的学期"
///    （《Whm》，2026-12-05 刚重导），其它学期不预填（走预设/默认兜底）。
/// 2. Dao：同一节次在两个学期可存不同时间；改 A 学期不影响 B 学期；
///    删学期联同删作息（外键级联）。
/// 3. 全仓红线：无参读/写全局作息的入口已全部删除（本文件只调带 semesterId 的接口）。
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('v7 -> v8 迁移', () {
    late String dbPath;

    setUp(() {
      dbPath = p.join(
        Directory.systemTemp.path,
        'xiaoma_migration_275_${DateTime.now().microsecondsSinceEpoch}.db',
      );
    });

    tearDown(() async {
      try {
        await databaseFactory.deleteDatabase(dbPath);
      } catch (_) {}
    });

    /// 按 v7 建库：旧 time_slots（无 semesterId）+ semesters + courses。
    Future<Database> openV7() => databaseFactory.openDatabase(
          dbPath,
          options: OpenDatabaseOptions(
            version: 7,
            onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
            onCreate: (db, v) async {
              await db.execute('''
                CREATE TABLE semesters (
                  id INTEGER PRIMARY KEY AUTOINCREMENT,
                  name TEXT NOT NULL,
                  startDate TEXT NOT NULL,
                  totalWeeks INTEGER NOT NULL DEFAULT 20,
                  isCurrent INTEGER NOT NULL DEFAULT 0
                )
              ''');
              await db.execute('''
                CREATE TABLE time_slots (
                  section INTEGER PRIMARY KEY,
                  startTime TEXT NOT NULL,
                  endTime TEXT NOT NULL
                )
              ''');
              await db.execute('''
                CREATE TABLE courses (
                  id INTEGER PRIMARY KEY AUTOINCREMENT,
                  semesterId INTEGER NOT NULL,
                  name TEXT NOT NULL,
                  teacher TEXT,
                  classroom TEXT,
                  colorValue INTEGER NOT NULL,
                  dayOfWeek INTEGER NOT NULL,
                  startSection INTEGER NOT NULL,
                  endSection INTEGER NOT NULL,
                  weeksJson TEXT NOT NULL,
                  weekType INTEGER NOT NULL DEFAULT 0,
                  note TEXT,
                  examDate INTEGER,
                  examEndTime TEXT,
                  examPlace TEXT,
                  updatedAt INTEGER,
                  FOREIGN KEY (semesterId) REFERENCES semesters(id)
                    ON DELETE CASCADE
                )
              ''');
            },
          ),
        );

    /// 按 v8 打开（触发真实 upgradeSchema）。
    Future<Database> openV8() => databaseFactory.openDatabase(
          dbPath,
          options: OpenDatabaseOptions(
            version: 8,
            onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
            onCreate: (db, v) => DbHelper.instance.createSchema(db),
            onUpgrade: (db, from, to) =>
                DbHelper.instance.upgradeSchema(db, from, to),
          ),
        );

    test('旧全局大连 14 节归最近更新的学期，其它学期不预填', () async {
      final v7 = await openV7();
      // 两学期：1 大三下（浙师大）、6 《Whm》（大连）。
      await v7.insert('semesters', {
        'id': 1,
        'name': '大三下',
        'startDate': '2026-09-07',
        'totalWeeks': 20,
        'isCurrent': 1,
      });
      await v7.insert('semesters', {
        'id': 6,
        'name': '《Whm》',
        'startDate': '2026-09-01',
        'totalWeeks': 20,
        'isCurrent': 0,
      });
      // 旧全局作息：大连 14 节（只写关键几节断言用）。
      const dalian = [
        (1, '08:00', '08:45'),
        (10, '16:55', '17:40'),
        (13, '20:10', '20:55'),
        (14, '21:00', '21:45'),
      ];
      for (final (sec, st, et) in dalian) {
        await v7.insert('time_slots', {
          'section': sec,
          'startTime': st,
          'endTime': et,
        });
      }
      // 大三下的课 updatedAt 较早；《Whm》的课 updatedAt 最新（刚重导）。
      await v7.insert('courses', {
        'semesterId': 1,
        'name': '药物化学',
        'colorValue': 0xFF000000,
        'dayOfWeek': 1,
        'startSection': 1,
        'endSection': 2,
        'weeksJson': '[1,2]',
        'updatedAt': 1000,
      });
      await v7.insert('courses', {
        'semesterId': 6,
        'name': '渔业简史',
        'colorValue': 0xFF000000,
        'dayOfWeek': 3,
        'startSection': 11,
        'endSection': 13,
        'weeksJson': '[6,7]',
        'updatedAt': 2000,
      });
      await v7.close();

      final db = await openV8();

      // 《Whm》拿到旧全局作息（大连 14 节）。
      final whm = await db.query(
        'time_slots',
        where: 'semesterId = ?',
        whereArgs: [6],
        orderBy: 'section ASC',
      );
      expect(whm.length, 4);
      expect(whm[1]['section'], 10);
      expect(whm[1]['startTime'], '16:55');
      expect(whm[1]['endTime'], '17:40');
      expect(whm[3]['section'], 14);
      expect(whm[3]['endTime'], '21:45');
      // 大三下不预填（走预设/默认兜底，浙师大默认 13 节）。
      final zjnu = await db.query(
        'time_slots',
        where: 'semesterId = ?',
        whereArgs: [1],
      );
      expect(zjnu, isEmpty);
      await db.close();
    });
  });

  group('Dao 分学期作息', () {
    late Database db;

    setUp(() async {
      db = await databaseFactory.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: 8,
          onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
          onCreate: (d, v) => DbHelper.instance.createSchema(d),
          onUpgrade: (d, from, to) =>
              DbHelper.instance.upgradeSchema(d, from, to),
        ),
      );
      DbHelper.instance.useDatabaseForTest(db);
    });

    tearDown(() async {
      await db.close();
    });

    test('同一节次两个学期可存不同时间，互不影响', () async {
      // createSchema 播种了默认学期（id 1）与默认作息；再建一个学期。
      final id2 = await Dao.instance.insertSemester(
        const Semester(name: '《Whm》', startDate: '2026-09-01'),
      );
      // 把默认学期的第 10 节改成浙师大时间，把《Whm》的第 10 节写成大连时间。
      await Dao.instance.updateTimeSlot(
        const TimeSlot(section: 10, startTime: '18:00', endTime: '18:40'),
        semesterId: 1,
      );
      await Dao.instance.updateTimeSlot(
        const TimeSlot(section: 10, startTime: '16:55', endTime: '17:40'),
        semesterId: id2,
      );
      final s1 = await Dao.instance.getTimeSlots(semesterId: 1);
      final s2 = await Dao.instance.getTimeSlots(semesterId: id2);
      expect(s1.firstWhere((s) => s.section == 10).startTime, '18:00');
      expect(s2.firstWhere((s) => s.section == 10).startTime, '16:55');
      // 再改 A 学期的第 10 节，B 学期不受影响。
      await Dao.instance.updateTimeSlot(
        const TimeSlot(section: 10, startTime: '18:10', endTime: '18:50'),
        semesterId: 1,
      );
      final s2After = await Dao.instance.getTimeSlots(semesterId: id2);
      expect(s2After.firstWhere((s) => s.section == 10).startTime, '16:55');
    });

    test('删学期联同删掉该学期作息', () async {
      final id2 = await Dao.instance.insertSemester(
        const Semester(name: '《Whm》', startDate: '2026-09-01'),
      );
      await Dao.instance.updateTimeSlot(
        const TimeSlot(section: 14, startTime: '21:00', endTime: '21:45'),
        semesterId: id2,
      );
      expect(
        (await Dao.instance.getTimeSlots(semesterId: id2)).length,
        1,
      );
      await Dao.instance.deleteSemester(id2);
      expect(
        (await Dao.instance.getTimeSlots(semesterId: id2)),
        isEmpty,
      );
    });
  });
}
