import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pharmshop_vpn/core/sub_parser.dart';
import 'package:pharmshop_vpn/core/tun.dart';
import 'package:pharmshop_vpn/core/xray_config.dart';

// Проверка логики TUN без Windows: команды подменены, проверяется порядок, откат и обработка ошибок.

class _FakeProc implements TunProcess {
  final out = StreamController<String>();
  final exit = Completer<int>();
  @override
  int get pid => 4242;
  @override
  Stream<String> get output => out.stream;
  @override
  Future<int> get exitCode => exit.future;
  void die(int code) {
    if (!exit.isCompleted) exit.complete(code);
  }
}

class _Env {
  final calls = <List<String>>[];
  _FakeProc? proc;
  late final Tun tun;
  _Env(Directory dir, {bool noRoute = false, bool noAdapter = false, bool dies = false, bool ipv6Fails = false, bool routeFails = false, int wait = 1500}) {
    Future<String> run(String file, List<String> args) async {
      calls.add([file, ...args]);
      final joined = args.join(' ');
      if (file == 'route.exe' && joined.startsWith('-4 print')) {
        return noRoute
            ? 'Active Routes:\r\n'
            : 'Active Routes:\r\n  Network Destination        Netmask          Gateway       Interface  Metric\r\n          0.0.0.0          0.0.0.0      192.168.1.1    192.168.1.10     25\r\n        127.0.0.0        255.0.0.0         On-link         127.0.0.1    306\r\n';
      }
      if (file == 'netsh.exe' && joined.contains('show interfaces')) {
        return noAdapter
            ? 'Idx     Met         MTU          State                Name\r\n  1          50  4294967295  connected     Loopback Pseudo-Interface 1\r\n'
            : 'Idx     Met         MTU          State                Name\r\n  1          50  4294967295  connected     Loopback Pseudo-Interface 1\r\n 27           5        1500  connected     PharmVPN\r\n';
      }
      if (file == 'taskkill.exe') {
        Timer.run(() => proc?.die(1));
        return '';
      }
      if (file == 'netsh.exe' && joined.contains('ipv6 add') && ipv6Fails) throw Exception('Отказано в доступе');
      if (file == 'route.exe' && joined.startsWith('add 8.8.8.8') && routeFails) throw Exception('Неверный параметр');
      return '';
    }

    Future<TunProcess> spawn(String exe, List<String> args, String cwd) async {
      calls.add(['spawn', exe, ...args]);
      final p = _FakeProc();
      proc = p;
      if (dies) {
        Timer.run(() {
          p.out.add('wintun: access denied');
          p.die(1);
        });
      }
      return p;
    }

    tun = Tun(
      dirs: [dir.path],
      run: run,
      runSync: (f, a) => calls.add(['sync', f, ...a]),
      spawn: spawn,
      resolve: (h) async => h == 'nohost.example' ? [] : ['203.0.113.7'],
      adapterWaitMs: wait,
    );
  }

  int idx(bool Function(List<String>) f) => calls.indexWhere(f);
  bool has(List<String> parts) => calls.any((c) => parts.every(c.contains));
}

Directory _binDir() {
  final d = Directory.systemTemp.createTempSync('tn-');
  File('${d.path}/tun2socks.exe').writeAsStringSync('');
  File('${d.path}/wintun.dll').writeAsStringSync('');
  return d;
}

