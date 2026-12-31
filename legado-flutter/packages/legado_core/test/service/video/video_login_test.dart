import 'dart:convert';
import 'dart:io';

import 'package:legado_core/src/service/video/video_fetch_service.dart';
import 'package:legado_core/src/service/video/video_login_service.dart';
import 'package:legado_core/src/service/video/video_source_service.dart';
import 'package:legado_core/src/store/database.dart';
import 'package:legado_core/src/store/store.dart';
import 'package:test/test.dart';

import '../../store/store_test_support.dart';

/// `Video.Login.*` 背后的服务语义：与书源登录同一套契约，主键是 `videoSourceUrl`，
/// 登录态与抓取共用同一个 NetClient / cookies.json。
void main() {
  late Directory home;
  late HttpServer server;
  late String base;
  late LegadoDatabase db;
  late StoreDaos daos;
  late VideoFetchService fetch;
  late VideoLoginService login;
  late VideoSourceService sources;
  String? lastCookie;
  String? lastUserAgent;
  String? lastMethod;
  String? lastBody;
  String? lastContentType;

  setUp(() async {
    home = await Directory.systemTemp.createTemp('legado-video-login');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      final response = request.response;
      final path = request.uri.path;
      lastCookie = request.headers.value('cookie');
      lastUserAgent = request.headers.value('user-agent');
      lastMethod = request.method;
      lastContentType = request.headers.value('content-type');
      lastBody = await utf8.decoder.bind(request).join();
      if (path == '/login') {
        response.headers.add('set-cookie', 'sid=web-login; Path=/');
        response.write('ok');
      } else if (path == '/needlogin') {
        response.write('NEED_LOGIN');
      } else if (path == '/home') {
        response.write('welcome');
      } else {
        response.write('home');
      }
      await response.close();
    });

    db = openTestDb();
    daos = StoreDaos(db.db);
    sources = VideoSourceService(daos, allowLocal: true);
    fetch = VideoFetchService(daos: daos, allowLocal: true)..setHomeDir(home.path);
    login = VideoLoginService(daos: daos, fetch: fetch);
  });

  tearDown(() async {
    fetch.close();
    db.close();
    await server.close(force: true);
    if (home.existsSync()) home.deleteSync(recursive: true);
  });

  void saveSource(String url, Map<String, Object?> extra) {
    sources.save(jsonEncode({
      'videoSourceUrl': url,
      'videoSourceName': '登录假站',
      'ruleVideoPlay': {'streams': '[]'},
      ...extra,
    }));
  }

  test('Profile 按 loginUrl 形态判定 kind', () {
    saveSource('$base/s1', {'loginUrl': '<js>1</js>'});
    saveSource('$base/s2', {'loginUrl': '$base/login,{"method":"POST","body":"u=1"}'});
    saveSource('$base/s3', {'loginUrl': '$base/login'});
    saveSource('$base/s4', {});
    expect(login.profile('$base/s1').kind, 'js');
    expect(login.profile('$base/s2').kind, 'request');
    expect(login.profile('$base/s3').kind, 'page');
    expect(login.profile('$base/s4').kind, 'header');
  });

  test('page 登录返回 openUrl；Check 无 cookie 判需要登录', () async {
    saveSource('$base/p', {'loginUrl': '$base/login'});
    final result = await login.login('$base/p', {});
    expect(result.ok, true);
    expect(result.loggedIn, false);
    expect(result.openUrl, '$base/login');

    final probe = await login.check('$base/p', '$base/home');
    expect(probe.needLogin, true);
    expect(probe.detail, contains('没有登录 cookie'));
  });

  test('SaveHeader 提取 Cookie 导入、请求头合并、清空只删粘贴头', () async {
    saveSource('$base/h', {
      'header': '{"X-Base":"1"}',
    });
    const header = 'Cookie: uid=42; token=zzz\nUser-Agent: PastedUA';
    final saved = await login.saveHeader('$base/h', header);
    expect(saved.ok, true);
    expect(saved.loggedIn, true);
    expect(login.header('$base/h'), header);
    expect(login.profile('$base/h').hasCookie, true);

    final merged = await fetch.headersOfAsync(fetch.requireSource('$base/h'));
    expect(merged['X-Base'], '1');
    expect(merged['user-agent'], 'PastedUA');

    // 真正发请求时 Cookie 与粘贴头都要带上。
    await fetch.requestUrl(fetch.requireSource('$base/h'), '$base/home');
    expect(lastCookie, contains('uid=42'));
    expect(lastUserAgent, 'PastedUA');

    final cleared = await login.saveHeader('$base/h', '');
    expect(cleared.message, contains('已清除'));
    expect(login.header('$base/h'), '');
  });

  test('结构化 jar：整体替换本站 cookie、清粘贴头 Cookie 行、UA 同落', () async {
    saveSource('$base/jar', {'loginUrl': '$base/login'});
    await login.saveHeader('$base/jar', 'Cookie: uid=old\nX-Token: abc');

    final jar = jsonEncode([
      {
        'name': 'sid',
        'value': 'v2',
        'domain': '127.0.0.1',
        'hostOnly': true,
        'path': '/',
        'secure': false,
        'httpOnly': true,
      },
    ]);
    const ua = 'Mozilla/5.0 (Linux; Android 17) WebViewUA';
    final result = await login.importWebCookies('$base/jar', 'sid=v2', ua, jarJson: jar);
    expect(result.ok, true);
    expect(result.loggedIn, true);

    await login.check('$base/jar', '$base/home');
    expect(lastCookie, 'sid=v2');
    expect(lastCookie, isNot(contains('uid=old')));

    final header = login.header('$base/jar');
    expect(header.contains('Cookie:'), false);
    expect(header, contains('X-Token: abc'));

    // UA 覆盖表随 cookies.json 一起落盘。
    await login.check('$base/jar', '$base/home');
    expect(lastUserAgent, ua);
    final saved = File('${home.path}/cookies.json').readAsStringSync();
    expect(saved, contains('userAgents'));
    expect(saved, contains(ua));
  });

  test('扁平 cookie 兜底按视频源地址落库', () async {
    saveSource('$base/flat', {'loginUrl': '$base/login'});
    final result = await login.importWebCookies('$base/flat', 'a=1; b=2', '');
    expect(result.ok, true);
    expect(result.cookieMask, contains('a=***'));
    await login.check('$base/flat', '$base/home');
    expect(lastCookie, contains('a=1'));
  });

  test('ImportWebTokens 落 v_video_<videoSourceUrl>_<key>，空值清除', () async {
    saveSource('$base/tok', {'loginUrl': '$base/login'});
    final result = await login.importWebTokens('$base/tok', {
      'access_token': 'tok-abc',
      'refresh_token': 'ref-xyz',
    });
    expect(result.ok, true);
    expect(result.loggedIn, true);
    expect(daos.cache.get('v_video_$base/tok_access_token')?.value, 'tok-abc');
    expect(daos.cache.get('v_video_$base/tok_refresh_token')?.value, 'ref-xyz');

    await login.importWebTokens('$base/tok', {'access_token': ''});
    expect(daos.cache.get('v_video_$base/tok_access_token'), isNull);
  });

  test('LoginHeaders 合并源 header 与粘贴头，剔除 Cookie', () async {
    saveSource('$base/LoginHeaders', {'header': '{"X-Base":"1"}'});
    await login.saveHeader('$base/LoginHeaders', 'Cookie: uid=7\nX-Token: abc');
    final headers = await login.loginHeaders('$base/LoginHeaders');
    expect(headers.containsKey('cookie'), false);
    expect(headers.containsKey('user-agent'), false);
    expect(headers['X-Base'], '1');
    expect(headers['x-token'], 'abc');
  });

  test('request 形态登录：按 URL 规则发 POST 并收下 set-cookie', () async {
    saveSource('$base/req', {
      'loginUrl': '$base/login,{"method":"POST","body":"u=admin&p=123"}',
    });
    final result = await login.login('$base/req', {});
    expect(result.ok, true);
    expect(result.loggedIn, true);
    expect(lastMethod, 'POST');
    expect(lastBody, contains('u=admin'));
    expect(lastContentType, contains('application/x-www-form-urlencoded'));
    expect(login.profile('$base/req').hasCookie, true);
  });

  test('js 形态登录：脚本用 java.post 发请求，cookie 由 CookieStore 收下', () async {
    saveSource('$base/js', {
      'loginUrl': "@js:java.post('$base/login', 'u=script'); return 'script-ok';",
    });
    final result = await login.login('$base/js', {});
    expect(result.ok, true);
    expect(result.loggedIn, true);
    expect(result.output, 'script-ok');
    expect(lastMethod, 'POST');
    expect(lastBody, contains('u=script'));
  });

  test('Check 以 loginCheckJs 为准（返回 true = 需要登录）', () async {
    saveSource('$base/chk', {
      'loginCheckJs': "@js:return result.indexOf('NEED_LOGIN') >= 0;",
    });
    final need = await login.check('$base/chk', '$base/needlogin');
    expect(need.needLogin, true);
    expect(need.detail, contains('loginCheckJs'));

    final ok = await login.check('$base/chk', '$base/home');
    expect(ok.needLogin, false);
  });

  test('Clear：withForm=false 保留粘贴头，withForm=true 连粘贴头一起删', () async {
    saveSource('$base/clr', {'loginUrl': '$base/login'});
    await login.saveHeader('$base/clr', 'Cookie: sid=x\nX-Token: keep');
    await login.clear('$base/clr', false);
    expect(login.header('$base/clr'), contains('X-Token: keep'));
    expect(login.profile('$base/clr').hasCookie, false);

    await login.clear('$base/clr', true);
    expect(login.header('$base/clr'), '');
  });
}
