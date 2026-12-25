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
import '../features/notifications/notifications_page.dart';

/// 首页横幅：签到 + 未读通知提醒 + 每日一言。
///
/// 状态流转：
/// - 已登录且今日未签到：大号渐变签到卡；有未读通知时在下方追加提醒；
/// - 已签到但有未读通知：紧凑状态条，显示连续天数与未读通知入口；
/// - 已签到且通知全部已读：显示每日一言（接口按天缓存）；
/// - 未登录：直接显示每日一言，横幅仍有内容；
/// - 右上角叉可当天关闭，次日自动恢复。
class CheckinBanner extends StatefulWidget {
  const CheckinBanner({Key? key}) : super(key: key);

  @override
  State<CheckinBanner> createState() => _CheckinBannerState();
}

class _CheckinBannerState extends State<CheckinBanner> {
  /// 右上角装饰圆环的直径与描边。
  static const double _ringSize = 118;
  static const double _ringStroke = 15;

  /// 圆环圆心正对卡片右上角点。
  static const double _ringInset = -_ringSize / 2;

  /// 关闭叉距右上角的内距。
  static const double _closeInset = 6;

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

    final scheme = Theme.of(context).colorScheme;
    final user = _user;
    final canCheckin = logged && user != null && user.canCheckin;
    final checkedIn = logged && user != null && !user.canCheckin;
    final showQuote = !logged || (checkedIn && _unread == 0);

    Widget? content;
    var expanded = false;
    if (!_loading) {
      if (canCheckin) {
        expanded = true;
        content = _buildExpanded(
          context,
          auth,
          scheme,
          user.totalContinuousCheckIn,
        );
      } else if (checkedIn && _unread > 0) {
        content = _buildCompact(scheme, user.totalContinuousCheckIn);
      } else if (showQuote && _quote != null) {
        content = _buildQuote(scheme, user, logged && checkedIn);
      }
    }

    final visible = !_dismissed && content != null;

