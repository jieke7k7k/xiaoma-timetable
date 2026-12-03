import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 公开通道（1.2.4）：App 从公开小仓库读一个 channel.json，同时拿到
/// 「最新版本信息」和「公告」——支撑检查更新与公告功能，无需后端服务器。
///
/// 通道文件：https://raw.githubusercontent.com/jieke7k7k/xiaoma-app-channel/main/channel.json
/// 发布方（开发者）改那个文件即可，所有装了 App 的人下次打开就能看到。
///
/// 本地状态存文档目录 channel_state.json：缓存的通道内容、已读公告 id、
/// 已关闭的横幅与版本号，避免重复打扰；所有读写都容错，坏了就当没缓存。
class LatestInfo {
  const LatestInfo({
    required this.versionName,
    required this.versionCode,
    required this.notes,
    required this.downloadUrl,
    this.downloadUrlCn = '',
    required this.releaseUrl,
  });

  final String versionName;
  final int versionCode;
  final String notes;
  final String downloadUrl;

  /// 国内备用下载地址（WB_SPEC_262，可选；老版本 channel.json 没有时为空）
  final String downloadUrlCn;
  final String releaseUrl;
}

class Announcement {
  const Announcement({
    required this.id,
    required this.title,
    required this.body,
    required this.date,
    required this.level,
  });

  final String id;
  final String title;
  final String body;
  final String date;

  /// normal 普通 / important 重要（首次会弹窗）
  final String level;

  bool get isImportant => level == 'important';
}

class ChannelInfo {
  const ChannelInfo({required this.latest, required this.announcements});

  final LatestInfo? latest;
  final List<Announcement> announcements;
}

/// 解析通道 JSON（纯函数，可测）；任何字段缺失/类型不对都尽量兜底，
/// 整体坏掉返回 null。
ChannelInfo? parseChannel(String raw) {
  try {
    final map = jsonDecode(raw);
    if (map is! Map<String, dynamic>) return null;
    LatestInfo? latest;
    final l = map['latest'];
    if (l is Map<String, dynamic>) {
      latest = LatestInfo(
        versionName: l['versionName'] as String? ?? '',
        versionCode: (l['versionCode'] as num?)?.toInt() ?? 0,
        notes: l['notes'] as String? ?? '',
        downloadUrl: l['downloadUrl'] as String? ?? '',
        downloadUrlCn: l['downloadUrlCn'] as String? ?? '',
        releaseUrl: l['releaseUrl'] as String? ?? '',
      );
    }
    final announcements = <Announcement>[];
    final list = map['announcements'];
    if (list is List) {
      for (final a in list) {
        if (a is Map<String, dynamic> && a['id'] is String) {
          announcements.add(
            Announcement(
              id: a['id'] as String,
              title: a['title'] as String? ?? '',
              body: a['body'] as String? ?? '',
              date: a['date'] as String? ?? '',
              level: a['level'] as String? ?? 'normal',
            ),
          );
        }
      }
    }
    return ChannelInfo(latest: latest, announcements: announcements);
  } catch (_) {
    return null;
  }
}

/// 通道里的最新版是否比当前安装的新（按 versionCode 比，纯函数可测）
bool hasNewerVersion(ChannelInfo info, int currentVersionCode) =>
    info.latest != null && info.latest!.versionCode > currentVersionCode;

class ChannelService {
  ChannelService._();

  static const String channelUrl =
      'https://raw.githubusercontent.com/jieke7k7k/xiaoma-app-channel/main/channel.json';

  /// jsDelivr 镜像（WB_SPEC_262）：同一份 channel.json 的国内可达地址，
  /// GitHub raw 不通时自动切过来读
  static const String channelMirrorUrl =
      'https://cdn.jsdelivr.net/gh/jieke7k7k/xiaoma-app-channel@main/channel.json';

  /// 检查更新的默认源顺序（1A）：GitHub raw 5 秒 → jsDelivr 8 秒
  static const List<({String url, Duration timeout})> _defaultSources =
      <({String url, Duration timeout})>[
    (url: channelUrl, timeout: Duration(seconds: 5)),
    (url: channelMirrorUrl, timeout: Duration(seconds: 8)),
  ];

  /// 问题反馈入口：公开通道仓的 Issues（源码仓是私有的，外人打不开）
  static const String issuesUrl =
      'https://github.com/jieke7k7k/xiaoma-app-channel/issues';

  /// 对外主页：公开通道仓
  static const String homeUrl =
      'https://github.com/jieke7k7k/xiaoma-app-channel';

