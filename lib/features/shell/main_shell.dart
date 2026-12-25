import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/haptics.dart';
import '../../core/services/app_state.dart';
import '../../core/services/banner_events.dart';
import '../../core/services/update_checker.dart';
import '../home/home_page.dart';
import '../search/search_page.dart';
import '../discussion/super_sticky_page.dart';
import '../compose/compose_discussion_page.dart';
import '../notifications/notifications_page.dart';
import '../profile/profile_page.dart';
import '../tags/tags_page.dart';
import '../../core/logger.dart';

/// 应用主框架：自适应导航与各功能页。
class MainShell extends StatefulWidget {
  const MainShell({Key? key}) : super(key: key);

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _index = 0;

  static const _pages = [
    HomePage(),
    TagsPage(),
    NotificationsPage(),
    ProfilePage(),
  ];

  @override
  void initState() {
    super.initState();
    AppTabController.selectTab = _selectTab;
    _maybeAutoCheckUpdate();
    _loadIgnoredUsers();
  }

  @override
  void dispose() {
    if (AppTabController.selectTab == _selectTab) {
      AppTabController.selectTab = null;
    }
    super.dispose();
  }

  /// 启动时同步服务端的屏蔽用户列表（用于全局列表隐藏被屏蔽内容）。
  Future<void> _loadIgnoredUsers() async {
    final auth = context.read<AuthState>();
    if (!auth.isLoggedIn) return;
    try {
      await auth.loadIgnoredUsers();
    } catch (e, s) {
      AppLogger.instance.swallow('main_shell', '_loadIgnoredUsers', e, s);
      // 忽略：列表为空也不影响正常使用。
    }
  }

  /// 启动时静默检查更新（开关由「设置 -> 更新 -> 自动检查更新」控制）。
  Future<void> _maybeAutoCheckUpdate() async {
    final settings = context.read<SettingsState>();
    if (!settings.autoCheckUpdate) return;
    // 稍作延迟，避免与首屏数据加载争抢网络。
    await Future<void>.delayed(const Duration(seconds: 3));
    if (!mounted) return;
    final result = await UpdateChecker.check();
    if (!mounted || result == null || !result.hasUpdate) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('发现新版本 ${result.latestVersion}'),
        action: SnackBarAction(
          label: '查看',
          onPressed: () => _openUrl(result.releaseUrl),
        ),
      ),
    );
  }

  Future<void> _openUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e, s) {
      AppLogger.instance.swallow('main_shell', '_openUrl', e, s);
      // 打开失败时忽略。
    }
  }

  void _selectTab(int i) {
    if (i != _index) {
      final settings = context.read<SettingsState>();
      Haptics.play(
        enabled: settings.hapticsEnabled,
        level: settings.hapticsLevel,
      );
    }
    if (i == 0) {
      // 切回首页时刷新横幅（签到状态 / 未读通知 / 每日一言）。
      BannerEvents.triggerRefresh();
    }
    setState(() => _index = i);
  }

  @override
  Widget build(BuildContext context) {
    const destinations = [
      NavigationDestination(
        icon: Icon(Icons.home_outlined),
        selectedIcon: Icon(Icons.home),
        label: '首页',
      ),
      NavigationDestination(
        icon: Icon(Icons.grid_view_outlined),
        selectedIcon: Icon(Icons.grid_view),
        label: '板块',
      ),
      NavigationDestination(
        icon: Icon(Icons.notifications_outlined),
        selectedIcon: Icon(Icons.notifications),
        label: '通知',
      ),
      NavigationDestination(
        icon: Icon(Icons.person_outline),
        selectedIcon: Icon(Icons.person),
        label: '我的',
      ),
    ];
    final media = MediaQuery.of(context);
    return LayoutBuilder(builder: (context, bounds) {
      final width = bounds.maxWidth - media.padding.horizontal;
      final rail = width >= 600 || (width >= 480 && width > bounds.maxHeight);
      final compact = bounds.maxHeight - media.padding.vertical < 380 ||
          media.textScaleFactor > 1.3;
      return Scaffold(
        body: SafeArea(
          top: false,
          bottom: false,
          child: Row(
            children: [
              // 用固定的 key 标识页面区域，旋转时保留右侧各页的 State。
              if (rail) _buildWideRail(context, destinations, compact),
              if (rail) const VerticalDivider(width: 1),
              Expanded(
                key: const ValueKey('main-pages'),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 980),
                    child: IndexedStack(index: _index, children: _pages),
                  ),
                ),
              ),
            ],
          ),
        ),
        bottomNavigationBar: rail
            ? null
            : NavigationBar(
                selectedIndex: _index,
                onDestinationSelected: _selectTab,
                destinations: destinations,
              ),
      );
    });
  }

  Widget _buildWideRail(BuildContext context,
      List<NavigationDestination> destinations, bool compact) {
    final width = compact ? 72.0 : 124.0;
    Widget tool(IconData icon, String label, VoidCallback onTap) {
      final child = IconButton(
        tooltip: label,
        onPressed: onTap,
        icon: Icon(icon),
      );
      return compact
          ? child
          : Column(mainAxisSize: MainAxisSize.min, children: [
              child,
              Text(label, style: const TextStyle(fontSize: 11)),
            ]);
    }
    return SizedBox(
      width: width,
      child: Column(
        children: [
          SizedBox(height: 8 + MediaQuery.of(context).padding.top),
          tool(Icons.person_outline, '我的', () => _selectTab(3)),
          const SizedBox(height: 4),
          tool(Icons.search, '搜索', () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const SearchPage()))),
          tool(Icons.push_pin_outlined, '超级置顶', () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const SuperStickyPage()))),
          const Divider(indent: 12, endIndent: 12),
          Expanded(
            child: SingleChildScrollView(
              child: NavigationRail(
                selectedIndex: _index,
                onDestinationSelected: _selectTab,
                labelType: compact
                    ? NavigationRailLabelType.none
                    : NavigationRailLabelType.all,
                destinations: destinations.map((d) => NavigationRailDestination(
                  icon: d.icon,
                  selectedIcon: d.selectedIcon ?? d.icon,
                  label: Text(d.label),
                )).toList(),
              ),
            ),
          ),
          const Divider(indent: 12, endIndent: 12),
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: tool(Icons.edit, '发帖', () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const ComposeDiscussionPage()))),
          ),
        ],
      ),
    );
  }
}
