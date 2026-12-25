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
import '../notifications/notifications_page.dart';
import '../profile/profile_page.dart';
import '../tags/tags_page.dart';
import '../../core/logger.dart';

final homeRouteObserver = RouteObserver<PageRoute<dynamic>>();

enum _Panel { search, sticky }

/// 应用主框架：自适应导航与各功能页。
class MainShell extends StatefulWidget {
  const MainShell({Key? key}) : super(key: key);

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> with RouteAware, WidgetsBindingObserver {
  int _visit = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute<dynamic>) homeRouteObserver.subscribe(this, route);
  }

  @override
  void didPopNext() {
    if (_index == 0 && _panel == null) setState(() => _visit++);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        ModalRoute.of(context)?.isCurrent == true) {
      didPopNext();
    }
  }

  int _index = 0;

  _Panel? _panel;

  void _showPanel(_Panel? panel) {
    FocusScope.of(context).unfocus();
    setState(() {
      if (panel == null && _index == 0) _visit++;
      _panel = panel;
    });
  }

  void _closePanel() => _showPanel(null);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AppTabController.selectTab = _selectTab;
    _maybeAutoCheckUpdate();
    _loadIgnoredUsers();
  }

  @override
  void dispose() {
    if (AppTabController.selectTab == _selectTab) {
      AppTabController.selectTab = null;
    }
    WidgetsBinding.instance.removeObserver(this);
    homeRouteObserver.unsubscribe(this);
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
    FocusScope.of(context).unfocus();
    setState(() {
      _panel = null;
      _index = i;
      if (i == 0) _visit++;
    });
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
      final compact = bounds.maxHeight - media.padding.vertical < 600 ||
          media.textScaleFactor > 1.25;
      return WillPopScope(
        onWillPop: () async {
          if (_panel == null) return true;
          _closePanel();
          return false;
        },
        child: Scaffold(
          // 由各内容页的 Scaffold 适配键盘，避免侧栏被键盘压缩。
          resizeToAvoidBottomInset: false,
          body: SafeArea(
            top: false,
            bottom: false,
            child: Row(
              children: [
                if (rail) _buildWideRail(context, destinations, compact),
                if (rail) const VerticalDivider(width: 1),
                Expanded(
                  key: const ValueKey('main-pages'),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 980),
                      child: IndexedStack(
                        index: _panel == null ? _index : 4,
                        children: [
                          HomePage(hasRail: rail, visit: _visit),
                          const TagsPage(),
                          const NotificationsPage(),
                          const ProfilePage(),
                          if (_panel == _Panel.search)
                            SearchPage(onBack: _closePanel),
                          if (_panel == _Panel.sticky)
                            SuperStickyPage(onBack: _closePanel),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          bottomNavigationBar: rail ? null : NavigationBar(
            selectedIndex: _index,
            onDestinationSelected: _selectTab,
            destinations: destinations,
          ),
        ),
      );
    });
  }

  Widget _buildWideRail(BuildContext context,
      List<NavigationDestination> destinations, bool compact) {
    final scheme = Theme.of(context).colorScheme;
    Widget item(Widget icon, String label, bool selected, VoidCallback action) {
      final color = selected ? scheme.primary : scheme.onSurfaceVariant;
      return Semantics(
        button: true,
        selected: selected,
        child: Tooltip(
          message: label,
          child: Material(
            color: selected ? scheme.primary.withOpacity(0.12) : Colors.transparent,
            borderRadius: BorderRadius.circular(16),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: action,
              child: SizedBox(
                height: compact ? 48 : 68,
                width: double.infinity,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconTheme(data: IconThemeData(color: color, size: 24), child: icon),
                    if (!compact) ...[
                      const SizedBox(height: 4),
                      Text(label, style: TextStyle(color: color, fontSize: 12,
                          fontWeight: selected ? FontWeight.w700 : FontWeight.w500)),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    Widget destination(int i) {
      final d = destinations[i];
      final selected = _panel == null && _index == i;
      return item(selected ? d.selectedIcon ?? d.icon : d.icon, d.label,
          selected, () => _selectTab(i));
    }

    return Material(
      color: scheme.surface,
      child: SafeArea(
        child: SizedBox(
          width: compact ? 68 : 96,
          child: Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  primary: false,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  child: Column(
                    children: [
                      const SizedBox(height: 52, child: HomeAvatar()),
                      item(const Icon(Icons.search), '搜索', _panel == _Panel.search,
                          () => _showPanel(_Panel.search)),
                      item(const Icon(Icons.push_pin_outlined), '超级置顶',
                          _panel == _Panel.sticky, () => _showPanel(_Panel.sticky)),
                      const Divider(indent: 6, endIndent: 6),
                      for (var i = 0; i < destinations.length; i++) destination(i),
                    ],
                  ),
                ),
              ),
              const Divider(height: 1, indent: 12, endIndent: 12),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: ComposeEntry(inRail: true, compact: compact),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
