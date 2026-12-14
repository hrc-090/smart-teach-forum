import 'package:flutter/material.dart';

import '../../core/models.dart';
import '../../core/services/forum_service.dart';
import '../../core/utils.dart';
import '../../widgets/html_content.dart';
import '../../widgets/user_avatar.dart';
import '../../core/logger.dart';

/// 某个楼层的编辑记录（the-turk/flarum-diff）。
///
/// 入口只在 `Post.canViewEditHistory == true` 且 `revisionCount > 0`
/// 时出现，因此普通访客看不到这个页面。
class EditHistoryPage extends StatefulWidget {
  const EditHistoryPage({
    Key? key,
    required this.postId,
    this.postNumber,
    this.authorName,
  }) : super(key: key);

  final String postId;
  final int? postNumber;
  final String? authorName;

  @override
  State<EditHistoryPage> createState() => _EditHistoryPageState();
}

class _EditHistoryPageState extends State<EditHistoryPage> {
  final List<PostRevision> _items = [];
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
    if (_scroll.hasClients &&
        _scroll.position.pixels >= _scroll.position.maxScrollExtent - 240) {
      _loadMore();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await ForumService.instance.getEditHistory(widget.postId);
      if (!mounted) return;
      setState(() {
        _items
          ..clear()
          ..addAll(list);
        _hasMore = list.length >= 20;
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
    if (_loadingMore || !_hasMore || _loading) return;
    setState(() => _loadingMore = true);
    try {
      final list = await ForumService.instance
          .getEditHistory(widget.postId, offset: _items.length);
      if (!mounted) return;
      setState(() {
        _items.addAll(list);
        _hasMore = list.length >= 20;
        _loadingMore = false;
      });
    } catch (e, s) {
      AppLogger.instance.swallow('edit_history_page', '_loadMore', e, s);
      if (!mounted) return;
      setState(() {
        _loadingMore = false;
        _hasMore = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.postNumber == null ? '编辑记录' : '编辑记录 · #${widget.postNumber}',
        ),
      ),
      body: _buildBody(scheme),
    );
  }

  Widget _buildBody(ColorScheme scheme) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.history_toggle_off, size: 40, color: scheme.outline),
              const SizedBox(height: 12),
              Text(
                _friendlyError(_error!),
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
              ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: _load,
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    if (_items.isEmpty) {
      return Center(
        child: Text(
          '没有找到编辑记录',
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
      );
    }

    final currentRevision = _items
        .where((r) => !r.isDeleted)
        .fold<int>(-1, (m, r) => r.revision > m ? r.revision : m);

    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
      itemCount: _items.length + 1 + (_hasMore ? 1 : 0),
      itemBuilder: (context, i) {
        if (i == 0) return _buildSummary(scheme);
        final index = i - 1;
        if (index >= _items.length) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 18),
            child: Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        final rev = _items[index];
        return RevisionTimelineTile(
          revision: rev,
          isCurrent: rev.revision == currentRevision && !rev.isDeleted,
          // 列表是「最新在上」，所以第 0 条没有上段；只有全部加载完，
          // 最后一条才收尾，否则线要接着往下走（还有更早的版本）。
          hideTop: index == 0,
          hideBottom: index == _items.length - 1 && !_hasMore,
          onTap: () {
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => RevisionPreviewPage(
                  revision: rev,
                  postNumber: widget.postNumber,
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildSummary(ColorScheme scheme) {
    final names = <String>[];
    for (final r in _items) {
      final n = r.actor?.displayName;
      if (n != null && n.isNotEmpty && !names.contains(n)) names.add(n);
    }
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withOpacity(0.5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.history, size: 18, color: scheme.primary),
              const SizedBox(width: 8),
              Text(
                '共 ${_items.length} 条编辑记录',
                style: const TextStyle(
                    fontSize: 14, fontWeight: FontWeight.w600),
              ),
            ],
          ),
          if (names.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              '编辑者：${names.take(4).join('、')}${names.length > 4 ? ' 等' : ''}',
              style: TextStyle(
                  fontSize: 12, color: scheme.onSurfaceVariant, height: 1.4),
            ),
          ],
          if (widget.authorName != null && widget.authorName!.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              '楼层作者：${widget.authorName}',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );
  }

  String _friendlyError(String raw) {
    if (raw.contains('403') || raw.contains('permission')) {
      return '没有查看编辑记录的权限，或登录状态已过期。';
    }
    if (raw.contains('404')) return '该楼层的编辑记录不存在。';
    return raw;
  }
}

/// 时间轴上的一条编辑记录。
///
/// 左侧竖线用两段拼：`hideTop` 为真时上段透明（列表第一条），
/// `hideBottom` 为真时下段透明（列表最后一条）。中间各条两段都画，
/// 逐条首尾相接，整列才是一条连续的线。
class RevisionTimelineTile extends StatelessWidget {
  const RevisionTimelineTile({
    Key? key,
    required this.revision,
    required this.isCurrent,
    required this.hideTop,
    required this.hideBottom,
    required this.onTap,
  }) : super(key: key);

  final PostRevision revision;
  final bool isCurrent;
  final bool hideTop;
  final bool hideBottom;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final who = revision.isDeleted
        ? (revision.deletedUser?.displayName ?? '未知用户')
        : (revision.actor?.displayName ?? '未知用户');
    final when = revision.isDeleted
        ? (revision.deletedAt ?? revision.createdAt)
        : revision.createdAt;
    final lineColor = scheme.outline.withOpacity(0.45);

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 时间轴：上段固定 24 高，圆点正好落在卡片「第 N 次编辑」那行；
          // 下段撑满剩余高度，与下一条的上段首尾相接，整列是一条连续的线。
          SizedBox(
            width: 28,
            child: Column(
              children: [
                SizedBox(
                  height: 24,
                  child: Center(
                    child: Container(
                      key: const ValueKey('rail-top'),
                      width: 2,
                      height: 24,
                      color: hideTop ? Colors.transparent : lineColor,
                    ),
                  ),
                ),
                Container(
                  key: const ValueKey('rail-dot'),
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: revision.isDeleted
                        ? scheme.error
                        : (isCurrent ? scheme.primary : scheme.outline),
                  ),
                ),
                Expanded(
                  child: Container(
                    key: const ValueKey('rail-bottom'),
                    width: 2,
                    color: hideBottom ? Colors.transparent : lineColor,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Material(
                color: scheme.surface,
                borderRadius: BorderRadius.circular(12),
                child: InkWell(
                  onTap: onTap,
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      // 不用描边：当前版本只给一层极浅的主色底，其余版本
                      // 用卡面色。描边在这张时间轴里显得脏，也和列表卡片
                      // 的「无边框」风格不一致。
                      color: isCurrent
                          ? scheme.primary.withOpacity(0.06)
                          : null,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              revision.revision == 0
                                  ? '初始版本'
                                  : '第 ${revision.revision} 次编辑',
                              style: const TextStyle(
                                  fontSize: 14, fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(width: 8),
                            if (isCurrent) _tag(scheme, '当前版本', scheme.primary),
                            if (revision.isDeleted)
                              _tag(scheme, '已删除', scheme.error),
                            if (revision.isRollbacked)
                              _tag(scheme, '已回滚', scheme.tertiary),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            if (revision.actor != null)
                              UserAvatar(user: revision.actor!, radius: 11),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '$who · ${formatDateTime(when)}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            Icon(Icons.chevron_right,
                                size: 18, color: scheme.outline),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _tag(ColorScheme scheme, String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(text,
          style: TextStyle(fontSize: 10, color: color, height: 1.2)),
    );
  }
}

/// 单个版本的内容预览。
///
/// 优先用 `previewHtml`（该版本完整正文，渲染最干净）；没有时退回
/// `combinedHtml`（带增删标记的差异视图）。
class RevisionPreviewPage extends StatelessWidget {
  const RevisionPreviewPage({
    Key? key,
    required this.revision,
    this.postNumber,
  }) : super(key: key);

  final PostRevision revision;
  final int? postNumber;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final preview = revision.previewHtml.trim();
    final diff = revision.combinedHtml.trim();
    final html = preview.isNotEmpty ? preview : diff;
    final isDiff = preview.isEmpty && diff.isNotEmpty;
    final who = revision.isDeleted
        ? (revision.deletedUser?.displayName ?? '未知用户')
        : (revision.actor?.displayName ?? '未知用户');

    return Scaffold(
      appBar: AppBar(
        title: Text(revision.revision == 0
            ? '初始版本'
            : '第 ${revision.revision} 次编辑'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withOpacity(0.45),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                if (revision.actor != null) ...[
                  UserAvatar(user: revision.actor!, radius: 13),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Text(
                    '${postNumber == null ? '' : '#$postNumber · '}$who · ${formatDateTime(revision.createdAt)}',
                    style: TextStyle(
                        fontSize: 12, color: scheme.onSurfaceVariant),
                  ),
                ),
                if (revision.isDeleted)
                  Text('已删除',
                      style: TextStyle(fontSize: 11, color: scheme.error)),
              ],
            ),
          ),
          if (isDiff) ...[
            const SizedBox(height: 10),
            Text(
              '该版本没有独立内容快照，以下为与上一版的差异（绿色为新增，红色为删除）。',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ],
          const SizedBox(height: 12),
          if (html.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 40),
              child: Center(
                child: Text('该版本没有可展示的内容',
                    style: TextStyle(color: scheme.onSurfaceVariant)),
              ),
            )
          else
            HtmlContent(html: html),
        ],
      ),
    );
  }
}
