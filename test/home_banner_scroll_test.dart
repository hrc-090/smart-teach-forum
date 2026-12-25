import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_teach_client/core/api_client.dart';
import 'package:smart_teach_client/core/config.dart';
import 'package:smart_teach_client/core/services/app_state.dart';
import 'package:smart_teach_client/features/home/home_page.dart';
import 'package:smart_teach_client/widgets/checkin_banner.dart';
import 'package:smart_teach_client/widgets/discussion_card.dart';

/// 签到横幅的两个约束：
/// 1. 位置在固定标题栏（标题 + Tab）下方，不能压到标题栏上；
/// 2. 它属于列表内容，跟着帖子一起滚走，而不是钉在首屏。
void main() {
  final fixture = File('test/fixtures/home_discussions.json')
      .readAsStringSync();

  setUp(() {
    ApiClient.instance.httpClient = MockClient((request) async {
      final path = request.url.path;
      if (path.endsWith('/discussions')) {
        return http.Response.bytes(
          utf8.encode(fixture),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      if (path == '/api' || path.endsWith('/api')) {
        return http.Response.bytes(
          utf8.encode(jsonEncode({
            'data': {
              'type': 'forums',
              'id': '1',
              'attributes': {
                'title': '智教联盟论坛',
                'allowCheckIn': true,
                'actor': {
                  'type': 'users',
                  'id': '7',
                  'attributes': {
                    'username': 'hurui',
                    'displayName': 'hurui',
                    'canCheckin': true,
                    'canCheckinContinuous': true,
                    'totalContinuousCheckIn': 3,
                  },
                },
              },
            },
            'included': [],
          })),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      return http.Response.bytes(
        utf8.encode('{"data":[]}'),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
  });

  Future<SettingsState> pumpHome(WidgetTester tester) async {
    tester.binding.window.physicalSizeTestValue = const Size(390, 844);
    tester.binding.window.devicePixelRatioTestValue = 1.0;
    addTearDown(tester.binding.window.clearPhysicalSizeTestValue);
    addTearDown(tester.binding.window.clearDevicePixelRatioTestValue);

    SharedPreferences.setMockInitialValues({
      AppConfig.kAuthOrigin: AppConfig.baseUrl,
      'auth_token': 't',
      'auth_user_id': '7',
      'auth_username': 'hurui',
      'auth_display_name': 'hurui',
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
        child: const MaterialApp(home: HomePage()),
      ),
    );
    for (var i = 0; i < 16; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    return settings;
  }

  testWidgets('横幅在标题栏下方，且随列表内容滚走', (tester) async {
    await pumpHome(tester);

    final bannerText = find.text('签到领积分 +5', skipOffstage: false);
    expect(bannerText, findsOneWidget);
    expect(find.byType(DiscussionCard), findsWidgets);

    final tabBar = tester.getRect(find.byType(TabBar));
    final bannerTop = tester.getTopLeft(bannerText).dy;
    expect(bannerTop, greaterThan(tabBar.bottom),
        reason: '横幅必须在 Tab 栏下方，不能压在标题栏上（bannerTop=$bannerTop, '
            'tabBarBottom=${tabBar.bottom}）');

    // 横幅在列表内容里：把列表滚上去，横幅跟着一起滚。
    final listScroll = tester.state<ScrollableState>(find
        .descendant(
            of: find.byType(CustomScrollView).first,
            matching: find.byType(Scrollable))
        .first);
    final before = tester.getTopLeft(bannerText).dy;
    // 夹具里的帖子不多，可滚距离有限；滚动量与横幅位移必须一致。
    final target = listScroll.position.maxScrollExtent.clamp(0.0, 120.0);
    expect(target, greaterThan(20), reason: '列表需要有可滚动空间才能验证跟随滚动');
    listScroll.position.jumpTo(target);
    await tester.pumpAndSettle();

    final after = tester.getTopLeft(bannerText).dy;
    expect(before - after, closeTo(target, 2),
        reason: '横幅应随列表一起上滚，而不是钉住不动');
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置里关掉开关后首页不再出现横幅', (tester) async {
    final settings = await pumpHome(tester);
    expect(find.byType(CheckinBanner), findsWidgets);

    await settings.setShowCheckinBanner(false);
    await tester.pumpAndSettle();

    final bannerText = find.text('签到领积分 +5', skipOffstage: false);
    expect(bannerText, findsNothing);
  });
}
