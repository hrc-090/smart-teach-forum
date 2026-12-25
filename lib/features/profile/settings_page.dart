import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/config.dart';
import '../../core/haptics.dart';
import '../../core/card_prefs.dart';
import '../../core/models.dart';
import '../../core/theme_presets.dart';
import '../../core/services/app_state.dart';
import '../../core/services/forum_service.dart';
import '../../core/services/update_checker.dart';
import '../../core/logger.dart';
import 'about_page.dart';
import 'ai_settings_page.dart';
import 'account_security_page.dart';
import 'edit_profile_page.dart';
import 'developer_page.dart';
import 'ignored_users_page.dart';

/// 「我的 → 设置」页：外观、更新、其他与账号相关设置。
class SettingsPage extends StatefulWidget {
  const SettingsPage({Key? key}) : super(key: key);

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  ForumUser? _me;

  @override
  void initState() {
    super.initState();
    _loadMe();
  }

  Future<void> _loadMe() async {
    final auth = context.read<AuthState>();
    if (!auth.isLoggedIn || auth.userId == null) return;
    final user = await ForumService.instance.getUser(auth.userId!);
    if (mounted) setState(() => _me = user);
  }

  ForumUser _selfUser(AuthState auth) {
    if (_me != null) return _me!;
    final attrs = <String, dynamic>{
      'username': auth.username ?? '',
      'displayName': auth.displayName ?? auth.username ?? '',
      'avatarUrl': auth.avatarUrl ?? '',
    };
    return ForumUser.fromJson(<String, dynamic>{
      'id': auth.userId ?? '',
      'attributes': attrs,
    });
  }

