import 'dart:convert';
import 'dart:io';

import 'package:legado_core/src/kernel/module.dart';
import 'package:legado_core/src/kernel/registry.dart';
import 'package:legado_core/src/service/login/login_module.dart';
import 'package:legado_core/src/service/shelf/shelf_module.dart';
import 'package:legado_core/src/service/source/source_fetch_module.dart';
import 'package:legado_core/src/service/source/source_module.dart';
import 'package:legado_core/src/store/store.dart';
import 'package:test/test.dart';

/// `SourceLogin.*` 七个方法的端到端测试。
///
/// 用真实 HttpServer：cookie 是网络层写的，mock 掉就等于没测登录。
void main() {
  late Directory home;
  late StoreModule store;
  late ShelfModule shelf;
  late SourceModule source;
  late SourceFetchModule fetch;
  late LoginModule login;
  late Registry registry;
  late HttpServer server;
  late String base;

  /// 服务端最近一次收到的 Cookie / UA：验证「内核真的把这些头发出去了」，
  /// 只断言内存里的 cookie 容器是不够的（顶掉登录态的正是发送环节）。
  String? lastCookie;
  String? lastUserAgent;

  LegadoContext ctx() =>
      LegadoContext(homeDir: home.path, version: 'test', host: 'test');

  setUp(() async {
    home = await Directory.systemTemp.createTemp('legado-login');
    store = StoreModule();
    await store.migrate(ctx());
    registry = Registry();
    shelf = ShelfModule();
    shelf.register(registry, ctx());
    source = SourceModule();
    source.register(registry, ctx());
    fetch = SourceFetchModule();
    fetch.register(registry, ctx());
    login = LoginModule();
    login.register(registry, ctx());

    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      final response = request.response;
      final path = request.uri.path;
      lastCookie = request.headers.value('cookie');
      lastUserAgent = request.headers.value('user-agent');
      if (path == '/login') {
        response.headers.add('set-cookie', 'sid=abc123; Path=/');
        response.write('ok');
      } else if (path == '/probe') {
        response.write('请登录');
      } else {
        response.write('home');
      }
      await response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await login.close();
    await fetch.close();
    await source.close();
    await shelf.close();
    await store.close();
    if (home.existsSync()) home.deleteSync(recursive: true);
  });

  Future<Object?> call(String method, [List<Object?> args = const []]) =>
      registry.invoke(method, args);

  Future<Map<String, Object?>> callMap(String method,
          [List<Object?> args = const []]) async =>
      (await call(method, args) as Map).cast<String, Object?>();

  Future<int> addSource({
    required String url,
    String? loginUrl,
    String? loginUi,
    String? loginCheckJs,
    String jsLib = '',
  }) async {
    final raw = jsonEncode(<String, Object?>{
      'bookSourceUrl': url,
      'bookSourceName': '登录源',
      'bookSourceGroup': '测试',
      'enabled': true,
      'searchUrl': '$url/search?q={{key}}',
      if (loginUrl != null) 'loginUrl': loginUrl,
      if (loginUi != null) 'loginUi': loginUi,
      if (loginCheckJs != null) 'loginCheckJs': loginCheckJs,
      if (jsLib.isNotEmpty) 'jsLib': jsLib,
      'ruleSearch': jsonEncode(<String, Object?>{
        'bookList': 'li',
        'name': 'a@text',
        'bookUrl': 'a@href',
      }),
    });
    final saved = await callMap('Source.Save', [
      0,
      '登录源',
      '测试',
      url,
      '',
      raw,
      true,
      0,
    ]);
    return saved['id'] as int;
  }

  test('Profile 按 loginUrl 形态判定登录方式', () async {
    final jsId = await addSource(url: '$base/s1', loginUrl: '<js>1</js>');
    final reqId = await addSource(
      url: '$base/s2',
      loginUrl: '$base/login,{"method":"POST","body":"u=1"}',
    );
    final pageId = await addSource(url: '$base/s3', loginUrl: '$base/login');
    final headerId = await addSource(url: '$base/s4');

    expect((await callMap('SourceLogin.Profile', [jsId]))['kind'], 'js');
    expect((await callMap('SourceLogin.Profile', [reqId]))['kind'], 'request');
    expect((await callMap('SourceLogin.Profile', [pageId]))['kind'], 'page');
    expect((await callMap('SourceLogin.Profile', [headerId]))['kind'], 'header');
  });

  test('Profile 解析 loginUi 字段并回报 cookie 状态', () async {
    final id = await addSource(
      url: '$base/s5',
      loginUrl: '<js>1</js>',
      loginUi: jsonEncode(<String, Object?>{
        'chars': [
          {'name': '账号', 'type': 'text'},
          {'name': '密码', 'type': 'password'},
          {'name': '登录', 'type': 'button', 'action': '@js:1'},
        ],
      }),
      loginCheckJs: '@js:result.indexOf("请登录") >= 0',
    );
    final profile = await callMap('SourceLogin.Profile', [id]);
    expect((profile['fields'] as List), hasLength(3));
    expect(profile['hasCookie'], false);
    expect(profile['kind'], 'js');
    expect('${profile['checkJs']}', contains('请登录'));
  });

  test('Profile 解析顶层数组形态的 loginUi（字段表约定 RowUi[]）', () async {
    // 回归：内核早期只认 {"chars":[...]}，导致顶层数组源（含 pica）解析出
    // 空字段 → 登录页无输入框 → 脚本里 email/password 未定义。
    final id = await addSource(
      url: '$base/s5b',
      loginUrl: '<js>1</js>',
      loginUi: jsonEncode(<Object?>[
        {'name': 'email', 'type': 'text'},
        {'name': 'password', 'type': 'password'},
      ]),
    );
    final profile = await callMap('SourceLogin.Profile', [id]);
    final fields = (profile['fields'] as List).cast<Map>();
    expect(fields, hasLength(2));
    expect(fields.map((f) => f['name']), containsAll(['email', 'password']));
    expect(fields.first['type'], 'text');
  });

  test('js 登录脚本能拿到顶层数组 loginUi 注入的表单变量', () async {
    // 端到端钉死整条链路：Profile 解析字段 → 页面收集 form → _runScript 注入。
    // 直接调 Login 传字段名 email/password，验证脚本读到的是用户填的值。
    final id = await addSource(
      url: '$base/s5c',
      loginUrl:
          '<js>(function(){ java.ajax("$base/login"); return String(email) + "|" + String(password); })()</js>',
      loginUi: jsonEncode(<Object?>[
        {'name': 'email', 'type': 'text'},
        {'name': 'password', 'type': 'password'},
      ]),
    );
    final result = await callMap('SourceLogin.Login', [
      id,
      {'email': 'me@example.com', 'password': 'secret'},
    ]);
    expect(result['ok'], true);
    expect('${result['output']}', 'me@example.com|secret');
  });

  test('js 脚本登录：Set-Cookie 收下并落盘', () async {
    final id = await addSource(
      url: '$base/s6',
      loginUrl: '<js>java.ajax("$base/login")</js>',
    );
    final result = await callMap('SourceLogin.Login', [
      id,
      {'账号': 'u', '密码': 'p'},
    ]);
    expect(result['ok'], true);
    expect(result['loggedIn'], true);
    expect('${result['cookieMask']}', contains('sid=***'));

    final profile = await callMap('SourceLogin.Profile', [id]);
    expect(profile['hasCookie'], true);

    // 登录态必须能跨进程：cookies.json 落盘是唯一途径。
    final cookieFile = File('${home.path}/cookies.json');
    expect(cookieFile.existsSync(), true);
    expect(cookieFile.readAsStringSync(), contains('abc123'));
  });

  test('URL 规则（request）登录', () async {
    final id = await addSource(
      url: '$base/s7',
      loginUrl: '$base/login,{"method":"POST","body":"u={{账号}}"}',
    );
    final result = await callMap('SourceLogin.Login', [
      id,
      {'账号': 'u'},
    ]);
    expect(result['ok'], true);
    expect(result['loggedIn'], true);
  });

  test('page 方式返回 openUrl，不假装登录成功', () async {
    final id = await addSource(url: '$base/s8', loginUrl: '$base/login');
    final result = await callMap('SourceLogin.Login', [id, const {}]);
    expect('${result['openUrl']}', '$base/login');
    expect(result['loggedIn'], false);
    expect('${result['message']}', contains('网页登录'));
  });

  test('网页登录：导入浏览器完整 cookie 串（含 HttpOnly 项）并落盘', () async {
    final id = await addSource(url: '$base/s8w', loginUrl: '$base/login');
    // 浏览器 getCookie 返回的是扁平串，HttpOnly 项与普通项无法区分，
    // 一律整串导入；这里传一个普通串即可验证通路。
    final result = await callMap('SourceLogin.ImportWebCookies', [
      id,
      'sid=web123; token=xyz',
      'Mozilla/5.0 (Test WebView)',
    ]);
    expect(result['ok'], true);
    expect(result['loggedIn'], true);
    expect('${result['cookieMask']}', contains('sid=***'));

    final profile = await callMap('SourceLogin.Profile', [id]);
    expect(profile['hasCookie'], true);
    expect('${profile['info']}', contains('网页登录'));

    // 按书源地址落库：cookie.json 里必须能查到，重启后仍生效。
    final cookieFile = File('${home.path}/cookies.json');
    expect(cookieFile.readAsStringSync(), contains('web123'));
  });

  test('ImportWebCookies 空串不误报成功', () async {
    final id = await addSource(url: '$base/s8e', loginUrl: '$base/login');
    final result = await callMap('SourceLogin.ImportWebCookies', [id, '', '']);
    expect(result['ok'], false);
    expect(result['loggedIn'], false);
    expect('${result['message']}', contains('没有返回 cookie'));
  });

  test('ImportWebTokens 落 v_<url>_<key>，供 @js: header 的 java.get 读取', () async {
    final url = '$base/s8webtoken';
    final id = await addSource(url: url, loginUrl: '$base/login');
    final result = await callMap('SourceLogin.ImportWebTokens', [
      id,
      {'access_token': 'tok-abc', 'refresh_token': 'ref-xyz'},
    ]);
    expect(result['ok'], true);
    expect(result['loggedIn'], true);

    // 键必须落在 java.put/get 用的前缀下，规则里才读得到。
    expect(store.daos.cache.get('v_${url}_access_token')?.value, 'tok-abc');
    expect(store.daos.cache.get('v_${url}_refresh_token')?.value, 'ref-xyz');
    expect('${result['message']}', contains('凭证'));

    // 空值清除旧 token（换账号时防残留）。
    final cleared = await callMap('SourceLogin.ImportWebTokens', [
      id,
      {'access_token': ''},
    ]);
    expect(cleared['ok'], true);
    expect(store.daos.cache.get('v_${url}_access_token'), isNull);
  });

  test('LoginHeaders 合并粘贴的请求头，但剔除 Cookie（浏览器自管）', () async {
    final id = await addSource(url: '$base/s8h');
    await call('SourceLogin.SaveHeader', [id, 'Cookie: uid=7\nX-Token: abc']);
    final headers = (await call('SourceLogin.LoginHeaders', [id]) as Map)
        .cast<String, Object?>();
    // 浏览器有自己的 cookie jar，旧 Cookie 串塞进去只会与它冲突。
    expect(headers.containsKey('cookie'), false);
    expect(headers['x-token'], 'abc');
  });

  test('结构化 jar：按真实作用域落地并整体替换本站旧 cookie', () async {
    final id = await addSource(url: '$base/s8j');
    // 先用「粘贴请求头」写入一份旧会话：cookie 进容器、原文进 source_login。
    await call('SourceLogin.SaveHeader', [id, 'Cookie: uid=old\nX-Token: abc']);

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
    final result = await callMap('SourceLogin.ImportWebCookies', [
      id,
      'sid=v2',
      'Mozilla/5.0 (Linux; Android 17) WebViewUA',
      jar,
    ]);
    expect(result['ok'], true);
    expect(result['loggedIn'], true);

    // 旧 cookie 必须被整体替换：新旧并存时站点取第一条，很可能仍是旧会话。
    await call('SourceLogin.Check', [id, '']);
    expect(lastCookie, 'sid=v2');
    expect(lastCookie, isNot(contains('uid=old')));

    // 粘贴头里的 Cookie 行已清掉，其余头保留。
    final header = '${await call('SourceLogin.Header', [id])}';
    expect(header.contains('Cookie:'), false);
    expect(header, contains('X-Token: abc'));
  });

  test('结构化 jar：UA 写入 host 覆盖表并随 cookies.json 落盘', () async {
    final id = await addSource(url: '$base/s8u');
    const ua = 'Mozilla/5.0 (Linux; Android 17) WebViewUA';
    await call('SourceLogin.ImportWebCookies', [
      id,
      'sid=u1',
      ua,
      jsonEncode([
        {
          'name': 'sid',
          'value': 'u1',
          'domain': '127.0.0.1',
          'hostOnly': true,
          'path': '/',
        },
      ]),
    ]);

    // cf_clearance 与 UA 绑定：后续请求必须换成登录时的那个 UA。
    await call('SourceLogin.Check', [id, '']);
    expect(lastUserAgent, ua);

    // 重启后仍要生效，所以 UA 覆盖表必须和 cookie 一起落盘。
    final saved = File('${home.path}/cookies.json').readAsStringSync();
    expect(saved, contains('userAgents'));
    expect(saved, contains(ua));
  });

  test('结构化 jar 为空时退回扁平串，按书源地址落库', () async {
    final id = await addSource(url: '$base/s8f', loginUrl: '$base/login');
    final result = await callMap('SourceLogin.ImportWebCookies', [
      id,
      'a=1; b=2',
      '',
      '',
    ]);
    expect(result['ok'], true);
    expect('${result['cookieMask']}', contains('a=***'));
    await call('SourceLogin.Check', [id, '']);
    expect(lastCookie, contains('a=1'));
  });

  test('粘贴请求头：提取 Cookie 并保留原文', () async {
    final id = await addSource(url: '$base/s9');
    final header = 'Cookie: uid=42; token=zzz\nUser-Agent: Mozilla/5.0';
    final result = await callMap('SourceLogin.SaveHeader', [id, header]);
    expect(result['ok'], true);
    expect(result['loggedIn'], true);

    expect(await call('SourceLogin.Header', [id]), header);

    final profile = await callMap('SourceLogin.Profile', [id]);
    expect(profile['hasCookie'], true);
    expect('${profile['header']}', contains('User-Agent'));
  });

  test('Clear(withForm=false) 只清 cookie，保留请求头', () async {
    final id = await addSource(url: '$base/s10');
    await call('SourceLogin.SaveHeader', [id, 'Cookie: uid=1']);
    await call('SourceLogin.Clear', [id, false]);

    final profile = await callMap('SourceLogin.Profile', [id]);
    expect(profile['hasCookie'], false);
    expect('${profile['header']}', contains('uid=1'));
  });

  test('Clear(withForm=true) 连请求头一起清', () async {
    final id = await addSource(url: '$base/s11');
    await call('SourceLogin.SaveHeader', [id, 'Cookie: uid=1']);
    await call('SourceLogin.Clear', [id, true]);

    final profile = await callMap('SourceLogin.Profile', [id]);
    expect(profile['hasCookie'], false);
    expect('${profile['header']}', isEmpty);
  });

  test('Check 用 loginCheckJs 判定需要登录', () async {
    final id = await addSource(
      url: '$base/s12',
      loginCheckJs: 'result.indexOf("请登录") >= 0',
    );
    final probe = await callMap('SourceLogin.Check', [id, '$base/probe']);
    expect(probe['needLogin'], true);
    expect(probe['statusCode'], 200);
    expect('${probe['detail']}', contains('loginCheckJs'));
  });

  test('Check 无脚本时按 cookie 与 HTTP 状态判断', () async {
    final id = await addSource(url: '$base/s13');
    final probe = await callMap('SourceLogin.Check', [id, '$base/probe']);
    expect(probe['needLogin'], true);
    expect('${probe['detail']}', contains('没有登录 cookie'));
  });
}
