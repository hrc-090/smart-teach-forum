import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_teach_client/core/api_client.dart';
import 'package:smart_teach_client/core/config.dart';
import 'package:smart_teach_client/core/models.dart';
import 'package:smart_teach_client/core/services/app_state.dart';
import 'package:smart_teach_client/core/test_fixtures.dart';
import 'package:smart_teach_client/features/discussion/discussion_page.dart';

final List<Uri> _requests = [];

Future<void> _pump(
  WidgetTester tester, {
  Size size = const Size(390, 844),
}) async {
  tester.binding.window.physicalSizeTestValue = size;
  tester.binding.window.devicePixelRatioTestValue = 1.0;
  addTearDown(tester.binding.window.clearPhysicalSizeTestValue);
  addTearDown(tester.binding.window.clearDevicePixelRatioTestValue);

  final auth = AuthState();
  final settings = SettingsState();
  await Future.wait([auth.load(), settings.load()]);

  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthState>.value(value: auth),
        ChangeNotifierProvider<SettingsState>.value(value: settings),
      ],
      child: const MaterialApp(
        home: DiscussionPage(
          discussionId: TestFixtures.discussionId,
          testData: true,
        ),
      ),
    ),
  );
  for (var i = 0; i < 16; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

void main() {
  setUp(() {
    _requests.clear();
    SharedPreferences.setMockInitialValues({});
    ApiClient.instance.httpClient = MockClient((request) async {
      _requests.add(request.url);
      return http.Response.bytes(
        utf8.encode('{"data":[],"included":[]}'),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
  });

  tearDown(() {
    ApiClient.instance.httpClient = http.Client();
  });

  testWidgets('阅读记忆落在末尾且内容不满一屏时，不把最后一层顶到最上方',
      (tester) async {
    final key = '${AppConfig.kReadProgressPrefix}${TestFixtures.discussionId}';
    SharedPreferences.setMockInitialValues({key: 8});

    await _pump(tester, size: const Size(390, 5000));

    final highlighted = tester
        .widgetList<PostTile>(find.byType(PostTile))
        .firstWhere((t) => t.isHighlighted);
    final rect = tester.getRect(find.byWidget(highlighted));

    expect(_requests, isEmpty);
    expect(highlighted.post.number, 8);
    expect(rect.top, greaterThan(400),
        reason: '进度恢复到末尾且内容不足一屏时，最后一层应顺排在下方而不是贴顶');
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('阅读记忆落在倒数第二、第三层时，也不把该层顶到最上方',
      (tester) async {
    final key = '${AppConfig.kReadProgressPrefix}${TestFixtures.discussionId}';
    for (final saved in [7, 6]) {
      SharedPreferences.setMockInitialValues({key: saved});

      await _pump(tester, size: const Size(390, 5000));

      final highlighted = tester
          .widgetList<PostTile>(find.byType(PostTile))
          .firstWhere((t) => t.isHighlighted);
      final rect = tester.getRect(find.byWidget(highlighted));

      final scrollable = tester.state<ScrollableState>(
        find
            .descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      final position = scrollable.position;

      expect(highlighted.post.number, saved);
      expect(rect.top, greaterThan(400),
          reason: '恢复位置为第 $saved 楼时，不应把它顶到页面最上方导致底部留白');
      expect(position.pixels, position.maxScrollExtent,
          reason: '末尾恢复后应停在滚动范围尽头，不能再向下滑出底部留白');
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    }
  });

  testWidgets('测试帖子详情会记住阅读楼层，重新进入从上次进度继续', (tester) async {
    await _pump(tester);

    expect(_requests, isEmpty);
    expect(tester.widgetList<PostTile>(find.byType(PostTile))
        .any((t) => t.isHighlighted), isFalse);

    final scrollable = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    final position = scrollable.position;
    for (var i = 0; i < 30; i++) {
      position.jumpTo(
        (position.pixels + 300).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
      );
      await tester.pump(const Duration(milliseconds: 160));
    }
    await tester.pump(const Duration(seconds: 2));

    final prefs = await SharedPreferences.getInstance();
    final key = '${AppConfig.kReadProgressPrefix}${TestFixtures.discussionId}';

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    final saved = prefs.getInt(key);
    final total = TestFixtures.discussion.lastPostNumber;
    expect(saved, isNotNull);
    expect(saved!, greaterThan(1), reason: '滚动后应把读到的楼层写入本地');
    expect(saved, lessThanOrEqualTo(total));
    expect(_requests, isEmpty);

    await _pump(tester);

    final highlighted = tester
        .widgetList<PostTile>(find.byType(PostTile))
        .where((t) => t.isHighlighted)
        .toList();
    final expectedTarget = saved;
    expect(highlighted, hasLength(1));
    expect(highlighted.single.post.number, expectedTarget);
    expect(find.textContaining('第 8 楼'), findsOneWidget);
    expect(_requests, isEmpty, reason: '测试阅读进度只存本地，不请求接口');
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('关闭记录阅读楼层后，不恢复上次进度也不写入新进度', (tester) async {
    final key = '${AppConfig.kReadProgressPrefix}${TestFixtures.discussionId}';
    SharedPreferences.setMockInitialValues({
      key: 5,
      AppConfig.kRememberReadFloor: false,
    });

    await _pump(tester);

    expect(tester.widgetList<PostTile>(find.byType(PostTile))
        .any((t) => t.isHighlighted), isFalse);

    final scrollable = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    final position = scrollable.position;
    for (var i = 0; i < 10; i++) {
      position.jumpTo(
        (position.pixels + 300).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
      );
      await tester.pump(const Duration(milliseconds: 160));
    }
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt(key), 5, reason: '关掉开关后不应再改写本地进度');
    expect(_requests, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