  void _openEditProfile(ForumUser me) {
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => EditProfilePage(user: me)))
        .then((_) => _loadMe());
  }

  void _openAccountSecurity(ForumUser me) {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => AccountSecurityPage(user: me)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthState>();

    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: Theme(
        data: Theme.of(context).copyWith(
          // 与「编辑资料」页保持一致：卡片左右留白交给列表本身，
          // 不再叠一层全局 cardTheme 的 16 横向 margin，圆角 12、无描边。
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
            if (auth.isLoggedIn) ...[
              _buildAccountCard(auth),
              const SizedBox(height: 8),
            ],
            _buildPreferencesCard(),
            const SizedBox(height: 8),
            _buildUpdateCard(),
            const SizedBox(height: 8),
            _buildOtherCard(),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  Widget _buildAccountCard(AuthState auth) {
    final me = _selfUser(auth);
    return Card(
      child: Column(
        children: [
          const ListTile(
            leading: Icon(Icons.manage_accounts_outlined),
            title: Text('账号', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          _menuTile(Icons.edit_outlined, '编辑资料', () => _openEditProfile(me)),
          _menuTile(
              Icons.lock_outline, '账号与安全', () => _openAccountSecurity(me)),
          ListTile(
            leading: const Icon(Icons.block),
            title: const Text('屏蔽列表'),
            trailing: const Icon(Icons.chevron_right, size: 20),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const IgnoredUsersPage()),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUpdateCard() {
    final settings = context.watch<SettingsState>();
    return Card(
      child: Column(
        children: [
          const ListTile(
            leading: Icon(Icons.system_update_alt_outlined),
            title: Text('更新', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.autorenew),
            title: const Text('自动检查更新'),
            value: settings.autoCheckUpdate,
            onChanged: (v) {
              settings.setAutoCheckUpdate(v);
              _haptic();
            },
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.update),
            title: const Text('检查更新'),
            trailing: const Icon(Icons.chevron_right, size: 20),
            onTap: _checkUpdate,
          ),
        ],
      ),
    );
  }

  Future<void> _checkUpdate() async {
    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('正在检查更新…')));

    final result = await UpdateChecker.check();
    if (!mounted) return;

    if (result == null) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('检查更新失败，请检查网络后重试')));
      return;
    }

    messenger.hideCurrentSnackBar();
    if (result.hasUpdate) {
      await _showUpdateDialog(result);
    } else {
      messenger.showSnackBar(const SnackBar(content: Text('当前已是最新版本')));
    }
  }

  Future<void> _showUpdateDialog(UpdateResult result) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('发现新版本 ${result.latestVersion}'),
        content: Text(
          '当前版本 ${AppConfig.appVersion}，最新版本 ${result.latestVersion}。',
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('稍后'),
          ),
          ElevatedButton(
            onPressed: () async {
              Navigator.pop(ctx);
              await _openUrl(result.releaseUrl);
            },
            child: const Text('前往下载'),
          ),
        ],
      ),
    );
  }

  Future<void> _openUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e, s) {
      AppLogger.instance.swallow('settings_page', '_openUrl', e, s);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('无法打开链接')),
        );
      }
    }
  }

  Widget _menuTile(IconData icon, String title, VoidCallback onTap) {
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      trailing: const Icon(Icons.chevron_right, size: 20),
      onTap: onTap,
    );
  }

  /// 设置卡片的大标题（每张卡一行）。
  Widget _cardHeader(String title, IconData icon) {
    return ListTile(
      leading: Icon(icon),
      title: Text(
        title,
        style: const TextStyle(fontWeight: FontWeight.bold),
      ),
    );
  }

  Widget _buildPreferencesCard() {
    final settings = context.watch<SettingsState>();
    final scheme = Theme.of(context).colorScheme;
    void haptic() => Haptics.play(
        enabled: settings.hapticsEnabled, level: settings.hapticsLevel);

    final presets = <Widget>[
      for (var i = 0; i < kThemePresets.length; i++)
        _PresetSwatch(
          settings: settings,
          scheme: scheme,
          index: i,
        ),
    ];

    return Card(
      child: Column(
        children: [
          _cardHeader('外观', Icons.palette_outlined),

          ListTile(
            leading: const Icon(Icons.brightness_6_outlined),
            title: const Text('深色模式'),
            trailing: DropdownButton<ThemeMode>(
              value: settings.themeMode,
              isDense: true,
              underline: const SizedBox.shrink(),
              onChanged: (m) {
                if (m != null) settings.setThemeMode(m);
              },
              items: const [
                DropdownMenuItem(value: ThemeMode.system, child: Text('跟随系统')),
                DropdownMenuItem(value: ThemeMode.light, child: Text('浅色')),
                DropdownMenuItem(value: ThemeMode.dark, child: Text('深色')),
              ],
            ),
          ),
          const Divider(height: 1),
          SwitchListTile(
            secondary: const Icon(Icons.auto_awesome),
            title: const Text('动态取色'),
            value: settings.dynamicColor,
            onChanged: (v) {
              settings.setDynamicColor(v);
              haptic();
            },
          ),
          // 配色预设：只在不用动态取色时才有意义，跟着开关一起收起。
          if (!settings.dynamicColor) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('配色预设',
                      style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 12),
                  Wrap(spacing: 14, runSpacing: 14, children: presets),
                ],
              ),
            ),
          ],
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.animation),
            title: const Text('页面过渡动画'),
            trailing: DropdownButton<PageTransitionType>(
              value: settings.pageTransition,
              isDense: true,
              underline: const SizedBox.shrink(),
              onChanged: (t) {
                if (t != null) settings.setPageTransition(t);
              },
              items: [
                for (final t in PageTransitionType.values)
                  DropdownMenuItem(value: t, child: Text(t.label)),
              ],
            ),
          ),

          const Divider(height: 1),
          SwitchListTile(
            secondary: const Icon(Icons.vibration),
            title: const Text('震动反馈'),
            value: settings.hapticsEnabled,
            onChanged: (v) {
              settings.setHaptics(v);
              // 打开时就按当前档位震一下，顺手给了个预览。
              Haptics.play(enabled: v, level: settings.hapticsLevel);
            },
          ),
          if (settings.hapticsEnabled) ...[
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.graphic_eq),
              title: const Text('震动强度'),
              trailing: DropdownButton<HapticsLevel>(
                value: settings.hapticsLevel,
                isDense: true,
                underline: const SizedBox.shrink(),
                onChanged: (l) {
                  if (l == null) return;
                  settings.setHapticsLevel(l);
                  // 选中即试，三档的差别能马上感觉到。
                  Haptics.play(enabled: true, level: l);
                },
                items: [
                  for (final l in HapticsLevel.values)
                    DropdownMenuItem(value: l, child: Text(l.label)),
                ],
              ),
            ),
          ],
          const Divider(height: 1),

          SwitchListTile(
            secondary: const Icon(Icons.text_fields),
            title: const Text('工具栏显示功能名'),
            value: settings.toolbarLabels,
            onChanged: (v) {
              settings.setToolbarLabels(v);
              haptic();
            },
          ),
          const Divider(height: 1),
          SwitchListTile(
            secondary: const Icon(Icons.label_outline),
            title: const Text('显示帖子板块'),
            value: settings.showDiscussionTags,
            onChanged: (v) {
              settings.setShowDiscussionTags(v);
              haptic();
            },
          ),
          const Divider(height: 1),
          ListTile(
            enabled: settings.showDiscussionTags,
            leading: const Icon(Icons.vertical_align_top),
            title: const Text('板块显示位置'),
            trailing: DropdownButton<CardTagPosition>(
              value: settings.cardTagPosition,
              isDense: true,
              underline: const SizedBox.shrink(),
              onChanged: settings.showDiscussionTags
                  ? (p) {
                      if (p != null) {
                        settings.setCardTagPosition(p);
                        haptic();
                      }
                    }
                  : null,
              items: [
                for (final p in CardTagPosition.values)
                  DropdownMenuItem(value: p, child: Text(p.label)),
              ],
            ),
          ),
          const Divider(height: 1),
          SwitchListTile(
            secondary: const Icon(Icons.notes),
            title: const Text('显示帖子内容'),
            value: settings.showCardExcerpt,
            onChanged: (v) {
              settings.setShowCardExcerpt(v);
              haptic();
            },
          ),
          const Divider(height: 1),
          SwitchListTile(
            secondary: const Icon(Icons.event_available_outlined),
            title: const Text('首页横幅'),
            value: settings.showCheckinBanner,
            onChanged: (v) {
              settings.setShowCheckinBanner(v);
              haptic();
            },
          ),
        ],
      ),
    );
  }

  Widget _buildOtherCard() {
    final settings = context.watch<SettingsState>();
    final auth = context.watch<AuthState>();

    return Card(
      child: Column(
        children: [
          _cardHeader('其他', Icons.more_horiz),
          if (settings.devMode) ...[
            ListTile(
              leading: const Icon(Icons.developer_mode),
              title: const Text('开发者模式'),
              trailing: const Icon(Icons.chevron_right, size: 20),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const DeveloperPage()),
              ),
            ),
            const Divider(height: 1),
          ],
          ListTile(
            leading: const Icon(Icons.auto_awesome),
            title: const Text('AI 总结'),
            trailing: const Icon(Icons.chevron_right, size: 20),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const AiSettingsPage()),
            ),
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.app_settings_alt_outlined),
            title: const Text('关于本应用'),
            trailing: const Icon(Icons.chevron_right, size: 20),
            onTap: () => Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => const AboutPage())),
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.verified_outlined),
            title: const Text('开源许可'),
            trailing: const Icon(Icons.chevron_right, size: 20),
            onTap: () => showLicensePage(
              context: context,
              applicationName: AppConfig.siteName,
              applicationVersion: AppConfig.appVersion,
            ),
          ),
          if (auth.isLoggedIn) ...[
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.logout, color: Colors.red),
              title: const Text('退出登录', style: TextStyle(color: Colors.red)),
              onTap: () async {
                await auth.logout();
                setState(() => _me = null);
              },
            ),
          ],
        ],
      ),
    );
  }

  void _haptic() {
    final settings = context.read<SettingsState>();
    Haptics.play(
      enabled: settings.hapticsEnabled,
      level: settings.hapticsLevel,
    );
  }
}

/// 主题预设色块。
class _PresetSwatch extends StatelessWidget {
  const _PresetSwatch({
    Key? key,
    required this.settings,
    required this.scheme,
    required this.index,
  }) : super(key: key);

  final SettingsState settings;
  final ColorScheme scheme;
  final int index;

  @override
  Widget build(BuildContext context) {
    final preset = kThemePresets[index];
    final selected = settings.themePresetIndex == index;
    return GestureDetector(
      onTap: () {
        settings.setThemePreset(index);
        Haptics.play(
            enabled: settings.hapticsEnabled, level: settings.hapticsLevel);
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: preset.primary,
              shape: BoxShape.circle,
              border: Border.all(
                color: selected ? scheme.primary : Colors.transparent,
                width: 2.5,
              ),
            ),
            child: selected
                ? const Icon(Icons.check, color: Colors.white, size: 20)
                : null,
          ),
          const SizedBox(height: 6),
          SizedBox(
            width: 56,
            child: Text(
              preset.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 11,
                color: selected ? scheme.primary : scheme.onSurfaceVariant,
                fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
