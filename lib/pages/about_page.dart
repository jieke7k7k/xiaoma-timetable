import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/channel_service.dart';
import '../ui/app_styles.dart';
import '../utils/app_haptics.dart';
import '../widgets/app_dialog.dart';
import '../widgets/update_download_dialog.dart';

/// 关于页（1.2.4）：版本号、检查更新、公告入口、更新日志、开源许可、
/// 使用帮助、问题反馈与联系作者——完整应用该有的收尾都在这一页。
///
/// 2.1.3（WB_SPEC_214 第 1 节）：版本行恢复为纯展示。此前的「连点解锁」入口
/// 与其计数器一并删除——版本行不再有点击手势、不再写任何设置、不再弹提示。
class AboutPage extends StatefulWidget {
  const AboutPage({super.key});

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  PackageInfo? _pkg;
  ChannelInfo? _channel;
  Set<String> _seen = {};
  bool _checking = false;
  String? _updateHint;

  @override
  void initState() {
    super.initState();
    PackageInfo.fromPlatform().then((p) {
      if (mounted) setState(() => _pkg = p);
    });
    ChannelService.cached().then((c) async {
      final seen = await ChannelService.seenIds();
      if (mounted) {
        setState(() {
          _channel = c;
          _seen = seen;
        });
      }
    });
  }

  int get _currentCode => int.tryParse(_pkg?.buildNumber ?? '') ?? 0;

