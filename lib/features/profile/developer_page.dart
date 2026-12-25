import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/config.dart';
import '../../core/logger.dart';
import '../../core/services/app_state.dart';
import 'logs_page.dart';

/// 开发者模式页面：日志查看、测试数据模式。
class DeveloperPage extends StatelessWidget {
  const DeveloperPage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsState>();
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('开发者模式')),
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
          Card(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const ListTile(
                  leading: Icon(Icons.cloud_outlined),
                  title: Text('接口与数据',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                ),
                ListTile(
                  leading: const Icon(Icons.link),
                  title: const Text('当前 API 地址'),
                  subtitle: Text(
                    AppConfig.apiUrl,
                    style: TextStyle(fontSize: 12, color: scheme.primary),
                  ),
                ),
                const Divider(height: 1),
                SwitchListTile(
                  secondary: const Icon(Icons.science_outlined),
                  title: const Text('测试数据模式'),
                  value: settings.testDataMode,
                  onChanged: (v) {
                    settings.setTestDataMode(v);
                    ScaffoldMessenger.of(context)
                      ..hideCurrentSnackBar()
                      ..showSnackBar(SnackBar(
                        content: Text(v ? '测试数据模式已开启' : '测试数据模式已关闭'),
                      ));
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Card(
            child: Column(
              children: [
                const ListTile(
                  leading: Icon(Icons.bug_report_outlined),
                  title: Text('调试工具',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.article_outlined),
                  title: const Text('查看运行日志'),
                  trailing: const Icon(Icons.chevron_right, size: 20),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const LogsPage()),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Card(
            child: Column(
              children: [
                const ListTile(
                  leading: Icon(Icons.developer_mode),
                  title: Text('开发者模式',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                ),
                const Divider(height: 1),
                SwitchListTile(
                  secondary: const Icon(Icons.power_settings_new),
                  title: const Text('启用开发者模式'),
                  value: settings.devMode,
                  onChanged: (v) {
                    settings.setDevMode(v);
                    if (!v) {
                      Navigator.of(context).pop();
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('开发者模式已关闭')),
                      );
                    }
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Center(
            child: Text(
              '${AppConfig.siteName} ${AppConfig.appVersion}',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ),
          ],
        ),
      ),
    );
  }
}
