import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoma_timetable/services/notification_service.dart';

/// WB_SPEC_267：渠道重要性迁移判定（纯函数）。
/// 锁屏折叠修法的底线：删渠道前必须先确认「该删」——用户关掉的渠道、新装、
/// 已是 DEFAULT 以上的渠道、已迁移过的，一律不动；只删开着的 MIN/LOW。
void main() {
  group('shouldMigrateChannelImportance', () {
    test('新装（渠道不存在）不删', () {
      expect(
        shouldMigrateChannelImportance(
          existing: null,
          alreadyMigrated: false,
        ),
        isFalse,
      );
    });

    test('用户关掉的渠道（NONE）不动', () {
      expect(
        shouldMigrateChannelImportance(
          existing: Importance.none,
          alreadyMigrated: false,
        ),
        isFalse,
      );
    });

    test('LOW 删了重建', () {
      expect(
        shouldMigrateChannelImportance(
          existing: Importance.low,
          alreadyMigrated: false,
        ),
        isTrue,
      );
    });

    test('MIN 删了重建', () {
      expect(
        shouldMigrateChannelImportance(
          existing: Importance.min,
          alreadyMigrated: false,
        ),
        isTrue,
      );
    });

    test('已是 DEFAULT 不动', () {
      expect(
        shouldMigrateChannelImportance(
          existing: Importance.defaultImportance,
          alreadyMigrated: false,
        ),
        isFalse,
      );
    });

    test('HIGH 不动', () {
      expect(
        shouldMigrateChannelImportance(
          existing: Importance.high,
          alreadyMigrated: false,
        ),
        isFalse,
      );
    });

    test('已迁移过不再删', () {
      expect(
        shouldMigrateChannelImportance(
          existing: Importance.low,
          alreadyMigrated: true,
        ),
        isFalse,
      );
    });
  });

  group('channelId 新旧一致', () {
    test('新渠道 ID 与旧渠道 ID 不同（同 ID 重建会被系统恢复旧设置）', () {
      expect(kOngoingCourseChannelId, isNot(kLegacyOngoingCourseChannelId));
      expect(kNoteChannelId, isNot(kLegacyNoteChannelId));
      expect(kOngoingCourseChannelId, 'ongoing_course_channel_v2');
      expect(kNoteChannelId, 'note_ongoing_channel_v2');
      expect(kLegacyOngoingCourseChannelId, 'ongoing_course_channel');
      expect(kLegacyNoteChannelId, 'note_ongoing_channel');
    });
  });

  group('planChannelMigration', () {
    test('两个旧渠道都不存在：什么都不做，写 flag', () {
      final plan = planChannelMigration(
        ongoingExisting: null,
        noteExisting: null,
      );
      expect(plan.deleteIds, isEmpty);
      expect(plan.disableOngoing, isFalse);
      expect(plan.keepNoteDisabled, isFalse);
      expect(plan.writeFlag, isTrue);
    });

    test('今日课程旧渠道被关掉：同步关开关并删旧渠道', () {
      final plan = planChannelMigration(
        ongoingExisting: Importance.none,
        noteExisting: null,
      );
      expect(plan.deleteIds, [kLegacyOngoingCourseChannelId]);
      expect(plan.disableOngoing, isTrue);
      expect(plan.keepNoteDisabled, isFalse);
      expect(plan.writeFlag, isTrue);
    });

    test('备注旧渠道被关掉：保持禁用，不删不建，不写 flag', () {
      final plan = planChannelMigration(
        ongoingExisting: null,
        noteExisting: Importance.none,
      );
      expect(plan.deleteIds, isEmpty);
      expect(plan.disableOngoing, isFalse);
      expect(plan.keepNoteDisabled, isTrue);
      expect(plan.writeFlag, isFalse);
    });

    test('两个旧渠道都被关掉：今日课程同步关开关并删，备注保持禁用不写 flag', () {
      final plan = planChannelMigration(
        ongoingExisting: Importance.none,
        noteExisting: Importance.none,
      );
      expect(plan.deleteIds, [kLegacyOngoingCourseChannelId]);
      expect(plan.disableOngoing, isTrue);
      expect(plan.keepNoteDisabled, isTrue);
      expect(plan.writeFlag, isFalse);
    });

    test('两个旧渠道都是 LOW：都删，写 flag', () {
      final plan = planChannelMigration(
        ongoingExisting: Importance.low,
        noteExisting: Importance.low,
      );
      expect(
        plan.deleteIds,
        [kLegacyOngoingCourseChannelId, kLegacyNoteChannelId],
      );
      expect(plan.disableOngoing, isFalse);
      expect(plan.keepNoteDisabled, isFalse);
      expect(plan.writeFlag, isTrue);
    });

    test('今日课程旧渠道已是 DEFAULT：不管，写 flag', () {
      final plan = planChannelMigration(
        ongoingExisting: Importance.defaultImportance,
        noteExisting: null,
      );
      expect(plan.deleteIds, isEmpty);
      expect(plan.disableOngoing, isFalse);
      expect(plan.keepNoteDisabled, isFalse);
      expect(plan.writeFlag, isTrue);
    });

    test('今日课程关掉、备注是 LOW：前者同步关开关并删，后者也删，写 flag', () {
      final plan = planChannelMigration(
        ongoingExisting: Importance.none,
        noteExisting: Importance.low,
      );
      expect(
        plan.deleteIds,
        [kLegacyOngoingCourseChannelId, kLegacyNoteChannelId],
      );
      expect(plan.disableOngoing, isTrue);
      expect(plan.keepNoteDisabled, isFalse);
      expect(plan.writeFlag, isTrue);
    });
  });
}
