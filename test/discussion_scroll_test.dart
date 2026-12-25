import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_teach_client/core/api_client.dart';
import 'package:smart_teach_client/core/config.dart';
import 'package:smart_teach_client/core/services/app_state.dart';
import 'package:smart_teach_client/features/discussion/discussion_page.dart';

const int _total = 60;

Map<String, dynamic> _post(int n) => {
      'type': 'posts',
      'id': '$n',
      'attributes': {
        'number': n,
        'contentType': 'comment',
        'contentHtml': '<p>第 $n 楼：' + ('内容 ' * 40) + '</p>',
        'isApproved': true,
        'createdAt': '2026-12-13T00:00:00+00:00',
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
    ApiClient.instance.httpClient = MockClient((request) async {
      final path = request.url.path;
      final q = request.url.queryParameters;

      if (path.startsWith('/api/discussions/')) {
        return _json({
          'data': {
            'type': 'discussions',
            'id': '1',
            'attributes': {
              'title': '测试长帖',
              'lastPostNumber': _total,
              'commentCount': _total - 1,
              'canReply': false,
            },
            'relationships': <String, dynamic>{},
          },
          'included': <dynamic>[],
        });
      }

      if (path == '/api/posts') {
        final near = int.tryParse(q['page[near]'] ?? '');
        final offset = int.tryParse(q['page[offset]'] ?? '0') ?? 0;
        final limit = int.tryParse(q['page[limit]'] ?? '20') ?? 20;
        final List<int> numbers;
        if (near != null) {
          final start = (near - (limit ~/ 2)).clamp(1, _total);
          numbers = List.generate(limit, (i) => start + i)
              .where((n) => n <= _total)
              .toList();
        } else {
          numbers = List.generate(limit, (i) => offset + i + 1)
              .where((n) => n <= _total)
              .toList();
        }
        return _json({
          'data': numbers.map(_post).toList(),
          'included': [
            {
              'type': 'users',
              'id': '7',
              'attributes': {'username': 'hurui', 'displayName': 'hurui'},
            }
          ],
        });
      }

      return _json({'data': <dynamic>[], 'included': <dynamic>[]});
    });
  });

  testWidgets('加载更多后向上滚动，不应被拽回列表底部', (tester) async {
    tester.binding.window.physicalSizeTestValue = const Size(390, 844);
    tester.binding.window.devicePixelRatioTestValue = 1.0;
    addTearDown(tester.binding.window.clearPhysicalSizeTestValue);
    addTearDown(tester.binding.window.clearDevicePixelRatioTestValue);

    // 模拟「上次读到第 30 楼」，页面上来就停在中段，存在更早楼层。
    SharedPreferences.setMockInitialValues({
      AppConfig.kAuthOrigin: AppConfig.baseUrl,
      'auth_token': 't',
      'auth_user_id': '7',
      'auth_username': 'hurui',
      'read_progress_1': 30,
    });
    final auth = AuthState();
    final settings = SettingsState();
    await Future.wait([auth.load(), settings.load()]);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: auth),
          ChangeNotifierProvider.value(value: settings),
        ],
        child: const MaterialApp(
          home: DiscussionPage(discussionId: '1'),
        ),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    final pos = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    // ignore: avoid_print
    print('初始 pixels=${pos.pixels} max=${pos.maxScrollExtent}');

    // 向下滚到底，触发加载更多
    for (var i = 0; i < 12; i++) {
      await tester.drag(find.byType(ListView), const Offset(0, -420));
      await tester.pump(const Duration(milliseconds: 120));
    }
    await tester.pumpAndSettle();
    // ignore: avoid_print
    print('到底后 pixels=${pos.pixels} max=${pos.maxScrollExtent}');

    // 一路向上滚到顶部，途中会触发「加载更早楼层」
    for (var i = 0; i < 30; i++) {
      await tester.drag(find.byType(ListView), const Offset(0, 420));
      await tester.pump(const Duration(milliseconds: 120));
      // ignore: avoid_print
      if (i % 5 == 0) print('上滚第 $i 次 pixels=${pos.pixels} max=${pos.maxScrollExtent}');
    }
    await tester.pumpAndSettle();

    final pixels = pos.pixels;
    final max = pos.maxScrollExtent;

    // 关键断言：向上滚动（含触发「加载更早楼层」）之后，视口仍停在中段，
    // 没有被夹到 maxScrollExtent。旧实现在插入前文后按「原第一楼的屏幕坐标」
    // 反推偏移量，第一楼不在视口内时会算出一个巨大偏移并被 clamp 到最底部。
    expect(max - pixels, greaterThan(500),
        reason: '向上滚动后应停在中段，而不是被送回底部（pixels=$pixels max=$max）');
  });
}
