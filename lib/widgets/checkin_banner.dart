import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/config.dart';
import '../core/design_tokens.dart';
import '../core/models.dart';
import '../core/services/app_state.dart';
import '../core/services/banner_events.dart';
import '../core/services/daily_quote_service.dart';
import '../core/services/forum_service.dart';
import '../core/logger.dart';
import '../features/auth/web_login_page.dart';
import '../features/checkin/checkin_sheet.dart';
import '../features/notifications/notifications_page.dart';

/// 首页横幅：签到 + 未读通知提醒 + 每日一言。
///
/// 各状态共用待签到卡片，操作区按可用宽度在右侧或下方排列。
class CheckinBanner extends StatefulWidget {
  const CheckinBanner({Key? key}) : super(key: key);

  @override
  State<CheckinBanner> createState() => _CheckinBannerState();
}

class _CheckinBannerState extends State<CheckinBanner> {
  ForumUser? _user;
  bool _loading = true;
  bool _checking = false;

  /// 当前未读通知数。
  int _unread = 0;

  /// 每日一言（按天缓存）。
  DailyQuote? _quote;
  String? _quoteDay;
  bool _quoteLoading = false;

  /// 用户今天手动点了叉。
  bool _dismissed = false;

  /// 上一次 build 看到的登录状态：用来发现「刚登录 / 刚退出」。
  bool? _lastLoggedIn;

  int _loadToken = 0;

  @override
  void initState() {
    super.initState();
    _restoreDismissed();
    BannerEvents.refresh.addListener(_onExternalRefresh);
    _load();
  }

  @override
  void dispose() {
    BannerEvents.refresh.removeListener(_onExternalRefresh);
    super.dispose();
  }

  void _onExternalRefresh() {
    if (!mounted) return;
    _load();
  }

