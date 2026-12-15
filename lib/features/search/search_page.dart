import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/models.dart';
import '../../core/services/app_state.dart';
import '../../core/services/forum_service.dart';
import '../../widgets/discussion_list.dart';
import '../../widgets/tag_chip.dart';
import '../tags/tag_discussions_page.dart';

/// 搜索页：关键词检索 + 筛选（板块）+ 自定义排序 + 最近搜索 + 热门板块。
class SearchPage extends StatefulWidget {
  const SearchPage({Key? key}) : super(key: key);

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final TextEditingController _controller = TextEditingController();
  String _submitted = '';
  late Future<List<Tag>> _tagsFuture;

  /// 排序方式（Flarum sort 参数）。
  String _sort = '-lastPostedAt';

  /// 板块筛选（null 表示全部板块）。
  Tag? _filterTag;

  @override
  void initState() {
    super.initState();
    _tagsFuture = ForumService.instance.getTags();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit(String value) {
    final q = value.trim();
    if (q.isEmpty) return;
    setState(() => _submitted = q);
    context.read<SettingsState>().addRecentSearch(q);
  }

  String get _sortLabel {
    switch (_sort) {
      case '-createdAt':
        return '最新发布';
      case '-commentCount':
        return '最多回复';
      default:
        return '最近回复';
    }
  }

  Future<void> _pickSort() async {
    final options = <String, String>{
      '-lastPostedAt': '最近回复',
      '-createdAt': '最新发布',
      '-commentCount': '最多回复',
    };
    final picked = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('排序方式',
                    style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ),
            for (final e in options.entries)
              ListTile(
                title: Text(e.value),
                trailing: _sort == e.key
                    ? Icon(Icons.check,
                        color: Theme.of(context).colorScheme.primary)
                    : null,
                onTap: () => Navigator.pop(ctx, e.key),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked != null && picked != _sort) {
      setState(() => _sort = picked);
    }
  }

  Future<void> _pickTag() async {
    final tags = await _tagsFuture;
    final parents = tags.where((t) => !t.isChild).toList();
    final picked = await showModalBottomSheet<Object>(
      context: context,
      builder: (ctx) => ListView(
        shrinkWrap: true,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child:
                  Text('筛选板块', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.apps),
            title: const Text('全部板块'),
            trailing: _filterTag == null
                ? Icon(Icons.check,
                    color: Theme.of(context).colorScheme.primary)
                : null,
            onTap: () => Navigator.pop(ctx, 'all'),
          ),
          for (final p in parents)
            ListTile(
              leading: CircleAvatar(
                radius: 6,
                backgroundColor: Color(
                    Tag.parseColor(p.color) ??
                        Theme.of(context).colorScheme.primary.value),
              ),
              title: Text(p.name),
              trailing: _filterTag?.id == p.id
                  ? Icon(Icons.check,
                      color: Theme.of(context).colorScheme.primary)
                  : null,
              onTap: () => Navigator.pop(ctx, p),
            ),
          const SizedBox(height: 8),
        ],
      ),
    );
    if (picked == null) return;
    setState(() {
      _filterTag = picked is Tag ? picked : null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsState>();
    final recent = settings.recentSearches;

    return Scaffold(
      appBar: AppBar(
        title: TextField(
          controller: _controller,
          autofocus: true,
          textInputAction: TextInputAction.search,
          decoration: const InputDecoration(
            hintText: '搜索帖子、关键词…',
            border: InputBorder.none,
          ),
          onSubmitted: _submit,
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.search),
            onPressed: () => _submit(_controller.text),
          ),
        ],
      ),
      body: _submitted.isEmpty
          ? _buildSuggestions(context, recent)
          : Column(
              children: [
                _buildFilterBar(context),
                const Divider(height: 1),
                Expanded(
                  child: DiscussionList(
                    key: ValueKey('$_submitted|$_sort|${_filterTag?.id ?? "all"}'),
                    query: _submitted,
                    sort: _sort,
                    tagSlug: _filterTag?.slug,
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildFilterBar(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          _filterPill(
            context,
            icon: Icons.sort,
            label: _sortLabel,
            onTap: _pickSort,
            active: false,
          ),
          const SizedBox(width: 8),
          _filterPill(
            context,
            icon: Icons.filter_list,
            label: _filterTag?.name ?? '全部板块',
            onTap: _pickTag,
            active: _filterTag != null,
          ),
        ],
      ),
    );
  }

  Widget _filterPill(
    BuildContext context, {
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    required bool active,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: active
              ? scheme.primary.withOpacity(0.10)
              : scheme.onSurface.withOpacity(0.04),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: active
                ? scheme.primary.withOpacity(0.6)
                : scheme.onSurface.withOpacity(0.12),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon,
                size: 15,
                color: active ? scheme.primary : scheme.onSurfaceVariant),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                color: active ? scheme.primary : scheme.onSurface,
                fontWeight: active ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
            const SizedBox(width: 2),
            Icon(Icons.arrow_drop_down,
                size: 16,
                color: active ? scheme.primary : scheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }

  Widget _buildSuggestions(BuildContext context, List<String> recent) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (recent.isNotEmpty) ...[
          Row(
            children: [
              const Text('最近搜索', style: TextStyle(fontWeight: FontWeight.w600)),
              const Spacer(),
              TextButton(
                onPressed: () => context.read<SettingsState>().clearRecentSearches(),
                child: const Text('清空'),
              ),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final q in recent)
                ActionChip(
                  label: Text(q),
                  // 原版是纯椭圆胶囊、没有边框。新版 Flutter 的 M3 默认
                  // 给了个带描边的小圆角方框，观感差一截，这里显式指回。
                  shape: const StadiumBorder(side: BorderSide.none),
                  side: BorderSide.none,
                  backgroundColor: Theme.of(context)
                      .colorScheme
                      .onSurface
                      .withOpacity(0.05),
                  elevation: 0,
                  pressElevation: 0,
                  onPressed: () {
                    _controller.text = q;
                    _submit(q);
                  },
                ),
            ],
          ),
          const SizedBox(height: 20),
        ],
        const Text('热门板块', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 12),
        FutureBuilder<List<Tag>>(
          future: _tagsFuture,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              );
            }
            if (snapshot.data == null) return const SizedBox.shrink();
            final parents = snapshot.data!.where((t) => !t.isChild).toList();
            return Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final p in parents)
                  TagChip(
                    tag: p,
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => TagDiscussionsPage(tag: p)),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}
