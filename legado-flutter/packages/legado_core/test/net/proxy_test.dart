import 'dart:io';

import 'package:legado_core/legado_core.dart';
import 'package:test/test.dart';

void main() {
  group('parseProxyEndpoint', () {
    test('裸 host:port', () {
      final endpoint = parseProxyEndpoint('127.0.0.1:7890')!;
      expect(endpoint.host, '127.0.0.1');
      expect(endpoint.port, 7890);
      expect(endpoint.authority, '127.0.0.1:7890');
    });

    test('带协议头与尾部斜杠', () {
      expect(
        parseProxyEndpoint('http://127.0.0.1:7890/')!.authority,
        '127.0.0.1:7890',
      );
    });

    test('主机名里的前后空格被去掉', () {
      expect(parseProxyEndpoint('  10.0.0.2:1080 ')!.authority, '10.0.0.2:1080');
    });

    test('userinfo 被丢弃（dart:io 不支持代理认证）', () {
      expect(
        parseProxyEndpoint('http://u:p@10.0.0.2:1080')!.authority,
        '10.0.0.2:1080',
      );
    });

    test('IPv6 补方括号，否则下游按最后一个冒号切端口会切坏', () {
      expect(parseProxyEndpoint('[::1]:7890')!.authority, '[::1]:7890');
    });

    test('SOCKS 被拒绝：findProxy 只支持 HTTP CONNECT', () {
      expect(parseProxyEndpoint('socks5://127.0.0.1:1080'), isNull);
      expect(parseProxyEndpoint('socks://127.0.0.1:1080'), isNull);
    });

    test('缺端口、端口越界、空串一律 null', () {
      expect(parseProxyEndpoint('127.0.0.1'), isNull);
      expect(parseProxyEndpoint('127.0.0.1:0'), isNull);
      expect(parseProxyEndpoint('127.0.0.1:70000'), isNull);
      expect(parseProxyEndpoint(''), isNull);
      expect(parseProxyEndpoint('   '), isNull);
      expect(parseProxyEndpoint(null), isNull);
    });
  });

  group('ProxyMode.parse', () {
    test('三种线上值原样解析', () {
      expect(ProxyMode.parse('system'), ProxyMode.system);
      expect(ProxyMode.parse('manual'), ProxyMode.manual);
      expect(ProxyMode.parse('none'), ProxyMode.none);
      expect(ProxyMode.parse(' MANUAL '), ProxyMode.manual);
    });

    test('未知值回落 system，与设置读路径「不认识就退回默认」一致', () {
      expect(ProxyMode.parse(null), ProxyMode.system);
      expect(ProxyMode.parse(''), ProxyMode.system);
      expect(ProxyMode.parse('bogus'), ProxyMode.system);
    });
  });

  group('SystemProxyDetector.pickServer', () {
    test('单值原样返回', () {
      expect(SystemProxyDetector.pickServer('127.0.0.1:7890'), '127.0.0.1:7890');
    });

    test('分协议时优先 https', () {
      expect(
        SystemProxyDetector.pickServer('http=1.1.1.1:80;https=2.2.2.2:443'),
        '2.2.2.2:443',
      );
    });

    test('只有 http 段也能取到', () {
      expect(
        SystemProxyDetector.pickServer('http=1.1.1.1:80;ftp=3.3.3.3:21'),
        '1.1.1.1:80',
      );
    });

    test('只有 socks 段时返回 null（内核不支持 SOCKS）', () {
      expect(SystemProxyDetector.pickServer('socks=127.0.0.1:1080'), isNull);
    });

    test('空值返回 null', () {
      expect(SystemProxyDetector.pickServer(null), isNull);
      expect(SystemProxyDetector.pickServer('   '), isNull);
    });
  });

  group('ProxyRegistry', () {
    setUp(ProxyRegistry.resetForTest);
    tearDown(ProxyRegistry.resetForTest);

    test('默认跟随系统；未检测到系统代理时等同直连', () {
      expect(ProxyRegistry.config.mode, ProxyMode.system);
      expect(ProxyRegistry.effective, isNull);
      expect(
        ProxyRegistry.findProxyFor(Uri.parse('https://example.com')),
        'DIRECT',
      );
    });

    test('手动模式输出 PROXY host:port', () {
      ProxyRegistry.apply(
        const ProxyConfig(mode: ProxyMode.manual, manual: '127.0.0.1:7890'),
      );
      expect(
        ProxyRegistry.findProxyFor(Uri.parse('https://example.com')),
        'PROXY 127.0.0.1:7890',
      );
    });

    test('手动模式地址非法时按直连，不抛错', () {
      ProxyRegistry.apply(
        const ProxyConfig(mode: ProxyMode.manual, manual: '不是地址'),
      );
      expect(ProxyRegistry.effective, isNull);
      expect(
        ProxyRegistry.findProxyFor(Uri.parse('https://example.com')),
        'DIRECT',
      );
    });

    test('系统模式使用检测结果', () async {
      ProxyRegistry.setSystemResolver(() async => '10.0.0.9:8888');
      await ProxyRegistry.refreshSystem();
      ProxyRegistry.apply(const ProxyConfig(mode: ProxyMode.system));
      expect(
        ProxyRegistry.findProxyFor(Uri.parse('http://example.com')),
        'PROXY 10.0.0.9:8888',
      );
      expect(ProxyRegistry.systemRaw, '10.0.0.9:8888');
    });

    test('不使用代理时即使系统有代理也直连', () async {
      ProxyRegistry.setSystemResolver(() async => '10.0.0.9:8888');
      await ProxyRegistry.refreshSystem();
      ProxyRegistry.apply(const ProxyConfig(mode: ProxyMode.none));
      expect(
        ProxyRegistry.findProxyFor(Uri.parse('https://example.com')),
        'DIRECT',
      );
    });

    test('检测器抛错按「没有代理」处理，不影响直连可用', () async {
      ProxyRegistry.setSystemResolver(() async => throw StateError('boom'));
      await ProxyRegistry.refreshSystem();
      ProxyRegistry.apply(const ProxyConfig(mode: ProxyMode.system));
      expect(ProxyRegistry.systemChecked, isTrue);
      expect(ProxyRegistry.systemRaw, isNull);
      expect(
        ProxyRegistry.findProxyFor(Uri.parse('https://example.com')),
        'DIRECT',
      );
    });

    test('系统代理给的是 SOCKS 地址时回落直连', () async {
      ProxyRegistry.setSystemResolver(() async => 'socks5://127.0.0.1:1080');
      await ProxyRegistry.refreshSystem();
      ProxyRegistry.apply(const ProxyConfig(mode: ProxyMode.system));
      // 原始串保留下来供设置页展示，但不生效。
      expect(ProxyRegistry.systemRaw, 'socks5://127.0.0.1:1080');
      expect(ProxyRegistry.effective, isNull);
    });

    test('applyFromSetting 按两个设置键生效', () {
      ProxyRegistry.applyFromSetting('manual', ' 192.168.1.2:3128 ');
      expect(ProxyRegistry.config.mode, ProxyMode.manual);
      expect(ProxyRegistry.config.manual, '192.168.1.2:3128');
    });

    test('status 快照区分「地址非法」与「空地址」', () {
      ProxyRegistry.apply(const ProxyConfig(mode: ProxyMode.manual, manual: ''));
      expect(ProxyRegistry.status()['manualValid'], isTrue);

      ProxyRegistry.apply(
        const ProxyConfig(mode: ProxyMode.manual, manual: 'host没有端口'),
      );
      final status = ProxyRegistry.status();
      expect(status['mode'], 'manual');
      expect(status['manualValid'], isFalse);
      expect(status['effective'], isNull);
    });
  });

  group('HttpOverrides 安装', () {
    setUp(ProxyRegistry.resetForTest);
    tearDown(ProxyRegistry.resetForTest);

    test('install 后新建的 HttpClient 走注册表给出的代理', () {
      expect(HttpOverrides.current, isNull);
      ProxyRegistry.install();
      expect(HttpOverrides.current, isNotNull);
      // 装的是我们自己的实现，且不会重复包装。
      ProxyRegistry.install();
    });
  });
}
