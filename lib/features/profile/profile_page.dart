import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/browse_history.dart';
import '../../core/models.dart';
import '../../core/services/app_state.dart';
import '../../core/services/forum_service.dart';
import '../../core/utils.dart';
import '../../widgets/user_avatar.dart';
import '../auth/web_login_page.dart';
import '../discussion/discussion_page.dart';
import 'followed_discussions_page.dart';
import 'settings_page.dart';
import 'user_page.dart';

/// 「我的」页：资料卡片、关注的帖子卡片、历史记录卡片。
///
/// 所有设置项收进右上角设置入口（[SettingsPage]），这里只保留个人信息
/// 与最近动态，首屏更干净。
class ProfilePage extends StatefulWidget {
  const ProfilePage({Key? key}) : super(key: key);

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  ForumUser? _me;

  final List<Discussion> _followed = [];
  bool _followedLoading = false;
  String? _followedError;

  bool? _wasLoggedIn;

  @override
  void initState() {
    super.initState();
    _loadMe();
    _loadFollowed();
    BrowseHistoryStore.instance.ensureLoaded();
  }

  Future<void> _loadMe() async {
    final auth = context.read<AuthState>();
    if (!auth.isLoggedIn || auth.userId == null) {
      if (mounted) setState(() => _me = null);
      return;
    }
    try {
      final user = await ForumService.instance.getUser(auth.userId!);
      if (mounted) setState(() => _me = user);
    } catch (_) {
      // 加载失败保留登录态兜底信息。
    }
  }

  Future<void> _loadFollowed() async {
    final auth = context.read<AuthState>();
    if (!auth.isLoggedIn) {
      if (mounted) {
        setState(() {
          _followed.clear();
          _followedLoading = false;
          _followedError = null;
        });
      }
      return;
    }
    setState(() {
      _followedLoading = true;
      _followedError = null;
    });
    try {
      final result = await ForumService.instance.getFollowedDiscussions(limit: 10);
      if (!mounted) return;
      setState(() {
        _followed
          ..clear()
          ..addAll(result.items);
        _followedLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _followedLoading = false;
        _followedError = e.toString();
      });
    }
  }

  Future<void> _refreshAll() async {
    await Future.wait([
      _loadMe(),
      _loadFollowed(),
      BrowseHistoryStore.instance.ensureLoaded(),
    ]);
  }

