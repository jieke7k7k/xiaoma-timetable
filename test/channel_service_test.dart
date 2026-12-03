import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoma_timetable/services/channel_service.dart';

/// 公开通道（1.2.4）：channel.json 解析兜底与版本比较
void main() {
  group('parseChannel', () {
    test('完整 JSON 正确解析', () {
      final info = parseChannel('''
{
  "schema": 1,
  "latest": {
    "versionName": "1.2.4",
    "versionCode": 2010,
    "notes": "要点",
    "downloadUrl": "https://example.com/a.apk",
    "releaseUrl": "https://example.com/release"
  },
  "announcements": [
    {"id": "a1", "title": "标题", "body": "正文", "date": "2026-10-21", "level": "important"},
    {"id": "a2", "title": "普通", "body": "正文2", "date": "2026-10-20", "level": "normal"}
  ]
}
''');
      expect(info, isNotNull);
      expect(info!.latest!.versionName, '1.2.4');
      expect(info.latest!.versionCode, 2010);
      expect(info.announcements, hasLength(2));
      expect(info.announcements.first.isImportant, isTrue);
      expect(info.announcements.last.isImportant, isFalse);
    });

    test('字段缺失兜底：无 latest、无 level 的公告不崩', () {
      final info = parseChannel('{"announcements": [{"id": "x"}]}');
      expect(info, isNotNull);
      expect(info!.latest, isNull);
      expect(info.announcements.single.level, 'normal');
      expect(info.announcements.single.title, '');
    });

    test('坏 JSON / 非对象返回 null；无 id 的公告被跳过', () {
      expect(parseChannel('不是 json'), isNull);
      expect(parseChannel('[1,2]'), isNull);
      final info = parseChannel('{"announcements": [{"title": "没id"}, {"id": "ok"}]}');
      expect(info!.announcements, hasLength(1));
    });
  });

  group('parseChannel downloadUrlCn（WB_SPEC_262）', () {
    test('有 downloadUrlCn 时解析出来；没有时默认为空串', () {
      final withCn = parseChannel('''
{
  "latest": {
    "versionName": "2.17.0",
    "versionCode": 2057,
    "downloadUrl": "https://github.com/x/releases/download/v2.17.0/a.apk",
    "downloadUrlCn": "https://gitee.com/x/releases/download/v2.17.0/a.apk",
    "releaseUrl": "https://github.com/x/releases/tag/v2.17.0"
  }
}
''');
      expect(withCn!.latest!.downloadUrlCn,
          'https://gitee.com/x/releases/download/v2.17.0/a.apk');
      final withoutCn = parseChannel(
          '{"latest": {"versionName": "2.16.2", "versionCode": 2056}}');
      expect(withoutCn!.latest!.downloadUrlCn, '');
    });
  });

  group('hasNewerVersion', () {
    test('按 versionCode 比较', () {
      final info = parseChannel(
          '{"latest": {"versionName": "1.2.4", "versionCode": 2010}}')!;
      expect(hasNewerVersion(info, 2009), isTrue);
      expect(hasNewerVersion(info, 2010), isFalse);
      expect(hasNewerVersion(info, 2011), isFalse);
      expect(hasNewerVersion(parseChannel('{}')!, 1), isFalse);
    });
  });

  group('fetch 双通道（WB_SPEC_262，本地 HttpServer）', () {
    const mainJson = '''
{
  "latest": {
    "versionName": "2.17.0",
    "versionCode": 2057,
    "downloadUrl": "https://github.com/x/a.apk",
    "downloadUrlCn": "https://gitee.com/x/a.apk",
    "releaseUrl": "https://github.com/x/tag/v2.17.0"
  }
}
''';
    const mirrorJson = '''
{
  "latest": {
    "versionName": "2.17.0-mirror",
    "versionCode": 2058,
    "downloadUrl": "https://github.com/x/a.apk",
    "downloadUrlCn": "https://gitee.com/x/a.apk",
    "releaseUrl": "https://github.com/x/tag/v2.17.0"
  }
}
''';

    /// 起一个本地源服务器：按 handler 决定每个请求回什么。
    Future<(HttpServer, List<String>)> startSource(
      Future<void> Function(HttpRequest req) handler,
    ) async {
      final hits = <String>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        hits.add(req.uri.path);
        await handler(req);
      });
      addTearDown(() => server.close(force: true));
      return (server, hits);
    }

    List<({String url, Duration timeout})> sourcesFor(
      HttpServer main,
      HttpServer mirror, {
      Duration mainTimeout = const Duration(milliseconds: 500),
      Duration mirrorTimeout = const Duration(seconds: 2),
    }) =>
        [
          (
            url: 'http://127.0.0.1:${main.port}/channel.json',
            timeout: mainTimeout,
          ),
          (
            url: 'http://127.0.0.1:${mirror.port}/channel.json',
            timeout: mirrorTimeout,
          ),
        ];

    Future<void> replyJson(HttpRequest req, String body) async {
      req.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(body);
      await req.response.close();
    }

    test('主源 200 合法 JSON 直接返回，不请求备用源', () async {
      final (main, mainHits) = await startSource(
        (req) => replyJson(req, mainJson),
      );
      final (mirror, mirrorHits) = await startSource(
        (req) => replyJson(req, mirrorJson),
      );

      final info = await ChannelService.fetch(
        sources: sourcesFor(main, mirror),
      );

      expect(info, isNotNull);
      expect(info!.latest!.versionCode, 2057);
      expect(mainHits, hasLength(1));
      expect(mirrorHits, isEmpty);
    });

    test('主源 500 自动切备用源', () async {
      final (main, mainHits) = await startSource((req) async {
        req.response.statusCode = HttpStatus.internalServerError;
        await req.response.close();
      });
      final (mirror, mirrorHits) = await startSource(
        (req) => replyJson(req, mirrorJson),
      );

      final info = await ChannelService.fetch(
        sources: sourcesFor(main, mirror),
      );

      expect(info, isNotNull);
      expect(info!.latest!.versionCode, 2058);
      expect(mainHits, hasLength(1));
      expect(mirrorHits, hasLength(1));
    });

    test('主源 200 但 JSON 非法，自动切备用源', () async {
      final (main, _) = await startSource((req) async {
        req.response
          ..statusCode = HttpStatus.ok
          ..write('这不是 json');
        await req.response.close();
      });
      final (mirror, mirrorHits) = await startSource(
        (req) => replyJson(req, mirrorJson),
      );

      final info = await ChannelService.fetch(
        sources: sourcesFor(main, mirror),
      );

      expect(info, isNotNull);
      expect(info!.latest!.versionCode, 2058);
      expect(mirrorHits, hasLength(1));
    });

    test('主源超时自动切备用源', () async {
      final (main, mainHits) = await startSource((req) async {
        await Future.delayed(const Duration(milliseconds: 600));
        try {
          await replyJson(req, mainJson);
        } catch (_) {
          // 客户端已超时断开，写响应失败是预期的
        }
      });
      final (mirror, _) = await startSource(
        (req) => replyJson(req, mirrorJson),
      );

      final info = await ChannelService.fetch(
        sources: sourcesFor(
          main,
          mirror,
          mainTimeout: const Duration(milliseconds: 150),
        ),
      );

      expect(info, isNotNull);
      expect(info!.latest!.versionCode, 2058);
      expect(mainHits, hasLength(1));
    });

    test('主备全挂返回 null（测试环境无本地缓存）', () async {
      final (main, _) = await startSource((req) async {
        req.response.statusCode = HttpStatus.internalServerError;
        await req.response.close();
      });
      final (mirror, mirrorHits) = await startSource((req) async {
        req.response.statusCode = HttpStatus.internalServerError;
        await req.response.close();
      });

      final info = await ChannelService.fetch(
        sources: sourcesFor(main, mirror),
      );

      expect(info, isNull);
      expect(mirrorHits, hasLength(1));
    });

    test('主备全挂回退已有本地缓存', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      // TestWidgetsFlutterBinding 会把 HttpClient 换成永远 400 的假实现，
      // 这里要真连本地 HttpServer，先把它撤掉（只影响本用例）。
      HttpOverrides.global = null;
      final tempDir = await Directory.systemTemp.createTemp('channel_cache_');
      addTearDown(() => tempDir.delete(recursive: true));
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'getApplicationDocumentsDirectory') {
          return tempDir.path;
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      // 先一次成功拉取写缓存。
      final (main, _) = await startSource(
        (req) => replyJson(req, mainJson),
      );
      final (mirror, _) = await startSource(
        (req) => replyJson(req, mirrorJson),
      );
      final first = await ChannelService.fetch(
        sources: sourcesFor(main, mirror),
      );
      expect(first!.latest!.versionCode, 2057);

      // 再拉时主备都挂，回退缓存。
      final (main2, _) = await startSource((req) async {
        req.response.statusCode = HttpStatus.internalServerError;
        await req.response.close();
      });
      final (mirror2, _) = await startSource((req) async {
        req.response.statusCode = HttpStatus.internalServerError;
        await req.response.close();
      });
      final second = await ChannelService.fetch(
        sources: sourcesFor(main2, mirror2),
      );
      expect(second, isNotNull);
      expect(second!.latest!.versionCode, 2057);
    });
  });

}
