import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/config.dart';
import '../../core/services/app_state.dart';
import 'logs_page.dart';

/// 开发者选项。
///
/// 不放在设置里直接可见：要在「关于」页连点图标 7 次解锁后才出现，
/// 免得普通用户误触。里面都是实验性或排查用的开关，不保证稳定。
class DeveloperOptionsPage extends StatelessWidget {
  const DeveloperOptionsPage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsState>();
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('开发者选项')),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          _header(context, '外观实验', Icons.science_outlined),
          SwitchListTile(
            secondary: const Icon(Icons.blur_on),
            title: const Text('液态玻璃底栏'),
            subtitle: const Text('底栏半透明并模糊背景，页面内容从下方透出'),
            value: settings.liquidGlass,
            onChanged: (v) => settings.setLiquidGlass(v),
          ),
          const Divider(height: 1),
          _header(context, '排查工具', Icons.bug_report_outlined),
          ListTile(
            leading: const Icon(Icons.article_outlined),
            title: const Text('运行日志'),
            subtitle: const Text('查看应用运行期间记录的错误与请求'),
            trailing: const Icon(Icons.chevron_right, size: 20),
            onTap: () => Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => const LogsPage())),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
            child: Text(
              '这些选项面向调试，可能影响性能或显示效果。'
              '遇到异常时请先关掉再确认问题是否还在。',
              style: TextStyle(
                fontSize: 12,
                height: 1.6,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(height: 16),
          Center(
            child: Text(
              '${AppConfig.appVersion}  ·  ${AppConfig.siteName}',
              style: TextStyle(fontSize: 12, color: scheme.outline),
            ),
          ),
        ],
      ),
    );
  }

  Widget _header(BuildContext context, String title, IconData icon) {
    return ListTile(
      leading: Icon(icon, size: 20),
      title: Text(
        title,
        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
      ),
      dense: true,
    );
  }
}
