import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_teach_client/core/utils.dart';
import 'package:smart_teach_client/widgets/html_content.dart';

void main() {
  final guide = File('test/fixtures/guide_post.html').readAsStringSync();
  final sections = guide.split(RegExp(r'\n<hr>\n'));
  final cases = <String, String>{
    'prefix12': sections.sublist(0, 12).join('\n<hr>\n'),
    's9_s10_s11': sections.sublist(9, 12).join('\n<hr>\n'),
    'prefix11': sections.sublist(0, 11).join('\n<hr>\n'),
  };
  for (final e in cases.entries) {
    testWidgets(e.key, (tester) async {
      final out = resolveHtmlAssets(e.value);
      final blocks = splitHtmlBlocks(out);
      final types = blocks.map((b) {
        if (b.isEmbed) return 'embed';
        if (b.isCloud) return 'cloud';
        if (b.isImage) return 'img';
        if (b.isImageGroup) return 'imgs';
        if (b.isAlert) return 'alert(${b.alert!.kind}/${b.alert!.message})';
        if (b.isCode) return 'code(${b.code!.text.length})';
        if (b.isDetails) return 'details';
        if (b.isGithub) return 'github';
        if (b.isLink) return 'link';
        return 'html(${b.html.length}:${b.html.replaceAll('\n', ' ').substring(0, b.html.length < 80 ? b.html.length : 80)})';
      }).join(' | ');
      // ignore: avoid_print
      print('PROBE_BLOCKS ${e.key} len=${e.value.length} rawAainfo=${out.contains('aainfo')} blocks=$types');
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: HtmlContent(html: e.value)),
        ),
      ));
      final err = tester.takeException();
      // ignore: avoid_print
      print('PROBE_RENDER ${e.key} ${err == null ? "OK" : "FAIL"}');
    });
  }
}
