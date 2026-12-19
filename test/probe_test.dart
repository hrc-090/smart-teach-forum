import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_teach_client/widgets/html_content.dart';

void main() {
  final guide = File('test/fixtures/guide_post.html').readAsStringSync();
  final sections = guide.split(RegExp(r'\n<hr>\n'));
  for (var i = 0; i < sections.length; i++) {
    final part = sections[i];
    testWidgets('probe $i', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: HtmlContent(html: part)),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 50));
      final e = tester.takeException();
      if (e != null) {
        // ignore: avoid_print
        print('PROBE_FAIL $i len=${part.length} head=${part.substring(0, part.length < 160 ? part.length : 160).replaceAll('\n', ' ')}');
      } else {
        // ignore: avoid_print
        print('PROBE_OK $i len=${part.length}');
      }
    });
  }

  testWidgets('probe full', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(child: HtmlContent(html: guide)),
      ),
    ));
    for (var k = 0; k < 6; k++) {
      final e = tester.takeException();
      // ignore: avoid_print
      print('PROBE_FULL step=$k err=${e == null ? "none" : e.toString().split("\n").first}');
      await tester.pump(const Duration(milliseconds: 100));
    }
  });
}
