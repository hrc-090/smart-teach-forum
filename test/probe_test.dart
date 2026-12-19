import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_teach_client/widgets/html_content.dart';

void main() {
  final guide = File('test/fixtures/guide_post.html').readAsStringSync();
  final sections = guide.split(RegExp(r'\n<hr>\n'));
  final cases = <String, String>{};
  final s11 = sections[11];
  for (var i = 0; i < 11; i++) {
    cases['pair_$i'] = '${sections[i]}\n<hr>\n$s11';
  }
  cases['skip11'] = '${sections.sublist(0, 11).join('\n<hr>\n')}\n<hr>\n${sections[12]}';
  cases['only_11'] = s11;
  cases['s10_s11'] = '${sections[10]}\n<hr>\n$s11';
  cases['s9_s10_s11'] = '${sections.sublist(9, 12).join('\n<hr>\n')}';
  for (final e in cases.entries) {
    final part = e.value;
    testWidgets(e.key, (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: HtmlContent(html: part)),
        ),
      ));
      final err = tester.takeException();
      // ignore: avoid_print
      print('PROBE_CASE ${e.key} ${err == null ? "OK" : "FAIL"}');
    });
  }
}
