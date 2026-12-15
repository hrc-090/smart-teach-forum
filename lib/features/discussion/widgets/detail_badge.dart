// 详情页语义状态胶囊。
part of '../discussion_page.dart';

/// 详情页语义状态胶囊。
class _DetailBadge extends StatelessWidget {
  const _DetailBadge({required this.text, required this.color});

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

/// 已解决小勾。
///
/// 官网用 `fas fa-check` 在标题后打一枚勾，不是文字胶囊；这里照做，
/// 颜色沿用站点的智教绿。
class _BestAnswerTick extends StatelessWidget {
  const _BestAnswerTick();

  @override
  Widget build(BuildContext context) {
    return Icon(
      Icons.check_rounded,
      size: 17,
      color: AppTokens.solved,
      semanticLabel: '已解决',
    );
  }
}
