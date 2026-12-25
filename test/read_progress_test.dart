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
import 'package:smart_teach_client/core/services/forum_service.dart';
import 'package:smart_teach_client/features/discussion/discussion_page.dart';

const int _total = 60;

Map<String, dynamic> _discussion({int lastRead = 0}) => {
      'type': 'discussions',
      'id': '1',
      'attributes': {
        'title': '测试长帖',
        'lastPostNumber': _total,
        'commentCount': _total - 1,
        'lastReadPostNumber': lastRead,
        'canReply': false,
      },
      'relationships': <String, dynamic>{},
    };

Map<String, dynamic> _post(int n) => {
      'type': 'posts',
      'id': '$n',
      'attributes': {
        'number': n,
        'contentType': 'comment',
        'contentHtml': '<p>第 $n 楼：${'内容 ' * 30}</p>',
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
  tearDown(() {
    ApiClient.instance.httpClient = http.Client();
  });

  group('Discussion 的阅读进度字段', () {
    test('登录态下解析 lastReadPostNumber 与 lastReadAt', () {
      final doc = ApiDocument({
        'data': {
          'type': 'discussions',
          'id': '9',
          'attributes': {
            'title': 't',
            'lastPostNumber': 42,
            'commentCount': 41,
            'lastReadPostNumber': 18,
            'lastReadAt': '2026-12-12T08:00:00+00:00',
          },
        },
        'included': <dynamic>[],
      });
      final d = Discussion.fromJson(doc.data!, doc);
      expect(d.lastReadPostNumber, 18);
      expect(d.lastReadAt, '2026-12-12T08:00:00+00:00');
    });

    test('游客响应里没有该字段时按 0 处理', () {
      final doc = ApiDocument({
        'data': {
          'type': 'discussions',
          'id': '9',
          'attributes': {'title': 't', 'lastPostNumber': 42},
        },
        'included': <dynamic>[],
      });
      final d = Discussion.fromJson(doc.data!, doc);
      expect(d.lastReadPostNumber, 0);
      expect(d.lastReadAt, isNull);
    });
  });

  test('saveReadProgress 用 PATCH /discussions/{id} 提交 lastReadPostNumber', () async {
    http.Request? seen;
    ApiClient.instance.httpClient = MockClient((request) async {
      seen = request;
      return _json({'data': _discussion(), 'included': <dynamic>[]});
    });

    await ForumService.instance.saveReadProgress('1', 27);

    expect(seen?.method, 'PATCH');
    expect(seen?.url.path, '/api/discussions/1');
    final body = jsonDecode(seen!.body) as Map<String, dynamic>;
    final data = body['data'] as Map<String, dynamic>;
    expect(data['type'], 'discussions');
    expect(data['id'], '1');
    expect((data['attributes'] as Map)['lastReadPostNumber'], 27);
  });

  group('讨论页与服务端的进度同步', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    Future<void> _pumpPage(
      WidgetTester tester,
      List<http.Request> writes, {
      int serverRead = 0,
      List<Uri>? reads,
    }) async {
      tester.binding.window.physicalSizeTestValue = const Size(390, 844);
      tester.binding.window.devicePixelRatioTestValue = 1.0;
      addTearDown(tester.binding.window.clearPhysicalSizeTestValue);
      addTearDown(tester.binding.window.clearDevicePixelRatioTestValue);

      ApiClient.instance.httpClient = MockClient((request) async {
        final path = request.url.path;
        if (request.method != 'GET') {
          writes.add(request);
          return _json({'data': _discussion(lastRead: serverRead), 'included': <dynamic>[]});
        }
        if (path.startsWith('/api/discussions/')) {
          return _json({
            'data': _discussion(lastRead: serverRead),
            'included': <dynamic>[],
          });
        }
        if (path == '/api/posts') {
          reads?.add(request.url);
          final near = int.tryParse(request.url.queryParameters['page[near]'] ?? '');
          final offset = int.tryParse(request.url.queryParameters['page[offset]'] ?? '0') ?? 0;
          final limit = int.tryParse(request.url.queryParameters['page[limit]'] ?? '20') ?? 20;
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

      final auth = AuthState();
      final settings = SettingsState();
      await Future.wait([auth.load(), settings.load()]);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: auth),
            ChangeNotifierProvider.value(value: settings),
          ],
          child: const MaterialApp(home: DiscussionPage(discussionId: '1')),
        ),
      );
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }
    }

    testWidgets('本地没记录时用服务端的 lastReadPostNumber 恢复位置', (tester) async {
      SharedPreferences.setMockInitialValues({
        AppConfig.kAuthOrigin: AppConfig.baseUrl,
        'auth_token': 't',
        'auth_user_id': '7',
        'auth_username': 'hurui',
      });
      final reads = <Uri>[];
      await _pumpPage(tester, <http.Request>[], serverRead: 34, reads: reads);

      final near = reads
          .map((u) => u.queryParameters['page[near]'])
          .whereType<String>()
          .toList();
      expect(near, isNotEmpty, reason: '应按服务端进度取目标附近的一页');
      expect(near.first, '34');

      // 定位到中段会留一个 2.5s 的重试 Timer，销毁页面后要把时间走完，
      // 否则测试框架会因「树已销毁但还有待处理 Timer」报错。
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('游客不写服务端进度', (tester) async {
      final writes = <http.Request>[];
      await _pumpPage(tester, writes);

      for (var i = 0; i < 6; i++) {
        await tester.drag(find.byType(ListView), const Offset(0, -420));
        await tester.pump(const Duration(milliseconds: 120));
      }
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();

      expect(writes.where((r) => r.method == 'PATCH'), isEmpty);
    });

    testWidgets('登录后滚动会把进度 PATCH 给服务端，且只增不减', (tester) async {
      SharedPreferences.setMockInitialValues({
        AppConfig.kAuthOrigin: AppConfig.baseUrl,
        'auth_token': 't',
        'auth_user_id': '7',
        'auth_username': 'hurui',
      });
      final writes = <http.Request>[];
      await _pumpPage(tester, writes, serverRead: 1);

      for (var i = 0; i < 8; i++) {
        await tester.drag(find.byType(ListView), const Offset(0, -420));
        await tester.pump(const Duration(milliseconds: 120));
      }
      // 向上翻回去，不应该把进度改小。
      for (var i = 0; i < 4; i++) {
        await tester.drag(find.byType(ListView), const Offset(0, 420));
        await tester.pump(const Duration(milliseconds: 120));
      }
      // 退出页面触发最后一次强制同步（跳过节流）。
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();

      final patches = writes.where((r) => r.method == 'PATCH').toList();
      expect(patches, isNotEmpty, reason: '滚动后应把阅读进度同步到服务端');
      final floors = patches
          .map((r) => ((jsonDecode(r.body) as Map)['data'] as Map)['attributes']
              ['lastReadPostNumber'] as int)
          .toList();
      expect(floors.last, greaterThan(1));
      for (var i = 1; i < floors.length; i++) {
        expect(floors[i], greaterThanOrEqualTo(floors[i - 1]),
            reason: '进度只能前进：$floors');
      }
    });
  });
}
