import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/models.dart';
import '../../core/services/app_state.dart';
import '../../core/services/forum_service.dart';
import '../../core/utils.dart';
import '../auth/web_login_page.dart';

/// 弹出签到面板（接入论坛 ziven-checkin 签到接口）。
///
/// 固定为屏宽，避免加载态与完成态宽度不一致导致的「先宽后窄」跳变。
Future<void> showCheckinSheet(BuildContext context) {
  final width = MediaQuery.of(context).size.width;
  return showModalBottomSheet<void>(
    context: context,
    constraints: BoxConstraints(maxWidth: width),
    builder: (_) => SizedBox(
      width: width,
      child: const CheckinSheet(),
    ),
  );
}

class CheckinSheet extends StatefulWidget {
  const CheckinSheet({Key? key}) : super(key: key);

  @override
  State<CheckinSheet> createState() => _CheckinSheetState();
}

class _CheckinSheetState extends State<CheckinSheet> {
  bool _loading = true;
  bool _checking = false;
  ForumUser? _user;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final auth = context.read<AuthState>();
    if (!auth.isLoggedIn || auth.userId == null) {
      setState(() {
        _loading = false;
        _user = null;
        _error = null;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final user = await ForumService.instance.getCurrentUser();
      if (!mounted) return;
      setState(() {
        _user = user;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _onCheckIn() async {
    final auth = context.read<AuthState>();
    final user = _user;
    if (user == null || auth.userId == null) return;
    setState(() => _checking = true);
    try {
      final updated = await ForumService.instance.checkIn(
        auth.userId!,
        continuous: user.canCheckinContinuous,
        currentContinuous: user.totalContinuousCheckIn,
      );
      if (!mounted) return;
      setState(() {
        _user = updated;
        _checking = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('签到成功，已连续签到 ${updated.totalContinuousCheckIn} 天'),
      ));
    } catch (e) {
      if (!mounted) return;
      setState(() => _checking = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('签到失败：$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
        child: _buildBody(context, scheme),
      ),
    );
  }

  Widget _buildBody(BuildContext context, ColorScheme scheme) {
    final auth = context.read<AuthState>();

    if (!auth.isLoggedIn) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.event_available_outlined,
              size: 48, color: Colors.grey),
          const SizedBox(height: 12),
          const Text('登录后即可每日签到'),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: () async {
                final ok = await Navigator.of(context).push<bool>(
                  MaterialPageRoute(builder: (_) => const WebLoginPage()),
                );
                if (ok == true) _load();
              },
              icon: const Icon(Icons.login),
              label: const Text('去登录'),
              // 默认 ElevatedButton 是浅色填充 + 主色字，弹窗底色也浅，
              // 两者几乎同色，只靠一点投影区分，按钮边界看不出来。
              // 改用主色实心 + onPrimary 文字，轮廓立刻清楚。
              style: ElevatedButton.styleFrom(
                backgroundColor: scheme.primary,
                foregroundColor: scheme.onPrimary,
                elevation: 0,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: const StadiumBorder(),
              ),
            ),
          ),
        ],
      );
    }

    if (_loading) {
      return const SizedBox(
        height: 200,
        child: Center(child: CircularProgressIndicator()),
      );
    }

    if (_error != null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('加载签到状态失败', style: TextStyle(color: scheme.error)),
          const SizedBox(height: 8),
          Text(_error!,
              style: const TextStyle(fontSize: 12, color: Colors.grey)),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: _load,
            icon: const Icon(Icons.refresh),
            label: const Text('重试'),
          ),
        ],
      );
    }

    final user = _user;
    final canCheckin = user?.canCheckin ?? false;
    final continuous = user?.totalContinuousCheckIn ?? 0;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('每日签到', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _metric(context, '连续签到', '$continuous', '天'),
            Container(
              width: 1,
              height: 40,
              margin: const EdgeInsets.symmetric(horizontal: 28),
              color: scheme.onSurface.withOpacity(0.12),
            ),
            _metric(context, '今日状态', canCheckin ? '待签到' : '已签到', ''),
          ],
        ),
        if (user?.lastCheckinTime != null) ...[
          const SizedBox(height: 12),
          Text(
            '上次签到：${formatDateTime(user!.lastCheckinTime)}',
            style: const TextStyle(fontSize: 12, color: Colors.grey),
          ),
        ],
        const SizedBox(height: 20),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton.icon(
            onPressed: (canCheckin && !_checking) ? _onCheckIn : null,
            icon: _checking
                // 这里不能用 const：内部的 valueColor 引用了运行时取到的
                // scheme.onPrimary，常量表达式里不允许出现非编译期值。
                ? SizedBox(
                    width: 16,
                    height: 16,
                    // 按钮底是主色实心，转圈用默认色会糊在底色里。
                    // 这里跟随 foregroundColor（onPrimary）才看得见。
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      valueColor: AlwaysStoppedAnimation<Color>(
                        scheme.onPrimary,
                      ),
                    ),
                  )
                : Icon(canCheckin ? Icons.event_available : Icons.check_circle),
            label: Text(
              _checking ? '签到中…' : (canCheckin ? '签到' : '今日已签到'),
            ),
            style: ButtonStyle(
              // 主色实心填充 + 对比文字，胶囊轮廓才清楚；默认的浅灰填充
              // 在浅色主题下和白色弹窗几乎糊在一起。
              backgroundColor: WidgetStateProperty.resolveWith<Color>((states) {
                if (states.contains(WidgetState.disabled)) {
                  return scheme.onSurface.withOpacity(0.12);
                }
                return scheme.primary;
              }),
              foregroundColor: WidgetStateProperty.resolveWith<Color>((states) {
                if (states.contains(WidgetState.disabled)) {
                  return scheme.onSurface.withOpacity(0.55);
                }
                return scheme.onPrimary;
              }),
              elevation: WidgetStateProperty.all(0),
              padding: WidgetStateProperty.all(
                const EdgeInsets.symmetric(vertical: 14),
              ),
              shape: WidgetStateProperty.all(const StadiumBorder()),
            ),
          ),
        ),
      ],
    );
  }

  Widget _metric(
      BuildContext context, String label, String value, String unit) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        Text(label,
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
        const SizedBox(height: 4),
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(
              value,
              style: TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.bold,
                color: scheme.primary,
              ),
            ),
            if (unit.isNotEmpty) ...[
              const SizedBox(width: 2),
              Text(unit,
                  style:
                      TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
            ],
          ],
        ),
      ],
    );
  }
}
