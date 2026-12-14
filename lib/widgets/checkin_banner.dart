import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/config.dart';
import '../core/design_tokens.dart';
import '../core/models.dart';
import '../core/services/app_state.dart';
import '../core/services/forum_service.dart';
import '../core/logger.dart';

/// 首页签到横幅（提案中的「顶部渐变欢迎卡」）。
///
/// 状态流转：
/// - 未登录 / 今日已签到 / 已隐藏：不占位，首屏完全归还给内容；
/// - 未签到：大号渐变 CTA 卡（问候语 + 连续天数 + 积分 + 签到按钮）；
/// - 签到成功：收缩为一行轻量状态条；两种形态右上角都有叉，可手动关掉。
///
/// 关掉后记下当天日期（[AppConfig.kCheckinBannerHiddenDate]），当天不再打扰，
/// 第二天重新出现——比「永久关闭」温和，也不至于每天一进来就弹。
///
/// 颜色取自当前 [ColorScheme]，自动适配深浅色与 6 套主题预设。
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
  ///
  /// 这样环带（半径 44~59）大部分落在卡片之外，被卡片圆角裁掉，只在
  /// 角上留下与两条边界自然相交的一段弧——贴边走，而不是浮在内部。
  /// 若把圆心放进卡片内（例如对齐圆角圆心，距角 16px），环带会完整
  /// 画在卡片内部，看上去就是一个悬空的大圆圈。
  static const double _ringInset = -_ringSize / 2;

  /// 关闭叉距右上角的内距。叉按钮整体 26px（图标 16 + 内边距 5×2），
  /// 取 6 让图标视觉上落在角内一点点，不被边界切到。
  static const double _closeInset = 6;

  ForumUser? _user;
  bool _loading = true;
  bool _checking = false;
  bool _justCheckedIn = false;

  /// 用户今天手动点了叉。
  bool _dismissed = false;

  /// 上一次 build 看到的登录状态：用来发现「刚登录 / 刚退出」。
  bool? _lastLoggedIn;

  /// 点击签到后紧凑态已展示，5 秒后自动收起的标志。
  bool _autoDismissed = false;

  /// 紧凑态自动关闭计时器。
  Timer? _compactTimer;

  @override
  void initState() {
    super.initState();
    _restoreDismissed();
    _load();
  }

  @override
  void dispose() {
    _compactTimer?.cancel();
    super.dispose();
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

  Future<void> _load() async {
    final auth = context.read<AuthState>();
    // 不卡本地 userId：WebView 登录偶尔只落了 cookie，没有 userId，
    // 但会话本身是好的，照样能问到当前用户。
    if (!auth.isLoggedIn) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    try {
      final user = await ForumService.instance.getCurrentUser();
      if (!mounted) return;
      setState(() {
        _user = user;
        _loading = false;
      });
    } catch (e, s) {
      AppLogger.instance.swallow('checkin_banner', '_load', e, s);
      if (mounted) setState(() => _loading = false);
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
        _justCheckedIn = true;
      });
      // 签到后的紧凑态展示 5 秒后自动收起，不长期占首屏。
      _compactTimer?.cancel();
      _compactTimer = Timer(const Duration(seconds: 5), () {
        if (!mounted) return;
        setState(() => _autoDismissed = true);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _checking = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('签到失败：$e')),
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
    final user = _user;
    final canCheckin = user?.canCheckin ?? false;

    // 登录状态变了（刚在 WebView 里登录回来 / 退出登录）就重新拉一次。
    // initState 只拉一次，之后不重试的话，登录后横幅要等冷启动才出现。
    final logged = auth.isLoggedIn;
    if (_lastLoggedIn != null && _lastLoggedIn != logged) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          _user = null;
          _loading = true;
          _justCheckedIn = false;
        });
        _load();
      });
    }
    _lastLoggedIn = logged;

    // 只有「这一次打开 App 后刚签完」才给一行紧凑状态条，5 秒后收起；
    // 冷启动时今天已经签过就完全不占位。
    //
    // 早先这里还额外判断了 `continuous > 0`，于是已签到的用户每次重开
    // 首页都会再弹一次那条紧凑条——既和本组件「今日已签到不占位」的
    // 设计相反，也确实是用户反馈的那个重复弹出。
    final checkedIn = _justCheckedIn;
    final visible = !_loading &&
        !_dismissed &&
        !_autoDismissed &&
        auth.isLoggedIn &&
        user != null &&
        (canCheckin || checkedIn);

    return AnimatedSize(
      duration: const Duration(milliseconds: 450),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: visible
          ? _buildCard(context, auth, user, !canCheckin)
          : const SizedBox(width: double.infinity, height: 0),
    );
  }

  Widget _buildCard(
      BuildContext context, AuthState auth, ForumUser user, bool compact) {
    final scheme = Theme.of(context).colorScheme;
    final continuous = user.totalContinuousCheckIn;

    final radius = compact ? 12.0 : AppTokens.radiusLg;
    final card = AnimatedContainer(
      duration: const Duration(milliseconds: 450),
      curve: Curves.easeOutCubic,
      margin: EdgeInsets.fromLTRB(compact ? 16 : 12, compact ? 12 : 8,
          compact ? 16 : 12, 0),
      decoration: BoxDecoration(
        color: compact
            ? AppTokens.soft(scheme.primary, 0.14)
            : scheme.primary,
        borderRadius: BorderRadius.circular(radius),
      ),
      // 圆环要溢出到卡片边界之外再被裁掉，才能与圆角严丝合缝。
      clipBehavior: Clip.antiAlias,
      child: Stack(
        // 卡片必须占满列表宽度（削弱 Stack 只按定位子元素收缩的可能）。
        fit: StackFit.passthrough,
        children: [
          if (compact)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Row(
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
            )
          else
            _buildExpanded(context, auth, scheme, continuous),
          // 关闭叉与装饰圆环同心，都在右上角贴边。
          Positioned(
            right: _closeInset,
            top: _closeInset,
            child: _closeButton(
                compact ? scheme.primary : scheme.onPrimary),
          ),
        ],
      ),
    );
    return card;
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

  Widget _buildExpanded(BuildContext context, AuthState auth,
      ColorScheme scheme, int continuous) {
    final onPrimary = scheme.onPrimary;
    final name = (auth.displayName?.isNotEmpty ?? false)
        ? auth.displayName!
        : (auth.username ?? '朋友');

    return Stack(
      // 圆环保留溢出，交给外层卡片按圆角裁剪；这里若用默认的 hardEdge
      // 会先被裁成直角方块缺口。
      clipBehavior: Clip.none,
      // 让内容铺满宽度，圆环的 right/top 才相对卡片边界定位。
      fit: StackFit.passthrough,
      children: [
        // 右上角装饰圆环：圆心落在卡片右上角以内 `_ringSize/2 -
        // _ringInset` 处，外沿越过边界后被卡片的圆角裁剪，于是只在角上
        // 留下一段与边界完全吻合的弧——而不是悬在卡片内部的一个整圆。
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
        // 内容整体内缩，避开右上角的圆环与叉。
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
          child: Column(
            // 高度跟着内容走：放进 Column / Expanded 时也不会把整屏撑满。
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
                // 右上角已被 Positioned 叉按钮占用，这里留等宽占位，
                // 避免长名字被 Ellipsis 后仍压到叉上。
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
                // 按钮底是主色实心，图标和文字必须用 onPrimary。
                // 之前这里写死 scheme.primary，和底色完全相同，
                // 整个按钮看起来只是一块空的蓝色胶囊。
                icon: _checking
                    ? SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: onPrimary,
                        ),
                      )
                    : Icon(Icons.event_available, size: 16, color: onPrimary),
                label: Text(
                  _checking ? '签到中…' : '签到领积分 +5',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: onPrimary,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  foregroundColor: onPrimary,
                  backgroundColor: scheme.primary,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppTokens.radiusPill),
                  ),
                ),
              ),
            ),
            ],
          ),
        ),
      ],
    );
  }
}
