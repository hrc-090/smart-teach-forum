// 举报对话框（flarum-flags 的四档原因）。
part of '../discussion_page.dart';

/// 举报对话框（flarum-flags 的四档原因）。
///
/// 返回 `{'reason': ..., 'detail': ...}`；`reason` 为 null 表示「其他」，
/// 此时 detail 必填。
class FlagDialog extends StatefulWidget {
  const FlagDialog({Key? key, required this.postNumber}) : super(key: key);

  final int postNumber;

  @override
  State<FlagDialog> createState() => _FlagDialogState();
}

class _FlagDialogState extends State<FlagDialog> {
  static const _reasons = <List<String>>[
    ['spam', '垃圾信息', '广告、刷屏、无意义的重复内容'],
    ['inappropriate', '不当内容', '辱骂、攻击或令人不适的内容'],
    ['off_topic', '偏离主题', '与当前主题无关的讨论'],
    ['other', '其他', '其他需要版主处理的情况'],
  ];

  String _reason = 'spam';
  final TextEditingController _detailCtrl = TextEditingController();

  @override
  void dispose() {
    _detailCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isOther = _reason == 'other';
    final canSubmit = !isOther || _detailCtrl.text.trim().isNotEmpty;
    return AlertDialog(
      title: Text('举报 #${widget.postNumber} 楼'),
      contentPadding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final r in _reasons)
              RadioListTile<String>(
                value: r[0],
                groupValue: _reason,
                dense: true,
                onChanged: (v) => setState(() => _reason = v ?? 'spam'),
                // 选中项的标题默认会继承 ListTile 的 selectedColor（主色），
                // 看上去跟「提交举报」按钮一个颜色；这里显式压回正文色，
                // 选中与否只靠圆点和字重区分。
                title: Text(
                  r[1],
                  style: TextStyle(
                    fontSize: 14,
                    color: scheme.onSurface,
                    fontWeight: _reason == r[0]
                        ? FontWeight.w600
                        : FontWeight.w400,
                  ),
                ),
                subtitle: Text(r[2],
                    style: TextStyle(
                        fontSize: 11, color: scheme.onSurfaceVariant)),
              ),
            if (isOther)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                child: TextField(
                  controller: _detailCtrl,
                  maxLines: 3,
                  maxLength: 200,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    hintText: '请说明举报原因',
                    border: InputBorder.none,
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          style: TextButton.styleFrom(foregroundColor: scheme.onSurfaceVariant),
          child: const Text('取消'),
        ),
        ElevatedButton(
          onPressed: canSubmit
              ? () => Navigator.of(context).pop({
                    'reason': isOther ? null : _reason,
                    'detail': _detailCtrl.text.trim(),
                  })
              : null,
          // M3 的 ElevatedButton 默认前景色就是 primary（它本来是「浅底 +
          // 主色字」），只换背景成 primary 会让文字和背景同色、整颗按钮糊成
          // 一片。这里显式把前景绑到 onPrimary。
          style: ElevatedButton.styleFrom(
            foregroundColor: scheme.onPrimary,
            backgroundColor: scheme.primary,
          ),
          child: const Text('提交举报'),
        ),
      ],
    );
  }
}