  static Future<File> _stateFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/channel_state.json');
  }

  /// B18：channel_state.json 读写串行异步锁，避免 fetch() 与 markSeen()/dismiss() 交错覆盖
  static Future<void> _stateLock = Future<void>.value();

  static Future<T> _withStateLock<T>(Future<T> Function() action) {
    final prev = _stateLock;
    final completer = Completer<void>();
    _stateLock = completer.future;
    return prev.then((_) => action()).whenComplete(() {
      if (!completer.isCompleted) completer.complete();
    });
  }

  static Future<Map<String, dynamic>> _readStateUnlocked() async {
    try {
      final f = await _stateFile();
      if (!await f.exists()) return {};
      final map = jsonDecode(await f.readAsString());
      return map is Map<String, dynamic> ? map : {};
    } catch (_) {
      return {};
    }
  }

  static Future<void> _writeStateUnlocked(Map<String, dynamic> state) async {
    try {
      final f = await _stateFile();
      // B18：先写临时文件并 flush，再原子 rename 覆盖目标文件，避免中途被杀损坏状态文件
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(jsonEncode(state), flush: true);
      await tmp.rename(f.path);
    } catch (_) {
      // 状态存不下只是少点记忆，不影响功能
    }
  }

  /// 缓存中的通道内容（离线/首屏先用它垫着）
  static Future<ChannelInfo?> cached() => _withStateLock(() async {
        final state = await _readStateUnlocked();
        final raw = state['cache'] as String?;
        return raw == null ? null : parseChannel(raw);
      });

  /// 拉取最新通道内容并写缓存；失败返回缓存，都没有返回 null
  /// （WB_SPEC_262：顺序尝试 GitHub raw（5 秒）→ jsDelivr 镜像（8 秒），
  /// 仅 200 且 JSON 合法才算成功并写缓存；全部失败回退本地缓存。）
  static Future<ChannelInfo?> fetch({
    HttpClient Function()? httpClientFactory,
    List<({String url, Duration timeout})>? sources,
  }) async {
    // 网络请求不占状态锁：拉取完成后再在锁内重读最新状态并合并写入，
    // 防止覆盖网络耗时期间发生的 markSeen / dismiss 写入 (B18)
    String? fetchedRaw;
    ChannelInfo? fetchedInfo;
    final candidates = sources ?? _defaultSources;
    final clientFactory = httpClientFactory ?? HttpClient.new;
    for (final source in candidates) {
      // client 声明在 try 外、构造在 try 内：构造本身也可能抛
      // （如测试环境阻断 HttpClient 创建），必须同样静默切下一个源
      HttpClient? client;
      try {
        client = clientFactory()..connectionTimeout = source.timeout;
        final req = await client
            .getUrl(Uri.parse(source.url))
            .timeout(source.timeout);
        final resp = await req.close().timeout(source.timeout);
        if (resp.statusCode == HttpStatus.ok) {
          final raw = await resp
              .transform(utf8.decoder)
              .join()
              .timeout(source.timeout);
          final info = parseChannel(raw);
          if (info != null) {
            fetchedRaw = raw;
            fetchedInfo = info;
            break;
          }
        } else {
          await resp.drain<void>().timeout(
            const Duration(seconds: 2),
            onTimeout: () {},
          );
        }
      } catch (_) {
        // 当前源失败，静默切换下一个地址
      } finally {
        client?.close(force: true);
      }
    }

    if (fetchedRaw != null && fetchedInfo != null) {
      await _withStateLock(() async {
        final state = await _readStateUnlocked();
        state['cache'] = fetchedRaw;
        state['lastCheckAt'] = DateTime.now().millisecondsSinceEpoch;
        await _writeStateUnlocked(state);
      });
      return fetchedInfo;
    }
    return cached();
  }

  /// 是否该做一次静默检查（距上次成功拉取超过 20 小时）
  static Future<bool> shouldSilentCheck() => _withStateLock(() async {
        final state = await _readStateUnlocked();
        final last = state['lastCheckAt'] as int? ?? 0;
        return DateTime.now().millisecondsSinceEpoch - last >
            const Duration(hours: 20).inMilliseconds;
      });

  static Future<Set<String>> _idSet(String key) => _withStateLock(() async {
        final state = await _readStateUnlocked();
        final list = state[key];
        return list is List ? list.whereType<String>().toSet() : {};
      });

  static Future<void> _addIds(String key, Iterable<String> ids) =>
      _withStateLock(() async {
        final state = await _readStateUnlocked();
        final cur = state[key] is List
            ? (state[key] as List).whereType<String>().toSet()
            : <String>{};
        cur.addAll(ids);
        state[key] = cur.toList();
        await _writeStateUnlocked(state);
      });

  /// 已读公告 id 集合
  static Future<Set<String>> seenIds() => _idSet('seenIds');

  static Future<void> markSeen(Iterable<String> ids) => _addIds('seenIds', ids);

  /// 被用户关掉横幅的公告 id（不再横幅打扰，公告页仍可见）
  static Future<Set<String>> dismissedIds() => _idSet('dismissedIds');

  static Future<void> dismiss(String id) => _addIds('dismissedIds', [id]);

  /// 已关闭过更新提示的版本号（同一个新版本只提示到被关掉为止）
  static Future<int> dismissedVersionCode() => _withStateLock(() async {
        final state = await _readStateUnlocked();
        return state['dismissedVersionCode'] as int? ?? 0;
      });

  static Future<void> dismissVersion(int versionCode) =>
      _withStateLock(() async {
        final state = await _readStateUnlocked();
        state['dismissedVersionCode'] = versionCode;
        await _writeStateUnlocked(state);
      });
}
