import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_teach_client/core/api_client.dart';
import 'package:smart_teach_client/core/services/app_state.dart';
import 'package:smart_teach_client/features/discussion/discussion_page.dart';

Map<String, dynamic> _discussion() => {
      'type': 'discussions',
      'id': '1',
      'attributes': {
        'title': '短帖恢复位置测试',
        'lastPostNumber': 3,
        'commentCount': 2,
        'canReply': false,
      },
      'relationships': <String, dynamic>{},
    };

Map<String, dynamic> _post(int number) => {
      'type': 'posts',
      'id': '$number',
      'attributes': {
        'number': number,
        'contentType': 'comment',
        'contentHtml': '<p>第 $number 楼</p>',
        'isApproved': true,
        'createdAt': '2026-12-25T00:00:00+00:00',
        'canEdit': false,
        'canDelete': false,
      },
      'relationships': {
        'user': {
          'data': {'type': 'users', 'id': '7'}
        }
      },
    };

http.Response _json(Object body) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({
      'read_progress_1': 1,
    });
    ApiClient.instance.httpClient = MockClient((request) async {
      if (request.url.path.startsWith('/api/discussions/')) {
        return _json({
          'data': _discussion(),
          'included': <dynamic>[],
        });
      }
      if (request.url.path == '/api/posts') {
        return _json({
          'data': [_post(1), _post(2), _post(3)],
          'included': [
            {
              'type': 'users',
              'id': '7',
              'attributes': {
                'username': 'tester',
                'displayName': '测试用户',
              },
            }
          ],
        });
      }
      return _json({'data': <dynamic>[], 'included': <dynamic>[]});
    });
  });

  tearDown(() {
    ApiClient.instance.httpClient = http.Client();
  });

  testWidgets('恢复到倒数第二层时不把目标楼层顶到屏幕最上方',
      (tester) async {
    tester.binding.window.physicalSizeTestValue = const Size(390, 844);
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
        child: const MaterialApp(home: DiscussionPage(discussionId: '1')),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    final highlighted = tester
        .widgetList<PostTile>(find.byType(PostTile))
        .firstWhere((tile) => tile.isHighlighted);
    final rect = tester.getRect(find.byWidget(highlighted));
    final scrollable = tester.state<ScrollableState>(
      find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.byType(Scrollable),
      ).first,
    );

    expect(highlighted.post.number, 2);
    expect(rect.top, greaterThan(80));
    expect(scrollable.position.pixels, scrollable.position.maxScrollExtent);
    expect(tester.takeException(), isNull);
  });
}
