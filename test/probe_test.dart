import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_teach_client/widgets/html_content.dart';

void main() {
  final guide = File('test/fixtures/guide_post.html').readAsStringSync();
  final sections = guide.split(RegExp(r'\n<hr>\n'));
  String join(int from, int to) => sections.sublist(from, to).join('\n<hr>\n');
  for (var n = 1; n <= sections.length; n++) {
    final part = join(0, n);
    testWidgets('prefix $n', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: HtmlContent(html: part)),
        ),
      ));
      final e = tester.takeException();
      // ignore: avoid_print
      print('PROBE_PREFIX n=$n len=${part.length} ${e == null ? "OK" : "FAIL"}');
      if (e != null) {
        // ignore: avoid_print
        print('PROBE_LAST_SECTION_START $n ${sections[n - 1].substring(0, sections[n - 1].length < 200 ? sections[n - 1].length : 200).replaceAll('\n', ' ')}');
      }
    });
  }
}
