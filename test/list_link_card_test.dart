import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_teach_client/widgets/html_content.dart';

void main() {
  testWidgets('无序列表中的链接卡片不破坏项目符号和后续列表项', (tester) async {
    const html = '<ul>'
        '<li><p>项目地址：<a href="https://github.com/svenstaro/genact">'
        'svenstaro/genact</a></p></li>'
        '<li><p>开发者：Sven-Hendrik Haase</p></li>'
        '</ul>';
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: SingleChildScrollView(child: HtmlContent(html: html))),
    ));
    await tester.pump(const Duration(milliseconds: 100));

    final rendered = tester
        .widgetList<RichText>(find.byType(RichText))
        .map((r) => r.text.toPlainText())
        .join('\n');
    expect('•'.allMatches(rendered).length, 2);
    expect(find.text('svenstaro/genact'), findsOneWidget);
    expect(find.textContaining('开发者：Sven-Hendrik Haase'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
