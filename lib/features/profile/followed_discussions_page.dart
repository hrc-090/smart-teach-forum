import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/models.dart';
import '../../core/services/app_state.dart';
import '../../core/services/forum_service.dart';
import '../../widgets/discussion_card.dart';
import '../discussion/discussion_page.dart';
import '../tags/tag_discussions_page.dart';
import 'user_page.dart';

/// 「我的 → 关注的帖子」完整列表。
class FollowedDiscussionsPage extends StatefulWidget {
  const FollowedDiscussionsPage({Key? key}) : super(key: key);

  @override
  State<FollowedDiscussionsPage> createState() =>
      _FollowedDiscussionsPageState();
}

class _FollowedDiscussionsPageState extends State<FollowedDiscussionsPage> {
  final List<Discussion> _items = [];
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await ForumService.instance.getFollowedDiscussions();
      if (!mounted) return;
      setState(() {
        _items
          ..clear()
          ..addAll(result.items);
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
      final result = await ForumService.instance
          .getFollowedDiscussions(offset: _items.length);
      if (!mounted) return;
      setState(() {
        _items.addAll(result.items);
        _hasMore = result.hasMore;
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsState>();
    return Scaffold(
      appBar: AppBar(title: const Text('关注的帖子')),
      body: _buildBody(settings),
    );
  }

  Widget _buildBody(SettingsState settings) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2.5));
    }
    if (_error != null && _items.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('加载失败：$_error'),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: _refresh, child: const Text('重试')),
          ],
        ),
      );
    }
    if (_items.isEmpty) {
      return RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: const [
            SizedBox(height: 140),
            Icon(Icons.bookmark_border, size: 56, color: Colors.grey),
            SizedBox(height: 12),
            Center(child: Text('还没有关注的帖子')),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _refresh,
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n.metrics.extentAfter < 300) _loadMore();
          return false;
        },
        child: ListView.separated(
          physics: const AlwaysScrollableScrollPhysics(),
          itemCount: _items.length + (_hasMore ? 1 : 0),
          separatorBuilder: (_, __) => Divider(
            height: 1,
            indent: 16,
            endIndent: 16,
            color: Theme.of(context).colorScheme.outline.withOpacity(0.12),
          ),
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
              key: ValueKey(d.id),
              discussion: d,
              showTags: settings.showDiscussionTags,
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
                MaterialPageRoute(
                    builder: (_) => TagDiscussionsPage(tag: tag)),
              ),
            );
          },
        ),
      ),
    );
  }
}
