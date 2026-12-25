import 'package:flutter_test/flutter_test.dart';
import 'package:smart_teach_client/core/utils.dart';

void main() {
  group('图片段落切块', () {
    test('纯图片段落切成独立图片块', () {
      const html = '<p>截图</p>'
          '<p><a rel="" target="" data-fancybox="single" '
          'href="https://forum.smart-teach.cn/assets/files/a.png">'
          '<img src="https://forum.smart-teach.cn/assets/files/a.png" '
          'alt="" loading="lazy"></a></p>';

      final blocks = splitHtmlBlocks(resolveHtmlAssets(html));
      final images = blocks.where((b) => b.isImage).toList();

      expect(images.length, 1);
      expect(images.first.image!.url,
          'https://stcn.tjhzzc.cn/assets/files/a.png');
      expect(images.first.image!.href, images.first.image!.url);
      // 图片前后的文字段落仍然保留
      expect(blocks.where((b) => b.isHtml).length, 1);
      // 图片所在的空 <p> 不能留下一个空 HTML 块（那正是「图片下方空白」的来源）
      for (final b in blocks.where((b) => b.isHtml)) {
        expect(b.html.contains('<img'), isFalse);
      }
    });

    test('懒加载图片回退到 data-lazy-src', () {
      const html = '<p><img src="" data-lazy-src="/assets/files/b.jpg"></p>';
      final blocks = splitHtmlBlocks(resolveHtmlAssets(html));
      final image = blocks.firstWhere((b) => b.isImage).image!;
      expect(image.url, contains('/assets/files/b.jpg'));
    });

    test('一段多图合并成横向滑动组', () {
      const html = '<p><img src="https://x/1.png"><img src="https://x/2.png"></p>';
      final blocks = splitHtmlBlocks(resolveHtmlAssets(html));

      expect(blocks.where((b) => b.isImage), isEmpty);
      final group = blocks.firstWhere((b) => b.isImageGroup).images!;
      expect(group.map((e) => e.url), ['https://x/1.png', 'https://x/2.png']);
    });

    test('相邻图片段落合并，中间夹文字则不合并', () {
      const run = '<p><img src="https://x/1.png"></p>'
          '<p><img src="https://x/2.png"></p>'
          '<p><img src="https://x/3.png"></p>';
      final group =
          splitHtmlBlocks(resolveHtmlAssets(run)).firstWhere((b) => b.isImageGroup);
      expect(group.images!.length, 3);

      const mixed = '<p><img src="https://x/1.png"></p>'
          '<p>中间有字</p>'
          '<p><img src="https://x/2.png"></p>';
      final blocks = splitHtmlBlocks(resolveHtmlAssets(mixed));
      expect(blocks.where((b) => b.isImageGroup), isEmpty);
      expect(blocks.where((b) => b.isImage).length, 2);
    });

    test('图文混排段落不切块（保留原段落）', () {
      const html = '<p>看图<img src="https://x/c.png">说明</p>';
      final blocks = splitHtmlBlocks(resolveHtmlAssets(html));
      expect(blocks.where((b) => b.isImage), isEmpty);
      expect(blocks.any((b) => b.isHtml && b.html.contains('<img')), isTrue);
    });

    test('文字换行后跟图片：拆成文字块 + 图片块（958 的空白来源）', () {
      // 图片前有 <br>，说明文字和图片各占一行；整段交给 flutter_html 时
      // 图片会被包成 WidgetSpan，下方多出一大条空白。
      const html = '<p>下面这个更严重，每隔 2 秒闪屏：<br>'
          '（去年拿破 sony ccd 相机拍的，可能看不出来）<br>'
          '<a href="https://x/d.jpg"><img src="https://x/d.jpg" alt=""></a></p>';
      final blocks = splitHtmlBlocks(resolveHtmlAssets(html));

      final image = blocks.firstWhere((b) => b.isImage).image!;
      expect(image.url, 'https://x/d.jpg');
      expect(image.href, 'https://x/d.jpg');
      // 说明文字留在自己的段落里，一行都不少
      final htmlBlocks = blocks.where((b) => b.isHtml).toList();
      expect(htmlBlocks.length, 1);
      expect(htmlBlocks.first.html, contains('每隔 2 秒闪屏'));
      expect(htmlBlocks.first.html, contains('sony ccd'));
      expect(htmlBlocks.first.html.contains('<img'), isFalse);
    });

    test('图片换行后跟文字：同样拆开，文字留在图下方', () {
      const html = '<p><a href="https://x/e.jpg">'
          '<img src="https://x/e.jpg"></a><br>（上面这张是贴主自己班的）</p>';
      final blocks = splitHtmlBlocks(resolveHtmlAssets(html));

      expect(blocks.firstWhere((b) => b.isImage).image!.url, 'https://x/e.jpg');
      final htmlBlock = blocks.firstWhere((b) => b.isHtml);
      expect(htmlBlock.html, contains('贴主自己班'));
      expect(htmlBlock.html.contains('<img'), isFalse);
    });

    test('图片夹在句子中间且没有换行时不动它', () {
      // 前后都紧贴文字，拆开会把一句话切成两段，宁可保持行内渲染。
      const html = '<p>前面<img src="https://x/f.png">后面</p>';
      final blocks = splitHtmlBlocks(resolveHtmlAssets(html));
      expect(blocks.where((b) => b.isImage), isEmpty);
      expect(blocks.single.html.contains('<img'), isTrue);
    });
  });
}
