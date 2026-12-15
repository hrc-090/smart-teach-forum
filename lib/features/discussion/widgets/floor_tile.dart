// 楼层卡片：单条回复的完整渲染（作者、正文、投票、反应、菜单）。
//
// 这是 discussion_page 的 part：拆出来只为把这页缩短到能读的长度，
// 私有符号仍与主文件共享同一作用域。
part of '../discussion_page.dart';

/// 单个楼层。
class PostTile extends StatelessWidget {
  const PostTile({
    Key? key,
    required this.post,
    required this.isHighlighted,
    required this.onImageTap,
    required this.onFloorLink,
    required this.onUserLink,
    required this.onAuthorTap,
    required this.onReply,
    required this.onQuote,
    required this.onCopyLink,
    required this.onVote,
    required this.onReact,
    this.onEdit,
    this.onEditHistory,
    this.onDelete,
    this.onReport,
    this.currentReactionEmoji,
    this.reactionEmojis = const {},
    this.isOwnPost = false,
    this.repliedBy = const [],
  }) : super(key: key);

  final Post post;

  /// 谁回复了这条回复（flarum-mentions 的 mentionedBy）。
  ///
  /// 官方在楼层底部列出来，并折成「回复 张三、李四 等 N 人」。
  final List<Post> repliedBy;
  final bool isHighlighted;
  final void Function(List<String>, int) onImageTap;
  final void Function(String, int) onFloorLink;
  final void Function(String) onUserLink;
  final VoidCallback? onAuthorTap;
  final VoidCallback onReply;

  /// 选中正文的一段文字后点「引用」：带着这段文字进入回复页。
  final void Function(String selected) onQuote;
  final VoidCallback onCopyLink;
  final void Function(bool upvote, bool downvote) onVote;
  final VoidCallback onReact;

  /// 编辑该回复（无权限时为 null）。
  final VoidCallback? onEdit;

  /// 查看编辑记录（无权限或编辑次数不足时为 null）。
  final VoidCallback? onEditHistory;

  /// 删除该回复（无权限时为 null）。
  final VoidCallback? onDelete;

  /// 举报该回复（无权限时为 null）。
  final VoidCallback? onReport;

  /// 当前用户所选表情的 Emoji（用于在按钮上显示）。
  final String? currentReactionEmoji;

  /// reaction id -> Emoji 映射，用于展示该楼层收到的全部表情。
  final Map<String, String> reactionEmojis;

  /// 是否为当前登录用户自己的楼层（自己的回复不显示表情按钮）。
  final bool isOwnPost;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final number = post.number ?? 0;

