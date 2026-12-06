import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

// Проверка пинга и скорости. Запросы идут через локальный HTTP-прокси ядра, пока VPN включён в режиме «системный»
// или «прокси» (в TUN весь трафик и так идёт через туннель), поэтому тест показывает скорость через VPN.
// Пинг — время ответа на пустой запрос (6 замеров, медиана; дрожание — средняя разница соседних замеров).
// Скорость — скачивание и отдача через speed.cloudflare.com (публичный сервис Cloudflare для таких тестов).

const speedVpnUrl = 'https://pvpn.vitrinka.net/';
const speedNetUrl = 'https://speed.cloudflare.com/__down?bytes=0';
const speedDownUrl = 'https://speed.cloudflare.com/__down?bytes=25000000';
const speedUpUrl = 'https://speed.cloudflare.com/__up';
const speedDownSeconds = 8;
const speedUpSeconds = 6;

double mbps(num bytes, num ms) => ms <= 0 ? 0 : bytes * 8 / 1e6 / (ms / 1000);

/// Сигнал остановки (в Dart нет AbortController). Срабатывает один раз.
class Aborter {
  bool _done = false;
  final List<void Function()> _subs = [];

  bool get aborted => _done;

  void abort() {
    if (_done) return;
    _done = true;
    final s = List.of(_subs);
    _subs.clear();
    for (final f in s) {
      f();
    }
  }

  /// Подписка на остановку; если сигнал уже сработал, вызывается сразу. Возвращает функцию отписки.
  void Function() listen(void Function() f) {
    if (_done) {
      f();
      return () {};
    }
    _subs.add(f);
    return () => _subs.remove(f);
  }
}

class Limited {
  final Aborter signal;
  final Timer _timer;
  final void Function() _unlink;
  Limited(this.signal, this._timer, this._unlink);
  void clear() {
    _timer.cancel();
    _unlink();
  }
}

/// Сигнал, который срабатывает по любому из двух условий: остановка теста или таймаут.
Limited limited(Aborter parent, Duration d) {
  final c = Aborter();
  final unlink = parent.listen(c.abort);
  final t = Timer(d, c.abort);
  return Limited(c, t, unlink);
}

/// Медиана и дрожание по списку замеров (мс). null, если удачных замеров меньше трёх.
({int ping, int jitter})? summarize(List<double>? times) {
  if (times == null || times.length < 3) return null;
  final sorted = List<double>.from(times)..sort();
  var j = 0.0;
  for (var i = 1; i < times.length; i++) {
    j += (times[i] - times[i - 1]).abs();
  }
  return (ping: sorted[sorted.length ~/ 2].round(), jitter: (j / (times.length - 1)).round());
}

class SpeedResult {
  int vpnPing = -1, vpnJitter = -1, netPing = -1, netJitter = -1;
  double down = -1, up = -1;
  SpeedResult copy() => SpeedResult()
    ..vpnPing = vpnPing
    ..vpnJitter = vpnJitter
    ..netPing = netPing
    ..netJitter = netJitter
    ..down = down
    ..up = up;
}

/// Сеть для теста (в тестах подменяется).
abstract class SpeedNet {
  /// GET: поток тела ответа. Запрос обрывается по [stop].
  Future<Stream<List<int>>> get(String url, Aborter stop);

  /// POST: отправляет [body] и дочитывает ответ. Запрос обрывается по [stop].
  Future<void> post(String url, List<int> body, Aborter stop);

  void close();
}

class SpeedAborted implements Exception {
  const SpeedAborted();
  @override
  String toString() => 'Запрос отменён';
}

class HttpSpeedNet implements SpeedNet {
  final HttpClient _c = HttpClient();

  /// [proxyPort] — порт локального HTTP-прокси ядра; null — напрямую.
  HttpSpeedNet({int? proxyPort}) {
    _c.connectionTimeout = const Duration(seconds: 5);
    _c.autoUncompress = false;
    _c.userAgent = 'PharmShopVPN';
    _c.findProxy = (_) => proxyPort == null ? 'DIRECT' : 'PROXY 127.0.0.1:$proxyPort';
  }

  void _noCache(HttpClientRequest r) {
    r.headers.set('Cache-Control', 'no-cache, no-store');
    r.headers.set('Pragma', 'no-cache');
  }

