import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/config.dart';
import '../../core/logger.dart';
import '../../core/services/app_state.dart';
import 'developer_options_page.dart';

/// 「关于」二级界面。
class AboutPage extends StatefulWidget {
  const AboutPage({Key? key}) : super(key: key);

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  /// 连点图标累计次数，够 [_devTapsNeeded] 次解锁开发者选项。
  ///
  /// 不写进 SharedPreferences：累计只活在这一次打开「关于」页的时间里，
  /// 退出重进就清零，避免用户随手点几下日积月累莫名其妙解锁。
  int _devTaps = 0;
  static const int _devTapsNeeded = 7;
  DateTime? _lastDevTapAt;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('关于')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Center(
            child: Column(
              children: [
                // 图标连点 7 次解锁开发者选项。没有提示、没有进度，
                // 和 Android 点版本号一样藏在暗处。
                GestureDetector(
                  onTap: _onDevTap,
                  child: CircleAvatar(
                    radius: 40,
                    backgroundColor: scheme.primary.withOpacity(0.12),
                    child: Icon(Icons.forum_outlined,
                        size: 44, color: scheme.primary),
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  AppConfig.siteName,
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 4),
                Text(
                  '版本 ${AppConfig.appVersion}',
                  style:
                      TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          Card(
            child: Column(
              children: [
                _infoRow(context, Icons.public, '官方网站', AppConfig.baseUrl),
                const Divider(height: 1),
                _infoRow(context, Icons.code, '开源框架', 'Flutter'),
                const Divider(height: 1),
                _infoRow(context, Icons.settings_suggest_outlined, '数据接口',
                    'Flarum JSON:API'),
                const Divider(height: 1),
                _infoRow(context, Icons.login, '登录方式', 'FoF Passport SSO'),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.source, size: 20),
                  title: const Text('源代码',
                      style: TextStyle(fontSize: 14, color: Colors.grey)),
                  subtitle: const Text('查看开源仓库'),
                  trailing: const Icon(Icons.open_in_new, size: 18),
                  onTap: _openSource,
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              '本应用为「${AppConfig.siteName}」的非官方第三方客户端，'
              '使用 Flutter 开源框架构建，覆盖论坛浏览、发帖、回复、搜索、'
              '通知与个人中心等核心功能。',
              style: TextStyle(
                fontSize: 13,
                height: 1.6,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 连点图标：满 7 次解锁开发者选项并直接进入。
  ///
  /// 两次点击间隔超过 2 秒就重新计数，不然用户隔几分钟想起来点一下，
  /// 迟早会凑够 7 次。已经解锁过的直接进去，不用再点。
  Future<void> _onDevTap() async {
    final settings = context.read<SettingsState>();
    if (settings.developerMode) {
      _openDeveloperOptions();
      return;
    }

    final now = DateTime.now();
    if (_lastDevTapAt != null &&
        now.difference(_lastDevTapAt!) > const Duration(seconds: 2)) {
      _devTaps = 0;
    }
    _lastDevTapAt = now;
    _devTaps++;

    final left = _devTapsNeeded - _devTaps;
    if (left > 0) {
      if (left <= 2) {
        // 只到最后两下才提示，否则一上来就剧透。
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(
            content: Text('再点 $left 次可打开开发者选项'),
            duration: const Duration(milliseconds: 800),
          ));
      }
      return;
    }

    _devTaps = 0;
    await settings.setDeveloperMode(true);
    if (!mounted) return;
    _openDeveloperOptions();
  }

  void _openDeveloperOptions() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const DeveloperOptionsPage()),
    );
  }

  Future<void> _openSource() async {
    final uri = Uri.parse('https://github.com/${AppConfig.githubRepo}');
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e, s) {
      AppLogger.instance.swallow('about_page', '_openSource', e, s);
      // 打开失败时忽略。
    }
  }

  Widget _infoRow(
      BuildContext context, IconData icon, String label, String value) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      leading: Icon(icon, size: 20),
      title:
          Text(label, style: const TextStyle(fontSize: 14, color: Colors.grey)),
      subtitle: Text(
        value,
        style: TextStyle(fontSize: 15, color: scheme.onSurface),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}
