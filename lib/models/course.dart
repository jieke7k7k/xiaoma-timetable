import 'dart:convert';

/// 课程模型：对应数据库 courses 表
class Course {
  final int? id;
  final int semesterId; // 所属学期 id
  final String name; // 课程名
  final String? teacher; // 老师，可空
  final String? classroom; // 教室，可空
  final int colorValue; // ARGB 颜色整数
  final int dayOfWeek; // 星期几，1~7（周一为 1）
  final int startSection; // 开始节次
  final int endSection; // 结束节次
  final List<int> weeks; // 上课周次列表，如 [1,2,3,5]，入库时序列化为 JSON
  final int weekType; // 0-全部，1-单周，2-双周
  final String? note; // 备注，可空
  final int? examDate; // 考试日期时间戳（毫秒），可空，阶段五预留
  final String? examEndTime; // 考试结束时间 HH:mm，可空（云同步 2.1.0）
  final String? examPlace; // 考试地点，可空（云同步 2.1.0）

  const Course({
    this.id,
    required this.semesterId,
    required this.name,
    this.teacher,
    this.classroom,
    required this.colorValue,
    required this.dayOfWeek,
    required this.startSection,
    required this.endSection,
    required this.weeks,
    this.weekType = 0,
    this.note,
    this.examDate,
    this.examEndTime,
    this.examPlace,
  });

  Map<String, dynamic> toMap() => {
        if (id != null) 'id': id,
        'semesterId': semesterId,
        'name': name,
        'teacher': teacher,
        'classroom': classroom,
        'colorValue': colorValue,
        'dayOfWeek': dayOfWeek,
        'startSection': startSection,
        'endSection': endSection,
        'weeksJson': jsonEncode(weeks),
        'weekType': weekType,
        'note': note,
        'examDate': examDate,
        'examEndTime': examEndTime,
        'examPlace': examPlace,
      };

  factory Course.fromMap(Map<String, dynamic> map) {
    final rawStart = (map['startSection'] as num?)?.toInt() ?? 1;
    final startSection = rawStart < 1 ? 1 : rawStart;
    final rawEnd = (map['endSection'] as num?)?.toInt() ?? startSection;
    final endSection = rawEnd < startSection ? startSection : rawEnd;
    return Course(
      id: map['id'] as int?,
      semesterId: map['semesterId'] as int,
      name: map['name'] as String,
      teacher: map['teacher'] as String?,
      classroom: map['classroom'] as String?,
      colorValue: map['colorValue'] as int,
      // 容错：脏数据导致星期越界时钳制到 1~7，避免页面按星期下标取值崩溃
      dayOfWeek: (map['dayOfWeek'] as int? ?? 1).clamp(1, 7),
      startSection: startSection,
      endSection: endSection,
      // 容错：weeksJson 损坏时按空列表处理，避免解析异常导致闪退
      weeks: _parseWeeks(map['weeksJson'] as String?),
      weekType: map['weekType'] as int? ?? 0,
      note: map['note'] as String?,
      examDate: map['examDate'] as int?,
      examEndTime: map['examEndTime'] as String?,
      examPlace: map['examPlace'] as String?,
    );
  }

  static List<int> _parseWeeks(String? json) {
    if (json == null || json.isEmpty) return [];
    try {
      final decoded = jsonDecode(json);
      if (decoded is! List) return [];
      final weeks = decoded
          .whereType<num>()
          .map((e) => e.toInt())
          .where((w) => w > 0)
          .toSet()
          .toList()
        ..sort();
      return weeks;
    } catch (_) {
      return [];
    }
  }

  /// 判断某周次是否应该显示本课程（结合周次列表与单双周设置）
  bool isActiveInWeek(int week) {
    if (!weeks.contains(week)) return false;
    switch (weekType) {
      case 1:
        return week.isOdd;
      case 2:
        return week.isEven;
      default:
        return true;
    }
  }

  Course copyWith({
    int? id,
    int? semesterId,
    String? name,
    String? teacher,
    String? classroom,
    int? colorValue,
    int? dayOfWeek,
    int? startSection,
    int? endSection,
    List<int>? weeks,
    int? weekType,
    String? note,
    int? examDate,
    String? examEndTime,
    String? examPlace,
  }) =>
      Course(
        id: id ?? this.id,
        semesterId: semesterId ?? this.semesterId,
        name: name ?? this.name,
        teacher: teacher ?? this.teacher,
        classroom: classroom ?? this.classroom,
        colorValue: colorValue ?? this.colorValue,
        dayOfWeek: dayOfWeek ?? this.dayOfWeek,
        startSection: startSection ?? this.startSection,
        endSection: endSection ?? this.endSection,
        weeks: weeks ?? this.weeks,
        weekType: weekType ?? this.weekType,
        note: note ?? this.note,
        examDate: examDate ?? this.examDate,
        examEndTime: examEndTime ?? this.examEndTime,
        examPlace: examPlace ?? this.examPlace,
      );

  /// 重建一份课程，只覆盖可变字段（[colorValue] / [note] / [examDate] /
  /// [examEndTime] / [examPlace]）。
  ///
  /// 与 [copyWith] 的区别：copyWith 用 `??` 合并，传 null 清不掉可空字段
  /// （note / examDate 等）；本方法按「给定值原样写」处理，null 就是清空。
  /// 不想改的字段传原值即可（调用方手里通常有当前课程对象）。
  Course withMutableFields({
    required int colorValue,
    required String? note,
    required int? examDate,
    String? examEndTime,
    String? examPlace,
  }) =>
      Course(
        id: id,
        semesterId: semesterId,
        name: name,
        teacher: teacher,
        classroom: classroom,
        colorValue: colorValue,
        dayOfWeek: dayOfWeek,
        startSection: startSection,
        endSection: endSection,
        weeks: weeks,
        weekType: weekType,
        note: note,
        examDate: examDate,
        examEndTime: examEndTime,
        examPlace: examPlace,
      );
}
