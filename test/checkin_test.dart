import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_teach_client/core/api_client.dart';
import 'package:smart_teach_client/core/services/app_state.dart';
import 'package:smart_teach_client/core/services/forum_service.dart';
import 'package:smart_teach_client/widgets/checkin_banner.dart';

/// Flarum 的 `/api` 把当前用户放在 `data.attributes.actor`，不是
/// `data.relationships.actor`。这组测试锁住这个结构，以及横幅的两种形态。
Map<String, dynamic> _forum({bool? canCheckin, int continuous = 0}) {
  final attrs = <String, dynamic>{
    'title': '智教联盟论坛',
    'allowCheckIn': true,
  };
  if (canCheckin != null) {
    attrs['actor'] = <String, dynamic>{
      'type': 'users',
      'id': '7',
      'attributes': <String, dynamic>{
        'username': 'hurui',
        'displayName': 'hurui',
        'canCheckin': canCheckin,
        'canCheckinContinuous': true,
        'totalContinuousCheckIn': continuous,
      },
    };
  } else {
    attrs['actor'] = null;
  }
  return <String, dynamic>{
    'data': <String, dynamic>{
      'type': 'forums',
      'id': '1',
      'attributes': attrs,
    },
    'included': <dynamic>[],
  };
}

http.Response _json(Map<String, dynamic> body) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

Future<AuthState> _auth({Map<String, Object> extra = const {}}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{
    'auth_token': 't',
    'auth_user_id': '7',
    'auth_username': 'hurui',
    'auth_display_name': 'hurui',
    ...extra,
  });
  final auth = AuthState();
  await auth.load();
  return auth;
}

Future<void> _pumpBanner(WidgetTester tester, AuthState auth) async {
  tester.binding.window.physicalSizeTestValue = const Size(390, 844);
  tester.binding.window.devicePixelRatioTestValue = 1.0;
  addTearDown(tester.binding.window.clearPhysicalSizeTestValue);
  addTearDown(tester.binding.window.clearDevicePixelRatioTestValue);

  await tester.pumpWidget(
    ChangeNotifierProvider<AuthState>.value(
      value: auth,
      child: const MaterialApp(home: Scaffold(body: CheckinBanner())),
    ),
  );
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  test('从 data.attributes.actor 解析当前用户与签到状态', () async {
    ApiClient.instance.httpClient = MockClient(
      (request) async => _json(_forum(canCheckin: true, continuous: 6)),
    );

    final user = await ForumService.instance.getCurrentUser();
    expect(user, isNotNull);
    expect(user!.id, '7');
    expect(user.displayName, 'hurui');
    expect(user.canCheckin, isTrue);
    expect(user.totalContinuousCheckIn, 6);
  });

  test('未登录（actor 为 null）返回 null，不误判成已登录', () async {
    ApiClient.instance.httpClient = MockClient(
      (request) async => _json(_forum(canCheckin: null)),
    );

    expect(await ForumService.instance.getCurrentUser(), isNull);
  });

  testWidgets('签到前：横幅出现，带连续天数与签到按钮', (tester) async {
    ApiClient.instance.httpClient = MockClient(
      (request) async => _json(_forum(canCheckin: true, continuous: 3)),
    );

    await _pumpBanner(tester, await _auth());

    expect(find.text('签到领积分 +5'), findsOneWidget);
    expect(find.textContaining('连续签到 3 天'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点签到：真的发出 PATCH，成功后变成「今日已签到」', (tester) async {
    var patched = false;
    ApiClient.instance.httpClient = MockClient((request) async {
      if (request.method == 'PATCH') {
        patched = true;
        return _json(<String, dynamic>{
          'data': <String, dynamic>{
            'type': 'users',
            'id': '7',
            'attributes': <String, dynamic>{
              'username': 'hurui',
              'displayName': 'hurui',
              'canCheckin': false,
              'canCheckinContinuous': true,
              'totalContinuousCheckIn': 4,
            },
          },
        });
      }
      return _json(_forum(canCheckin: true, continuous: 3));
    });

    await _pumpBanner(tester, await _auth());
    await tester.tap(find.text('签到领积分 +5'));
    await tester.pump();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(patched, isTrue, reason: '必须真的请求 PATCH /users/7');
    expect(find.textContaining('今日已签到'), findsOneWidget);
    expect(find.textContaining('连续 4 天'), findsOneWidget);
    expect(find.text('签到领积分 +5'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('冷启动时今日已签到：不显示紧凑条，不占首屏', (tester) async {
    ApiClient.instance.httpClient = MockClient(
      (request) async => _json(_forum(canCheckin: false, continuous: 4)),
    );

    await _pumpBanner(tester, await _auth());

    expect(find.textContaining('今日已签到'), findsNothing);
    expect(find.text('签到领积分 +5'), findsNothing);
    expect(find.byType(CheckinBanner), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  String _today() {
    final n = DateTime.now();
    final m = n.month.toString().padLeft(2, '0');
    final d = n.day.toString().padLeft(2, '0');
    return '${n.year}-$m-$d';
  }

  testWidgets('签到前有叉：点掉后横幅消失，并记下今天', (tester) async {
    ApiClient.instance.httpClient = MockClient(
      (request) async => _json(_forum(canCheckin: true, continuous: 3)),
    );

    await _pumpBanner(tester, await _auth());
    expect(find.byIcon(Icons.close_rounded), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.text('签到领积分 +5'), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('checkin_banner_hidden_date'), _today());
    expect(tester.takeException(), isNull);
  });

  testWidgets('签到后的一行状态条也能点叉收起', (tester) async {
    ApiClient.instance.httpClient = MockClient((request) async {
      if (request.method == 'PATCH') {
        return _json(<String, dynamic>{
          'data': <String, dynamic>{
            'type': 'users',
            'id': '7',
            'attributes': <String, dynamic>{
              'username': 'hurui',
              'displayName': 'hurui',
              'canCheckin': false,
              'canCheckinContinuous': true,
              'totalContinuousCheckIn': 4,
            },
          },
        });
      }
      return _json(_forum(canCheckin: true, continuous: 3));
    });

    await _pumpBanner(tester, await _auth());
    await tester.tap(find.text('签到领积分 +5'));
    await tester.pump();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('今日已签到'), findsOneWidget);
    expect(find.byIcon(Icons.close_rounded), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.textContaining('今日已签到'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('今天已经关过：再次进入不再显示', (tester) async {
    ApiClient.instance.httpClient = MockClient(
      (request) async => _json(_forum(canCheckin: true, continuous: 3)),
    );

    await _pumpBanner(
      tester,
      await _auth(extra: {'checkin_banner_hidden_date': _today()}),
    );

    expect(find.text('签到领积分 +5'), findsNothing);
    expect(find.byType(CheckinBanner), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
