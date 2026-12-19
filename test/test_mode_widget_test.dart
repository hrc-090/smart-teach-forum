import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_teach_client/core/api_client.dart';
import 'package:smart_teach_client/core/models.dart';
import 'package:smart_teach_client/core/services/app_state.dart';
import 'package:smart_teach_client/features/discussion/discussion_page.dart';
import 'package:smart_teach_client/features/home/home_page.dart';
import 'package:smart_teach_client/features/notifications/notifications_page.dart';
import 'package:smart_teach_client/features/profile/profile_page.dart';
import 'package:smart_teach_client/features/profile/user_page.dart';
import 'package:smart_teach_client/features/tags/tag_discussions_page.dart';
import 'package:smart_teach_client/features/tags/tags_page.dart';
import 'package:smart_teach_client/widgets/discussion_card.dart';

final List<Uri> _requests = [];

http.Response _emptyJson() => http.Response.bytes(
      utf8.encode('{"data":[],"included":[]}'),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

Future<void> _pump(
  WidgetTester tester,
  SettingsState settings,
  AuthState auth,
  Widget home, {
  Size size = const Size(390, 844),
}) async {
  tester.binding.window.physicalSizeTestValue = size;
  tester.binding.window.devicePixelRatioTestValue = 1.0;
  addTearDown(tester.binding.window.clearPhysicalSizeTestValue);
  addTearDown(tester.binding.window.clearDevicePixelRatioTestValue);

  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthState>.value(value: auth),
        ChangeNotifierProvider<SettingsState>.value(value: settings),
      ],
      child: MaterialApp(home: home),
    ),
  );
  await _settle(tester);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 16; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

Future<(AuthState, SettingsState)> _states() async {
  SharedPreferences.setMockInitialValues({});
  final auth = AuthState();
  final settings = SettingsState();
  await Future.wait([auth.load(), settings.load()]);
  return (auth, settings);
}

