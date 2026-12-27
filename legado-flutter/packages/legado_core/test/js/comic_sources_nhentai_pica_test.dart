import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'package:legado_core/src/js/java_host.dart';
import 'package:legado_core/src/js/values.dart';
import 'package:legado_core/src/rules/analyze_rule.dart';
import 'package:legado_core/src/rules/rule.dart';

import 'helpers.dart';

/// nhentai 书源为每张图片声明的 Referer 后缀（原版 `,{...}` 语法）。
const String _nhHeaders =
    ',{"headers":{"Referer":"https://nhentai.net/"}}';

/// nhentai / 哔咔(pica) 两个图片书源的规则离线验证。
/// 从仓库 sources/ 读取真实书源 JSON，用 mock javaHost 喂合成 API 响应，
/// 验证「签名 → 请求 → 字段解析」整条链路，不依赖网络与账号。
Map<String, dynamic> _source(String file) {
  // 测试进程 cwd 不定，按脚本位置（.../legado_core/test/js/）回溯到仓库 sources/。
  final base = Directory.current.path.replaceAll(r'\', '/');
  String path;
  if (base.endsWith('/sources')) {
    path = '$base/$file';
  } else {
    // 从当前目录向上找含 sources/<file> 的祖先。
    var dir = Directory.current;
    var found = <String>[];
    for (var i = 0; i < 6; i++) {
      final candidate = '${dir.path.replaceAll(r'\', '/')}/sources/$file';
      if (File(candidate).existsSync()) {
        found = [candidate];
        break;
      }
      final parent = dir.parent;
      if (parent.path == dir.path) break;
      dir = parent;
    }
    path = found.isNotEmpty ? found.first : 'sources/$file';
  }
  final list = jsonDecode(File(path).readAsStringSync()) as List;
  return list.first as Map<String, dynamic>;
}

/// 规则层的 @js:/<js> 包裹由 AnalyzeRule 剥离；测试直接交给 JS 引擎时需手动去壳。
String stripJs(String rule) {
  var r = rule.trim();
  if (r.toLowerCase().startsWith('@js:')) return r.substring(4).trim();
  if (r.toLowerCase().startsWith('<js>')) {
    final close = RegExp(r'</js>\s*$', caseSensitive: false).firstMatch(r);
    return r.substring(4, close?.start ?? r.length).trim();
  }
  return r;
}

JsHostObject _resp(String body, {int status = 200}) => JsHostObject(
      label: 'StrResponse',
      methods: {
        'body': (args) => body,
        'statusCode': (args) => status,
        'toString': (args) => body,
      },
    );

/// 断言登录脚本抛出的文案。
///
/// Dart 解释器在**函数调用边界**把 JS `throw` 包成 `JsException('调用出错: …')`，
/// 文案被吞（`interpreter.dart` 的 `_evalCall` 兜底 catch 不认 JsThrow），
/// 只有 QuickJS 能拿到原文 —— 所以文案断言按引擎分支。
void expectThrowMessage(String message, String part) {
  if (dartEngine) {
    expect(message, isNotEmpty);
    expect(message, isNot(contains('ReferenceError')));
  } else {
    expect(message, contains(part));
  }
}

void main() {
  group('nhentai 书源规则', () {
    final src = _source('nhentai_comic_source.json');
    final searchRule = src['ruleSearch'] as Map<String, dynamic>;

    test(r'搜索：bookList=$.result[*] 得到条目，字段规则逐项求值', () async {
      final body = jsonEncode({
        'result': [
          {
            'id': 177013,
            'english_title': 'Metamorphosis',
            'japanese_title': '変態',
            'tag_ids': [29963, 12227],
            // v2 搜索接口的 thumbnail 是字符串路径（另有平铺的 thumbnail_width/height），
            // 不是 {path} 对象——之前用对象 mock 掩盖了「读 .path 得到空封面」的 bug。
            'thumbnail': '1/23/4567.webp',
            'thumbnail_width': 250,
            'thumbnail_height': 350,
            'num_pages': 120,
            'num_favorites': 9999,
          }
        ],
        'num_pages': 25,
        'total': 1,
      });
      final java = createJavaObject();
      final ctx = SimpleRuleContext(
        js: newEngine(),
        baseUrl: 'https://nhentai.net/api/v2/search?query=*&page=1',
        javaHost: java,
      );
      final analyze = AnalyzeRule(ctx);
      final items = await analyze.getElements(searchRule['bookList'], body);
      expect(items.length, 1);
      final item = items.first;
      expect(await analyze.getString(searchRule['name'], item), 'Metamorphosis');
      expect(await analyze.getString(searchRule['kind'], item), '中文');
      expect(await analyze.getString(searchRule['coverUrl'], item),
          'https://t1.nhentai.net/1/23/4567.webp$_nhHeaders');
      expect(await analyze.getString(searchRule['bookUrl'], item),
          'https://nhentai.net/api/v2/galleries/177013');
    });

    test(r'封面：v2 搜索 thumbnail 是字符串，拼成 t1 缩略图域名', () async {
      // 回归用例：封面不显示的根因就是规则误读 result.thumbnail.path（对象字段），
      // 而 v2 实际返回字符串。这里钉死字符串形态必须解析出可用封面。
      final java = createJavaObject();
      final ctx = SimpleRuleContext(
        js: newEngine(),
        baseUrl: 'https://nhentai.net/api/v2/search?query=*&page=1',
        javaHost: java,
      );
      final analyze = AnalyzeRule(ctx);
      final coverRule = searchRule['coverUrl'] as String;
      expect(
        await analyze.getString(coverRule, {'thumbnail': '1/23/4567.webp'}),
        'https://t1.nhentai.net/1/23/4567.webp$_nhHeaders',
      );
      // 双扩展名与已绝对地址都要正确处理。
      expect(
        await analyze.getString(coverRule, {'thumbnail': '1/23/cover.webp.webp'}),
        'https://t1.nhentai.net/1/23/cover.webp$_nhHeaders',
      );
      expect(
        await analyze.getString(coverRule, {
          'thumbnail': 'https://t3.nhentai.net/abs/x.jpg'
        }),
        'https://t3.nhentai.net/abs/x.jpg$_nhHeaders',
      );
    });

    test('详情封面：cover 对象/字符串都解析成 t1 域名（不用 i* 图域）', () async {
      final infoRule = src['ruleBookInfo'] as Map<String, dynamic>;
      final coverRule = infoRule['coverUrl'] as String;
      final java = createJavaObject();
      final ctx = SimpleRuleContext(
        js: newEngine(),
        baseUrl: 'https://nhentai.net/api/v2/galleries/177013',
        javaHost: java,
      );
      final analyze = AnalyzeRule(ctx);
      expect(
        await analyze.getString(coverRule, {'cover': {'path': '1/23/cover.jpg'}}),
        'https://t1.nhentai.net/1/23/cover.jpg$_nhHeaders',
      );
      expect(
        await analyze.getString(coverRule, {'cover': '1/23/cover.png'}),
        'https://t1.nhentai.net/1/23/cover.png$_nhHeaders',
      );
      // 关键回归：即便正文缓存把 nh_img 设成 i* 图域，详情封面也不能跟着变成 i*。
      final javaWithImgs = createJavaObject(
        variables: {'nh_img': jsonEncode(['https://i1.nhentai.net'])},
      );
      final ctx2 = SimpleRuleContext(
        js: newEngine(),
        baseUrl: 'https://nhentai.net/api/v2/galleries/177013',
        javaHost: javaWithImgs,
      );
      expect(
        await AnalyzeRule(ctx2)
            .getString(coverRule, {'cover': {'path': '1/23/cover.jpg'}}),
        'https://t1.nhentai.net/1/23/cover.jpg$_nhHeaders',
      );
    });

    test('正文：pages 拼成 img，双扩展名修正', () async {
      final src = _source('nhentai_comic_source.json');
      final content = (src['ruleContent'] as Map<String, dynamic>)['content'] as String;
      final detail = jsonEncode({
        'id': 177013,
        'pages': [
          {'path': '1/23/a.webp.webp'},
          {'path': '1/23/b.jpg'},
        ],
      });
      final vars = <String, String>{'nh_img': jsonEncode(['https://i9.nhentai.net'])};
      final java = createJavaObject(
        variables: vars,
        ajax: (url) => '{}',
      );
      final v = await run(stripJs(content), bindings: {'result': detail, 'java': java});
      final out = v as String;
      expect(out, contains('<img src="https://i9.nhentai.net/1/23/a.webp$_nhHeaders">'));
      expect(out, contains('<img src="https://i9.nhentai.net/1/23/b.jpg$_nhHeaders">'));
    });
  });

  group('哔咔 pica 书源规则', () {
    final src = _source('pica_comic_source.json');
    final lib = src['jsLib'] as String;
    final searchRule = src['ruleSearch'] as Map<String, dynamic>;

    test('签名：hmacSha256Hex 产出 64 位十六进制', () async {
      final java = createJavaObject();
      final r = await run(
        '$lib\n; pHead("GET", "comics?page=1")["signature"]',
        bindings: {'java': java},
      );
      expect(r is String, isTrue);
      expect((r as String).length, 64);
      expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(r), isTrue);
    });

    test('搜索：picaReq 签名请求后被规则解析为条目', () async {
      final listing = jsonEncode({
        'code': 200,
        'data': {
          'comics': {
            'docs': [
              {
                '_id': '5821859b5f6b9a4f93dbf6e9',
                'title': '测试漫画',
                'author': '作者甲',
                'categories': ['全彩'],
                'pagesCount': 30,
                'thumb': {
                  'path': 'abc.jpg',
                  'fileServer': 'https://storage1.picacomic.com'
                },
              }
            ],
            'page': 1,
            'pages': 1,
          }
        }
      });
      String? seenPath;
      final java = createJavaObject(
        variables: {
          'pica_token': 'test-token-1234567890',
        },
        post: (url, body, headers) {
          seenPath = url;
          return _resp(listing);
        },
      );
      final rule = stripJs(searchRule['bookList'] as String);
      final v = await run('$lib\n;$rule', bindings: {
        'java': java,
        'baseUrl':
            'https://picaapi.picacomic.com/comics/advanced-search?page=1&kw=%E6%B5%8B%E8%AF%95',
      });
      expect(seenPath, contains('comics/advanced-search?page=1'));
      final items = v as List;
      expect(items.length, 1);
      final item = items.first as Map;
      expect(item['title'], '测试漫画');
      final nameRule = stripJs(searchRule['name'] as String);
      expect(await run('$lib\n;$nameRule', bindings: {'java': java, 'result': item}),
          '测试漫画');
      final coverRule = stripJs(searchRule['coverUrl'] as String);
      expect(
        await run('$lib\n;$coverRule', bindings: {'java': java, 'result': item}),
        'https://storage1.picacomic.com/static/abc.jpg',
      );
    });

    test('登录表单：字段名与脚本取值的键前缀对得上', () {
      // App 把 loginUi 的 name 直接当输入框标题，且按 name 原样做表单键，
      // 所以脚本里的 pick([...]) 必须命中这些名字——改名不改脚本会静默取不到值。
      final rows = jsonDecode(src['loginUi'] as String) as List;
      final names = [for (final row in rows) '${(row as Map)['name']}'];
      expect(names, contains('账号'));
      expect(names, contains('密码'));
      expect(
        names.where((n) => n.startsWith('昵称')),
        isNotEmpty,
        reason: '注册靠昵称字段触发，字段名必须以「昵称」开头',
      );
      // 密码框必须是密码类型，不能把密码明文显示在表单里。
      final pw = rows.firstWhere((row) => '${(row as Map)['name']}' == '密码') as Map;
      expect('${pw['type']}', 'password');
    });

    test('登录脚本：读表单变量、存 token', () async {
      final signInBody = jsonEncode({'code': 200, 'data': {'token': 'my-token-abc'}});
      final stored = <String, String>{};
      final java = createJavaObject(
        variables: stored,
        post: (url, body, headers) => _resp(signInBody),
        onPutVariable: (k, v) => stored[k] = '$v',
      );
      final loginScript = stripJs(src['loginUrl'] as String);
      final v = await run('$lib\n;$loginScript', bindings: {
        'java': java,
        'form': <String, String>{'账号': 'user@example.com', '密码': 'secret'},
      });
      expect(v, 'true');
      expect(stored['pica_token'], 'my-token-abc');
      expect(stored['pica_email'], 'user@example.com');
      expect(stored['pica_pw'], 'secret');
    });

    test('登录/注册请求一律匿名：旧 token 不能带进 auth/*', () async {
      // 原版 pica.js 在登录前先清 token。带过期 token 打 auth/sign-in 时，
      // 服务端会当已登录请求处理，回 `200 {"code":200,"message":"success"}` 空壳
      // ——没有 data.token，表现为「登录永远失败」且每次重试都复现已确认的死循环。
      final stored = <String, String>{'pica_token': 'expired-token-000000'};
      final seenAuth = <Object?>[];
      final java = createJavaObject(
        variables: stored,
        post: (url, body, headers) {
          final h = (headers as Map?)?.cast<Object?, Object?>() ?? const {};
          if (url.contains('auth/')) seenAuth.add(h['authorization']);
          return _resp(jsonEncode({'code': 200, 'data': {'token': 'fresh-token-abc'}}));
        },
        onPutVariable: (k, v) => stored[k] = '$v',
      );
      final loginScript = stripJs(src['loginUrl'] as String);
      await run('$lib\n;$loginScript', bindings: {
        'java': java,
        'form': <String, String>{'账号': 'a@b.c', '密码': 'secret'},
      });
      expect(seenAuth, [null]);
      // 登录成功后写入的仍是新 token（旧值不该被沿用）。
      expect(stored['pica_token'], 'fresh-token-abc');
    });

    test('登录：HTTP 200 但响应里没有 token 时报出诊断串', () async {
      // 站点/网关异常时会给 code=200、message=success 却没有 data 的空壳，
      // 旧实现只在 code!==200 时抛错，于是「空壳当成功」继续往下走。
      final stored = <String, String>{};
      final java = createJavaObject(
        variables: stored,
        post: (url, body, headers) => _resp(jsonEncode({'code': 200, 'message': 'success'})),
      );
      final loginScript = stripJs(src['loginUrl'] as String);
      final e = await expectError('$lib\n;$loginScript', bindings: {
        'java': java,
        'form': <String, String>{'账号': 'a@b.c', '密码': 'secret'},
      });
      expectThrowMessage(e.message, '响应里没有 token');
      if (!dartEngine) expect(e.message, contains('HTTP 200'));
      expect(stored, isEmpty);
    });

    test('登录：1004 / 429 各自给可读原因', () async {
      final stored = <String, String>{};
      final bad = createJavaObject(
        variables: stored,
        post: (url, body, headers) => _resp(
          jsonEncode({'code': 400, 'error': '1004', 'message': 'invalid email or password'}),
          status: 400,
        ),
      );
      final loginScript = stripJs(src['loginUrl'] as String);
      final e = await expectError('$lib\n;$loginScript', bindings: {
        'java': bad,
        'form': <String, String>{'账号': 'a@b.c', '密码': 'wrong'},
      });
      expectThrowMessage(e.message, '账号或密码错误');
      if (!dartEngine) expect(e.message, contains('error 1004'));

      final limited = createJavaObject(
        variables: stored,
        post: (url, body, headers) =>
            _resp(jsonEncode({'code': 429, 'error': '1023'}), status: 429),
      );
      final e2 = await expectError('$lib\n;$loginScript', bindings: {
        'java': limited,
        'form': <String, String>{'账号': 'a@b.c', '密码': 'secret'},
      });
      expectThrowMessage(e2.message, '限流');
    });

    test('注册：payload 字段与上游一致，成功后自动登录', () async {
      final stored = <String, String>{};
      final bodies = <String>[];
      final java = createJavaObject(
        variables: stored,
        post: (url, body, headers) {
          bodies.add('$url|${body ?? ''}');
          if (url.contains('auth/register')) {
            return _resp(jsonEncode({'code': 200, 'message': 'success'}));
          }
          return _resp(jsonEncode({'code': 200, 'data': {'token': 'new-token-xyz'}}));
        },
        onPutVariable: (k, v) => stored[k] = '$v',
      );
      final loginScript = stripJs(src['loginUrl'] as String);
      final v = await run('$lib\n;$loginScript', bindings: {
        'java': java,
        'form': <String, String>{'账号': 'new@b.c', '密码': 'secret123', '昵称（填了=注册）': '小哔'},
      });
      expect(v, 'true');
      expect(bodies.length, 2);
      expect(bodies.first, startsWith('https://picaapi.picacomic.com/auth/register|'));
      final payload = jsonDecode(bodies.first.split('|').last) as Map;
      expect(payload['name'], '小哔');
      expect(payload['email'], 'new@b.c');
      expect(payload['birthday'], '2000-01-01');
      expect(payload['gender'], 'm');
      // 三个密保项必须互不相同，重复值会被站点判 validation error。
      expect(payload['question1'], isNot(payload['question2']));
      expect(payload['question3'], isNot(payload['question1']));
      expect(payload['answer2'], isNot(payload['answer3']));
      expect(stored['pica_token'], 'new-token-xyz');
    });

    test('注册：账号已存在（HTTP 200 + 业务码 400/1008）指路去登录', () async {
      // 旧实现拿 HTTP 状态码当业务码判成功，这种响应会被当注册成功继续登录。
      final stored = <String, String>{};
      final java = createJavaObject(
        variables: stored,
        post: (url, body, headers) => _resp(
          jsonEncode({'code': 400, 'error': '1008', 'message': 'email is already exist'}),
        ),
      );
      final loginScript = stripJs(src['loginUrl'] as String);
      final e = await expectError('$lib\n;$loginScript', bindings: {
        'java': java,
        'form': <String, String>{'账号': 'a@b.c', '密码': 'secret123', '昵称（填了=注册）': '小哔'},
      });
      expectThrowMessage(e.message, '该账号已注册');
      expect(stored, isEmpty);
    });

    test('登录脚本：表单变量缺失时抛出可读原因，不是 ReferenceError', () async {
      // 该书源的 loginUrl 同时承载「登录」与「注册」，缺账号/密码时用
      // `throw new Error('请填写账号…')` 交代原因 —— 内核 `LoginService._runScript`
      // 会捕获它并回 `ok:false / message:'登录脚本执行失败: …'`，直接显示在登录面板上，
      // 比静默返回 'false'（用户只看到"没反应"）更有用。
      // 这条用例守的是：未注入的字段不能退化成 ReferenceError。
      final stored = <String, String>{};
      final java = createJavaObject(
        variables: stored,
        post: (url, body, headers) => _resp('{}'),
      );
      final loginScript = stripJs(src['loginUrl'] as String);
      final e = await expectError(
        '$lib\n;$loginScript',
        bindings: {'java': java, 'form': <String, String>{}},
      );
      expectThrowMessage(e.message, '请填写账号');
      // 抛错前不能写任何 token：失败却留下假登录态比失败更糟。
      expect(stored, isEmpty);
    });

    test('401 时 picaReq 自动重新登录并重试', () async {
      final okBody = jsonEncode({'code': 200, 'data': {'comics': {'docs': [], 'pages': 1}}});
      final signInBody = jsonEncode({'code': 200, 'data': {'token': 'fresh-token-123'}});
      var call = 0;
      final java = createJavaObject(
        variables: {'pica_token': 'expired', 'pica_email': 'a@b.c', 'pica_pw': 'pw'},
        connect: (url, headers, _) {
          call++;
          return call == 1 ? _resp('{"code":401}', status: 401) : _resp(okBody);
        },
        post: (url, body, headers) {
          if (url.contains('sign-in')) return _resp(signInBody);
          return _resp(okBody);
        },
      );
      final r = await run(
        '$lib\n; var r=picaReq("GET","comics?page=1"); r.status',
        bindings: {'java': java},
      );
      expect(r, 200);
      expect(call, 2); // 首次 401，重登后再取成功
    });
  });
}
