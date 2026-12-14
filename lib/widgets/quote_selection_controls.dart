import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// 正文的选择工具栏：在系统「复制 / 全选」之外加一个「引用」。
///
/// Flutter 3.0.5 的 `SelectableText` 还没有 `contextMenuBuilder`，只能通过
/// `selectionControls` 整个替换工具栏。
///
/// 定位一定要交给 [TextSelectionToolbar]：外层 `_SelectionToolbarOverlay`
/// 用 `CompositedTransformFollower` 把这里返回的东西挂在编辑区左上角，
/// 并不会替我们摆位置。早先自己套 `Stack` + `Positioned`，坐标基准和框架
/// 给的不一致，工具栏会跑到屏幕中间；改成只返回裸组件又贴在左上角。
/// `TextSelectionToolbar` 内部按 anchor 算好上/下、贴边，正好是系统行为。
class QuoteSelectionControls extends MaterialTextSelectionControls {
  QuoteSelectionControls({required this.onQuote});

  /// 点「引用」时把选中文字交给外层。为空表示不提供引用。
  final void Function(String selected) onQuote;

  @override
  Widget buildToolbar(
    BuildContext context,
    Rect globalEditableRegion,
    double textLineHeight,
    Offset selectionMidpoint,
    List<TextSelectionPoint> endpoints,
    TextSelectionDelegate delegate,
    ValueListenable<ClipboardStatus>? clipboardStatus,
    Offset? lastSecondaryTapDownPosition,
  ) {
    final selected = delegate.textEditingValue.selection.textInside(
      delegate.textEditingValue.text,
    );
    if (selected.trim().isEmpty) return const SizedBox.shrink();

    // 锚点：选区中点。上方放不下时 TextSelectionToolbar 会自动翻到下面。
    final anchor = Offset(
      globalEditableRegion.left + selectionMidpoint.dx,
      globalEditableRegion.top + selectionMidpoint.dy - textLineHeight,
    );

    return TextSelectionToolbar(
      anchorAbove: anchor,
      anchorBelow: anchor,
      children: [
        TextSelectionToolbarTextButton(
          padding: TextSelectionToolbarTextButton.getPadding(0, 2),
          onPressed: () =>
              delegate.copySelection(SelectionChangedCause.toolbar),
          child: const Text('复制'),
        ),
        TextSelectionToolbarTextButton(
          padding: TextSelectionToolbarTextButton.getPadding(1, 2),
          onPressed: () {
            delegate.hideToolbar();
            onQuote(selected.trim());
          },
          child: const Text('引用'),
        ),
      ],
    );
  }
}
