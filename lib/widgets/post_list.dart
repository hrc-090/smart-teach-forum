import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/services/forum_service.dart';
import '../core/test_fixtures.dart';
import '../core/utils.dart';
import '../features/discussion/discussion_page.dart';
import 'user_avatar.dart';
import '../core/logger.dart';

/// 可复用的帖子分页列表，用于个人主页的「回复 / 投票 / 被提及」。
class PostList extends StatefulWidget {
  const PostList({
    Key? key,
    this.author,
    this.mentionedUserId,
    this.votedUserId,
    this.commentsOnly = false,
    this.overlapHandle,
    this.testData = false,
  }) : super(key: key);

  /// 按作者用户名筛选。
  final String? author;

  /// 按被提及用户 id 筛选。
  final String? mentionedUserId;

  /// 按投票用户 id 筛选。
  final String? votedUserId;

  /// 仅楼层回复（排除首帖）。
  final bool commentsOnly;

  /// 位于 NestedScrollView 中时传入，用于注入折叠头部的重叠量，
  /// 避免列表内容被 SliverAppBar/TabBar 遮挡。
  final SliverOverlapAbsorberHandle? overlapHandle;

  /// 功能测试模式：使用内置示例数据，不请求接口。
  final bool testData;

  @override
  State<PostList> createState() => _PostListState();
}

class _PostListState extends State<PostList>
    with AutomaticKeepAliveClientMixin {
  final List<Post> _items = [];
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  String? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void didUpdateWidget(PostList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.author != widget.author ||
        oldWidget.mentionedUserId != widget.mentionedUserId ||
        oldWidget.votedUserId != widget.votedUserId ||
        oldWidget.commentsOnly != widget.commentsOnly ||
        oldWidget.testData != widget.testData) {
      _refresh();
    }
  }

  bool _onScrollNotification(ScrollNotification n) {
    // 贴近底部时自动加载下一页（不依赖显式 ScrollController，
    // 以便在 NestedScrollView 中与折叠头部协同滚动）。
    if (n.metrics.extentAfter < 300) _loadMore();
    return false;
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      List<Post> items;
      bool hasMore;
      if (widget.testData) {
        items = TestFixtures.userPosts(
          author: widget.author,
          commentsOnly: widget.commentsOnly,
          mentionedUserId: widget.mentionedUserId,
          votedUserId: widget.votedUserId,
        );
        hasMore = false;
      } else {
        final result = await ForumService.instance.getUserPosts(
          author: widget.author,
          mentionedUserId: widget.mentionedUserId,
          votedUserId: widget.votedUserId,
          commentsOnly: widget.commentsOnly,
          offset: 0,
        );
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
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || !_hasMore) return;
    if (widget.testData) {
      if (mounted) setState(() => _hasMore = false);
      return;
    }
    setState(() => _loadingMore = true);
    try {
      final result = await ForumService.instance.getUserPosts(
        author: widget.author,
        mentionedUserId: widget.mentionedUserId,
        votedUserId: widget.votedUserId,
        commentsOnly: widget.commentsOnly,
        offset: _items.length,
      );
      if (!mounted) return;
      setState(() {
        _items.addAll(result.items);
        _hasMore = result.hasMore;
        _loadingMore = false;
      });
    } catch (e, s) {
      AppLogger.instance.swallow('post_list', '_loadMore', e, s);
      if (!mounted) return;
      setState(() => _loadingMore = false);
    }
  }

  void _open(Post post) {
    final d = post.discussion;
    if (d == null) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DiscussionPage(
          discussionId: d.id,
          initialTitle: d.title,
          initialPostNumber: post.number,
          testData: widget.testData,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _items.isEmpty) {
      return _ErrorView(message: _error!, onRetry: _refresh);
    }
    if (_items.isEmpty) {
      return RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: const [
            SizedBox(height: 120),
            Icon(Icons.inbox_outlined, size: 56, color: Colors.grey),
            SizedBox(height: 12),
            Center(child: Text('暂无内容')),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _refresh,
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScrollNotification,
        child: _buildList(),
      ),
    );
  }

  Widget _buildList() {
    final handle = widget.overlapHandle;
    final itemCount = _items.length + (_hasMore ? 1 : 0);

    Widget buildItem(BuildContext context, int i) {
      if (i >= _items.length) {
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
      final post = _items[i];
      return _PostTile(post: post, onTap: () => _open(post));
    }

    if (handle == null) {
      return ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: itemCount,
        separatorBuilder: (_, __) => const Divider(height: 1),
        itemBuilder: buildItem,
      );
    }

    return CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverOverlapInjector(handle: handle),
        SliverList(
          delegate: SliverChildBuilderDelegate(
            (context, i) {
              final item = buildItem(context, i);
              if (i >= itemCount - 1) return item;
              return Column(
                children: [item, const Divider(height: 1)],
              );
            },
            childCount: itemCount,
          ),
        ),
      ],
    );
  }
}

class _PostTile extends StatelessWidget {
  const _PostTile({required this.post, required this.onTap});

  final Post post;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final summary = stripHtml(post.contentHtml).trim();
    final discussion = post.discussion;

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (post.author != null) ...[
                  UserAvatar(user: post.author!, radius: 14),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        post.author?.displayName ?? '未知用户',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        timeAgo(post.createdAt),
                        style: TextStyle(
                            fontSize: 12, color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (summary.isNotEmpty) ...[
              const SizedBox(height: 8),
              _buildSummary(context, post.contentHtml, summary),
            ],
            if (discussion != null) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(Icons.forum_outlined, size: 14, color: scheme.primary),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      discussion.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: scheme.primary),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 渲染摘要，并把其中的 @提及 名字标绿（个人主页「回复」中对方名字高亮）。
  Widget _buildSummary(BuildContext context, String html, String summary) {
    final scheme = Theme.of(context).colorScheme;
    const baseStyle = TextStyle(fontSize: 14, height: 1.5);
    final mentions = _mentionNames(html);
    if (mentions.isEmpty) {
      return Text(
        summary,
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: baseStyle,
      );
    }
    final escaped = mentions.map(RegExp.escape).join('|');
    final re = RegExp('@?(?:$escaped)');
    final spans = <TextSpan>[];
    var last = 0;
    for (final m in re.allMatches(summary)) {
      if (m.start > last) {
        spans.add(TextSpan(text: summary.substring(last, m.start)));
      }
      spans.add(TextSpan(
        text: m.group(0),
        style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w500),
      ));
      last = m.end;
    }
    if (last < summary.length) {
      spans.add(TextSpan(text: summary.substring(last)));
    }
    return Text.rich(
      TextSpan(style: baseStyle, children: spans),
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
    );
  }

  /// 从 HTML 中提取 PostMention 的昵称集合。
  static Set<String> _mentionNames(String html) {
    final names = <String>{};
    final re = RegExp(
      r'<a[^>]*class="[^"]*(?:PostMention|UserMention)[^"]*"[^>]*>(.*?)</a>',
      caseSensitive: false,
      dotAll: true,
    );
    for (final m in re.allMatches(html)) {
      final name = stripHtml(m.group(1) ?? '').trim();
      if (name.isNotEmpty) names.add(name);
    }
    return names;
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.cloud_off,
              size: 48, color: Theme.of(context).colorScheme.outline),
          const SizedBox(height: 12),
          const Text('加载失败，请检查网络'),
          const SizedBox(height: 4),
          Text(message,
              style: const TextStyle(fontSize: 12, color: Colors.grey)),
          const SizedBox(height: 16),
          ElevatedButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh),
            label: const Text('重试'),
          ),
        ],
      ),
    );
  }
}
