import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// 下载进度快照
class ApkDownloadProgress {
  final int receivedBytes;

  /// 总字节数；服务器未返回 Content-Length 时为 -1
  final int totalBytes;

  const ApkDownloadProgress({
    required this.receivedBytes,
    required this.totalBytes,
  });

  /// 0.0 ~ 1.0；未知总量时返回 null（UI 显示不确定进度条）
  double? get fraction {
    if (totalBytes <= 0) return null;
    return (receivedBytes / totalBytes).clamp(0.0, 1.0);
  }

  /// 百分比文本（如 "42%"），未知总量时返回 null
  String? get percentText {
    final f = fraction;
    if (f == null) return null;
    return '${(f * 100).floor()}%';
  }

  /// 已下 / 总量格式化文案（如 "12.4 MB / 28.6 MB"）
  String get sizeText {
    final rec = _formatBytes(receivedBytes);
    if (totalBytes <= 0) return rec;
    return '$rec / ${_formatBytes(totalBytes)}';
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

/// 下载取消令牌
class ApkDownloadCancelToken {
  bool _isCancelled = false;
  void Function()? _onCancel;

  bool get isCancelled => _isCancelled;

  void cancel() {
    if (_isCancelled) return;
    _isCancelled = true;
    _onCancel?.call();
  }

  void _attach(void Function() onCancel) {
    _onCancel = onCancel;
    if (_isCancelled) {
      onCancel();
    }
  }

  void _detach() {
    _onCancel = null;
  }
}

/// 下载异常（区分用户主动取消与网络/IO 失败）
class ApkDownloadException implements Exception {
  final String message;
  final bool isCancelled;

  const ApkDownloadException(this.message, {this.isCancelled = false});

  @override
  String toString() => message;
}

/// App 内安装包下载与调起系统安装服务（WB_SPEC_252）
class ApkDownloadService {
  static const String installerChannelName =
      'com.jieke.xiaomakebiao/apk_installer';
  static const String fileProviderAuthority =
      'com.jieke.xiaomakebiao.fileprovider';
  static const String cacheSubDirName = 'apk_updates';

  static const MethodChannel _defaultChannel =
      MethodChannel(installerChannelName);

  final HttpClient Function() _httpClientFactory;
  final Future<Directory> Function() _getCacheDir;
  final MethodChannel _installerChannel;

  ApkDownloadService({
    HttpClient Function()? httpClientFactory,
    Future<Directory> Function()? getCacheDir,
    MethodChannel? installerChannel,
  }) : _httpClientFactory = httpClientFactory ?? HttpClient.new,
       _getCacheDir = getCacheDir ?? getTemporaryDirectory,
       _installerChannel = installerChannel ?? _defaultChannel;

  /// 构造带版本号的安装包文件名，避免与旧包混淆
  static String buildApkFileName(String version) {
    final safeVersion = version.replaceAll(RegExp(r'[^0-9A-Za-z._-]'), '_');
    return 'xiaomakebiao_v$safeVersion.apk';
  }

  /// 构造与 Android FileProvider 一致的 content:// URI（供单测与校验使用）。
  /// 注意：FileProvider 生成的 URI 第一段是 file_paths.xml 里 <cache-path>
  /// 的 name（apk_updates），必须与 cacheSubDirName 保持一致，否则
  /// getUriForFile 会抛 IllegalArgumentException。
  static Uri buildExpectedFileProviderUri(String fileName) {
    return Uri(
      scheme: 'content',
      host: fileProviderAuthority,
      path: '/$cacheSubDirName/$fileName',
    );
  }

  /// 下载安装包到缓存目录，支持 302 重定向、进度回调、取消与断点续传
  /// （WB_SPEC_262：主源失败自动切备用源；用户取消与空间不足直接中止，不切源。）
  Future<File> downloadApk({
    required String url,
    List<String> fallbackUrls = const <String>[],
    required String version,
    required void Function(ApkDownloadProgress progress) onProgress,
    void Function(int sourceIndex, int totalSources)? onSourceChange,
    ApkDownloadCancelToken? cancelToken,
    Duration connectionTimeout = const Duration(seconds: 10),
    Duration idleTimeout = const Duration(seconds: 15),
    Duration fallbackConnectionTimeout = const Duration(seconds: 20),
    Duration fallbackIdleTimeout = const Duration(seconds: 30),
  }) async {
    // 只认 HTTPS（B17）；空串、重复与无效地址直接过滤掉
    final uris = _parseValidUris(<String>[url, ...fallbackUrls]);
    if (uris.isEmpty) {
      throw const ApkDownloadException('下载地址无效（仅支持 HTTPS）');
    }

    // 供 on FileSystemException 清理残余 .part 用（partFile 本体在 try 内
    // 声明，catch 里不可见，故另留一个外层引用）。
    File? partFileForCleanup;

    try {
      final cacheRoot = await _getCacheDir();
      final updateDir = Directory('${cacheRoot.path}/$cacheSubDirName');
      if (!await updateDir.exists()) {
        await updateDir.create(recursive: true);
      }

      final fileName = buildApkFileName(version);
      final finalFile = File('${updateDir.path}/$fileName');
      final partFile = File('${updateDir.path}/$fileName.part');
      partFileForCleanup = partFile;

      // 若同版本完整包已在缓存中，直接复用——先校验 PK 魔数，防上次落盘
      // 损坏的包被直接复用（DeepSeek 复审「已核查」一节指出该缺口）。
      if (await finalFile.exists()) {
        final len = await finalFile.length();
        if (len > 0 && await _startsWithPkMagic(finalFile)) {
          onProgress(ApkDownloadProgress(receivedBytes: len, totalBytes: len));
          return finalFile;
        }
        try {
          await finalFile.delete();
        } catch (_) {
          // 删不掉就继续走下载流程覆盖
        }
      }

      // WB_SPEC_252 §3：发起新下载前清理其它版本的旧包/残片，只留本版本。
      await for (final e in updateDir.list()) {
        if (e is File &&
            e.path != finalFile.path &&
            e.path != partFile.path) {
          try {
            await e.delete();
          } catch (_) {
            // 删不掉的旧文件不影响本次下载
          }
        }
      }

      // 顺序尝试主源与备用源：任一源失败（网络/超时/状态码/HTML 墙/PK 坏包）
      // 都切下一个；用户取消与空间不足直接中止，不切源。
      ApkDownloadException? lastError;
      for (var sourceIndex = 0; sourceIndex < uris.length; sourceIndex++) {
        if (cancelToken?.isCancelled == true) {
          throw const ApkDownloadException('已取消下载', isCancelled: true);
        }
        // 3A：切源时删旧 .part 从头下载，防两边包不一致时跨源拼包损坏
        if (sourceIndex > 0) {
          try {
            if (await partFile.exists()) await partFile.delete();
          } catch (_) {
            // 删不掉就按从头写覆盖
          }
          onSourceChange?.call(sourceIndex, uris.length);
          onProgress(
            const ApkDownloadProgress(receivedBytes: 0, totalBytes: -1),
          );
        }
        final connTimeout =
            sourceIndex == 0 ? connectionTimeout : fallbackConnectionTimeout;
        final stallTimeout =
            sourceIndex == 0 ? idleTimeout : fallbackIdleTimeout;
        try {
          return await _downloadSingleSource(
            uri: uris[sourceIndex],
            finalFile: finalFile,
            partFile: partFile,
            onProgress: onProgress,
            cancelToken: cancelToken,
            connectionTimeout: connTimeout,
            stallTimeout: stallTimeout,
          );
        } on ApkDownloadException catch (e) {
          if (e.isCancelled) rethrow;
          lastError = e;
          if (sourceIndex > 0) {
            // 备用源中途失败会留下备用源字节的 .part；点重试回主源时
            // 不再续传它，必须清掉，防跨源拼包（两边是同一文件时本无害，
            // 但版本错位时会拼出坏包）。
            try {
              if (await partFile.exists()) await partFile.delete();
            } catch (_) {
              // 删不掉就按从头写覆盖
            }
          }
          if (sourceIndex == uris.length - 1) rethrow;
        }
      }
      throw lastError ?? const ApkDownloadException('下载失败，请稍后重试');
    } on ApkDownloadException {
      rethrow;
    } on FileSystemException {
      // WB_SPEC_252 §3：写满时提示存储空间不足，并清理残余 .part。
      try {
        await partFileForCleanup?.delete();
      } catch (_) {
        // 删不掉不影响提示
      }
      throw const ApkDownloadException('存储空间不足，请清理后重试');
    }
  }

  /// 从单个源下载安装包（断点续传 + PK 校验）；失败抛 ApkDownloadException，
  /// FileSystemException 原样上抛（由 downloadApk 转存储空间不足、不切源）。
  Future<File> _downloadSingleSource({
    required Uri uri,
    required File finalFile,
    required File partFile,
    required void Function(ApkDownloadProgress progress) onProgress,
    required ApkDownloadCancelToken? cancelToken,
    required Duration connectionTimeout,
    required Duration stallTimeout,
  }) async {
    HttpClient? client;
    IOSink? sink;
    StreamSubscription<List<int>>? subscription;
    // DeepSeek 复审 P1-5 相关（2026-11-22 我自查补出）：中途取消时
    // subscription.cancel() 会 detach 监听器，流的 onDone/onError 不会再
    // 触发，若不手动补完 completer，await completer.future 会永远挂起。
    Completer<void>? activeCompleter;

    try {
      var resumeFrom = await partFile.exists() ? await partFile.length() : 0;
      client = _httpClientFactory()
        ..connectionTimeout = connectionTimeout
        ..idleTimeout = stallTimeout;

      cancelToken?._attach(() {
        subscription?.cancel();
        client?.close(force: true);
        final c = activeCompleter;
        if (c != null && !c.isCompleted) {
          c.completeError(
            const ApkDownloadException('已取消下载', isCancelled: true),
          );
        }
      });

      // 最多尝试两次：第一次 416（断点续传被拒）时删 .part 从头重下。
      for (var attempt = 0; ; attempt++) {
        final response = await _openHttpsResponse(
          client: client,
          initialUri: uri,
          resumeFrom: resumeFrom,
          cancelToken: cancelToken,
          timeout: connectionTimeout,
        );
        if (cancelToken?.isCancelled == true) {
          throw const ApkDownloadException('已取消下载', isCancelled: true);
        }

        // WB_SPEC_252 §3：416 表示本地 .part 已损坏或比新包还大——
        // 删掉从头重下，只认 200/206 会永久卡死。
        if (response.statusCode == HttpStatus.requestedRangeNotSatisfiable &&
            resumeFrom > 0) {
          await response.drain<void>().timeout(
            const Duration(seconds: 2),
            onTimeout: () {},
          );
          if (attempt == 0) {
            try {
              await partFile.delete();
            } catch (_) {
              // 删不掉就按从头写覆盖
            }
            resumeFrom = 0;
            continue;
          }
          throw const ApkDownloadException('断点续传被服务器拒绝，请重试');
        }

        final isPartial = response.statusCode == HttpStatus.partialContent;
        final isOk = response.statusCode == HttpStatus.ok;
        if (!isOk && !isPartial) {
          await response.drain<void>().timeout(
            const Duration(seconds: 2),
            onTimeout: () {},
          );
          throw ApkDownloadException(
            '服务器返回异常状态码（${response.statusCode}）',
          );
        }

        // WB_SPEC_262：拦截被风控跳转到登录页或错误页的 HTML 响应
        // （200 text/html 不是安装包，必须切源，不能当包下下来）。
        final mimeType = response.headers.contentType?.mimeType.toLowerCase();
        if (mimeType == 'text/html') {
          await response.drain<void>().timeout(
            const Duration(seconds: 2),
            onTimeout: () {},
          );
          throw const ApkDownloadException('下载地址返回了网页而非安装包');
        }

        // 服务器支持 206 续传时追加写入；否则从头覆盖写入
        var received = isPartial ? resumeFrom : 0;
        final contentLength = response.contentLength;
        final totalBytes = contentLength > 0
            ? (isPartial ? resumeFrom + contentLength : contentLength)
            : -1;

        sink = partFile.openWrite(
          mode: isPartial ? FileMode.append : FileMode.write,
        );
        onProgress(
          ApkDownloadProgress(receivedBytes: received, totalBytes: totalBytes),
        );

        final completer = Completer<void>();
        activeCompleter = completer;
        // WB_SPEC_262：数据流加卡顿超时（idleTimeout 是连接池空闲超时，
        // 防不住下载中途假死），超过 stallTimeout 无数据即抛超时切源。
        subscription = response.timeout(stallTimeout).listen(
          (chunk) {
            if (cancelToken?.isCancelled == true) {
              subscription?.cancel();
              if (!completer.isCompleted) {
                completer.completeError(
                  const ApkDownloadException('已取消下载', isCancelled: true),
                );
              }
              return;
            }
            sink!.add(chunk);
            received += chunk.length;
            onProgress(
              ApkDownloadProgress(receivedBytes: received, totalBytes: totalBytes),
            );
          },
          onDone: () {
            if (!completer.isCompleted) completer.complete();
          },
          onError: (Object err) {
            if (!completer.isCompleted) completer.completeError(err);
          },
          cancelOnError: true,
        );

        await completer.future;
        activeCompleter = null;
        await sink.flush();
        await sink.close();
        sink = null;

        if (cancelToken?.isCancelled == true) {
          throw const ApkDownloadException('已取消下载', isCancelled: true);
        }

        // WB_SPEC_252 §3：落盘前完整性校验——总量已知时字节数必须对上，
        // 且文件头必须是 APK 的 ZIP 魔数 PK，否则不调安装器。
        // 内存里的 received 与磁盘长度双重核对（DeepSeek 复审 P1-2）。
        final downloadedLen = await partFile.length();
        if (totalBytes > 0 &&
            (downloadedLen != totalBytes || received != totalBytes)) {
          throw const ApkDownloadException('下载不完整，请重试');
        }
        if (!await _startsWithPkMagic(partFile)) {
          // WB_SPEC_262：PK 校验失败删 .part，否则重试会基于脏文件
          // Range 追加，永远下不出干净包。
          try {
            await partFile.delete();
          } catch (_) {
            // 删不掉不影响报错
          }
          throw const ApkDownloadException('下载的文件不是有效的安装包，请重试');
        }

        // 原子重命名为最终 APK
        if (await finalFile.exists()) {
          await finalFile.delete();
        }
        return await partFile.rename(finalFile.path);
      }
    } on ApkDownloadException {
      rethrow;
    } on FileSystemException {
      // 原样上抛：downloadApk 转「存储空间不足」且不切源
      rethrow;
    } on SocketException {
      // 取消时 _attach 回调会 close client，正在连接的 getUrl 会以
      // SocketException/HttpClientException 收尾——先判取消再报网络错
      // （否则预取消/连接中取消会误报「网络连接失败」）。
      if (cancelToken?.isCancelled == true) {
        throw const ApkDownloadException('已取消下载', isCancelled: true);
      }
      throw const ApkDownloadException('网络连接失败，请检查网络后重试');
    } on TimeoutException {
      if (cancelToken?.isCancelled == true) {
        throw const ApkDownloadException('已取消下载', isCancelled: true);
      }
      throw const ApkDownloadException('下载超时，请稍后重试');
    } on HttpException catch (e) {
      if (cancelToken?.isCancelled == true) {
        throw const ApkDownloadException('已取消下载', isCancelled: true);
      }
      throw ApkDownloadException('下载连接异常：${e.message}');
    } catch (e) {
      if (cancelToken?.isCancelled == true) {
        throw const ApkDownloadException('已取消下载', isCancelled: true);
      }
      throw ApkDownloadException('下载中断：$e');
    } finally {
      cancelToken?._detach();
      await subscription?.cancel();
      await sink?.close();
      client?.close(force: true);
    }
  }

  /// 手动跟随 3xx 重定向（最多 8 跳），每跳强制校验 scheme == https，
  /// 防止 GitHub Release 等重定向链路被降级为明文 http（B17）。
  static Future<HttpClientResponse> _openHttpsResponse({
    required HttpClient client,
    required Uri initialUri,
    required int resumeFrom,
    ApkDownloadCancelToken? cancelToken,
    required Duration timeout,
    int maxRedirects = 8,
  }) async {
    var currentUri = initialUri;
    for (var redirects = 0; ; redirects++) {
      // WB_SPEC_262：getUrl 与 close 都加超时，防连接/首包假死
      final request = await client.getUrl(currentUri).timeout(timeout);
      request.followRedirects = false;
      if (resumeFrom > 0) {
        request.headers.set(
          HttpHeaders.rangeHeader,
          'bytes=$resumeFrom-',
        );
      }
      final response = await request.close().timeout(timeout);
      if (cancelToken?.isCancelled == true) {
        await response.drain<void>().timeout(
          const Duration(seconds: 2),
          onTimeout: () {},
        );
        throw const ApkDownloadException('已取消下载', isCancelled: true);
      }
      final isRedirect = response.statusCode == HttpStatus.movedPermanently ||
          response.statusCode == HttpStatus.found ||
          response.statusCode == HttpStatus.seeOther ||
          response.statusCode == HttpStatus.temporaryRedirect ||
          response.statusCode == HttpStatus.permanentRedirect;
      if (!isRedirect) return response;

      final location = response.headers.value(HttpHeaders.locationHeader);
      await response.drain<void>().timeout(
        const Duration(seconds: 2),
        onTimeout: () {},
      );
      if (location == null || location.trim().isEmpty) {
        throw const ApkDownloadException('下载重定向地址无效');
      }
      if (redirects >= maxRedirects) {
        throw const ApkDownloadException('下载重定向次数过多');
      }
      final nextUri = currentUri.resolve(location.trim());
      if (nextUri.scheme != 'https') {
        throw const ApkDownloadException('下载重定向地址不安全（仅支持 HTTPS）');
      }
      currentUri = nextUri;
    }
  }

  /// 解析主源 + 备用源地址：只认 HTTPS（B17），空串、重复与无效地址过滤掉。
  /// （与 Neon 原版有意不同：Neon 放行了 http，本仓坚持仅 HTTPS。）
  static List<Uri> _parseValidUris(List<String> rawUrls) {
    final result = <Uri>[];
    final seen = <String>{};
    for (final raw in rawUrls) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty || !seen.add(trimmed)) continue;
      final uri = Uri.tryParse(trimmed);
      if (uri != null &&
          uri.scheme == 'https' &&
          uri.hasAuthority &&
          uri.host.isNotEmpty) {
        result.add(uri);
      }
    }
    return result;
  }

  /// 文件头是否为 APK 的 ZIP 魔数 PK（缓存复用与落盘前校验共用）。
  static Future<bool> _startsWithPkMagic(File file) async {
    try {
      final raf = await file.open();
      final header = await raf.read(2);
      await raf.close();
      return header.length == 2 && header[0] == 0x50 && header[1] == 0x4B;
    } catch (_) {
      return false;
    }
  }

  /// 检查是否已授权「安装未知应用」
  Future<bool> canRequestPackageInstalls() async {
    final granted = await _installerChannel.invokeMethod<bool>(
      'canRequestPackageInstalls',
    );
    return granted ?? true;
  }

  /// 打开系统「安装未知应用」授权设置页
  Future<void> openUnknownSourcesSettings() async {
    await _installerChannel.invokeMethod<void>('openUnknownSourcesSettings');
  }

  /// 调起系统安装器安装指定路径的 APK，返回 FileProvider content URI 字符串
  Future<String?> installApk(String filePath) async {
    return _installerChannel.invokeMethod<String>(
      'installApk',
      {'filePath': filePath},
    );
  }
}
