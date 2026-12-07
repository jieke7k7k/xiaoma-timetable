import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import '../database/dao.dart';
import '../database/db_helper.dart';
import '../utils/backup_codec.dart';
import 'fonts_service.dart';

/// 一份备份的组装结果：[json] 可直接落盘，[warnings] 是需要让用户知道的事
/// （如某个字体超过 8MB 没写进备份）。自动备份静默丢弃 warnings，
/// 手动导出由 UI 拼在提示里。
typedef BackupBundle = ({Map<String, dynamic> json, List<String> warnings});

/// 备份/导出文件服务（阶段五）
///
/// 只负责「文件怎么选、怎么存、怎么读」这类平台相关的脏活；
/// 数据的组装与校验在 [BackupCodec]（纯逻辑，可脱离文件系统单测）。
/// 异常一律向上抛，由 UI 层 catch 后转成中文提示，本层不做吞异常。
class BackupService {
  BackupService._();
  static final BackupService instance = BackupService._();

  /// 弹出系统文件选择器，让用户选一个 JSON 备份文件；取消返回 null
  Future<String?> pickJsonFile() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (files.isEmpty) return null;
    return files.first.path;
  }

  /// 读取并解析备份文件。只做内存校验、不写数据库 —— 落实「先校验后动手」：
  /// 任何格式问题都在用户确认覆盖之前暴露，此时现有数据零风险。
  Future<BackupData> readBackup(String path) async {
    final content = await File(path).readAsString();
    return BackupCodec.decode(content);
  }

  /// 组装一份完整备份（含自定义字体）。
  ///
  /// 手动导出与启动自动备份都走这里，保证两者格式永远一致（同一套 encode）。
  /// 字体先按体积过滤（[BackupCodec.collectFonts]），超限的不入备份，
  /// 理由以中文提示放进 [BackupBundle.warnings] 交 UI 展示。
  ///
  /// 备注（v3 起）与课表数据一起进备份；设置键由 encode 原样带入，本函数不需要
  /// （也不该）自己记得过滤什么。
  Future<BackupBundle> buildBackup({DateTime? now}) async {
    final pack = BackupCodec.collectFonts(await FontsService.readForBackup());
    final json = BackupCodec.encode(
      semesters: await Dao.instance.getAllSemesters(),
      timeSlots: await Dao.instance.getAllTimeSlots(),
      courses: await Dao.instance.getAllCourses(),
      overrides: await Dao.instance.getAllOverrides(),
      settings: await Dao.instance.getAllSettings(),
      notes: await Dao.instance.getAllNotes(),
      fonts: pack.fonts,
      now: now,
    );
    return (json: json, warnings: pack.warnings);
  }

  /// 执行恢复：单个事务内清空重建，失败自动回滚（细节见 BackupCodec.restore）。
  /// 成功后由调用方负责刷新 Provider 与通知/小组件联动。
  ///
  /// 字体文件（v2 备份才有）在数据库事务之外单独写回：文件 IO 不该进事务，
  /// 单个字体写失败也只跳过它自己，已经恢复好的课表数据不受影响。
  Future<RestoreSummary> restore(BackupData data) async {
    final db = await DbHelper.instance.database;
    final summary = await BackupCodec.restore(db, data);
    if (data.fonts.isNotEmpty) {
      await FontsService.restoreFonts(data.fonts);
    }
    // 无论备份是否携带字体文件，恢复事务结束后统一按数据库注册表重载内存列表，
    // 并剔除磁盘缺失的孤儿条目，避免残留恢复前的旧内存状态。
    await FontsService.init();
    return summary;
  }

  /// 通过系统「保存到…」选择器把文本写到用户选择的位置。
  /// Android 上传入 bytes 会让选择器直接落盘写入，返回最终保存路径；
  /// 用户取消返回 null。
  ///
  /// file_picker 13.x 的 saveFile 返回 Future<Uri?>，这里转成路径字符串，
  /// 与 [pickJsonFile] 的返回约定保持一致。
  Future<String?> saveTextFile({
    required String fileName,
    required String content,
    required String extension,
  }) async {
    final bytes = Uint8List.fromList(utf8.encode(content));
    final uri = await FilePicker.saveFile(
      dialogTitle: '选择保存位置',
      fileName: fileName,
      bytes: bytes,
    );
    if (uri == null) return null;
    // Android SAF 返回 content:// URI，调用 toFilePath() 会抛 UnsupportedError；
    // 仅 file:// 方案转本地路径，其余直接返回 URI 字符串。
    return uri.isScheme('file') ? uri.toFilePath() : uri.toString();
  }
}
