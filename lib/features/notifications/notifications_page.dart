import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/models.dart';
import '../../core/services/app_state.dart';
import '../../core/services/forum_service.dart';
import '../../core/test_fixtures.dart';
import '../../core/utils.dart';
import '../../widgets/user_avatar.dart';
import '../auth/web_login_page.dart';
import '../discussion/discussion_page.dart';
import '../profile/user_page.dart';
import '../../core/logger.dart';

/// 通知页（需登录）。
class NotificationsPage extends StatefulWidget {
  const NotificationsPage({Key? key}) : super(key: key);

  @override
  State<NotificationsPage> createState() => _NotificationsPageState();
}

class _NotificationsPageState extends State<NotificationsPage>
    with AutomaticKeepAliveClientMixin {
  final List<NotificationItem> _items = [];
  final ScrollController _scroll = ScrollController();
  final Set<String> _readIds = {};
  bool _loading = false;
  bool _loadingMore = false;
  bool _hasMore = true;
  bool _wasLoggedIn = false;
  bool _testMode = false;

  /// 分类筛选索引：0 全部 / 1 回复 / 2 提及 / 3 点赞 / 4 回应。
  int _filter = 0;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _testMode = _readTestMode();
    // 首次进入自动加载（未登录时 _refresh 内部会直接返回）。
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  bool _readTestMode() {
    try {
      return context.read<SettingsState>().testNotifications;
    } on ProviderNotFoundException {
      return false;
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 300) {
      _loadMore();
    }
  }

  Future<void> _refresh() async {
    final testMode = _readTestMode();
    _testMode = testMode;
    if (!testMode && !context.read<AuthState>().isLoggedIn) return;
    setState(() => _loading = true);
    try {
      List<NotificationItem> items;
      bool hasMore;
      if (testMode) {
        items = TestFixtures.notifications;
        hasMore = false;
      } else {
        final result = await ForumService.instance.getNotifications(offset: 0);
        items = result.items;
        hasMore = result.hasMore;
      }
      if (!mounted) return;
      setState(() {
        _items
          ..clear()
          ..addAll(items);
        _hasMore = hasMore;
        _loading = false;
      });
    } catch (e, s) {
      AppLogger.instance.swallow('notifications_page', '_refresh', e, s);
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || !_hasMore) return;
    if (_testMode) {
      if (mounted) setState(() => _hasMore = false);
      return;
    }
    setState(() => _loadingMore = true);
    try {
      final result =
          await ForumService.instance.getNotifications(offset: _items.length);
      if (!mounted) return;
      setState(() {
        _items.addAll(result.items);
        _hasMore = result.hasMore;
        _loadingMore = false;
      });
    } catch (e, s) {
      AppLogger.instance.swallow('notifications_page', '_loadMore', e, s);
      if (!mounted) return;
      setState(() => _loadingMore = false);
    }
  }

  Future<void> _markAllRead() async {
    if (_testMode) {
      setState(() {
        for (final n in _items) {
          _readIds.add(n.id);
        }
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已全部标记为已读')),
        );
      }
      return;
    }
    try {
      await ForumService.instance.markAllNotificationsRead();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已全部标记为已读')),
      );
      _refresh();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('操作失败：$e')),
      );
    }
  }

  /// 右滑标记单条已读（不删除该通知）。
  Future<void> _markRead(NotificationItem n) async {
    if (n.isRead || _readIds.contains(n.id)) return;
    if (_testMode) {
      if (mounted) setState(() => _readIds.add(n.id));
      return;
    }
    try {
      await ForumService.instance.markNotificationRead(n.id);
      if (!mounted) return;
      setState(() => _readIds.add(n.id));
    } catch (e, s) {
      AppLogger.instance.swallow('notifications_page', '_markRead', e, s);
      // 失败忽略，用户可再次右滑重试。
    }
  }

  /// 打开通知对应的内容。
  ///
  /// 帖子类通知统一进入帖子详情并定位到相关楼层；若接口未带出讨论
  /// 关系，则按帖子 id 再查一次兜底。用户类通知（关注、封禁等）进入
  /// 该用户主页，保证每条通知都可点击。
  Future<void> _openNotification(NotificationItem n) async {
    // 点开即视为已读：不 await，避免网络慢时卡住跳转；
    // 失败也没关系，下次右滑或重新进页面还能补。
    _markRead(n);

    if (_testMode) {
      final testDiscussionId = n.discussionId;
      if (testDiscussionId != null && testDiscussionId.isNotEmpty) {
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => DiscussionPage(
              discussionId: testDiscussionId,
              initialPostNumber:
                  (n.postNumber ?? 0) > 0 ? n.postNumber : null,
              testData: true,
            ),
          ),
        );
        return;
      }
      final from = n.fromUser;
      if (from != null && from.id.isNotEmpty) {
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => UserPage(user: from, testData: true),
          ),
        );
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('该通知暂无可跳转的内容')),
      );
      return;
    }

    var discussionId = n.discussionId;
    final subjectType = n.subjectType;
    final subjectId = n.subjectId;

    if (discussionId == null && subjectType == 'posts' && subjectId != null) {
      final post = await ForumService.instance.getPost(subjectId);
      discussionId = post?.discussion?.id;
    }

    if (!mounted) return;

    if (discussionId != null && discussionId.isNotEmpty) {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => DiscussionPage(
            discussionId: discussionId!,
            initialPostNumber:
                (n.postNumber ?? 0) > 0 ? n.postNumber : null,
          ),
        ),
      );
      return;
    }

    final from = n.fromUser;
    if (from != null && from.id.isNotEmpty) {
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => UserPage(user: from)),
      );
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('该通知暂无可跳转的内容')),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final auth = context.watch<AuthState>();
    final testMode = context.watch<SettingsState>().testNotifications;
    if (testMode != _testMode) {
      _testMode = testMode;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _refresh();
      });
    }
    final canView = auth.isLoggedIn || testMode;

    // 登录状态从「未登录」变为「已登录」时自动刷新通知。
    if (auth.isLoggedIn != _wasLoggedIn) {
      _wasLoggedIn = auth.isLoggedIn;
      if (auth.isLoggedIn) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
      }
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('通知'),
        actions: [
          if (canView)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: TextButton(
                onPressed: _markAllRead,
                style: TextButton.styleFrom(
                  foregroundColor: Theme.of(context).colorScheme.primary,
                ),
                child: const Text('全部已读'),
              ),
            ),
        ],
        bottom: canView
            ? PreferredSize(
                preferredSize: const Size.fromHeight(44),
                child: _buildFilterBar(),
              )
            : null,
      ),
      body: !canView ? _buildLoginPrompt() : _buildList(),
    );
  }

  /// 筛选表：标签与通知分类成对定义，避免以后加标签时顺序错位。
  /// 两个数组下标一一对应（Dart 2.17 无 record 类型）。
  static const List<String> _filterLabels = ['全部', '回复', '提及', '点赞', '回应'];
  static const List<String?> _filterKinds = [null, 'reply', 'mention', 'like', 'react'];

  /// 分类筛选栏：全部 / 回复 / 提及 / 点赞 / 回应。
  ///
  /// 「回应」是表情回应（`postReacted`），和点赞（`postLiked` / `vote`）
  /// 是两种通知，必须各有入口，否则回应会被当成点赞。
  Widget _buildFilterBar() {
    final scheme = Theme.of(context).colorScheme;
    // 顶栏底色用 AppBarTheme 的值（浅色纯白、深色 #1A1D1A），
    // 不能用 scheme.surface——列表背景是 #F6F8F6/#141614，比顶栏更灰，
    // 直接铺 surface 会在标题栏下面出现一条明显色差。
    final barColor =
        Theme.of(context).appBarTheme.backgroundColor ?? scheme.surface;
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: barColor,
        border: Border(bottom: BorderSide(color: scheme.outline.withOpacity(0.1))),
      ),
      child: Row(
        children: [
          for (var i = 0; i < _filterLabels.length; i++)
            Expanded(
              child: InkWell(
                onTap: () => setState(() => _filter = i),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      _filterLabels[i],
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight:
                            _filter == i ? FontWeight.w700 : FontWeight.w500,
                        color: _filter == i ? scheme.primary : scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Container(
                      height: 2.5,
                      width: _filter == i ? 22 : 0,
                      decoration: BoxDecoration(
                        color: scheme.primary,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 按分类过滤通知。认不出的类型保留在「全部」，避免漏数据。
  List<NotificationItem> _filtered(List<NotificationItem> source) {
    final kind = _filterKinds[_filter];
    if (kind == null) return source;
    return source.where((n) => n.kind == kind).toList();
  }

  Widget _buildLoginPrompt() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.notifications_none, size: 56, color: Theme.of(context).colorScheme.outline),
          const SizedBox(height: 12),
          const Text('登录后查看通知'),
          const SizedBox(height: 16),
          ElevatedButton.icon(
            onPressed: () => Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => const WebLoginPage()))
                .then((_) => _refresh()),
            icon: const Icon(Icons.login),
            label: const Text('去登录'),
          ),
        ],
      ),
    );
  }

  Widget _buildList() {
    if (_loading && _items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_items.isEmpty) {
      return RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: const [
            SizedBox(height: 140),
            Icon(Icons.notifications_off_outlined, size: 56, color: Colors.grey),
            SizedBox(height: 12),
            Center(child: Text('暂无通知')),
          ],
        ),
      );
    }

    final items = _filtered(_items);
    if (items.isEmpty && _filter != 0) {
      return RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            const SizedBox(height: 140),
            Icon(Icons.filter_alt_off_outlined,
                size: 52, color: Theme.of(context).colorScheme.outline),
            const SizedBox(height: 12),
            const Center(child: Text('该分类下暂无通知')),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView.separated(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: items.length + (_hasMore ? 1 : 0),
        separatorBuilder: (_, __) => Divider(
            height: 1,
            color: Theme.of(context).colorScheme.outline.withOpacity(0.1)),
        itemBuilder: (context, i) {
          if (i >= items.length) {
            return const Padding(
              padding: EdgeInsets.all(16),
              child: Center(
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            );
          }
          final n = items[i];
          final read = n.isRead || _readIds.contains(n.id);
          final scheme = Theme.of(context).colorScheme;
          return Dismissible(
            key: ValueKey('notification-${n.id}'),
            direction: DismissDirection.startToEnd,
            confirmDismiss: (_) async {
              await _markRead(n);
              return false; // 不删除，仅标记已读。
            },
            background: Container(
              color: scheme.primary.withOpacity(0.16),
              alignment: Alignment.centerLeft,
              padding: const EdgeInsets.only(left: 20),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.done_all, color: scheme.primary),
                  const SizedBox(width: 8),
                  Text('标记已读',
                      style: TextStyle(color: scheme.primary, fontSize: 13)),
                ],
              ),
            ),
            child: _NotificationTile(
              item: n,
              isRead: read,
              onOpen: (_) => _openNotification(n),
            ),
          );
        },
      ),
    );
  }
}

