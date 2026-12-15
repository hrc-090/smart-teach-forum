import 'package:flutter/material.dart';

import '../../core/design_tokens.dart';
import '../../core/models.dart';
import '../../core/services/forum_service.dart';
import '../../core/tag_subscription.dart';

/// 弹出某个板块的「关注设置」，返回用户确认后的状态。
///
/// 返回 null 表示用户取消（下拉关闭 / 点空白）；返回枚举表示已成功
/// 提交到服务端。界面与论坛 Web 端 fof/follow-tags 的五档设置一致。
Future<TagSubscription?> showTagSubscriptionSheet(
  BuildContext context,
  Tag tag,
) {
  final width = MediaQuery.of(context).size.width;
  return showModalBottomSheet<TagSubscription>(
    context: context,
    isScrollControlled: true,
    constraints: BoxConstraints(maxWidth: width),
    builder: (_) => _TagSubscriptionSheet(tag: tag),
  );
}

class _TagSubscriptionSheet extends StatefulWidget {
  const _TagSubscriptionSheet({Key? key, required this.tag}) : super(key: key);

  final Tag tag;

  @override
  State<_TagSubscriptionSheet> createState() => _TagSubscriptionSheetState();
}

class _TagSubscriptionSheetState extends State<_TagSubscriptionSheet> {
  late TagSubscription _draft;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _draft = TagSubscription.fromApi(widget.tag.subscription);
  }

  Future<void> _save() async {
    if (_saving) return;
    // 内容没变就不必打一次写接口（也避免无谓地刷新会话）。
    if (_draft.apiValue == widget.tag.subscription) {
      Navigator.of(context).pop(_draft);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ForumService.instance.setTagSubscription(widget.tag.id, _draft);
      if (!mounted) return;
      Navigator.of(context).pop(_draft);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final maxHeight = MediaQuery.of(context).size.height * 0.86;

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 下拉把手：暗示可以下滑关闭。
            Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 4),
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: scheme.onSurfaceVariant.withOpacity(0.35),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '${widget.tag.name} 的关注设置',
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: scheme.primary,
                      ),
                    ),
                    const SizedBox(height: 18),
                    Text(
                      '选择你对 ${widget.tag.name} 的关注方式',
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 12),
                    for (final option in TagSubscription.values) ...[
                      _OptionCard(
                        option: option,
                        selected: _draft == option,
                        onTap: _saving
                            ? null
                            : () => setState(() => _draft = option),
                      ),
                      const SizedBox(height: 8),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        _error!,
                        style: TextStyle(fontSize: 12, color: scheme.error),
                      ),
                    ],
                    const SizedBox(height: 10),
                    SizedBox(
                      height: 46,
                      child: ElevatedButton(
                        onPressed: _saving ? null : _save,
                        child: _saving
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Text('确认关注设置'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 单档选项：图标 + 名称 + 说明 + 选中勾。
class _OptionCard extends StatelessWidget {
  const _OptionCard({
    Key? key,
    required this.option,
    required this.selected,
    required this.onTap,
  }) : super(key: key);

  final TagSubscription option;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final surface = selected
        ? scheme.primary.withOpacity(0.12)
        : scheme.onSurface.withOpacity(0.04);

    return Material(
      color: surface,
      // 去描边：选中态靠主色淡底 + 主色文字区分，未选中态用极淡的
      // onSurface 底。细边框在浅色下比底色还重，正是要避免的那种脏边。
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Icon(
                option.icon,
                size: 20,
                color: selected ? scheme.primary : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 66,
                child: Text(
                  option.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: selected ? scheme.primary : scheme.onSurface,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  option.description,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.35,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              if (selected)
                Icon(Icons.check_rounded, size: 20, color: scheme.primary),
            ],
          ),
        ),
      ),
    );
  }
}