  Future<void> _openDiscussion(String id, String title) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DiscussionPage(discussionId: id, initialTitle: title),
      ),
    );
    if (!mounted) return;
    // 回来时关注状态可能变了（在帖子内取消/关注）。
    _loadFollowed();
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const SettingsPage()),
    );
    if (!mounted) return;
    _loadMe();
    _loadFollowed();
  }

  Future<void> _openFollowedAll() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const FollowedDiscussionsPage()),
    );
    if (!mounted) return;
    _loadFollowed();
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

  void _openSelf(int tab) {
    final auth = context.read<AuthState>();
    if (!auth.isLoggedIn) return;
    Navigator.of(context).push(
      MaterialPageRoute(
          builder: (_) => UserPage(user: _selfUser(auth), initialTab: tab)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthState>();

    // 登录状态变化时刷新关注列表与个人信息。
    if (_wasLoggedIn != null && _wasLoggedIn != auth.isLoggedIn) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _loadMe();
        _loadFollowed();
      });
    }
    _wasLoggedIn = auth.isLoggedIn;

    return Scaffold(
      appBar: AppBar(
        title: const Text('我的'),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            tooltip: '设置',
            onPressed: _openSettings,
          ),
        ],
      ),
      body: Theme(
        data: Theme.of(context).copyWith(
          // 卡片左右留白交给列表本身，圆角 12、无描边，与编辑资料页一致。
          cardTheme: Theme.of(context).cardTheme.copyWith(
                margin: const EdgeInsets.symmetric(vertical: 6),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
        ),
        child: RefreshIndicator(
          onRefresh: _refreshAll,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(16),
            children: [
              if (auth.isLoggedIn)
                ..._buildProfileCard(auth)
              else
                ..._buildGuestCard(),
              const SizedBox(height: 8),
              _buildFollowedCard(auth),
              const SizedBox(height: 8),
              _buildHistoryCard(),
              const SizedBox(height: 16),
            ],
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------
  // 资料卡片
  // ---------------------------------------------------------------------

  List<Widget> _buildProfileCard(AuthState auth) {
    final me = _selfUser(auth);
    final name = me.displayName.isNotEmpty
        ? me.displayName
        : (me.username.isNotEmpty ? me.username : '用户');
    final uid = auth.userId ?? '';

    return [
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              Row(
                children: [
                  if (_me != null)
                    UserAvatar(user: _me!, radius: 28, showGroupRing: true)
                  else
                    const CircleAvatar(
                      radius: 28,
                      child: Icon(Icons.person, size: 32),
                    ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(name,
                            style: const TextStyle(
                                fontSize: 18, fontWeight: FontWeight.bold)),
                        const SizedBox(height: 4),
                        Text('UID: $uid',
                            style: const TextStyle(
                                fontSize: 12, color: Colors.grey)),
                        if (_me?.ipLocationText != null) ...[
                          const SizedBox(height: 2),
                          Text('IP属地：${_me!.ipLocationText}',
                              style: const TextStyle(
                                  fontSize: 12, color: Colors.grey)),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  _stat(_me?.discussionCount ?? 0, '主题'),
                  _divider(),
                  _stat(_me?.commentCount ?? 0, '回复'),
                  _divider(),
                  _stat(_me?.points ?? 0, '积分'),
                  _divider(),
                  _stat(_me?.money ?? 0, '金钱'),
                ],
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: () => _openSelf(0),
                  icon: const Icon(Icons.person_outline),
                  label: const Text('查看完整主页'),
                ),
              ),
            ],
          ),
        ),
      ),
    ];
  }

  List<Widget> _buildGuestCard() {
    return [
      Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            children: [
              const CircleAvatar(
                radius: 32,
                child: Icon(Icons.person, size: 36),
              ),
              const SizedBox(height: 12),
              const Text('未登录',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: () => Navigator.of(context)
                    .push(
                        MaterialPageRoute(builder: (_) => const WebLoginPage()))
                    .then((_) => _refreshAll()),
                icon: const Icon(Icons.login),
                label: const Text('登录'),
              ),
            ],
          ),
        ),
      ),
    ];
  }

  // ---------------------------------------------------------------------
  // 关注的帖子卡片
  // ---------------------------------------------------------------------

  Widget _buildFollowedCard(AuthState auth) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            leading: const Icon(Icons.bookmark_outline),
            title: const Text('关注的帖子',
                style: TextStyle(fontWeight: FontWeight.bold)),
            trailing: auth.isLoggedIn && _followed.isNotEmpty
                ? TextButton(
                    onPressed: _openFollowedAll,
                    child: const Text('查看全部'),
                  )
                : null,
          ),
          if (!auth.isLoggedIn)
            _cardHint('登录后查看关注的帖子')
          else if (_followedLoading && _followed.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          else if (_followedError != null && _followed.isEmpty)
            InkWell(
              onTap: _loadFollowed,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
                child: Text(
                  '加载失败，点击重试',
                  style: TextStyle(fontSize: 13, color: scheme.error),
                ),
              ),
            )
          else if (_followed.isEmpty)
            _cardHint('还没有关注的帖子')
          else
            for (var i = 0; i < _followed.length && i < 3; i++) ...[
              if (i > 0) const Divider(height: 1),
              _discussionTile(
                discussionId: _followed[i].id,
                title: _followed[i].title,
                meta: _followedMeta(_followed[i]),
              ),
            ],
        ],
      ),
    );
  }

  String _followedMeta(Discussion d) {
    final author = d.author?.displayName ?? '';
    final parts = <String>[];
    if (author.isNotEmpty) parts.add(author);
    parts.add('${d.commentCount} 回复');
    final t = timeAgo(d.lastPostedAt);
    if (t.isNotEmpty) parts.add(t);
    return parts.join(' · ');
  }

  // ---------------------------------------------------------------------
  // 历史记录卡片
  // ---------------------------------------------------------------------

  Widget _buildHistoryCard() {
    return AnimatedBuilder(
      animation: BrowseHistoryStore.instance,
      builder: (context, _) {
        final store = BrowseHistoryStore.instance;
        final entries = store.entries;
        final scheme = Theme.of(context).colorScheme;
        return Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ListTile(
                leading: const Icon(Icons.history),
                title: const Text('历史记录',
                    style: TextStyle(fontWeight: FontWeight.bold)),
                trailing: entries.isNotEmpty
                    ? TextButton(
                        onPressed: _confirmClearHistory,
                        child: Text(
                          '清空',
                          style: TextStyle(fontSize: 13, color: scheme.primary),
                        ),
                      )
                    : null,
              ),
              if (!store.loaded)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 20),
                  child: Center(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                )
              else if (entries.isEmpty)
                _cardHint('暂无浏览记录')
              else
                for (var i = 0; i < entries.length && i < 5; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  _discussionTile(
                    discussionId: entries[i].discussionId,
                    title: entries[i].title,
                    meta: timeAgo(entries[i].viewedAt.toIso8601String()),
                    onRemove: () => store.remove(entries[i].discussionId),
                  ),
                ],
            ],
          ),
        );
      },
    );
  }

  Future<void> _confirmClearHistory() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空历史记录？'),
        content: const Text('清空后本地浏览记录将无法恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await BrowseHistoryStore.instance.clear();
    }
  }

  // ---------------------------------------------------------------------
  // 通用小组件
  // ---------------------------------------------------------------------

  Widget _cardHint(String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 13,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _discussionTile({
    required String discussionId,
    required String title,
    required String meta,
    VoidCallback? onRemove,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: () => _openDiscussion(discussionId, title),
      onLongPress: onRemove,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      height: 1.35,
                    ),
                  ),
                  if (meta.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (onRemove != null)
              IconButton(
                icon: Icon(Icons.close, size: 16, color: scheme.outline),
                tooltip: '移除',
                onPressed: onRemove,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              )
            else
              Icon(Icons.chevron_right, size: 18, color: scheme.outline),
          ],
        ),
      ),
    );
  }

  Widget _divider() => Container(width: 1, height: 32, color: Colors.black12);

  Widget _stat(int value, String label) {
    return Expanded(
      child: Column(
        children: [
          Text('$value',
              style:
                  const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 2),
          Text(label, style: const TextStyle(fontSize: 11, color: Colors.grey)),
        ],
      ),
    );
  }
}
