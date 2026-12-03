import '../models/course.dart';
import 'morandi_palette.dart';
import 'schedule_detail_parser.dart';
import 'week_parser.dart';

/// 课表文本启发式解析器（OCR 与 PDF 导入共用）
///
/// 输入按阅读顺序排列的文本行列表（每行来自 OCR 的 TextBlock 或 PDF 的一行），
/// 通过正则提取课程名、星期、节次、周次、教室号，生成草稿课程。
///
/// 设计说明：真实课表格式千差万别，启发式解析只能「尽力而为」——
/// 解析结果绝不直接入库，必须经过人工核对页确认。
/// 课程名与其时间信息可能分行（OCR 常见），因此用「最近一次出现」的
/// 星期/节次/周次/教室来填充后续识别出的课程。
///
/// WB_SPEC_266 通用修复：
/// - H1 表头行（学年学期、学号、星期名、裸数字、时段词）直接跳过，不当课；
/// - H2 详情行（以节次标记开头，或含 ≥2 个「键:值」段）只更新状态 +
///   回补上一门草稿，不产生新草稿；
/// - H3 课名行 + 详情行配对：详情行的节次/周次/教室/教师回补到上一门草稿；
/// - H4 教室号新增「汉字+数字」（獐210），年份区间不再被抠成教室；
/// - H5 课名清理走 ScheduleDetailParser（去【调】/⊙ 等标记）；
/// - P5 坐标星期：调用方可传 lineWeekdays（与 lines 等长，每行一个
///   坐标定出的星期，可空），优先于文本星期。
class HeuristicParser {
  HeuristicParser._();

  /// 常见课程名特征字（用于判断某行是否为课程名）
  static const _courseKeywords = [
    '学', '论', '理', '术', '语', '数', '英', '体', '政', '史', '地', '生', '化',
    '物', '医', '药', '护', '概论', '导论', '基础', '原理', '技术', '设计', '分析',
    '实验', '实习', '实践', '金融', '管理', '计算机', '工程', '哲学', '心理', '教育',
    '法学', '经济', '文学', '翻译', '写作', '口语', '听力', '阅读', '美术', '音乐',
    '思政', '军事', '形势', '就业', '创业', '劳动', '安全', '健康', '环境', '文化',
    // WB_SPEC_269：美育鉴赏类
    '鉴赏', '欣赏', '赏析', '鉴评', '歌剧', '戏剧', '戏曲', '京剧', '话剧', '舞剧',
    '舞蹈', '书法', '书画', '绘画', '国画', '油画', '雕塑', '陶艺', '剪纸',
    '茶艺', '围棋', '象棋', '桥牌', '插花', '摄影', '电影', '影视', '影片', '品鉴',
    '咖啡', '中国舞', '舞龙', '民族舞', '现代舞', '芭蕾舞',
    // WB_SPEC_269：体育项目类
    '羽毛球', '乒乓球', '篮球', '足球', '排球', '网球', '游泳', '瑜伽', '太极',
    '健美操', '田径', '滑冰', '滑雪', '轮滑', '健身', '运动',
    // WB_SPEC_269：思政德育类（法学类只列具体词，不用单字「法」，防「方法/办法」误伤）
    '思想', '道德', '法治', '法律', '宗教',
    '民法', '刑法', '宪法', '合同法', '婚姻法', '诉讼法', '商法', '税法', '国际法',
    // WB_SPEC_269：语言文化类
    '诗词', '讲读', '选读', '人文',
    // WB_SPEC_269：经管法类
    '财经', '保险', '战略', '会计', '财务', '商务', '营销', '新闻', '广告', '出版',
    '广播', '产权', '税收', '人力', '社会', '研究', '检索',
    // WB_SPEC_269：理工医农类
    '建筑', '自动', '电子', '测绘', '遥感', '冶金', '材料', '能源', '航空',
    '航天', '船舶', '交通', '消防', '天文', '海洋', '大气', '机器人', '智能', '统计',
    '针灸', '推拿', '康复', '麻醉', '视光', '园艺', '花艺', '水产', '考古',
    // WB_SPEC_269：通用类
    '思维', '逻辑', '创新', '网络', '传播', '职业', '规划', '礼仪', '沟通', '演讲',
    '烹饪', '急救', '棋牌', '穿搭', '旅行', '休闲',
  ];

  /// 表头行：整行只有星期名 / 时段词 / 裸数字，或含学年学期、学号，
  /// 或含 ≥3 个星期名（坐标路径下整行星期头）。
  static final _bareWeekdayRe =
      RegExp(r'^(星期|周|礼拜)[一二三四五六日天]$');
  static final _weekdayNameRe = RegExp(r'(星期|周|礼拜)[一二三四五六日天]');
  static final _bareNumberRe = RegExp(r'^\d{1,2}$');
  static const _periodWords = {'上午', '下午', '晚上', '时间段', '节次'};