    return AnimatedSize(
      duration: const Duration(milliseconds: 450),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: visible
          ? _wrapCard(context, content, expanded: expanded)
          : const SizedBox(width: double.infinity, height: 0),
    );
  }

  Widget _wrapCard(BuildContext context, Widget child,
      {required bool expanded}) {
    final scheme = Theme.of(context).colorScheme;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 450),
      curve: Curves.easeOutCubic,
      margin: EdgeInsets.fromLTRB(
          expanded ? 12 : 16, expanded ? 8 : 12, expanded ? 12 : 16, 0),
      decoration: BoxDecoration(
        color: expanded ? scheme.primary : AppTokens.soft(scheme.primary, 0.10),
        borderRadius: BorderRadius.circular(expanded ? AppTokens.radiusLg : 12),
      ),
      // 圆环要溢出到卡片边界之外再被裁掉，才能与圆角严丝合缝。
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          child,
          Positioned(
            right: _closeInset,
            top: _closeInset,
            child: _closeButton(expanded ? scheme.onPrimary : scheme.primary),
          ),
        ],
      ),
    );
  }

  /// 右上角关闭按钮：横幅是可选的提示，得让用户能自己收起来。
  Widget _closeButton(Color color) {
    return InkResponse(
      onTap: _dismiss,
      radius: 18,
      child: Tooltip(
        message: '关闭',
        child: Padding(
          padding: const EdgeInsets.all(5),
          child: Icon(
            Icons.close_rounded,
            size: 16,
            color: color.withOpacity(0.8),
          ),
        ),
      ),
    );
  }

  /// 已签到 + 未读通知：紧凑状态条。
  Widget _buildCompact(ColorScheme scheme, int continuous) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.check_circle, size: 18, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '今日已签到 · 连续 $continuous 天',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: scheme.primary,
                  ),
                ),
              ),
              const SizedBox(width: 26),
            ],
          ),
          const SizedBox(height: 8),
          InkWell(
            onTap: _openNotifications,
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Icon(Icons.notifications_active_outlined,
                      size: 15, color: scheme.primary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '有 $_unread 条未读通知',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                  Text(
                    '去查看',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: scheme.primary,
                    ),
                  ),
                  Icon(Icons.chevron_right, size: 16, color: scheme.primary),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 已签到且通知全部已读 / 未登录：每日一言卡片。
  Widget _buildQuote(ColorScheme scheme, ForumUser? user, bool checkedIn) {
    final quote = _quote!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.format_quote_rounded, size: 18, color: scheme.primary),
              const SizedBox(width: 6),
              Text(
                '每日一言',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: scheme.primary,
                ),
              ),
              const SizedBox(width: 26),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            quote.text,
            style: TextStyle(
              fontSize: 14,
              height: 1.5,
              fontWeight: FontWeight.w600,
              color: scheme.onSurface,
            ),
          ),
          if (quote.source.isNotEmpty) ...[
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerRight,
              child: Text(
                '— ${quote.source}',
                style: TextStyle(
                  fontSize: 11.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
          if (checkedIn && user != null) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(Icons.check_circle_outline,
                    size: 13, color: scheme.onSurfaceVariant),
                const SizedBox(width: 4),
                Text(
                  '今日已签到 · 连续 ${user.totalContinuousCheckIn} 天',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildExpanded(BuildContext context, AuthState auth,
      ColorScheme scheme, int continuous) {
    final onPrimary = scheme.onPrimary;
    final name = (auth.displayName?.isNotEmpty ?? false)
        ? auth.displayName!
        : (auth.username ?? '朋友');

    return Stack(
      // 圆环保留溢出，交给外层卡片按圆角裁剪。
      clipBehavior: Clip.none,
      fit: StackFit.passthrough,
      children: [
        // 右上角装饰圆环：外沿越过边界后被卡片圆角裁剪，只在角上留一段弧。
        Positioned(
          right: _ringInset,
          top: _ringInset,
          child: Container(
            width: _ringSize,
            height: _ringSize,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: onPrimary.withOpacity(0.16),
                width: _ringStroke,
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    '${_greeting()}，',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: onPrimary,
                    ),
                  ),
                  Flexible(
                    child: Text(
                      '$name 👋',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: onPrimary,
                      ),
                    ),
                  ),
                  // 右上角已被叉按钮占用，留等宽占位避免长名字压到叉上。
                  const SizedBox(width: 26),
                ],
              ),
              const SizedBox(height: 7),
              Text(
                '连续签到 $continuous 天 · 今日可领 +5 积分',
                style: TextStyle(
                  fontSize: 12.5,
                  color: onPrimary.withOpacity(0.88),
                ),
              ),
              const SizedBox(height: 14),
              SizedBox(
                height: 34,
                child: ElevatedButton.icon(
                  onPressed: _checking ? null : _checkIn,
                  icon: _checking
                      ? SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: scheme.primary,
                          ),
                        )
                      : Icon(Icons.event_available,
                          size: 16, color: scheme.primary),
                  label: Text(
                    _checking ? '签到中…' : '签到领积分 +5',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: scheme.primary,
                    ),
                  ),
                  style: ElevatedButton.styleFrom(
                    primary: onPrimary,
                    onPrimary: scheme.primary,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppTokens.radiusPill),
                    ),
                  ).copyWith(
                    // 签到中的禁用态默认是半透明灰底，压在主题色卡片上
                    // 对比度很低；显式保持浅色底 + 主题色文字。
                    backgroundColor: MaterialStateProperty.resolveWith<Color>(
                      (states) {
                        if (states.contains(MaterialState.disabled)) {
                          return onPrimary.withOpacity(0.88);
                        }
                        return onPrimary;
                      },
                    ),
                    foregroundColor: MaterialStateProperty.all(scheme.primary),
                  ),
                ),
              ),
              if (_unread > 0) ...[
                const SizedBox(height: 10),
                InkWell(
                  onTap: _openNotifications,
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                    decoration: BoxDecoration(
                      color: onPrimary.withOpacity(0.16),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.notifications_active_outlined,
                            size: 15, color: onPrimary),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '有 $_unread 条未读通知',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: onPrimary,
                            ),
                          ),
                        ),
                        Text(
                          '去查看',
                          style: TextStyle(
                            fontSize: 12,
                            color: onPrimary.withOpacity(0.9),
                          ),
                        ),
                        Icon(Icons.chevron_right,
                            size: 16, color: onPrimary.withOpacity(0.9)),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
