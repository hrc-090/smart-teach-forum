import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/config.dart';
import '../../core/logger.dart';
import '../../core/services/app_state.dart';
import 'contributors_page.dart';
import 'developer_page.dart';

/// 「关于」二级界面。
class AboutPage extends StatefulWidget {
  const AboutPage({Key? key}) : super(key: key);

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  int _iconTapCount = 0;
  DateTime? _lastIconTap;

  /// 短按应用图标：连续 7 次开启开发者模式。
  Future<void> _onIconTap() async {
    final now = DateTime.now();
    if (_lastIconTap == null ||
        now.difference(_lastIconTap!) > const Duration(seconds: 2)) {
      _iconTapCount = 0;
    }
    _lastIconTap = now;
    _iconTapCount++;
    if (_iconTapCount < 7) return;
    _iconTapCount = 0;
    _lastIconTap = null;

    final settings = context.read<SettingsState>();
    if (!settings.devMode) {
      await settings.setDevMode(true);
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('开发者模式已开启')));
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const DeveloperPage()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final settings = context.watch<SettingsState>();
    return Scaffold(
      appBar: AppBar(title: const Text('关于')),
      body: Theme(
        data: Theme.of(context).copyWith(
          // 与「编辑资料」页保持一致：卡片左右留白交给列表本身，不再叠一层
          // 全局 cardTheme 的 16 横向 margin，圆角 12、无描边。
          cardTheme: Theme.of(context).cardTheme.copyWith(
                margin: const EdgeInsets.symmetric(vertical: 6),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
        ),
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
          Center(
            child: Column(
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _onIconTap,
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
                if (settings.devMode) ...[
                  const SizedBox(height: 4),
                  Text(
                    '开发者模式已开启',
                    style: TextStyle(fontSize: 12, color: scheme.primary),
                  ),
                ],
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
                  title: Text('源代码',
                      style: TextStyle(
                          fontSize: 14, color: scheme.onSurface)),
                  trailing: const Icon(Icons.open_in_new, size: 18),
                  onTap: _openSource,
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.people_outline, size: 20),
                  title: Text('贡献者',
                      style: TextStyle(
                          fontSize: 14, color: scheme.onSurface)),
                  trailing: const Icon(Icons.chevron_right, size: 20),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(
                        builder: (_) => const ContributorsPage()),
                  ),
                ),
              ],
            ),
          ),
          if (settings.devMode) ...[
            const SizedBox(height: 16),
            Card(
              child: ListTile(
                leading: Icon(Icons.developer_mode, color: scheme.primary),
                title: const Text('开发者模式'),
                trailing: const Icon(Icons.chevron_right, size: 20),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const DeveloperPage()),
                ),
              ),
            ),
          ],
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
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
      ),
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