  Future<void> _launch(
    String url, {
    String failureMessage = '无法打开该链接，请检查浏览器',
  }) async {
    final uri = Uri.parse(url);
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(failureMessage)));
      }
    }
  }

  Future<void> _checkUpdate({required bool manual}) async {
    if (_checking) return;
    setState(() {
      _checking = true;
      if (manual) _updateHint = null;
    });
    final info = await ChannelService.fetch();
    if (!mounted) return;
    setState(() {
      _checking = false;
      _channel = info;
    });
    if (info == null || info.latest == null) {
      if (manual) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('检查失败：暂时无法连接更新通道，请稍后再试')));
      }
      return;
    }
    final latest = info.latest!;
    if (_currentCode > 0 && latest.versionCode > _currentCode) {
      setState(() => _updateHint = '有新版本 ${latest.versionName} 可用');
      await _showUpdateDialog(latest);
    } else if (manual) {
      setState(() => _updateHint = '已是最新版本');
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已是最新版本')));
    }
  }

  Future<void> _showUpdateDialog(LatestInfo latest) async {
    // WB_SPEC_252 §2：下载入口唯一——「去下载」改为 App 内直下，不跳浏览器；
    // 下载中 barrierDismissible: false + 对话框内 PopScope 拦截返回键。
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => UpdateDownloadDialog(
        version: latest.versionName,
        downloadUrl: latest.downloadUrl,
        // WB_SPEC_262：有国内备用地址时传给弹窗，主源不通自动切备用源
        fallbackDownloadUrl: latest.downloadUrlCn,
        releaseUrl: latest.releaseUrl,
        changelog: latest.notes,
        // 「更新说明」不动：仍外跳 GitHub Release 页看文字说明
        onOpenReleaseNotes: latest.releaseUrl.isNotEmpty
            ? () => _launch(latest.releaseUrl)
            : null,
      ),
    );
  }

  void _showPrivacy() {
    showDialog<void>(
      context: context,
      // WB_SPEC_230 第 4.2 节第 4 类：长文隐私说明保留 SingleChildScrollView
      builder: (ctx) => AppDialog(
        title: '隐私说明',
        content: const SingleChildScrollView(
          child: Text(
            '小马课表为完全本地运行的应用：\n\n'
            '· 课表、学期、考试与全部设置仅保存在本机，不会上传至任何服务器。\n'
            '· 唯一联网行为为读取公开的「版本与公告」通道（仅下载，不发送任何数据），以及主动点击的外链（下载新版、问题反馈）。\n'
            '· 导入的字体文件保存于应用私有目录，卸载时删除。\n'
            '· 数据备份文件由用户自行保管，其中包含全部课表数据，请勿随意转发。',
          ),
        ),
        actions: [
          // WB_SPEC_235 跟进 §1-5：隐私说明的「知道了」= 轻点档
          AppDialogAction(label: '知道了', onPressed: () => Navigator.pop(ctx)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final unseen =
        _channel?.announcements.where((a) => !_seen.contains(a.id)).length ?? 0;
    return Scaffold(
      appBar: AppBar(title: const Text('关于小马课表'), centerTitle: true),
      body: ListView(
        children: [
          const SizedBox(height: 24),
          Center(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadii.logo),
              child: Image.asset(
                'assets/icon/icon.png',
                width: 72,
                height: 72,
              ),
            ),
          ),
          const SizedBox(height: 12),
          const Center(
            child: Text(
              '小马课表',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
          ),
          const SizedBox(height: 4),
          // 版本行（2.1.3）：纯展示，不响应点击、不写设置、不弹提示
          Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(
                _pkg == null
                    ? '版本加载中…'
                    : '版本 ${_pkg!.version}（${_pkg!.buildNumber}）',
                style: TextStyle(fontSize: 13, color: scheme.outline),
              ),
            ),
          ),
          const SizedBox(height: 16),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.system_update_outlined),
            title: const Text('检查更新'),
            subtitle: Text(
              _updateHint ??
                  (_pkg == null ? '读取当前版本中…' : '当前 ${_pkg!.version}'),
            ),
            trailing: _checking
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.chevron_right),
            // WB_SPEC_235 跟进 §1-5：关于页 9 行入口全部轻点档
            // （`enableFeedback: false` 关掉 ListTile 自带反馈防双震）
            onTap: () {
              AppHaptics.tap();
              _checkUpdate(manual: true);
            },
            enableFeedback: false,
          ),
          ListTile(
            leading: const Icon(Icons.campaign_outlined),
            title: const Text('公告'),
            subtitle: Text(
              _channel == null
                  ? '暂无缓存，点击查看'
                  : _channel!.announcements.isEmpty
                  ? '暂无公告'
                  : '最新：${_channel!.announcements.first.title}',
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (unseen > 0)
                  Badge(
                    label: Text('$unseen'),
                    child: const Icon(Icons.chevron_right),
                  )
                else
                  const Icon(Icons.chevron_right),
              ],
            ),
            onTap: () async {
              AppHaptics.tap();
              await Navigator.pushNamed(context, '/announcements');
              final seen = await ChannelService.seenIds();
              if (mounted) setState(() => _seen = seen);
            },
            enableFeedback: false,
          ),
          ListTile(
            leading: const Icon(Icons.history_outlined),
            title: const Text('更新日志'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              AppHaptics.tap();
              Navigator.pushNamed(context, '/changelog');
            },
            enableFeedback: false,
          ),
          ListTile(
            leading: const Icon(Icons.help_outline),
            title: const Text('使用帮助'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              AppHaptics.tap();
              Navigator.pushNamed(context, '/help');
            },
            enableFeedback: false,
          ),
          ListTile(
            leading: const Icon(Icons.privacy_tip_outlined),
            title: const Text('隐私说明'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              AppHaptics.tap();
              _showPrivacy();
            },
            enableFeedback: false,
          ),
          ListTile(
            leading: const Icon(Icons.gavel_outlined),
            title: const Text('开源许可'),
            subtitle: const Text('第三方库与字体的许可声明'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              AppHaptics.tap();
              showLicensePage(
                context: context,
                applicationName: '小马课表',
                applicationVersion: _pkg?.version,
              );
            },
            enableFeedback: false,
          ),
          ListTile(
            leading: const Icon(Icons.feedback_outlined),
            title: const Text('问题反馈'),
            subtitle: const Text('至公开通道仓提交 Issue'),
            trailing: const Icon(Icons.open_in_new, size: 18),
            onTap: () {
              AppHaptics.tap();
              _launch(ChannelService.issuesUrl);
            },
            enableFeedback: false,
          ),
          ListTile(
            leading: const Icon(Icons.home_outlined),
            title: const Text('项目主页'),
            subtitle: const Text('公开通道仓（版本与公告发布处）'),
            trailing: const Icon(Icons.open_in_new, size: 18),
            onTap: () {
              AppHaptics.tap();
              _launch(ChannelService.homeUrl);
            },
            enableFeedback: false,
          ),
          ListTile(
            leading: const Icon(Icons.mail_outlined),
            title: const Text('联系作者'),
            subtitle: const Text('jieke7k7k@gmail.com'),
            trailing: const Icon(Icons.open_in_new, size: 18),
            onTap: () {
              AppHaptics.tap();
              _launch(
                'mailto:jieke7k7k@gmail.com',
                failureMessage: '没有可用的邮件应用',
              );
            },
            enableFeedback: false,
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
