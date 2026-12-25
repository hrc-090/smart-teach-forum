import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_teach_client/core/models.dart';
import 'package:smart_teach_client/features/discussion/discussion_page.dart';

Post _post({
  bool canEdit = false,
  bool canFlag = false,
  bool canDelete = false,
  int revisionCount = 1,
  bool canViewEditHistory = false,
  List<Map<String, dynamic>> warnings = const [],
  List<Map<String, dynamic>> included = const [],
}) {
  final doc = ApiDocument({
    'data': {
      'type': 'posts',
      'id': '77',
      'attributes': {
        'number': 3,
        'contentHtml': '<p>测试正文</p>',
        'canEdit': canEdit,
        'canFlag': canFlag,
        'canDelete': canDelete,
        'revisionCount': revisionCount,
        'canViewEditHistory': canViewEditHistory,
      },
      'relationships': {
        'user': {
          'data': {'type': 'users', 'id': '1'}
        },
        if (warnings.isNotEmpty)
          'warnings': {
            'data': [
              for (final w in warnings)
                {'type': 'warnings', 'id': w['id']}
            ]
          },
      },
    },
    'included': [
      {
        'type': 'users',
        'id': '1',
        'attributes': {'username': 'author', 'displayName': '作者'},
      },
      for (final w in warnings) {'type': 'warnings', ...w},
      ...included,
    ],
  })..indexIncluded();
  return Post.fromJson(doc.data!, doc);
}

Widget _wrap(Widget child) => MaterialApp(
      home: Scaffold(body: SingleChildScrollView(child: child)),
    );

PostTile _tile(
  Post post, {
  VoidCallback? onEdit,
  VoidCallback? onEditHistory,
  VoidCallback? onDelete,
  VoidCallback? onReport,
}) =>
    PostTile(
      post: post,
      isHighlighted: false,
      onImageTap: (_, __) {},
      onFloorLink: (_, __) {},
      onUserLink: (_) {},
      onAuthorTap: null,
      onReply: () {},
      onQuote: (_) {},
      onCopyLink: () {},
      onVote: (_, __) {},
      onReact: () {},
      onEdit: onEdit,
      onEditHistory: onEditHistory,
      onDelete: onDelete,
      onReport: onReport,
    );

void main() {
  testWidgets('有站务警告时楼层内显示警告条和公开说明', (tester) async {
    final post = _post(
      warnings: [
        {
          'id': '900',
          'attributes': {
            'strikes': 2,
            'public_comment': '<p>请注意言辞</p>',
            'createdAt': '2026-12-01T10:00:00+00:00',
            'hiddenAt': null,
          },
          'relationships': {
            'addedByUser': {
              'data': {'type': 'users', 'id': '9'}
            },
          },
        }
      ],
      included: [
        {
          'type': 'users',
          'id': '9',
          'attributes': {'username': 'mod', 'displayName': '管理员'},
        },
      ],
    );

    await tester.pumpWidget(_wrap(_tile(post)));
    await tester.pumpAndSettle();

    expect(find.text('站务警告'), findsOneWidget);
    expect(find.text('记 2 分'), findsOneWidget);
    expect(find.textContaining('请注意言辞'), findsOneWidget);
  });

  testWidgets('记 0 分的警告同样显示记分', (tester) async {
    final post = _post(
      warnings: [
        {
          'id': '901',
          'attributes': {
            'strikes': 0,
            'public_comment': '<p>口头提醒</p>',
            'createdAt': '2026-12-02T10:00:00+00:00',
            'hiddenAt': null,
          },
        }
      ],
    );

    await tester.pumpWidget(_wrap(_tile(post)));
    await tester.pumpAndSettle();

    expect(find.text('站务警告'), findsOneWidget);
    expect(find.text('记 0 分'), findsOneWidget);
    expect(find.textContaining('口头提醒'), findsOneWidget);
  });

  testWidgets('无警告时不会出现警告条', (tester) async {
    await tester.pumpWidget(_wrap(_tile(_post())));
    await tester.pumpAndSettle();
    expect(find.text('站务警告'), findsNothing);
  });

  testWidgets('有编辑记录回调时菜单可以打开', (tester) async {
    final post = _post(revisionCount: 3, canViewEditHistory: true);
    var opened = false;

    await tester.pumpWidget(_wrap(_tile(post, onEditHistory: () => opened = true)));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.more_horiz));
    await tester.pumpAndSettle();
    expect(find.text('编辑记录'), findsOneWidget);

    await tester.tap(find.text('编辑记录'));
    await tester.pumpAndSettle();
    expect(opened, isTrue);
  });

  testWidgets('可删除时菜单出现「删除回复」并回调', (tester) async {
    final post = _post(canDelete: true);
    var deleted = false;

    await tester.pumpWidget(_wrap(_tile(post, onDelete: () => deleted = true)));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.more_horiz));
    await tester.pumpAndSettle();
    expect(find.text('删除回复'), findsOneWidget);

    await tester.tap(find.text('删除回复'));
    await tester.pumpAndSettle();
    expect(deleted, isTrue);
  });

  testWidgets('自己的回复能编辑时，没编辑过也要有「编辑」入口', (tester) async {
    // 回归：菜单原先只在「有编辑记录或能删除」时才出现，导致自己刚发的
    // 回复（canEdit=true、revisionCount=0、不能删）根本点不到编辑。
    final post = _post(canEdit: true);
    var edited = false;

    await tester.pumpWidget(_wrap(_tile(post, onEdit: () => edited = true)));
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.more_horiz), findsOneWidget);
    await tester.tap(find.byIcon(Icons.more_horiz));
    await tester.pumpAndSettle();
    expect(find.text('编辑'), findsOneWidget);

    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    expect(edited, isTrue);
  });

  testWidgets('只能举报的楼层也要有菜单和「举报」', (tester) async {
    final post = _post(canFlag: true);
    var reported = false;

    await tester.pumpWidget(_wrap(_tile(post, onReport: () => reported = true)));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.more_horiz));
    await tester.pumpAndSettle();
    expect(find.text('举报'), findsOneWidget);

    await tester.tap(find.text('举报'));
    await tester.pumpAndSettle();
    expect(reported, isTrue);
  });

  testWidgets('既不能删也没有编辑记录时不显示更多按钮', (tester) async {
    await tester.pumpWidget(_wrap(_tile(_post())));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.more_horiz), findsNothing);
  });
}