  /// 详情行：以节次标记开头，或含 ≥2 个「键:值」段。
  static final _detailHeadRe = RegExp(
    r'^\s*[（(]?\s*(第\s*)?\d{1,2}\s*[-—~至]\s*\d{1,2}\s*节',
  );

  /// 解析文本行列表为草稿课程
  static List<Course> parse(
    List<String> lines, {
    List<int?>? lineWeekdays,
  }) {
    final drafts = <Course>[];
    var lastWeekday = 1;
    var lastStartSection = 1;
    var lastEndSection = 2;
    var lastWeeks = <int>[];
    String? lastClassroom;
    String? lastTeacher;
    // H3：最近一门草稿的下标；详情行回补它。
    int? lastDraftIndex;
    // 回补过本草稿的详情行累计周次（只含详情行给的周次，不含草稿创建时
    // lastSeen 带来的旧周次——连续两条详情行要并集，不能拿后一条覆盖
    // 前一条，也不能把上一门课的旧周次带进来）。
    var lastDraftDetailWeeks = <int>[];

    for (var i = 0; i < lines.length; i++) {
      final text = lines[i].trim();
      if (text.isEmpty) continue;

      // H1：表头行直接跳过，不更新任何 lastSeen 状态。
      if (_isHeaderLine(text)) continue;

      // P5：坐标星期优先于文本星期；但详情行不用自己的坐标星期
      // （详情串长、常跨列，中心不可靠——星期以课名行为准）。
      final coordWeekday = (lineWeekdays != null && i < lineWeekdays.length)
          ? lineWeekdays[i]
          : null;
      final weekday = coordWeekday ?? _extractWeekday(text);
      final sections = _extractSections(text);
      final weeks = _extractWeeks(text);

      // H2：详情行只更新状态 + 回补上一门草稿，不产生新草稿；
      // 不更新星期、不改草稿的星期（以课名行的星期为准）。
      if (_isDetailLine(text)) {
        if (sections != null) {
          lastStartSection = sections.$1;
          lastEndSection = sections.$2;
        }
        if (weeks != null && weeks.isNotEmpty) lastWeeks = weeks;
        final detail = ScheduleDetailParser.parseDetail(text);
        if (detail.classroom != null) lastClassroom = detail.classroom;
        if (detail.teacher != null) lastTeacher = detail.teacher;
        if (lastDraftIndex != null) {
          final idx = lastDraftIndex;
          // 连续详情行并集：后一条详情的周次并进前一条的，不覆盖；
          // 只累计详情行给的周次——第一条详情行直接替换草稿创建时
          // lastSeen 带来的旧周次（可能是上一门课的）。
          if (lastWeeks.isNotEmpty) {
            lastDraftDetailWeeks =
                <int>{...lastDraftDetailWeeks, ...lastWeeks}.toList()
                  ..sort();
          }
          drafts[idx] = drafts[idx].copyWith(
            startSection: lastStartSection,
            endSection: lastEndSection,
            weeks: lastDraftDetailWeeks.isEmpty
                ? null
                : lastDraftDetailWeeks,
            classroom: lastClassroom,
            teacher: lastTeacher,
          );
          // 回补完即清掉教室/教师，防止串到下一门无教室课程。
          lastClassroom = null;
          lastTeacher = null;
        }
        continue;
      }

      final classroom = _extractClassroom(text);
      final name = _extractCourseName(text);

      if (weekday != null) lastWeekday = weekday;
      if (sections != null) {
        lastStartSection = sections.$1;
        lastEndSection = sections.$2;
      }
      if (weeks != null && weeks.isNotEmpty) lastWeeks = weeks;
      if (classroom != null) lastClassroom = classroom;

      if (name != null) {
        drafts.add(Course(
          semesterId: 0,
          name: name,
          teacher: lastTeacher,
          classroom: lastClassroom,
          colorValue: MorandiPalette.colors[drafts.length % MorandiPalette.colors.length],
          dayOfWeek: lastWeekday,
          startSection: lastStartSection,
          endSection: lastEndSection,
          // 默认 1~16 周，核对页可改
          weeks: lastWeeks.isEmpty
              ? [for (var w = 1; w <= 16; w++) w]
              : lastWeeks,
        ));
        lastDraftIndex = drafts.length - 1;
        lastDraftDetailWeeks = [];
        // 每生成一门草稿课后重置教室，防止上一门课的教室号串台到下一门无教室课程
        lastClassroom = null;
        lastTeacher = null;
      } else {
        // 没认出课名：配对断开，后面的详情行不许再回补上一门无关课程。
        lastDraftIndex = null;
        lastDraftDetailWeeks = [];
      }
    }
    return drafts;
  }