class _NotificationTile extends StatelessWidget {
  const _NotificationTile({
    required this.item,
    required this.isRead,
    required this.onOpen,
  });

  final NotificationItem item;
  final bool isRead;
  final void Function(NotificationItem) onOpen;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final emoji = item.reactionEmoji;
    final summary = stripHtml(item.subjectText).trim();
    final from = item.fromUser;
    // 未读用整块底色区分，不再单点一个小圆点：列表左侧少一列，
    // 头像和文字都能回到统一的 16px 内边距上。
    final unreadTint =
        Theme.of(context).brightness == Brightness.dark ? 0.13 : 0.07;

    return InkWell(
      onTap: () => onOpen(item),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        color: isRead ? null : scheme.primary.withOpacity(unreadTint),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (from != null)
              UserAvatar(user: from, radius: 17)
            else
              CircleAvatar(
                radius: 17,
                backgroundColor: scheme.primary.withOpacity(0.13),
                child: Icon(Icons.notifications_none,
                    size: 18, color: scheme.primary),
              ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  RichText(
                    text: TextSpan(
                      style: DefaultTextStyle.of(context).style,
                      children: [
                        TextSpan(
                          text: item.fromUsername.isNotEmpty
                              ? item.fromUsername
                              : '有人',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        TextSpan(
                          text: ' ${item.actionText}',
                          style: TextStyle(color: scheme.onSurfaceVariant),
                        ),
                        if (emoji != null) TextSpan(text: ' $emoji'),
                      ],
                    ),
                  ),
                  if (summary.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      summary,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        // 未读的摘要用正文色，比已读更实，整块高亮才完整。
                        color: isRead
                            ? scheme.onSurfaceVariant
                            : scheme.onSurface.withOpacity(0.86),
                        height: 1.5,
                      ),
                    ),
                  ],
                  const SizedBox(height: 6),
                  Text(
                    timeAgo(item.createdAt),
                    style: const TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
