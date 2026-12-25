import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/models.dart';
import '../../core/services/app_state.dart';
import '../../core/services/forum_service.dart';
import '../../widgets/discussion_card.dart';
import '../discussion/discussion_page.dart';
import '../profile/user_page.dart';
import '../tags/tag_discussions_page.dart';
import '../../core/logger.dart';

/// 超级置顶帖列表（全站置顶，isStickiest）。
///
/// 不能只拉首页若干条再筛选：Flarum 的 `/api/discussions` 默认按
/// `lastPostedAt` 排序，全站置顶帖会散落在列表深处甚至 50 条之外。
/// 这里使用 sticky 扩展提供的 `is:stickiest` 搜索，服务端直接返回
/// 全部超级置顶帖，并支持继续分页。
class SuperStickyPage extends StatefulWidget {
  const SuperStickyPage({Key? key, this.onBack}) : super(key: key);

  final VoidCallback? onBack;

  @override
  State<SuperStickyPage> createState() => _SuperStickyPageState();
}

class _SuperStickyPageState extends State<SuperStickyPage> {
  final List<Discussion> _items = [];
  final ScrollController _scroll = ScrollController();
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _load();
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

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await ForumService.instance.getDiscussions(
        sort: '-lastPostedAt',
        query: 'is:stickiest',
        limit: 30,
      );
      if (!mounted) return;
      setState(() {
        _items
          ..clear()
          ..addAll(result.items.where((d) => d.isStickiest));
        _hasMore = result.hasMore;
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
    setState(() => _loadingMore = true);
    try {
      final result = await ForumService.instance.getDiscussions(
        sort: '-lastPostedAt',
        query: 'is:stickiest',
        offset: _items.length,
        limit: 30,
      );
      if (!mounted) return;
      setState(() {
        _items.addAll(result.items.where((d) => d.isStickiest));
        _hasMore = result.hasMore;
        _loadingMore = false;
      });
    } catch (e, s) {
      AppLogger.instance.swallow('super_sticky_page', '_loadMore', e, s);
      if (!mounted) return;
      setState(() => _loadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: widget.onBack == null ? null : BackButton(onPressed: widget.onBack),
        title: const Text('超级置顶'),
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    final settings = context.watch<SettingsState>();
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _items.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('加载失败，请检查网络'),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              onPressed: _load,
              icon: const Icon(Icons.refresh),
              label: const Text('重试'),
            ),
          ],
        ),
      );
    }
    if (_items.isEmpty) {
      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: const [
            SizedBox(height: 120),
            Icon(Icons.push_pin_outlined, size: 56, color: Colors.grey),
            SizedBox(height: 12),
            Center(child: Text('暂无超级置顶帖')),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: _items.length + (_hasMore ? 1 : 0),
        separatorBuilder: (_, __) =>
            const Divider(height: 1, indent: 16, endIndent: 16),
        itemBuilder: (context, i) {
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
          final d = _items[i];
          return DiscussionCard(
            discussion: d,
            tagPosition: settings.cardTagPosition,
            showSummary: settings.showCardExcerpt,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) =>
                    DiscussionPage(discussionId: d.id, initialTitle: d.title),
              ),
            ),
            onAuthorTap: d.author == null
                ? null
                : () => Navigator.of(context).push(
                      MaterialPageRoute(
                          builder: (_) => UserPage(user: d.author!)),
                    ),
            onTagTap: (tag) => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => TagDiscussionsPage(tag: tag)),
            ),
          );
        },
      ),
    );
  }
}