  @override
  Future<Stream<List<int>>> get(String url, Aborter stop) async {
    if (stop.aborted) throw const SpeedAborted();
    final req = await _c.getUrl(Uri.parse(url));
    _noCache(req);
    // пока ответа нет, запрос обрывается через abort()
    final unlinkReq = stop.listen(() {
      try {
        req.abort();
      } catch (_) {/* уже закрыт */}
    });
    final HttpClientResponse res;
    try {
      res = await req.close();
    } finally {
      unlinkReq();
    }
    if (stop.aborted) {
      res.listen(null).cancel();
      throw const SpeedAborted();
    }
    if (res.statusCode >= 400) {
      await res.drain<void>();
      throw HttpException('HTTP ${res.statusCode}', uri: Uri.parse(url));
    }
    // когда ответ уже идёт, abort() его не обрывает: соединение закрывается отменой подписки
    final out = StreamController<List<int>>();
    late final StreamSubscription<List<int>> sub;
    late final void Function() unlink;
    sub = res.listen(out.add, onError: out.addError, onDone: () {
      unlink();
      out.close();
    }, cancelOnError: true);
    unlink = stop.listen(() {
      sub.cancel();
      if (!out.isClosed) {
        out.addError(const SpeedAborted());
        out.close();
      }
    });
    out.onPause = sub.pause;
    out.onResume = sub.resume;
    out.onCancel = () {
      unlink();
      return sub.cancel();
    };
    return out.stream;
  }

  @override
  Future<void> post(String url, List<int> body, Aborter stop) async {
    if (stop.aborted) throw const SpeedAborted();
    final req = await _c.postUrl(Uri.parse(url));
    _noCache(req);
    req.headers.contentType = ContentType.binary;
    req.contentLength = body.length;
    stop.listen(() {
      try {
        req.abort();
      } catch (_) {/* уже закрыт */}
    });
    req.add(body);
    final res = await req.close();
    await res.drain<void>();
  }

  @override
  void close() => _c.close(force: true);
}

Future<({int ping, int jitter})?> _pingUrl(SpeedNet net, String url, Aborter ctl) async {
  final times = <double>[];
  for (var i = 0; i < 6; i++) {
    if (ctl.aborted) return null;
    final sw = Stopwatch()..start();
    final lim = limited(ctl, const Duration(seconds: 4));
    try {
      final body = await net.get(url, lim.signal);
      await body.drain<void>();
      times.add(sw.elapsedMicroseconds / 1000);
    } catch (_) {/* этот замер не удался — пропускаем */} finally {
      lim.clear();
    }
    await Future<void>.delayed(const Duration(milliseconds: 80));
  }
  return summarize(times);
}

/// Несколько потоков качают или отдают данные, пока не выйдет время. Возвращает Мбит/с (-1 — не удалось или остановлено).
Future<double> _transfer(int seconds, int threads, Aborter ctl, void Function(double) report, Future<void> Function(Aborter stop, void Function(int) add) work) async {
  var total = 0;
  final sw = Stopwatch()..start();
  final stop = Aborter();
  final unlink = ctl.listen(stop.abort);
  final timer = Timer(Duration(seconds: seconds), stop.abort);
  final tick = Timer.periodic(const Duration(milliseconds: 300), (_) => report(mbps(total, sw.elapsedMilliseconds)));
  try {
    await Future.wait(List.generate(threads, (_) => work(stop, (n) => total += n).catchError((Object _) {})));
  } finally {
    timer.cancel();
    tick.cancel();
    unlink();
  }
  if (ctl.aborted) return -1;
  final v = mbps(total, sw.elapsedMilliseconds);
  return total > 0 ? v : -1;
}

/// Запуск теста. [onUpdate] вызывается по мере готовности. -1 в результате — не удалось.
Future<SpeedResult> runSpeedTest(SpeedNet net, Aborter ctl, void Function(SpeedResult r, String stage) onUpdate) async {
  final r = SpeedResult();
  void upd(String stage) => onUpdate(r.copy(), stage);

  upd('Пинг до сайта VPN…');
  final a = await _pingUrl(net, speedVpnUrl, ctl);
  if (a != null) {
    r.vpnPing = a.ping;
    r.vpnJitter = a.jitter;
  }
  upd('Пинг до интернета…');
  final b = await _pingUrl(net, speedNetUrl, ctl);
  if (b != null) {
    r.netPing = b.ping;
    r.netJitter = b.jitter;
  }

  upd('Скачивание…');
  r.down = await _transfer(speedDownSeconds, 4, ctl, (v) {
    r.down = v;
    upd('Скачивание…');
  }, (stop, add) async {
    while (!stop.aborted) {
      final body = await net.get(speedDownUrl, stop);
      await for (final chunk in body) {
        add(chunk.length);
        if (stop.aborted) break;
      }
    }
  });

  upd('Отдача…');
  final chunk = Uint8List(1024 * 1024)..fillRange(0, 1024 * 1024, 0x61);
  r.up = await _transfer(speedUpSeconds, 3, ctl, (v) {
    r.up = v;
    upd('Отдача…');
  }, (stop, add) async {
    while (!stop.aborted) {
      await net.post(speedUpUrl, chunk, stop);
      add(chunk.length);
    }
  });
  upd('');
  return r;
}