import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_teach_client/core/test_fixtures.dart';
import 'package:smart_teach_client/core/utils.dart';
import 'package:smart_teach_client/widgets/html_content.dart';

void main() {
  test('测试帖包含 BBCode 渲染结果、B站视频与网易云音乐嵌入', () {
    final html = TestFixtures.posts.first.contentHtml;
    final blocks = splitHtmlBlocks(resolveHtmlAssets(html));

    expect(html.contains('<iframe'), isTrue, reason: '示例源应模拟服务端 s9e 输出');
    expect(blocks.where((b) => b.isEmbed).map((b) => b.embed!.platform),
        containsAll(<String>['bilibili', 'netease']));

    final bili = blocks
        .firstWhere((b) => b.isEmbed && b.embed!.platform == 'bilibili')
        .embed!;
    expect(bili.src, startsWith('https://player.bilibili.com/player.html?'));
    expect(bili.src, contains('bvid=BV1xx411c7mD'));
    expect(bili.landing, 'https://www.bilibili.com/video/BV1xx411c7mD');

    final music = blocks
        .firstWhere((b) => b.isEmbed && b.embed!.platform == 'netease')
        .embed!;
    expect(music.src, startsWith('https://music.163.com/outchain/player?'));
    expect(music.src, contains('id=2134556742'));
    expect(music.landing, 'https://music.163.com/#/song?id=2134556742');

    expect(blocks.any((b) => b.isAlert), isTrue);
    expect(blocks.any((b) => b.isDetails && b.details!.title == 'BBCode 黑幕 / 折叠块'),
        isTrue);
    expect(blocks.any((b) => b.isCode), isTrue);

    final plain = blocks
        .where((b) => b.isHtml)
        .map((b) => b.html)
        .join();
    expect(plain, contains('<strong>'));
    expect(plain, contains('<em>'));
    expect(plain, contains('<u>'));
    expect(plain, contains('<del>'));
    expect(plain, contains('<blockquote>'));
    expect(plain, contains('<ul>'));
    expect(plain, contains('<ol>'));
    expect(plain, contains('class="spoiler"'));
    expect(plain, contains('class="UserMention"'));
    expect(plain, contains('class="PostMention"'));
    expect(plain, contains('data-id="test-post-2"'));
  });

  testWidgets('测试帖正文渲染媒体卡片与 BBCode 块且不抛异常', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: HtmlContent(html: TestFixtures.posts.first.contentHtml),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('哔哩哔哩'), findsOneWidget);
    expect(find.text('网易云音乐'), findsOneWidget);
    expect(find.text('BBCode 黑幕 / 折叠块'), findsOneWidget);
    expect(find.textContaining('BBCode 提示'), findsWidgets);
    expect(find.textContaining('行内黑幕文本'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('测试帖提及渲染为可点击的用户提及与楼层提及', (tester) async {
    tester.binding.window.physicalSizeTestValue = const Size(800, 2400);
    tester.binding.window.devicePixelRatioTestValue = 1.0;
    addTearDown(tester.binding.window.clearPhysicalSizeTestValue);
    addTearDown(tester.binding.window.clearDevicePixelRatioTestValue);

    String? tappedUser;
    String? tappedDiscussion;
    int? tappedFloor;
    String? loadedPostId;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: HtmlContent(
              html: TestFixtures.posts.first.contentHtml,
              onUserLink: (username) => tappedUser = username,
              onFloorLink: (discussionId, number) {
                tappedDiscussion = discussionId;
                tappedFloor = number;
              },
              postHtmlLoader: (postId) async {
                loadedPostId = postId;
                for (final post in TestFixtures.posts) {
                  if (post.id == postId) return post.contentHtml;
                }
                return null;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));

    final userMention = find.text('@示例作者');
    final postMention = find.text('@回复用户 #2');
    expect(userMention, findsOneWidget);
    expect(postMention, findsOneWidget);

    await tester.tap(userMention);
    await tester.pump();
    expect(tappedUser, 'demo_author');

    await tester.tap(postMention);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(loadedPostId, 'test-post-2');
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.text('这是第 2 楼的示例回复，用于检查回复正文、作者头像与楼层操作栏。'),
        findsOneWidget);
    expect(tappedDiscussion, isNull);
    expect(tappedFloor, isNull);
    expect(tester.takeException(), isNull);
  });
}
