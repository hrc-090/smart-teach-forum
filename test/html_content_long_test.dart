import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_teach_client/core/utils.dart';
import 'package:smart_teach_client/widgets/html_content.dart';

/// 一篇约 8000 字的正文，按默认 2400 字一段应切成多段。
String _longHtml() {
  final buffer = StringBuffer();
  for (var i = 0; i < 40; i++) {
    buffer.write('<p>${'第$i段：这是用来测试长文分块渲染的正文。' * 6}</p>');
  }
  return buffer.toString();
}

class _Host extends StatefulWidget {
  const _Host({Key? key, required this.html}) : super(key: key);

  final String html;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  int _rebuilds = 0;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextButton(
          onPressed: () => setState(() => _rebuilds++),
          child: Text('rebuild $_rebuilds'),
        ),
        HtmlContent(html: widget.html),
      ],
    );
  }
}

void main() {
  testWidgets('长文只先解析首段，其余随滚动挂载', (tester) async {
    final html = _longHtml();
    final chunkCount = splitLongHtml(html).length;

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: SizedBox(width: 300, child: _Host(html: html)),
        ),
      ),
    ));

    // 自绘渲染每段正文最终产出一棵 RichText，用它数「已挂载几段」。
    // 原来数 flutter_html 的 Html 控件，那个依赖已经删了。
    final mounted = tester.widgetList(find.byType(RichText)).length;
    expect(chunkCount, greaterThan(2));
    expect(mounted, lessThan(chunkCount),
        reason: '屏幕外的段落不应该在首帧就解析');
    expect(mounted, greaterThan(0), reason: '首段必须立刻可见');
  });

  testWidgets('滚到后面时延迟段落会补上，不丢内容', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: SizedBox(width: 300, child: _Host(html: _longHtml())),
        ),
      ),
    ));

    bool foundLast() => find
        .byWidgetPredicate((w) =>
            w is RichText && w.text.toPlainText().contains('第39段'))
        .evaluate()
        .isNotEmpty;

    expect(foundLast(), isFalse, reason: '尾段一开始不该被解析');

    for (var i = 0; i < 40 && !foundLast(); i++) {
      await tester.drag(
          find.byType(SingleChildScrollView), const Offset(0, -800));
      await tester.pump();
    }

    expect(foundLast(), isTrue, reason: '滚到底部后应挂载并渲染尾段');
  });

  testWidgets('父级重建时复用同一批 Html 控件，不重新解析', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: SizedBox(width: 300, child: _Host(html: _longHtml())),
        ),
      ),
    ));

    final before = tester.widgetList<RichText>(find.byType(RichText)).toList();
    expect(before, isNotEmpty);

    await tester.tap(find.textContaining('rebuild'));
    await tester.pump();

    final after = tester.widgetList<RichText>(find.byType(RichText)).toList();
    expect(after.length, before.length);
    for (var i = 0; i < before.length; i++) {
      expect(identical(before[i], after[i]), isTrue,
          reason: '同一段 HTML 在重建时应命中缓存');
    }
  });
}