    return Container(
      color: isHighlighted ? scheme.primary.withOpacity(0.10) : null,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: post.isEvent
          ? _buildEventTile(context, scheme, number)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (post.author != null) ...[
                      InkWell(
                        onTap: onAuthorTap,
                        borderRadius: BorderRadius.circular(999),
                        child: UserAvatar(user: post.author!, radius: 15, showGroupRing: true),
                      ),
                      const SizedBox(width: 10),
                    ],
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          InkWell(
                            onTap: onAuthorTap,
                            child: Text(
                              post.author?.displayName ?? '未知用户',
                              // 与楼主的作者块统一：头像 15、昵称 13.5、时间 11.5。
                              style: const TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600),
                            ),
                          ),
                          Wrap(
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                formatDateTime(post.createdAt),
                                style: TextStyle(
                                    fontSize: 11.5,
                                    color: scheme.onSurfaceVariant),
                              ),
                              if (post.editedAt != null) ...[
                                const Text(' · ',
                                    style: TextStyle(
                                        fontSize: 11.5, color: Colors.grey)),
                                if (onEditHistory != null)
                                  InkWell(
                                    onTap: onEditHistory,
                                    borderRadius: BorderRadius.circular(4),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 1, vertical: 2),
                                      child: Text(
                                        // 站点把首个版本也算一条记录：
                                        // revisionCount=1 即「编辑过 1 次」，
                                        // 与实际编辑次数一致，直接显示次数。
                                        post.revisionCount > 0
                                            ? '已编辑 ${post.revisionCount} 次'
                                            : '已编辑',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: scheme.primary,
                                          decoration:
                                              TextDecoration.underline,
                                          decorationColor:
                                              scheme.primary.withOpacity(0.5),
                                        ),
                                      ),
                                    ),
                                  )
                                else
                                  const Text('已编辑',
                                      style: TextStyle(
                                          fontSize: 11.5, color: Colors.grey)),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ),
                    Text(
                      '#$number',
                      style: TextStyle(
                          fontSize: 13, color: scheme.onSurfaceVariant),
                    ),
                    // 菜单里现在固定有「复制链接」，任何楼层都要给入口，
                    // 不能再按「有没有编辑/删除权限」决定显不显示。
                    _floorMenu(scheme),
                  ],
                ),
                if (post.warnings.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  _WarningBanner(warnings: post.warnings),
                ],
                const SizedBox(height: 12),
                HtmlContent(
                  html: post.contentHtml,
                  onImageTap: onImageTap,
                  onQuoteText: onQuote,
                  onFloorLink: onFloorLink,
                  onUserLink: onUserLink,
                  // 正文里「注册/登录」这类无 href 的提示锚点：
                  // 点了就进应用内登录页，别让它毫无反应。
                  onNeedLogin: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const WebLoginPage(),
                    ),
                  ),
                  // 正文里的 `[#板块]` 胶囊点开就是该板块的帖子列表。
                  onTagTap: (slug, name, color) {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => TagDiscussionsPage(
                          tag: Tag.fromJson(<String, dynamic>{
                            'id': '',
                            'attributes': <String, dynamic>{
                              'name': name,
                              'slug': slug,
                              'color': color,
                            },
                          }),
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 2,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _voteButton(context, up: true),
                    _voteButton(context, up: false),
                    // 自己的回复不显示表情按钮（不能给自己加表情）。
                    if (!isOwnPost) _reactButton(context),
                    TextButton.icon(
                      onPressed: onReply,
                      icon: const Icon(Icons.reply, size: 16),
                      label: const Text('回复'),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                    ),
                  ],
                ),
                // 谁回复了这条回复。官方放在操作条下面、紧贴正文，
                // 用「回复」起头再列名字，超出就折成「等 N 人」。
                if (repliedBy.isNotEmpty)
                  _repliedByRow(context, scheme),
              ],
            ),
    );
  }

  /// 「回复 张三、李四 等 3 人」这一行。
  ///
  /// 点开看预览，因为一两层回复只看名字说明不了内容。这条行的存在本身
  /// 就是提示：这层下面还挂着别人的回复，别漏读。
  Widget _repliedByRow(BuildContext context, ColorScheme scheme) {
    final names = <String>[];
    for (final p in repliedBy) {
      final name = p.author?.displayName ?? '';
      if (name.isNotEmpty && !names.contains(name)) names.add(name);
    }
    if (names.isEmpty) return const SizedBox.shrink();
    // 最多点出两个名字，其余折成「等 N 人」，跟官网一致。
    final shown = names.take(2).join('、');
    final rest = names.length - 2;
    final label = rest > 0 ? '$shown 等 ${names.length} 人' : shown;
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton(
        onPressed: () => _showRepliedByDialog(context),
        style: TextButton.styleFrom(
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          alignment: Alignment.centerLeft,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.reply_all, size: 15, color: scheme.onSurfaceVariant),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                '回复 $label',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 弹出回复预览：一层一条，跟正文里点「提及」那个弹窗一个样子。
  ///
  /// 提及点开是圆角 Dialog + 标题行 + 分割线 + 正文，这里照搬同一套
  /// 视觉，免得同一个应用里两种预览长得不一样。区别只是内容从网络取
  /// 换成直接用已经拿到的楼层数据，点标题右侧的楼层号可以跳过去。
  void _showRepliedByDialog(BuildContext outer) {
    final host = outer.findAncestorStateOfType<_DiscussionPageState>();
    if (host == null) return;
    final scheme = Theme.of(outer).colorScheme;
    showDialog<void>(
      context: outer,
      barrierColor: Colors.black.withOpacity(0.35),
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.fromLTRB(20, 60, 20, 140),
        backgroundColor: scheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                child: Row(
                  children: [
                    Icon(Icons.reply_all, size: 16, color: scheme.primary),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '${repliedBy.length} 人回复了这条回复',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: scheme.primary,
                        ),
                      ),
                    ),
                    GestureDetector(
                      onTap: () => Navigator.of(ctx).pop(),
                      child: Icon(Icons.close,
                          size: 18, color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              Divider(
                height: 1,
                thickness: 1,
                color: scheme.onSurface.withOpacity(0.08),
              ),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  itemCount: repliedBy.length,
                  separatorBuilder: (_, __) => Divider(
                    height: 1,
                    thickness: 1,
                    indent: 14,
                    endIndent: 14,
                    color: scheme.onSurface.withOpacity(0.06),
                  ),
                  itemBuilder: (_, i) {
                    final p = repliedBy[i];
                    final name = p.author?.displayName ?? '';
                    final floor = p.number ?? 0;
                    return InkWell(
                      onTap: () {
                        Navigator.of(ctx).pop();
                        if (floor > 0) host._jumpTo(floor);
                      },
                      child: Padding(
                        padding:
                            const EdgeInsets.fromLTRB(14, 10, 14, 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    name.isEmpty ? '匿名' : name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: scheme.onSurface,
                                    ),
                                  ),
                                ),
                                if (floor > 0)
                                  Text(
                                    '#$floor',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 5),
                            // 正文预览：跟提及弹窗一样用 HtmlContent，
                            // 图片、代码块、表情都能正常显示。
                            HtmlContent(html: p.contentHtml),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 系统事件帖子（改标签 / 置顶 / 锁定 / 改标题等）的可读卡片。
  Widget _buildEventTile(BuildContext context, ColorScheme scheme, int number) {
    // 事件帖的 relationships.user 就是操作者，网页版会把它显示在描述前面。
    final author = post.author;
    final nameText = author == null
        ? ''
        : (author.displayName.isNotEmpty
            ? author.displayName
            : author.username);
    final actor = nameText.isEmpty ? null : nameText;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: scheme.primary.withOpacity(0.12),
          ),
          child: Icon(_eventIcon(), size: 18, color: scheme.primary),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 与网页版一致：「unDefFtr 添加了板块…」。
              // 网页端事件行的操作者名字和描述在同一行，颜色区分身份；
              // 这里用主色加粗名字，描述用正文色。
              Text.rich(
                TextSpan(
                  children: [
                    if (actor != null)
                      TextSpan(
                        text: '$actor ',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: scheme.primary,
                        ),
                      ),
                    TextSpan(text: post.eventDescription),
                  ],
                ),
                style: const TextStyle(fontSize: 14, height: 1.4),
              ),
              const SizedBox(height: 2),
              Text(
                formatDateTime(post.createdAt),
                style: const TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ],
          ),
        ),
        Text(
          '#$number',
          style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }

  IconData _eventIcon() {
    switch (post.contentType) {
      case 'discussionTagged':
        return Icons.label_outline;
      case 'discussionStickied':
      case 'discussionSuperStickied':
        return Icons.push_pin_outlined;
      case 'discussionRenamed':
        return Icons.edit_outlined;
      case 'discussionLocked':
        return Icons.lock_outline;
      default:
        return Icons.info_outline;
    }
  }

  /// 楼层右上角的「更多」菜单：编辑 / 编辑记录 / 举报 / 删除。
  Widget _floorMenu(ColorScheme scheme) {
    return PopupMenuButton<String>(
      icon: Icon(Icons.more_vert, size: 18, color: scheme.onSurfaceVariant),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
      tooltip: '楼层操作',
      onSelected: (v) {
        if (v == 'copy') onCopyLink();
        if (v == 'edit') onEdit?.call();
        if (v == 'history') onEditHistory?.call();
        if (v == 'delete') onDelete?.call();
        if (v == 'report') onReport?.call();
      },
      itemBuilder: (_) => [
        // 复制楼层链接收到这里：它不像回复、表情那样高频，摆在下方
        // 操作条上白占一段宽度，长楼层里还要多滚一屏才看得到。
        PopupMenuItem<String>(
          value: 'copy',
          child: Row(
            children: const [
              Icon(Icons.link, size: 19),
              SizedBox(width: 10),
              Text('复制链接'),
            ],
          ),
        ),
        if (onEdit != null)
          PopupMenuItem<String>(
            value: 'edit',
            child: Row(
              children: const [
                Icon(Icons.edit_outlined, size: 19),
                SizedBox(width: 10),
                Text('编辑'),
              ],
            ),
          ),
        if (onEditHistory != null)
          PopupMenuItem<String>(
            value: 'history',
            child: Row(
              children: const [
                Icon(Icons.history, size: 19),
                SizedBox(width: 10),
                Text('编辑记录'),
              ],
            ),
          ),
        if (onReport != null)
          PopupMenuItem<String>(
            value: 'report',
            child: Row(
              children: const [
                Icon(Icons.flag_outlined, size: 19),
                SizedBox(width: 10),
                Text('举报'),
              ],
            ),
          ),
        if (onDelete != null)
          PopupMenuItem<String>(
            value: 'delete',
            child: Row(
              children: [
                Icon(Icons.delete_outline, size: 19, color: scheme.error),
                const SizedBox(width: 10),
                Text('删除回复', style: TextStyle(color: scheme.error)),
              ],
            ),
          ),
      ],
    );
  }

  Widget _voteButton(BuildContext context, {required bool up}) {
    final scheme = Theme.of(context).colorScheme;
    final selected = up ? post.hasUpvoted : post.hasDownvoted;
    final color = up ? scheme.primary : Colors.redAccent;
    final icon = up
        ? (selected ? Icons.thumb_up_alt : Icons.thumb_up_alt_outlined)
        : (selected ? Icons.thumb_down_alt : Icons.thumb_down_alt_outlined);
    final label = up ? (post.votes > 0 ? '${post.votes}' : '赞') : '踩';
    return TextButton.icon(
      onPressed: post.canVote
          ? () => up
              ? onVote(!post.hasUpvoted, false)
              : onVote(false, !post.hasDownvoted)
          : null,
      icon: Icon(icon, size: 16, color: selected ? color : null),
      label: Text(label),
      style: TextButton.styleFrom(
        foregroundColor: selected ? color : scheme.onSurfaceVariant,
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 8),
      ),
    );
  }

  Widget _reactButton(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    // 汇总该楼层收到的全部表情（含他人），按数量从多到少展示。
    final entries = post.reactionCounts.entries
        .where((e) => e.value > 0)
        .toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final hasAny = entries.isNotEmpty;

    // 自己的楼层且没有任何表情时不显示按钮（不能给自己加表情）。
    if (isOwnPost && !hasAny) return const SizedBox.shrink();

    final ownReacted = post.userReactionIdentifier != null;
    final preview = entries.take(3).map((e) {
      final emoji = reactionEmojis[e.key] ?? '😀';
      return e.value > 1 ? '$emoji ${e.value}' : emoji;
    }).join('  ');

    return TextButton.icon(
      // 自己的楼层只读展示别人给的表情，不能继续添加。
      onPressed: (isOwnPost || !post.canReact) ? null : onReact,
      icon: Icon(
        ownReacted ? Icons.emoji_emotions : Icons.emoji_emotions_outlined,
        size: 16,
        color: (ownReacted || hasAny) ? scheme.primary : null,
      ),
      label: Text(hasAny ? preview : '表情'),
      style: TextButton.styleFrom(
        foregroundColor: (ownReacted || hasAny) ? scheme.primary : scheme.onSurfaceVariant,
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 8),
      ),
    );
  }
}