void main() {
  final dir = _binDir();

  test('разбор route print: основной маршрут с наименьшей метрикой, On-link и адрес самого адаптера пропускаются', () {
    const out = '''
          0.0.0.0          0.0.0.0      192.168.1.1    192.168.1.10     25
          0.0.0.0          0.0.0.0      10.0.0.1       10.0.0.7         40
          0.0.0.0          0.0.0.0      198.18.0.1     198.18.0.2        1
''';
    final r = parseDefaultRoute(out)!;
    expect(r.gateway, '192.168.1.1');
    expect(r.metric, 25);
    final onlink = parseDefaultRoute('          0.0.0.0          0.0.0.0         On-link    10.1.1.5     30')!;
    expect(onlink.gateway, '0.0.0.0');
    expect(parseDefaultRoute('нет маршрутов'), isNull);
  });

  test('разбор netsh show interfaces', () {
    const out = 'Idx     Met         MTU          State                Name\r\n---\r\n  1          50  4294967295  connected     Loopback Pseudo-Interface 1\r\n 27           5        1500  connected     PharmVPN\r\n';
    expect(parseInterfaceIndex(out, 'PharmVPN'), 27);
    expect(parseInterfaceIndex(out, 'Другой'), 0);
  });

  test('oemText: кириллица cp866', () {
    // «Отказано в доступе» в cp866
    final bytes = [0x8E, 0xE2, 0xAA, 0xA0, 0xA7, 0xA0, 0xAD, 0xAE, 0x20, 0xA2, 0x20, 0xA4, 0xAE, 0xE1, 0xE2, 0xE3, 0xAF, 0xA5];
    expect(oemText(bytes), 'Отказано в доступе');
  });

  test('available: нужны оба файла', () {
    expect(Tun(dirs: [dir.path]).available, isTrue);
    final d2 = Directory.systemTemp.createTempSync('tn2-');
    File('${d2.path}/tun2socks.exe').writeAsStringSync('');
    expect(Tun(dirs: [d2.path]).available, isFalse);
  });

  test('resolveHosts: IP как есть, имена резолвятся, IPv6 и неизвестные имена — ошибка', () async {
    final e = _Env(dir);
    expect(await e.tun.resolveHosts(['1.2.3.4', 'vpn.example.com', 'vpn.example.com']), {'1.2.3.4': '1.2.3.4', 'vpn.example.com': '203.0.113.7'});
    await expectLater(() => e.tun.resolveHosts(['2001:db8::1']), throwsA(isA<Exception>()));
    try {
      await e.tun.resolveHosts(['nohost.example']);
      throw StateError('нет ошибки');
    } catch (err) {
      expect(err.toString().contains('IPv4-адрес сервера nohost.example'), isTrue);
    }
  });

  test('start: серверы мимо туннеля раньше, чем уходит весь трафик; параметры tun2socks и netsh', () async {
    final e = _Env(dir);
    await e.tun.start(socksPort: 10808, ips: ['203.0.113.7', '203.0.113.7', '198.51.100.9'], dns: '1.1.1.1');
    expect(e.tun.running, isTrue);
    final sp = e.calls.firstWhere((c) => c[0] == 'spawn');
    expect(sp.sublist(2), ['--device', 'tun://PharmVPN', '--proxy', 'socks5://127.0.0.1:10808', '--loglevel', 'warn']);
    final host1 = e.idx((c) => c[0] == 'route.exe' && c[2] == '203.0.113.7');
    final host2 = e.idx((c) => c[0] == 'route.exe' && c[2] == '198.51.100.9');
    final spawnAt = e.idx((c) => c[0] == 'spawn');
    final lo = e.idx((c) => c[0] == 'route.exe' && c[2] == '0.0.0.0');
    final hi = e.idx((c) => c[0] == 'route.exe' && c[2] == '128.0.0.0');
    expect(host1 >= 0 && host2 >= 0 && host1 < spawnAt && host2 < spawnAt && spawnAt < lo && lo < hi, isTrue);
    expect(e.calls.where((c) => c[0] == 'route.exe' && c[2] == '203.0.113.7').length, 1); // дубликат не добавляется
    expect(e.calls[host1], ['route.exe', 'add', '203.0.113.7', 'mask', '255.255.255.255', '192.168.1.1', 'metric', '1']);
    expect(e.calls[lo], ['route.exe', 'add', '0.0.0.0', 'mask', '128.0.0.0', '198.18.0.1', 'metric', '5', 'if', '27']);
    expect(e.has(['netsh.exe', 'address=198.18.0.2', 'mask=255.254.0.0']), isTrue);
    expect(e.has(['netsh.exe', 'dnsservers', 'address=1.1.1.1']), isTrue);
    expect(e.has(['netsh.exe', 'metric=1']), isTrue);
    expect(e.has(['netsh.exe', 'ipv6', 'prefix=::/1', 'interface=27']), isTrue);
    expect(e.has(['netsh.exe', 'ipv6', 'prefix=8000::/1']), isTrue);
    await e.tun.stop();
  });

  test('stop: все маршруты удаляются, процесс убивается, повторный stop безопасен', () async {
    final e = _Env(dir);
    final exits = <TunExit>[];
    e.tun.exits.listen(exits.add);
    await e.tun.start(socksPort: 1080, ips: ['203.0.113.7'], dns: '9.9.9.9');
    final before = e.calls.length;
    await e.tun.stop();
    final after = e.calls.sublist(before);
    expect(after.any((c) => c[0] == 'route.exe' && c[1] == 'delete' && c[2] == '203.0.113.7'), isTrue);
    expect(after.any((c) => c[0] == 'route.exe' && c[1] == 'delete' && c[2] == '0.0.0.0'), isTrue);
    expect(after.any((c) => c[0] == 'route.exe' && c[1] == 'delete' && c[2] == '128.0.0.0'), isTrue);
    expect(after.any((c) => c[0] == 'netsh.exe' && c.contains('delete') && c.contains('prefix=::/1')), isTrue);
    expect(after.any((c) => c[0] == 'taskkill.exe' && c.contains('4242')), isTrue);
    expect(e.tun.running, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(exits.length, 1);
    expect(exits.first.expected, isTrue);
    await e.tun.stop();
  });

  test('stopSync (выход из приложения) чистит маршруты и процесс', () async {
    final e = _Env(dir);
    await e.tun.start(socksPort: 1080, ips: ['203.0.113.7'], dns: '1.1.1.1');
    e.tun.stopSync();
    expect(e.calls.any((c) => c[0] == 'sync' && c[1] == 'route.exe' && c[2] == 'delete' && c[3] == '0.0.0.0'), isTrue);
    expect(e.calls.any((c) => c[0] == 'sync' && c[1] == 'taskkill.exe'), isTrue);
    expect(e.tun.running, isFalse);
  });

  test('нет основного маршрута → ошибка, ничего не запущено', () async {
    final e = _Env(dir, noRoute: true);
    try {
      await e.tun.start(socksPort: 1, ips: ['1.1.1.1'], dns: '1.1.1.1');
      throw StateError('нет ошибки');
    } catch (err) {
      expect(err.toString().contains('основной сетевой маршрут'), isTrue);
    }
    expect(e.calls.any((c) => c[0] == 'spawn'), isFalse);
  });

  test('адаптер не появился → ошибка и откат уже добавленных маршрутов', () async {
    final e = _Env(dir, noAdapter: true, wait: 700);
    try {
      await e.tun.start(socksPort: 1, ips: ['203.0.113.7'], dns: '1.1.1.1');
      throw StateError('нет ошибки');
    } catch (err) {
      expect(err.toString().contains('Адаптер TUN не появился'), isTrue);
    }
    expect(e.calls.any((c) => c[0] == 'route.exe' && c[1] == 'delete' && c[2] == '203.0.113.7'), isTrue);
    expect(e.tun.running, isFalse);
  });

  test('tun2socks сразу упал → ошибка с выводом процесса', () async {
    final e = _Env(dir, dies: true, noAdapter: true);
    try {
      await e.tun.start(socksPort: 1, ips: ['203.0.113.7'], dns: '1.1.1.1');
      throw StateError('нет ошибки');
    } catch (err) {
      final t = err.toString();
      expect(t.contains('tun2socks завершился') && t.contains('access denied'), isTrue);
    }
  });

  test('сбой добавления маршрута к серверу → откат', () async {
    final e = _Env(dir, routeFails: true);
    try {
      await e.tun.start(socksPort: 1, ips: ['8.8.8.8'], dns: '1.1.1.1');
      throw StateError('нет ошибки');
    } catch (err) {
      expect(err.toString().contains('Неверный параметр'), isTrue);
    }
    expect(e.calls.any((c) => c[0] == 'spawn'), isFalse);
  });

  test('IPv6-маршрут не добавился → туннель всё равно поднят', () async {
    final e = _Env(dir, ipv6Fails: true);
    await e.tun.start(socksPort: 1, ips: ['203.0.113.7'], dns: '1.1.1.1');
    expect(e.tun.running, isTrue);
    await e.tun.stop();
  });

  test('неожиданный выход tun2socks даёт событие exit с expected=false', () async {
    final e = _Env(dir);
    await e.tun.start(socksPort: 1, ips: ['203.0.113.7'], dns: '1.1.1.1');
    final next = e.tun.exits.first;
    e.proc!.die(2);
    final x = await next;
    expect(x.expected, isFalse);
    expect(x.code, 2);
    expect(e.tun.running, isFalse);
  });

  test('buildXrayConfig в режиме TUN: адреса заменены на IP, SNI и Host сохранены, RU-direct отключён', () {
    final s = parseSubscription('vless://u@vpn.example.com:443?type=ws&security=tls&path=%2Fp#X').first;
    expect(s.endpoints, [('vpn.example.com', 443)]);
    final c = jsonDecode(buildXrayConfig(s, BuildOptions(tun: true, pins: {'vpn.example.com': '203.0.113.7'}, bypassRu: true, geoAvailable: true))) as Map;
    final o = (c['outbounds'] as List).first as Map;
    expect(o['settings']['vnext'][0]['address'], '203.0.113.7');
    expect(o['streamSettings']['tlsSettings']['serverName'], 'vpn.example.com');
    expect(o['streamSettings']['wsSettings']['headers']['Host'], 'vpn.example.com');
    expect(jsonEncode(c).contains('geoip:ru'), isFalse);

    final keep = jsonDecode(buildXrayConfig(
      parseSubscription('vless://u@vpn.example.com:443?type=ws&security=tls&sni=real.example&host=cdn.example&path=%2Fp#X').first,
      BuildOptions(tun: true, pins: {'vpn.example.com': '203.0.113.7'}),
    )) as Map;
    final ko = (keep['outbounds'] as List).first as Map;
    expect(ko['streamSettings']['tlsSettings']['serverName'], 'real.example'); // заданное не перезаписывается
    expect(ko['streamSettings']['wsSettings']['headers']['Host'], 'cdn.example');

    final noTun = jsonDecode(buildXrayConfig(s, BuildOptions(pins: {'vpn.example.com': '203.0.113.7'}))) as Map;
    expect((noTun['outbounds'] as List).first['settings']['vnext'][0]['address'], 'vpn.example.com'); // вне TUN подмены нет
  });

  test('buildXrayConfig в режиме TUN: свои исключения не добавляются', () {
    final s = parseSubscription('trojan://pass@h.example:8443#A').first;
    final c = buildXrayConfig(s, BuildOptions(tun: true, pins: {'h.example': '203.0.113.9'}, customDirect: 'example.com'));
    expect(c.contains('domain:example.com'), isFalse);
    final plain = buildXrayConfig(s, BuildOptions(customDirect: 'example.com'));
    expect(plain.contains('domain:example.com'), isTrue);
  });
}