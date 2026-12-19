import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/models.dart';
import '../core/services/app_state.dart';
import '../core/services/forum_service.dart';
import '../core/test_fixtures.dart';
import '../features/discussion/discussion_page.dart';
import '../features/profile/user_page.dart';
import '../features/tags/tag_discussions_page.dart';
import 'discussion_card.dart';
import '../core/logger.dart';

/// 可复用的讨论分页列表。
///
/// 支持按排序、板块、关键词加载，下拉刷新与滚动分页。
class DiscussionList extends StatefulWidget {
  const DiscussionList({
    Key? key,
    this.sort = '-lastPostedAt',
    this.tagSlug,
    this.query,
    this.author,
    this.overlapHandle,
    this.showTags = true,
    this.header,
    this.testData = false,
  }) : super(key: key);

  final String sort;
  final String? tagSlug;
  final String? query;
  final String? author;

  /// 位于 NestedScrollView 中时传入，用于注入折叠头部的重叠量。
  final SliverOverlapAbsorberHandle? overlapHandle;

  /// 是否在帖子卡片上显示所属板块。
  final bool showTags;

  /// 列表顶部的固定内容（如首页签到横幅）。
  ///
  /// 放在滚动视图内部而不是外层 Column：横幅要跟着列表一起向上滚走，
  /// 并且在 NestedScrollView 下只会被固定的标题栏盖住，不会压住标题栏。
  final Widget? header;

  /// 功能测试模式：使用内置示例数据，不请求接口。
  final bool testData;

  @override
  State<DiscussionList> createState() => _DiscussionListState();
}

class _DiscussionListState extends State<DiscussionList>
    with AutomaticKeepAliveClientMixin {
  final List<Discussion> _items = [];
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
  void didUpdateWidget(DiscussionList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sort != widget.sort ||
        oldWidget.tagSlug != widget.tagSlug ||
        oldWidget.query != widget.query ||
        oldWidget.author != widget.author ||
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
      List<Discussion> items;
      bool hasMore;
      if (widget.testData) {
        items = TestFixtures.discussions(
          author: widget.author,
          sort: widget.sort,
        );
        hasMore = false;
      } else {
        final result = await ForumService.instance.getDiscussions(
          sort: widget.sort,
          tagSlug: widget.tagSlug,
          query: widget.query,
          author: widget.author,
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
      final result = await ForumService.instance.getDiscussions(
        sort: widget.sort,
        tagSlug: widget.tagSlug,
        query: widget.query,
        author: widget.author,
        offset: _items.length,
      );
      if (!mounted) return;
      setState(() {
        _items.addAll(result.items);
        _hasMore = result.hasMore;
        _loadingMore = false;
      });
    } catch (e, s) {
      AppLogger.instance.swallow('discussion_list', '_loadMore', e, s);
      if (!mounted) return;
      setState(() => _loadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final auth = context.watch<AuthState>();
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(strokeWidth: 2.5),
      );
    }
    if (_error != null && _items.isEmpty) {
      return _ErrorView(message: _error!, onRetry: _refresh);
    }
    if (_items.isEmpty) {
      return _EmptyView(onRefresh: _refresh);
    }

    final visible = _visible(auth);
    if (visible.isEmpty) {
      return _EmptyView(onRefresh: _refresh);
    }

    return RefreshIndicator(
      onRefresh: _refresh,
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScrollNotification,
        child: _buildList(auth, visible),
      ),
    );
  }

  /// 被屏蔽用户的内容在全局列表中隐藏；作者主页（按作者筛选）不隐藏。
  List<Discussion> _visible(AuthState auth) {
    if (widget.author != null) return _items;
    return _items
        .where((d) => d.author == null || !auth.isIgnored(d.author!.id))
        .toList();
  }

  Widget _buildList(AuthState auth, List<Discussion> visible) {
    final settings = context.watch<SettingsState>();
    final handle = widget.overlapHandle;
    final itemCount = visible.length + (_hasMore ? 1 : 0);

    Widget buildItem(BuildContext context, int i) {
      if (i >= visible.length) {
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
      final d = visible[i];
      return RepaintBoundary(
        child: DiscussionCard(
        key: ValueKey(d.id),
        discussion: d,
        showTags: widget.showTags,
        tagPosition: settings.cardTagPosition,
        showSummary: settings.showCardExcerpt,
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => DiscussionPage(
              discussionId: d.id,
              initialTitle: d.title,
              testData: widget.testData,
            ),
          ),
        ),
        onAuthorTap: d.author == null
            ? null
            : () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => UserPage(
                      user: d.author!,
                      testData: widget.testData,
                    ),
                  ),
                ),
        onTagTap: (tag) => Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => TagDiscussionsPage(
              tag: tag,
              testData: widget.testData,
            ),
          ),
        ),
      ),
      );
    }

    final header = widget.header;

    if (handle == null) {
      if (header == null) {
        return ListView.separated(
          physics: const AlwaysScrollableScrollPhysics(),
          cacheExtent: 600,
          itemCount: itemCount,
          separatorBuilder: (_, __) => Divider(
              height: 1, indent: 16, endIndent: 16,
              color: Theme.of(context).colorScheme.outline.withOpacity(0.12)),
          itemBuilder: buildItem,
        );
      }

      return CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        cacheExtent: 600,
        slivers: [
          SliverToBoxAdapter(child: header),
          SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, i) => Column(
                children: [
                  buildItem(context, i),
                  if (i < itemCount - 1)
                    Divider(
                        height: 1,
                        indent: 16,
                        endIndent: 16,
                        color: Theme.of(context)
                            .colorScheme
                            .outline
                            .withOpacity(0.12)),
                ],
              ),
              childCount: itemCount,
            ),
          ),
        ],
      );
    }

    return CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      cacheExtent: 600,
      slivers: [
        SliverOverlapInjector(handle: handle),
        // 顶部内容放在注入器之后：位置正好在固定的标题栏下方，
        // 上滑时被标题栏盖住，而不是压在标题栏上面。
        if (header != null) SliverToBoxAdapter(child: header),
        SliverList(
          delegate: SliverChildBuilderDelegate(
            (context, i) {
              final item = buildItem(context, i);
              if (i >= itemCount - 1) return item;
              return Column(
                children: [
                  item,
                  const Divider(height: 1, indent: 16, endIndent: 16),
                ],
              );
            },
            childCount: itemCount,
          ),
        ),
      ],
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              color: scheme.primary.withOpacity(0.08),
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.cloud_off, size: 34, color: scheme.primary),
          ),
          const SizedBox(height: 16),
          Text('加载失败，请检查网络',
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface)),
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 40),
            child: Text(message,
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 12, color: scheme.onSurfaceVariant.withOpacity(0.7))),
          ),
          const SizedBox(height: 20),
          ElevatedButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('重试'),
          ),
        ],
      ),
    );
  }
}

class _EmptyView extends StatelessWidget {
  const _EmptyView({required this.onRefresh});

  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: onRefresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 120),
          Center(
            child: Container(
              width: 76,
              height: 76,
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primary.withOpacity(0.07),
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.inbox_outlined,
                  size: 36,
                  color: Theme.of(context).colorScheme.primary),
            ),
          ),
          const SizedBox(height: 14),
          Center(
            child: Text('暂无内容',
                style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ),
        ],
      ),
    );
  }
}
