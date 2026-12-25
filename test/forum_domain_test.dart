import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_teach_client/core/api_client.dart';
import 'package:smart_teach_client/core/config.dart';
import 'package:smart_teach_client/core/models.dart';
import 'package:smart_teach_client/core/services/app_state.dart';
import 'package:smart_teach_client/core/utils.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const site = 'https://stcn.tjhzzc.cn';
  const old = 'https://forum.smart-teach.cn';
  late ApiClient api;

  setUp(() {
    api = ApiClient.instance;
  });

  tearDown(() {
    api.logout();
    api.onSessionRefreshed = null;
    api.httpClient = http.Client();
  });

  test('API 和登录使用新站，旧站及相似地址不接收凭据', () async {
    expect(AppConfig.loginPath, '$site/auth/passport');
    expect(AppConfig.isForumOrigin(Uri.parse(AppConfig.loginPath)), isTrue);
    var calls = 0;
    api.httpClient = MockClient((request) async {
      calls++;
      expect(request.url.origin, site);
      expect(request.url.path, '/api/discussions');
      expect(request.url.queryParameters['page[offset]'], '20');
      return http.Response('{"data":[]}', 200);
    });
    await api.get('/discussions', query: {'page[offset]': '20'});
    for (final host in [
      old,
      '$site.example.org',
      '$site:8080',
      'http://stcn.tjhzzc.cn',
    ]) {
      expect(AppConfig.isForumOrigin(Uri.parse(host)), isFalse);
      await expectLater(api.get('$host/api'), throwsA(isA<ApiException>()));
    }
    expect(calls, 1);
  });

  test('旧站凭据不会跨域恢复，草稿和阅读进度保留', () async {
    const progress = '${AppConfig.kReadProgressPrefix}42';
    SharedPreferences.setMockInitialValues({
      AppConfig.kToken: 'old',
      AppConfig.kSessionCookie: 'flarum_session=old',
      AppConfig.kCsrfToken: 'old',
      AppConfig.kUserId: '7',
      AppConfig.kDraftComposeContent: '草稿',
      progress: 8,
    });
    final auth = AuthState();
    await auth.load();
    final prefs = await SharedPreferences.getInstance();
    expect(auth.isLoggedIn, isFalse);
    expect(auth.userId, isNull);
    expect(api.isLoggedIn, isFalse);
    expect(prefs.getString(AppConfig.kCsrfToken), isNull);
    expect(prefs.getString(AppConfig.kDraftComposeContent), '草稿');
    expect(prefs.getInt(progress), 8);
    expect(prefs.getString(AppConfig.kAuthOrigin), site);

    await prefs.setString(AppConfig.kSessionCookie, 'flarum_session=new');
    await auth.load();
    expect(api.sessionCookie, 'flarum_session=new');
  });

  test('新旧域名都不生成外链预览，外站查询参数中的域名不影响判断', () {
    const html =
        '<p><a href="$site/d/42">新</a></p>'
        '<p><a href="$old/d/42">旧</a></p>'
        '<p><a href="https://example.org/?site=stcn.tjhzzc.cn">外部</a></p>';
    final links = splitHtmlBlocks(html).where((block) => block.isLink);
    expect(links.single.link!.url, 'https://example.org/?site=stcn.tjhzzc.cn');
    expect(resolveAssetUrl('/assets/a.png'), '$site/assets/a.png');
  });

  test('分享链接迁移保留楼层、参数和锚点', () {
    String share(String? url) => Discussion.fromJson({
      'id': '42',
      'attributes': {'shareUrl': url},
    }, ApiDocument({})).shareUrl;
    expect(share(null), '$site/d/42');
    expect(share('/d/42/2'), '$site/d/42/2');
    expect(share('$old/d/42/3?a=1#post'), '$site/d/42/3?a=1#post');
    expect(share('//forum.smart-teach.cn/d/42'), '$site/d/42');
    expect(share('https://example.org/?next=$old'), 'https://example.org/?next=$old');
  });

  test('旧帖正文、头像和预览图片使用新站，外链和登录站保持原地址', () {
    const external = 'https://example.org/?url=$old/d/42';
    const login = 'https://auth.smart-teach.cn/login';
    const html = '<p><a href="$old/d/42/3?a=1&amp;b=2#post">帖子</a>'
        '<a href="$external">外部</a><a href="$login">登录</a></p>';
    final result = resolveHtmlAssets(html);
    expect(result, contains('href="$site/d/42/3?a=1&amp;b=2#post"'));
    expect(result, contains('href="$external"'));
    expect(result, contains('href="$login"'));
    expect(resolveAssetUrl('$old/assets/avatars/u.png'), '$site/assets/avatars/u.png');
    expect(resolveAssetUrl('//cdn.example.org/file.png'), 'https://cdn.example.org/file.png');
    expect(extractImageUrls('<img src="$old/assets/files/a.png">'),
        ['$site/assets/files/a.png']);
  });
}