void main() {
  setUp(() {
    _requests.clear();
    ApiClient.instance.httpClient = MockClient((request) async {
      _requests.add(request.url);
      return _emptyJson();
    });
  });

  tearDown(() {
    ApiClient.instance.httpClient = http.Client();
  });

  testWidgets('测试首页：示例讨论不请求网络，点卡片直接进入测试详情', (tester) async {
    final (auth, settings) = await _states();
    await settings.setTestHome(true);
    expect(settings.testPostDetail, isFalse);

    await _pump(tester, settings, auth, const HomePage(),
        size: const Size(390, 1400));

    expect(_requests, isEmpty);
    expect(find.text('测试帖子详情：功能测试与富文本示例'), findsWidgets);
    for (final label in ['超级置顶', '置顶', '板块置顶']) {
      expect(
        find.descendant(
          of: find.byType(DiscussionCard),
          matching: find.byTooltip(label),
        ),
        findsOneWidget,
        reason: '首页示例应同时展示 $label 样式',
      );
    }

    await tester.tap(find.text('测试帖子详情：功能测试与富文本示例').first);
    await _settle(tester);

    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(find.text('测试帖子详情：功能测试与富文本示例'), findsWidgets);
    expect(_requests, isEmpty, reason: '测试首页与测试详情都不应访问论坛接口');
    expect(tester.takeException(), isNull);
  });

  testWidgets('测试帖子详情：即使开关关闭，测试首页点入也进入示例详情', (tester) async {
    final (auth, settings) = await _states();
    await settings.setTestHome(true);
    await settings.setTestPostDetail(false);

    await _pump(tester, settings, auth, const HomePage());
    await tester.tap(find.text('测试帖子详情：功能测试与富文本示例').first);
    await _settle(tester);

    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(find.byType(PostTile), findsWidgets);
    expect(_requests, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('测试帖子详情：点楼层提及弹窗看原回复且不请求网络', (tester) async {
    final (auth, settings) = await _states();
    await settings.setTestPostDetail(true);

    await _pump(
      tester,
      settings,
      auth,
      const DiscussionPage(discussionId: 'real-discussion-id'),
      size: const Size(390, 1800),
    );

    final mention = find.text('@回复用户 #2');
    expect(mention, findsOneWidget);
    await tester.tap(mention);
    await _settle(tester);

    expect(find.byType(Dialog), findsOneWidget);
    expect(find.text('@回复用户 #2'), findsNWidgets(2));
    expect(find.text('这是第 2 楼的示例回复，用于检查回复正文、作者头像与楼层操作栏。'),
        findsOneWidget);
    expect(_requests, isEmpty, reason: '提及弹窗的原文也应来自本地 fixture');
    expect(tester.takeException(), isNull);
  });

  testWidgets('测试帖子详情开关：普通入口也用示例详情且不请求', (tester) async {
    final (auth, settings) = await _states();
    await settings.setTestPostDetail(true);

    await _pump(
      tester,
      settings,
      auth,
      const DiscussionPage(discussionId: 'real-discussion-id'),
    );

    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(find.text('测试帖子详情：功能测试与富文本示例'), findsWidgets);
    expect(find.byType(PostTile), findsWidgets);
    expect(_requests, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('测试个人主页：资料、徽章与主题都使用示例数据', (tester) async {
    final (auth, settings) = await _states();
    await settings.setTestUserProfile(true);
    final realUser = ForumUser.fromJson(<String, dynamic>{
      'id': 'real-user',
      'attributes': {
        'username': 'real_user',
        'displayName': '真实用户',
      },
    });

    await _pump(tester, settings, auth, UserPage(user: realUser));

    expect(find.text('测试用户'), findsWidgets);
    expect(find.text('正在检查离线页面排版'), findsOneWidget);
    expect(find.text('测试员'), findsOneWidget);
    expect(find.text('1280'), findsOneWidget);
    expect(find.text('真实用户'), findsNothing);
    expect(_requests, isEmpty);

    await tester.tap(find.widgetWithText(Tab, '徽章'));
    await _settle(tester);
    expect(find.text('测试先锋'), findsOneWidget);
    expect(_requests, isEmpty);

    await tester.tap(find.widgetWithText(Tab, '主题'));
    await _settle(tester);
    expect(find.text('测试个人主页 · 主题列表示例'), findsWidgets);
    expect(_requests, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('测试通知：游客也能看到示例通知并筛选分类', (tester) async {
    final (auth, settings) = await _states();
    await settings.setTestNotifications(true);

    await _pump(tester, settings, auth, const NotificationsPage());

    expect(find.byType(Dismissible), findsNWidgets(5));
    expect(find.text('全部已读'), findsOneWidget);
    expect(_requests, isEmpty);

    await tester.tap(find.text('点赞'));
    await _settle(tester);
    expect(find.byType(Dismissible), findsNWidgets(2));

    await tester.tap(find.text('回应'));
    await _settle(tester);
    expect(find.byType(Dismissible), findsOneWidget);

    expect(_requests, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('测试通知：点开示例通知进入测试帖子详情', (tester) async {
    final (auth, settings) = await _states();
    await settings.setTestNotifications(true);

    await _pump(tester, settings, auth, const NotificationsPage());
    await tester.tap(find.byType(Dismissible).first);
    await _settle(tester);

    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(find.text('测试帖子详情：功能测试与富文本示例'), findsWidgets);
    expect(_requests, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('测试板块：展示示例板块，进入子版后展示示例讨论', (tester) async {
    final (auth, settings) = await _states();
    await settings.setTestTags(true);

    await _pump(tester, settings, auth, const TagsPage());

    expect(find.text('功能测试'), findsOneWidget);
    expect(find.text('经验交流'), findsOneWidget);
    expect(find.text('站务公告'), findsOneWidget);
    expect(find.text('示例子版'), findsOneWidget);
    expect(find.text('排版检查'), findsOneWidget);
    expect(_requests, isEmpty);

    await tester.tap(find.text('示例子版'));
    await _settle(tester);

    expect(find.byType(TagDiscussionsPage), findsOneWidget);
    expect(find.text('测试帖子详情：功能测试与富文本示例'), findsWidgets);
    expect(_requests, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('「我的」页功能测试卡片：五个开关可切换并打开测试个人主页', (tester) async {
    final (auth, settings) = await _states();

    await _pump(
      tester,
      settings,
      auth,
      const ProfilePage(),
      size: const Size(800, 2600),
    );

    expect(find.text('功能测试'), findsOneWidget);
    for (final label in ['测试首页', '测试个人主页', '测试帖子详情', '测试通知', '测试板块']) {
      final tile = tester.widget<SwitchListTile>(
        find.widgetWithText(SwitchListTile, label),
      );
      expect(tile.value, isFalse, reason: '$label 默认关闭');
    }
    expect(find.text('打开测试个人主页'), findsNothing);
    expect(_requests, isEmpty);

    for (final label in ['测试首页', '测试个人主页', '测试帖子详情', '测试通知', '测试板块']) {
      await tester.tap(find.text(label));
      await tester.pump(const Duration(milliseconds: 150));
    }

    expect(settings.testHome, isTrue);
    expect(settings.testUserProfile, isTrue);
    expect(settings.testPostDetail, isTrue);
    expect(settings.testNotifications, isTrue);
    expect(settings.testTags, isTrue);
    expect(find.text('打开测试个人主页'), findsOneWidget);

    await tester.tap(find.text('打开测试个人主页'));
    await _settle(tester);
    expect(find.byType(UserPage), findsOneWidget);
    expect(find.text('测试用户'), findsWidgets);
    expect(_requests, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