  /// H1：表头行判定。
  static bool _isHeaderLine(String text) {
    final t = text.replaceAll(' ', '');
    if (t.contains('学年') && t.contains('学期')) return true;
    if (t.contains('学号')) return true;
    if (_bareWeekdayRe.hasMatch(t)) return true;
    if (_weekdayNameRe.allMatches(t).length >= 3) return true;
    if (_bareNumberRe.hasMatch(t)) return true;
    if (_periodWords.contains(t)) return true;
    // WB_SPEC_269：图例行不是课。真课名行尾最多带 1 个类型标记、从不带「标记 + 冒号」；
    // 含 ≥2 个标记，或 ≥1 组「标记 + 冒号」，即按图例跳过。标记集含 ⊙ 等其他符号。
    const legendMarks = '★△▲☆⊙◎○●◆■□※';
    var markCount = 0;
    for (var i = 0; i < text.length; i++) {
      if (legendMarks.contains(text[i])) markCount++;
    }
    if (markCount >= 2) return true;
    if (RegExp(r'[★△▲☆⊙◎○●◆■□※]\s*[:：]').hasMatch(text)) {
      return true;
    }
    // 以「课表」结尾的行是标题（如「研究生课表」），不是课名。
    if (text.endsWith('课表')) return true;
    return false;
  }

  /// H2：详情行判定。
  static bool _isDetailLine(String text) {
    if (_detailHeadRe.hasMatch(text)) {
      // 以节次标记开头，还要有周次或键值段才算详情（避免
      // `(1-2节)高等数学` 这类行首带节次的课名行被误判）。
      if (_extractWeeks(text) != null) return true;
      if (_countKeyValueSegments(text) >= 2) return true;
      // 只有节次标记、没有周次与键值时，按普通行处理（节次仍更新 lastSeen）。
      return false;
    }
    return _countKeyValueSegments(text) >= 2;
  }

  /// 数「键:值」段的个数（按 `/` `;` `；` 切段，含 `:` / `：` 的算一段）。
  static int _countKeyValueSegments(String text) {
    var count = 0;
    for (final seg in text.split(RegExp(r'[/;；]'))) {
      if (seg.contains(':') || seg.contains('：')) count++;
    }
    return count;
  }

  /// 提取星期（1~7），支持「周一」「星期3」「周1」等
  static int? _extractWeekday(String text) {
    const names = {
      '一': 1, '二': 2, '三': 3, '四': 4, '五': 5, '六': 6,
      '日': 7, '天': 7, '七': 7,
    };
    final m = RegExp(r'(?:星期|周|礼拜)\s*([一二三四五六日天1-7])').firstMatch(text);
    if (m == null) return null;
    final g = m.group(1)!;
    final asInt = int.tryParse(g);
    if (asInt != null) return asInt >= 1 && asInt <= 7 ? asInt : null;
    return names[g];
  }

  /// 提取节次区间，如「第3-4节」「3-4节」「第3节」
  static (int, int)? _extractSections(String text) {
    final range = RegExp(r'第?\s*(\d{1,2})\s*[-—~至]\s*(\d{1,2})\s*节')
        .firstMatch(text);
    if (range != null) {
      final a = int.parse(range.group(1)!);
      final b = int.parse(range.group(2)!);
      return (a >= 1 && a <= b) ? (a, b) : null;
    }
    final single = RegExp(r'第?\s*(\d{1,2})\s*节').firstMatch(text);
    if (single != null) {
      final a = int.parse(single.group(1)!);
      return a >= 1 ? (a, a) : null;
    }
    return null;
  }

