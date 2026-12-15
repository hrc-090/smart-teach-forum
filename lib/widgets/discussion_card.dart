import 'package:flutter/material.dart';

import '../core/card_prefs.dart';
import '../core/design_tokens.dart';
import '../core/models.dart';
import '../core/utils.dart';
import 'tag_chip.dart';
import 'user_avatar.dart';

/// 讨论列表卡片。
///
/// 视觉层级：状态/板块胶囊 → 标题（焦点）→ 两行摘要（辅助）→ 作者 + 数据 chip。
class DiscussionCard extends StatelessWidget {
  const DiscussionCard({
    Key? key,
    required this.discussion,
    required this.onTap,
    this.onAuthorTap,
    this.onTagTap,
    this.showTags = true,
    this.tagPosition = CardTagPosition.bottomRight,
    this.showSummary = true,
  }) : super(key: key);

  final Discussion discussion;
  final VoidCallback onTap;
  final VoidCallback? onAuthorTap;

  /// 点板块胶囊：不传时与点卡片一致（进帖子）。
  final void Function(Tag tag)? onTagTap;

  /// 是否显示所属板块。
  final bool showTags;

  /// 板块名放在标题上方还是作者名后方。
  final CardTagPosition tagPosition;

  /// 是否显示首帖摘要（关掉后只留标题、作者和数据）。
  final bool showSummary;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final summary = discussion.summary;
    // 板块分两级：主版（如「综合辅助工具」）与子版（如「莫宁岛」）。
    // 以前只取非子版，挂子版的帖子在首页就只剩主版、子版名整个丢了；
    // 现在两级都留，按「主版 › 子版」顺序展示。
    Tag? boardTag;
    Tag? childTag;
    Tag? aiTag;
    for (final t in discussion.tags) {
      if (t.isAiTag) {
        aiTag ??= t;
      } else if (t.isChild) {
        childTag ??= t;
      } else {
        boardTag ??= t;
      }
    }
    return InkWell(
      onTap: onTap,
      child: Stack(
        children: [
          Padding(
            // 内边距回到原版 16/8：之前加到 17 是想让卡片松一点，
            // 结果一屏少显示一条、行距也比原版散，整页密度对不上。
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_statusBadges().isNotEmpty) ...[
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: _statusBadges(),
                  ),
                  const SizedBox(height: 10),
                ],
                if (showTags &&
                    tagPosition == CardTagPosition.aboveTitle &&
                    (boardTag != null || childTag != null)) ...[
                  _BoardPath(
                    parent: boardTag,
                    child: childTag,
                    onTap: onTagTap,
                  ),
                  const SizedBox(height: 8),
                ],
                // 已解决的帖子在标题后面打一枚小勾（官网用 fas fa-check）。
                // 勾单独占一个位置、贴标题末尾，标题本身仍可折两行；不把
                // 勾塞进文字流里，否则跨行时勾会跟着最后一行乱跑。
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Flexible(
                      child: Text(
                        discussion.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          // 字号与字重回原版 16 / w600：17 + w700 比原版
                          // 明显更重，一屏标题挤在一起，密集列表里尤其压手。
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          height: 1.35,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                    if (discussion.hasBestAnswer) ...[
                      const SizedBox(width: 4),
                      // 勾对齐首行视觉中线，不跟着标题底部走。
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Icon(
                          Icons.check_rounded,
                          size: 16,
                          color: AppTokens.solved,
                        ),
                      ),
                    ],
                  ],
                ),
                // 作者行回到标题下方（原版顺序：标签 → 标题 → 作者）。
                // 之前把作者提到最顶，标题被挤到中间，整张卡的头重脚轻。
                const SizedBox(height: 10),
                _authorRow(scheme, boardTag, childTag, aiTag),
                if (showSummary && summary.isNotEmpty) ...[
                  // 标题与正文摘要间距拉小。
                  const SizedBox(height: 4),
                  Text(
                    summary,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.5,
                      color: scheme.onSurfaceVariant.withOpacity(0.88),
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                // 底部行：左侧回复数/浏览量，右下角收全部板块标签。
                _footerRow(scheme, boardTag, childTag, aiTag),
              ],
            ),
          ),
          // 置顶：左上角图钉，用数量表示层级——超级置顶两枚，其余各一枚。
          // 只靠颜色不够直观，数量一眼就能比出高低。
          if (_isPinned)
            Positioned(
              left: 3,
              top: 3,
              child: Tooltip(
                message: _pinLabel,
                child: Semantics(
                  label: _pinLabel,
                  // 两枚钉子并排显示，不再斜着串成一串：
                  // 并排一眼能数清是两枚，斜叠会看成一根歪钉子。
                  child: SizedBox(
                    width: 13 + (_pinCount - 1) * 11,
                    height: 13,
                    child: Stack(
                      children: [
                        for (var i = 0; i < _pinCount; i++)
                          Positioned(
                            left: i * 11,
                            top: 0,
                            child: Transform.rotate(
                              angle: -0.7854, // 45°，针尖朝向卡片角落
                              child: Icon(
                                Icons.push_pin,
                                size: 13,
                                color: _pinColor,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  bool get _isPinned =>
      discussion.isStickiest || discussion.isSticky || discussion.isTagSticky;

  String get _pinLabel {
    if (discussion.isStickiest) return '超级置顶';
    if (discussion.isSticky) return '置顶';
    return '板块置顶';
  }

  /// 图钉数量即层级：超级置顶两枚，普通置顶和板块置顶各一枚。
  int get _pinCount => discussion.isStickiest ? 2 : 1;

  /// 三级置顶三色，颜色即层级：超级 > 普通 > 板块。
  Color get _pinColor {
    if (discussion.isStickiest) return AppTokens.stickiest;
    if (discussion.isSticky) return AppTokens.sticky;
    return AppTokens.tagSticky;
  }

  List<Widget> _statusBadges() {
    final badges = <Widget>[];
    if (discussion.isLocked) {
      badges.add(const _StatusBadge(text: '已锁定', color: AppTokens.locked));
    }
    return badges;
  }

  /// 顶部作者行：头像 +（名字 / 时间）。
  ///
  /// 仅在「名字后方」位置时右侧才收一枚板块胶囊 + AI 标；其余位置标签由
  /// 标题上方 / 右下角承载。
  Widget _authorRow(
    ColorScheme scheme,
    Tag? boardTag,
    Tag? childTag,
    Tag? aiTag,
  ) {
    final author = discussion.author;
    final boardOrChild = boardTag ?? childTag;
    final showAfterAuthor =
        showTags && tagPosition == CardTagPosition.afterAuthor;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (author != null) ...[
          InkWell(
            onTap: onAuthorTap,
            borderRadius: BorderRadius.circular(AppTokens.radiusPill),
            child: UserAvatar(
              user: author,
              radius: 20,
            ),
          ),
          const SizedBox(width: 10),
        ],
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                author?.displayName ?? '未知用户',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  // 回原版作者名字号与字重：14.5/w700 比标题还抢眼，
                  // 卡片里出现了两个视觉焦点层。
                  fontSize: 13,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                timeAgo(discussion.lastPostedAt ?? discussion.createdAt),
                key: const ValueKey('card-time'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: scheme.onSurfaceVariant.withOpacity(0.7),
                ),
              ),
            ],
          ),
        ),
        if (showAfterAuthor && boardOrChild != null) ...[
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 140),
            child: TagChip(
              tag: boardOrChild,
              compact: true,
              onTap: onTagTap == null ? null : () => onTagTap!(boardOrChild),
            ),
          ),
        ],
        if (showAfterAuthor && aiTag != null) ...[
          const SizedBox(width: 4),
          TagChip(
            tag: aiTag,
            compact: true,
            onTap: onTagTap == null ? null : () => onTagTap!(aiTag),
          ),
        ],
      ],
    );
  }

  /// 底部行：左侧回复数 + 浏览量，右下角收全部板块标签（主版 + 子版 + AI）。
  ///
  /// 标签只在 `bottomRight` 位置出现；其余位置由标题上方 / 作者行承载。
  Widget _footerRow(
    ColorScheme scheme,
    Tag? boardTag,
    Tag? childTag,
    Tag? aiTag,
  ) {
    final tags = <Tag>[];
    if (boardTag != null) tags.add(boardTag);
    if (childTag != null && childTag.id != boardTag?.id) {
      tags.add(childTag);
    }
    if (aiTag != null && !tags.any((t) => t.id == aiTag.id)) {
      tags.add(aiTag);
    }

    final showBottomTags =
        showTags && tagPosition == CardTagPosition.bottomRight;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _Metric(
          icon: Icons.chat_bubble_outlined,
          value: discussion.commentCount,
        ),
        const SizedBox(width: 8),
        _Metric(
          icon: Icons.visibility_outlined,
          value: discussion.views,
        ),
        if (showBottomTags && tags.isNotEmpty) ...[
          const SizedBox(width: 10),
          Expanded(
            // 用 Row 而不是 Wrap：Wrap 只知道子项的「理想宽度」，长名字要
            // 么独占一行、要么被写死一个比例压窄，两种都会在右边留下大片
            // 空白。Row 里把最长的那个（子版）交给 Flexible，它就先按文字
            // 自然宽度排，排不下才吃满剩余空间并省略——正好只留省略号的
            // 位置，其余部分全用上。
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                for (var i = 0; i < tags.length; i++) ...[
                  if (i > 0) const SizedBox(width: 6),
                  if (childTag != null && tags[i].id == childTag.id)
                    // 用 Flexible 而不是 Expanded：子版名短的时候胶囊
                    // 只占文字需要的宽度（如「ExamAware」），右侧留白；
                    // 名字长到放不下时它才收缩，末尾补省略号。
                    // Expanded 会强制占满整行剩余空间，短名字也会被拉成
                    // 一条长条，文字挤在左边、右边一大片空色块。
                    Flexible(child: _footerChip(tags[i]))
                  else
                    _footerChip(tags[i]),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  /// 底部标签栏里的一枚胶囊。
  ///
  /// 不再给子版写死比例限宽。之前按 0.62 收紧，长名字确实只占一行，但
  /// 右侧会空出一大块——比例是猜的，跟主板实际宽度没关系。现在让胶囊
  /// 自己的宽度决定占位：TagChip 里的 Text 本来就有 maxLines 1 + 省略号，
  /// 一旦整行放不下，就由 Wrap 交给下一行，并在这里收窄。
  ///
  /// 只有 AI 胶囊仍然限宽：它只有图标加两个字的短名，不该吃掉整行。
  Widget _footerChip(Tag tag, {double? maxWidth}) {
    final chip = TagChip(
      tag: tag,
      compact: true,
      onTap: onTagTap == null ? null : () => onTagTap!(tag),
    );
    if (maxWidth == null) return chip;
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: chip,
    );
  }
}

/// 「主版 › 子版」两级板块胶囊。
///
/// 帖子常挂在子版上（如「综合辅助工具 › 莫宁岛」）。只画主版会把子版名
/// 整个丢掉，所以两级按顺序并排；只有一级时就只留一枚胶囊。用官方全名。
class _BoardPath extends StatelessWidget {
  const _BoardPath({
    Key? key,
    required this.parent,
    required this.child,
    this.onTap,
  }) : super(key: key);

  final Tag? parent;
  final Tag? child;
  final void Function(Tag tag)? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final first = parent ?? child;
    if (first == null) return const SizedBox.shrink();
    // 只挂子版时 first 就是子版，别把它再画第二遍。
    final second = (child != null && child!.id != first.id) ? child : null;

    return Wrap(
      spacing: 4,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _chip(first),
        if (second != null) ...[
          Text(
            '›',
            style: TextStyle(
              fontSize: 12,
              height: 1.1,
              color: scheme.onSurfaceVariant.withOpacity(0.45),
            ),
          ),
          _chip(second),
        ],
      ],
    );
  }

  Widget _chip(Tag tag) => TagChip(
        tag: tag,
        compact: true,
        onTap: onTap == null ? null : () => onTap!(tag),
      );
}

/// 语义色状态胶囊：淡色底 + 同色文字，一眼可辨。
class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(
        color: AppTokens.soft(color, 0.16),
        borderRadius: BorderRadius.circular(AppTokens.radiusPill),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10.5,
          color: color,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// 互动数据 chip。
class _Metric extends StatelessWidget {
  const _Metric({required this.icon, required this.value});

  final IconData icon;
  final int value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withOpacity(0.5),
        borderRadius: BorderRadius.circular(7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon,
              size: 13, color: scheme.onSurfaceVariant.withOpacity(0.75)),
          const SizedBox(width: 4),
          Text(
            _metricText(value),
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: scheme.onSurfaceVariant.withOpacity(0.9),
            ),
          ),
        ],
      ),
    );
  }
}

/// 数据 chip 里那串数字（4 位以上缩成 1.2k）。
String _metricText(int value) =>
    value > 999 ? '${(value / 1000).toStringAsFixed(1)}k' : '$value';