  /// 今天已经关过就保持隐藏；换天自动失效。
  Future<void> _restoreDismissed() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final hidden = prefs.getString(AppConfig.kCheckinBannerHiddenDate);
      if (!mounted || hidden == null) return;
      if (hidden == _today()) setState(() => _dismissed = true);
    } catch (e, s) {
      AppLogger.instance.swallow('checkin_banner', '_restoreDismissed', e, s);
      // 冷启动时读不到就当作没关过，不值得为它报错。
    }
  }

  static String _today() {
    final now = DateTime.now();
    final m = now.month.toString().padLeft(2, '0');
    final d = now.day.toString().padLeft(2, '0');
    return '${now.year}-$m-$d';
  }

  Future<void> _dismiss() async {
    setState(() => _dismissed = true);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(AppConfig.kCheckinBannerHiddenDate, _today());
    } catch (e, s) {
      AppLogger.instance.swallow('checkin_banner', '_dismiss', e, s);
    }
  }

  Future<void> _ensureQuote() async {
    final today = _today();
    if (_quote != null && _quoteDay == today) return;
    if (_quoteLoading) return;
    _quoteLoading = true;
    try {
      final q = await DailyQuoteService.getToday();
      if (mounted) {
        setState(() {
          _quote = q;
          _quoteDay = today;
        });
      }
    } finally {
      _quoteLoading = false;
    }
  }

  Future<void> _load() async {
    final token = ++_loadToken;
    final auth = context.read<AuthState>();
    // 每日一言按日期缓存，提前取一次，游客态与签到后可直接显示。
    unawaited(_ensureQuote());

    if (!auth.isLoggedIn) {
      if (!mounted || token != _loadToken) return;
      setState(() {
        _user = null;
        _unread = 0;
        _loading = false;
      });
      return;
    }

    try {
      var user = await ForumService.instance.getCurrentUser();
      // 测试数据模式 / 会话接口未带出用户时，用登录态里的 id 兜底。
      if (user == null && auth.userId != null) {
        user = await ForumService.instance.getUser(auth.userId!);
      }
      if (!mounted || token != _loadToken) return;
      setState(() {
        _user = user;
        _loading = false;
      });
      if (user == null) return;

      final unread =
          await ForumService.instance.getUnreadNotificationCount(user);
      if (!mounted || token != _loadToken) return;
      setState(() => _unread = unread);
    } catch (e, s) {
      AppLogger.instance.swallow('checkin_banner', '_load', e, s);
      if (!mounted || token != _loadToken) return;
      setState(() => _loading = false);
    }
  }

  Future<void> _checkIn() async {
    final auth = context.read<AuthState>();
    final user = _user;
    final userId = auth.userId ?? user?.id;
    if (user == null || userId == null || _checking) return;
    setState(() => _checking = true);
    try {
      final updated = await ForumService.instance.checkIn(
        userId,
        continuous: user.canCheckinContinuous,
        currentContinuous: user.totalContinuousCheckIn,
      );
      if (!mounted) return;
      setState(() {
        _user = updated;
        _checking = false;
      });
      // 签完到若没有未读通知，横幅会切到每日一言，确保它已加载。
      unawaited(_ensureQuote());
    } catch (e) {
      if (!mounted) return;
      setState(() => _checking = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('签到失败：$e')),
      );
    }
  }

  void _openNotifications() {
    if (AppTabController.selectTab != null) {
      AppTabController.open(2);
    } else {
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const NotificationsPage()),
      );
    }
  }

  String _greeting() {
    final hour = DateTime.now().hour;
    if (hour < 6) return '夜深了';
    if (hour < 11) return '早上好';
    if (hour < 14) return '中午好';
    if (hour < 18) return '下午好';
    return '晚上好';
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthState>();

    // 登录状态变了（刚在 WebView 里登录回来 / 退出登录）就重新拉一次。
    final logged = auth.isLoggedIn;
    if (_lastLoggedIn != null && _lastLoggedIn != logged) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          _user = null;
          _unread = 0;
          _loading = true;
        });
        _load();
      });
    }
    _lastLoggedIn = logged;

    final user = _user;
    final visible = !_dismissed && !_loading &&
        (logged ? user != null : _quote != null);
    return AnimatedSize(
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: visible
          ? _card(auth, logged ? user : null)
          : const SizedBox(width: double.infinity, height: 0),
    );
  }

  Widget _card(AuthState auth, ForumUser? user) {
    final scheme = Theme.of(context).colorScheme;
    final pending = user?.canCheckin ?? false;
    final unread = user != null && _unread > 0;
    final quote = pending || unread ? null : _quote;
    final days = user?.totalContinuousCheckIn ?? 0;
    final name = (auth.displayName?.isNotEmpty ?? false)
        ? auth.displayName!
        : (auth.username ?? '朋友');
    final heading = '${_greeting()}，${user == null ? "朋友" : name}';
    final subtitle = user == null
        ? '登录后即可每日签到'
        : pending
            ? '连续签到 $days 天'
            : '今日已签到 · 连续 $days 天';
    final details = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(heading,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: scheme.onSurface, fontSize: 16,
                fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        Text(subtitle,
            style: TextStyle(color: scheme.onSurface, fontSize: 14, height: 1.4)),
      ],
    );
    final action = _actionButton(scheme, user);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
      child: Material(
        color: Color.alphaBlend(scheme.primary.withOpacity(0.08), scheme.surface),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusLg),
          side: BorderSide(color: scheme.primary.withOpacity(0.16)),
        ),
        clipBehavior: Clip.antiAlias,
        child: LayoutBuilder(builder: (context, bounds) {
          final scale = MediaQuery.of(context).textScaleFactor;
          final inline = bounds.maxWidth >= 460 * scale.clamp(1.0, 2.0);
          final showIcon = bounds.maxWidth >= 260 && scale <= 1.6;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (showIcon) ...[
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: CircleAvatar(
                          radius: 18,
                          backgroundColor: scheme.primary.withOpacity(0.12),
                          child: Icon(Icons.event_available_outlined,
                              size: 21, color: scheme.primary),
                        ),
                      ),
                      const SizedBox(width: 12),
                    ],
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        child: details,
                      ),
                    ),
                    if (inline)
                      Padding(
                        padding: const EdgeInsets.only(left: 12, top: 6),
                        child: action,
                      ),
                    IconButton(
                      tooltip: '关闭',
                      icon: const Icon(Icons.close_rounded, size: 19),
                      color: scheme.onSurfaceVariant,
                      onPressed: _dismiss,
                    ),
                  ],
                ),
              ),
              if (!inline)
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                  child: action,
                ),
              if (unread || quote != null)
                Divider(height: 1, indent: 14, endIndent: 14,
                    color: scheme.primary.withOpacity(0.16)),
              if (quote != null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.format_quote_rounded, size: 18, color: scheme.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('每日一言', style: TextStyle(
                                color: scheme.primary, fontSize: 13,
                                fontWeight: FontWeight.w600)),
                            const SizedBox(height: 4),
                            Text(quote.text, style: TextStyle(
                                color: scheme.onSurface, fontSize: 14, height: 1.4)),
                            if (quote.source.isNotEmpty)
                              Text('— ${quote.source}', style: TextStyle(
                                  color: scheme.onSurfaceVariant, fontSize: 12)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              if (unread) ...[
                InkWell(
                  onTap: _openNotifications,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                    child: Row(children: [
                      Icon(Icons.notifications_active_outlined,
                          size: 18, color: scheme.primary),
                      const SizedBox(width: 8),
                      Expanded(child: Text('有 $_unread 条未读通知',
                          style: TextStyle(color: scheme.onSurface, fontSize: 13))),
                      if (showIcon)
                        Text('去查看', style: TextStyle(color: scheme.primary,
                            fontWeight: FontWeight.w600, fontSize: 13)),
                      Icon(Icons.chevron_right, size: 18, color: scheme.primary),
                    ]),
                  ),
                ),
              ],
            ],
          );
        }),
      ),
    );
  }

  Widget _actionButton(ColorScheme scheme, ForumUser? user) {
    final String label;
    final VoidCallback? onTap;
    if (user == null) {
      label = '去登录';
      onTap = () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const WebLoginPage()));
    } else if (user.canCheckin) {
      label = _checking ? '签到中…' : '签到领积分 +5';
      onTap = _checking ? null : _checkIn;
    } else {
      label = '签到详情';
      onTap = () => showCheckinSheet(context);
    }
    return ElevatedButton(
      onPressed: onTap,
      style: ElevatedButton.styleFrom(
        primary: scheme.primary,
        onPrimary: scheme.onPrimary,
        minimumSize: const Size(96, 42),
        elevation: 0,
        shape: const StadiumBorder(),
      ),
      child: Text(label,
          textAlign: TextAlign.center,
          style: const TextStyle(fontWeight: FontWeight.w600)),
    );
  }
}