  /// 提取周次，如「1-16周」「1-16单周」「1-16周(双)」「1,3,5周」
  static List<int>? _extractWeeks(String text) {
    // 「(共N周)」是总周数不是周次（如实践课「(共1周)/16周」指第 16 周、
    // 共 1 周），先去掉，否则「1」会被误当成第 1 周。
    text = text.replaceAll(RegExp(r'[（(]共\d+周[)）]'), ' ');
    // 区间或列表后必须带「周」，避免把「3-4节」「16-222」「08:00-09:40」误判为周次
    final match = RegExp(
      // WB_SPEC_269：重复段分两路——逗号/顿号分隔时周可省（如「1-3，5-7周」），
      // 空白分隔时必须带周（如「1-3周 5-7周」），否则「学分:2 5-8周」里的 2 会被吸纳；
      // 两路都允许周后「(单)/(双)」后缀。
      r'(?<!\d)((?:\d{1,2}(?:\s*[-—－~至]\s*\d{1,2})?\s*(?:[（(]?[单双]周?[)）]?)?\s*周?(?:\s*[（(][单双]周?[)）])?\s*[,，、]\s*|\d{1,2}(?:\s*[-—－~至]\s*\d{1,2})?\s*(?:[（(]?[单双]周?[)）]?)?\s*周(?:\s*[（(][单双]周?[)）])?\s+)*'
      r'\d{1,2}(?:\s*[-—－~至]\s*\d{1,2})?\s*(?:[（(]?[单双]周?[)）]?)?\s*周(?:\s*[（(][单双]周?[)）])?)',
    ).firstMatch(text);
    if (match == null) return null;

    // 归一化为 WeekParser.parse 接受的格式，统一处理单双周与范围校验
    final normalized = match
        .group(1)!
        .replaceAll('至', '-')
        .replaceAllMapped(
          RegExp(r'[（(]\s*([单双])周?\s*[)）]'),
          (m) => m.group(1)!,
        )
        .replaceAll('周', '')
        // WB_SPEC_269：空白分隔的段（如「1-3 5-7」「3-5单 6-11」）转成逗号再交给
        // WeekParser；只换数字/单/双与数字之间的空白，「1 - 3」区间内空格不受影响。
        .replaceAllMapped(
          RegExp(r'(?<=[\d单双])\s+(?=\d)'),
          (_) => ',',
        )
        .trim();
    if (normalized.isEmpty) return null;

    try {
      return WeekParser.parse(normalized).weeks;
    } catch (_) {
      return null;
    }
  }

  /// 提取教室号，如「16-222」「A301」「16号楼222」「獐210」（H4）。
  static String? _extractClassroom(String text) {
    // (a) 数字-数字：两侧不能再接数字，避免 `2026-2027` 被抠成 `026-2027`。
    final m = RegExp(r'(?<!\d)[A-Za-z]?\d{1,3}\s*[-—]\s*\d{2,4}(?!\d)')
        .firstMatch(text);
    if (m != null) {
      final v = m.group(0)!.replaceAll(' ', '');
      // 排除明显是节次/周次区间的（如 1-16 后面跟"周"，3-4 后面跟"节"）
      final after = text.substring(m.end).trim();
      if (after.startsWith('周') || after.startsWith('节')) return null;
      return v;
    }
    // (b) 汉字+数字：獐210 / 文101；后面不能紧跟 -数字（避免 给排水2024-1）。
    final cn = RegExp(r'[\u4e00-\u9fa5]{1,2}\d{2,4}(?![-—]?\d)')
        .firstMatch(text);
    if (cn != null) return cn.group(0);
    // (c) 单段教室：A301 / 16#222
    final single = RegExp(r'([A-Za-z]{1,2}\d{3})').firstMatch(text);
    if (single != null) return single.group(1);
    return null;
  }

  /// 提取课程名：含课程特征字的行，去掉时间/教室/节次/周次/星期/数字后的剩余文本
  static String? _extractCourseName(String text) {
    if (!_hasCourseKeyword(text)) return null;
    var t = text;
    t = t.replaceAll(RegExp(r'第\s*\d{1,2}\s*[-—~至]?\s*\d{0,2}\s*节'), ' ');
    t = t.replaceAll(RegExp(r'\d{1,2}\s*[-—~至]\s*\d{1,2}\s*周?'), ' ');
    t = t.replaceAll(RegExp(r'周\s*[一二三四五六日天]'), ' ');
    t = t.replaceAll(RegExp(r'星期\s*[一二三四五六日天]'), ' ');
    t = t.replaceAll(RegExp(r'[A-Za-z]?\d{1,3}\s*[-—]\s*\d{2,4}'), ' ');
    t = t.replaceAll(RegExp(r'[A-Za-z]{1,2}\d{3}'), ' ');
    // 先剥汉字+数字教室（獐210），再剥裸数字——否则只剥掉数字会剩个「獐」。
    t = t.replaceAll(RegExp(r'[\u4e00-\u9fa5]{1,2}\d{2,4}'), ' ');
    t = t.replaceAll(RegExp(r'\d{1,2}:\d{2}'), ' ');
    t = t.replaceAll(RegExp(r'\d+'), ' ');
    t = t.replaceAll(RegExp(r'\s+'), ' ').trim();
    // H5：去行首【调】等括号标记与行尾 ⊙ 等符号。
    t = ScheduleDetailParser.cleanCourseName(t);
    if (t.length >= 2) return t;
    return null;
  }

  static bool _hasCourseKeyword(String text) {
    return _courseKeywords.any(text.contains);
  }
}
