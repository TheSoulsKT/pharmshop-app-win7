import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pharmshop_vpn/core/speed.dart';

// Тест скорости: расчёт пинга, дрожания и Мбит/с, остановка в любой момент (сеть заменена заглушкой).

class _FakeNet implements SpeedNet {
  @override
  Future<Stream<List<int>>> get(String url, Aborter stop) async {
    if (stop.aborted) throw const SpeedAborted();
    if (url.contains('bytes=25000000')) {
      final c = StreamController<List<int>>();
      var n = 0;
      Future<void> pump() async {
        while (n++ < 1000) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
          if (stop.aborted) {
            c.addError(const SpeedAborted());
            break;
          }
          c.add(Uint8List(65536));
        }
        await c.close();
      }

      pump();
      return c.stream;
    }
    return Stream<List<int>>.value(Uint8List(0));
  }

  @override
  Future<void> post(String url, List<int> body, Aborter stop) async {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    if (stop.aborted) throw const SpeedAborted();
  }

  @override
  void close() {}
}

void main() {
  test('медиана и дрожание: медиана из замеров, дрожание — средняя разница соседних', () {
    expect(summarize([10, 20]), isNull);
    expect(summarize(null), isNull);
    final a = summarize([10, 30, 20, 20, 20, 20])!;
    expect((a.ping, a.jitter), (20, 6));
    final b = summarize([50, 50, 50])!;
    expect((b.ping, b.jitter), (50, 0));
    expect(mbps(1250000, 1000), 10);
    expect(mbps(100, 0), 0);
  });

  test('Aborter: подписка, отписка, срабатывание один раз', () {
    final a = Aborter();
    var n = 0;
    final off = a.listen(() => n++);
    a.listen(() => n += 10);
    off();
    a.abort();
    a.abort();
    expect(n, 10);
    var late = 0;
    a.listen(() => late++);
    expect(late, 1); // уже остановлен — вызывается сразу
  });

  test('limited: срабатывает по таймеру и по сигналу родителя', () async {
    final parent = Aborter();
    final l = limited(parent, const Duration(milliseconds: 30));
    expect(l.signal.aborted, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(l.signal.aborted, isTrue);
    final l2 = limited(parent, const Duration(seconds: 5));
    parent.abort();
    expect(l2.signal.aborted, isTrue);
    l2.clear();
  });

  test('уже остановленный тест заканчивается сразу и ничего не меряет', () async {
    final ctl = Aborter()..abort();
    final t0 = DateTime.now();
    final r = await runSpeedTest(_FakeNet(), ctl, (_, __) {});
    expect(DateTime.now().difference(t0).inMilliseconds < 1500, isTrue);
    expect([r.vpnPing, r.vpnJitter, r.netPing, r.netJitter, r.down, r.up], [-1, -1, -1, -1, -1, -1]);
  });

  test('остановка на ходу: пинги успевают, скачивание — -1', () async {
    final ctl = Aborter();
    final stages = <String>[];
    final t0 = DateTime.now();
    final r = await runSpeedTest(_FakeNet(), ctl, (res, stage) {
      stages.add(stage);
      if (stage == 'Скачивание…' && stages.where((s) => s == 'Скачивание…').length == 1) {
        Timer(const Duration(milliseconds: 400), ctl.abort);
      }
    });
    expect(DateTime.now().difference(t0).inMilliseconds < 6000, isTrue);
    expect(r.vpnPing >= 0 && r.netPing >= 0, isTrue);
    expect(r.down, -1);
    expect(stages.contains('Пинг до сайта VPN…') && stages.contains('Скачивание…'), isTrue);
  });

  test('HttpSpeedNet: скачивание, отдача, остановка и ошибка статуса на локальном сервере', () async {
    final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var posted = 0;
    srv.listen((req) async {
      if (req.uri.path == '/down') {
        req.response.add(Uint8List(300000));
        await req.response.close();
      } else if (req.uri.path == '/up') {
        await for (final c in req) {
          posted += c.length;
        }
        await req.response.close();
      } else if (req.uri.path == '/slow') {
        req.response.add(Uint8List(10));
        await req.response.flush();
        // дальше молчим: ждём обрыва клиентом
      } else {
        req.response.statusCode = 403;
        await req.response.close();
      }
    });
    final net = HttpSpeedNet();
    final base = 'http://127.0.0.1:${srv.port}';
    var got = 0;
    await for (final c in await net.get('$base/down', Aborter())) {
      got += c.length;
    }
    expect(got, 300000);
    await net.post('$base/up', Uint8List(123456), Aborter());
    expect(posted, 123456);
    var failed = false;
    try {
      await net.get('$base/nope', Aborter());
    } catch (_) {
      failed = true;
    }
    expect(failed, isTrue);
    // обрыв «зависшего» ответа
    final stop = Aborter();
    final s = await net.get('$base/slow', stop);
    Timer(const Duration(milliseconds: 100), stop.abort);
    var broke = false;
    try {
      await s.drain<void>().timeout(const Duration(seconds: 3));
    } on TimeoutException {
      broke = false;
    } catch (_) {
      broke = true;
    }
    expect(broke, isTrue);
    net.close();
    await srv.close(force: true);
  });
}