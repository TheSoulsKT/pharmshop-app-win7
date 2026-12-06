import 'dart:async';
import 'dart:convert';
import 'dart:io';

// Режим TUN для Windows: tun2socks создаёт виртуальный адаптер (wintun) и отдаёт весь трафик в локальный SOCKS Xray.
// Нужны права администратора (адаптер и маршруты).
//
// Порядок запуска:
//   1. узнаём основной маршрут (шлюз);
//   2. до всяких изменений добавляем маршруты к IP серверов VPN через прежний шлюз, иначе трафик самого ядра уйдёт в туннель (петля);
//   3. запускаем tun2socks, ждём появления адаптера, задаём адрес, DNS и низкую метрику;
//   4. перенаправляем весь трафик двумя маршрутами 0.0.0.0/1 и 128.0.0.0/1 (основной маршрут не трогаем, поэтому откат простой);
//   5. то же для IPv6 — пакеты уходят в туннель, где ядро их блокирует (утечек мимо VPN нет).
// Все маршруты непостоянные: исчезают при перезагрузке, а маршруты через адаптер удаляются вместе с ним.

const tunName = 'PharmVPN';
const tunAddr = '198.18.0.2'; // диапазон 198.18.0.0/15 зарезервирован для тестов и не встречается в обычных сетях
const tunMask = '255.254.0.0';
const tunGw = '198.18.0.1';
const _metric = '5';

typedef RunFn = Future<String> Function(String file, List<String> args);
typedef RunSyncFn = void Function(String file, List<String> args);
typedef ResolveFn = Future<List<String>> Function(String host);
typedef SpawnFn = Future<TunProcess> Function(String exe, List<String> args, String cwd);

/// Запущенный процесс tun2socks (в тестах подменяется).
abstract class TunProcess {
  int get pid;

  /// Строки вывода (stdout и stderr вместе).
  Stream<String> get output;
  Future<int> get exitCode;
}

class TunExit {
  final int code;
  final bool expected;
  const TunExit(this.code, this.expected);
}

// ---------------------------------------------------------------- разбор вывода route.exe и netsh.exe

// Windows 7 не знает командлетов Get-NetRoute / Get-NetAdapter (модуль NetTCPIP появился в Windows 8),
// поэтому всё берём из route.exe и netsh.exe: они есть во всех версиях.
const _ip4 = r'(\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3})';
final _routeLine = RegExp(r'^\s*' + _ip4 + r'\s+' + _ip4 + r'\s+(\S+)\s+' + _ip4 + r'\s+(\d+)\s*$');
final _ifaceLine = RegExp(r'^\s*(\d+)\s+\d+\s+\d+\s+\S+\s+(.+?)\s*$');

class DefaultRoute {
  final String gateway;
  final int metric;
  const DefaultRoute(this.gateway, this.metric);
}

/// Основной IPv4-маршрут из вывода `route -4 print`: с наименьшей метрикой, адрес самого VPN-адаптера не учитывается.
DefaultRoute? parseDefaultRoute(String out) {
  DefaultRoute? best;
  for (final line in out.split(RegExp(r'\r?\n'))) {
    final m = _routeLine.firstMatch(line);
    if (m == null || m.group(1) != '0.0.0.0' || m.group(2) != '0.0.0.0' || m.group(4) == tunAddr) continue;
    final metric = int.parse(m.group(5)!);
    if (best == null || metric < best.metric) {
      final gw = m.group(3)!;
      best = DefaultRoute(RegExp(r'^\d').hasMatch(gw) ? gw : '0.0.0.0', metric);
    }
  }
  return best;
}

/// Номер интерфейса по имени из вывода `netsh interface ipv4 show interfaces`. 0 — не найден.
int parseInterfaceIndex(String out, String name) {
  for (final line in out.split(RegExp(r'\r?\n'))) {
    final m = _ifaceLine.firstMatch(line);
    if (m != null && m.group(2) == name) return int.parse(m.group(1)!);
  }
  return 0;
}

/// Вывод консольных программ Windows приходит в кодовой странице cp866: делаем из него читаемый текст.
String oemText(List<int> bytes) {
  final b = StringBuffer();
  for (final c in bytes) {
    if (c < 0x80) {
      b.writeCharCode(c);
    } else if (c <= 0xAF) {
      b.writeCharCode(0x0410 + (c - 0x80)); // А–п
    } else if (c >= 0xE0 && c <= 0xEF) {
      b.writeCharCode(0x0440 + (c - 0xE0)); // р–я
    } else if (c == 0xF0) {
      b.writeCharCode(0x0401); // Ё
    } else if (c == 0xF1) {
      b.writeCharCode(0x0451); // ё
    } else {
      b.writeCharCode(0xFFFD);
    }
  }
  return b.toString();
}

String _bytesOf(Object? v) => v is List<int> ? oemText(v) : (v ?? '').toString();

Future<String> defaultRun(String file, List<String> args) async {
  final r = await Process.run(file, args, stdoutEncoding: null, stderrEncoding: null).timeout(const Duration(seconds: 20));
  final out = _bytesOf(r.stdout), err = _bytesOf(r.stderr);
  if (r.exitCode != 0) {
    final text = ('$err$out').trim().split(RegExp(r'\r?\n'));
    final tail = text.skip(text.length > 3 ? text.length - 3 : 0).join(' ').trim();
    throw Exception(tail.isEmpty ? '$file: код ${r.exitCode}' : tail);
  }
  return out;
}

void defaultRunSync(String file, List<String> args) {
  try {
    Process.runSync(file, args);
  } catch (_) {/* уже удалено */}
}

/// Есть ли права администратора (fltmc выполняется только в таком случае).
Future<bool> isAdmin([RunFn? run]) async {
  if (!Platform.isWindows && run == null) return false;
  try {
    await (run ?? defaultRun)('fltmc.exe', []);
    return true;
  } catch (_) {
    return false;
  }
}

class _RealProc implements TunProcess {
  final Process _p;
  final StreamController<String> _out = StreamController<String>();
  int _open = 2;
  _RealProc(this._p) {
    void pipe(Stream<List<int>> s) {
      s.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter()).listen(_out.add, onDone: () {
        if (--_open == 0) _out.close();
      }, onError: (_) {});
    }

    pipe(_p.stdout);
    pipe(_p.stderr);
  }
  @override
  int get pid => _p.pid;
  @override
  Stream<String> get output => _out.stream;
  @override
  Future<int> get exitCode => _p.exitCode;
}

Future<TunProcess> defaultSpawn(String exe, List<String> args, String cwd) async => _RealProc(await Process.start(exe, args, workingDirectory: cwd));

Future<List<String>> _defaultResolve(String host) async =>
    (await InternetAddress.lookup(host, type: InternetAddressType.IPv4)).map((a) => a.address).toList();

bool _isIpv4(String s) => RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(s) && s.split('.').every((p) => int.parse(p) <= 255);
bool _isIpv6(String s) => s.contains(':');

class _Route {
  final int v;
  final String dest, mask, prefix;
  final int idx;
  _Route.v4(this.dest, this.mask)
      : v = 4,
        prefix = '',
        idx = 0;
  _Route.v6(this.prefix, this.idx)
      : v = 6,
        dest = '',
        mask = '';
}

class Tun {
  final List<String> dirs;
  final void Function(String tag, String msg) log;
  final RunFn run;
  final RunSyncFn runSync;
  final SpawnFn spawn;
  final ResolveFn lookup;
  final int adapterWaitMs;

  TunProcess? _proc;
  bool _stopping = false;
  final List<_Route> _routes = [];
  final List<String> _tail = [];
  final _exits = StreamController<TunExit>.broadcast();

  Tun({
    this.dirs = const [],
    void Function(String, String)? log,
    RunFn? run,
    RunSyncFn? runSync,
    SpawnFn? spawn,
    ResolveFn? resolve,
    this.adapterWaitMs = 10000,
  })  : log = log ?? ((_, __) {}),
        run = run ?? defaultRun,
        runSync = runSync ?? defaultRunSync,
        spawn = spawn ?? defaultSpawn,
        lookup = resolve ?? _defaultResolve;

  Stream<TunExit> get exits => _exits.stream;
  bool get running => _proc != null;
  String get lastLines => _tail.length > 8 ? _tail.sublist(_tail.length - 8).join('\n') : _tail.join('\n');

  String _join(String d, String f) => d.endsWith('/') || d.endsWith('\\') ? '$d$f' : '$d${Platform.pathSeparator}$f';

  /// Папка, где лежат и tun2socks.exe, и wintun.dll.
  String? get binDir {
    for (final d in dirs) {
      if (d.isNotEmpty && File(_join(d, 'tun2socks.exe')).existsSync() && File(_join(d, 'wintun.dll')).existsSync()) return d;
    }
    return null;
  }

  bool get available => binDir != null;

  /// host → IPv4. Имя нельзя резолвить внутри туннеля, поэтому находим адреса заранее.
  Future<Map<String, String>> resolveHosts(Iterable<String> hosts) async {
    final pins = <String, String>{};
    for (final h in hosts.toSet()) {
      if (_isIpv4(h)) {
        pins[h] = h;
        continue;
      }
      if (_isIpv6(h)) throw Exception('Сервер $h имеет только IPv6-адрес: в режиме TUN такие серверы не поддерживаются');
      var ips = <String>[];
      try {
        ips = await lookup(h);
      } catch (_) {/* ниже понятная ошибка */}
      if (ips.isEmpty) throw Exception('Не удалось определить IPv4-адрес сервера $h. Проверьте интернет');
      pins[h] = ips.first;
    }
    return pins;
  }

  Future<DefaultRoute> defaultRoute() async {
    final r = parseDefaultRoute(await run('route.exe', ['-4', 'print', '0.0.0.0']));
    if (r == null) throw Exception('Не найден основной сетевой маршрут. Проверьте подключение к интернету');
    return r;
  }

  Future<int> _waitAdapter(TunProcess proc) async {
    final sw = Stopwatch()..start();
    while (sw.elapsedMilliseconds < adapterWaitMs) {
      if (!identical(_proc, proc)) throw Exception('tun2socks завершился при запуске:\n${lastLines.isEmpty ? 'без вывода' : lastLines}');
      var out = '';
      try {
        out = await run('netsh.exe', ['interface', 'ipv4', 'show', 'interfaces']);
      } catch (_) {/* ещё нет */}
      final idx = parseInterfaceIndex(out, tunName);
      if (idx > 0) return idx;
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    throw Exception('Адаптер TUN не появился за ${adapterWaitMs ~/ 1000} секунд.\n${lastLines.isEmpty ? 'tun2socks ничего не вывел' : lastLines}');
  }

  Future<void> _addRoute4(String dest, String mask, String gateway, String metric, [int? ifIndex]) async {
    final args = ['add', dest, 'mask', mask, gateway, 'metric', metric];
    if (ifIndex != null && ifIndex > 0) args.addAll(['if', '$ifIndex']);
    await run('route.exe', args);
    _routes.add(_Route.v4(dest, mask));
  }

  void _push(String line) {
    final t = line.trim();
    if (t.isEmpty) return;
    _tail.add(t);
    if (_tail.length > 100) _tail.removeAt(0);
    log('tun2socks', t);
  }

  /// [ips] — IPv4-адреса серверов VPN (до них трафик идёт мимо туннеля), [dns] — адрес DNS для адаптера.
  Future<void> start({required int socksPort, required List<String> ips, required String dns}) async {
    if (_proc != null) await stop();
    final dir = binDir;
    if (dir == null) throw Exception('Не найдены tun2socks.exe и wintun.dll для режима TUN. Переустановите приложение');
    _tail.clear();
    _routes.clear();
    _stopping = false;
    try {
      final gw = await defaultRoute();
      log('tun', 'основной маршрут: шлюз ${gw.gateway}');

      // 1. серверы VPN — мимо туннеля
      for (final ip in ips.toSet()) {
        await _addRoute4(ip, '255.255.255.255', gw.gateway, '1');
      }

      // 2. адаптер
      final proc = await spawn(_join(dir, 'tun2socks.exe'), ['--device', 'tun://$tunName', '--proxy', 'socks5://127.0.0.1:$socksPort', '--loglevel', 'warn'], dir);
      _proc = proc;
      proc.output.listen(_push, onError: (_) {});
      proc.exitCode.then((code) {
        final expected = _stopping;
        if (identical(_proc, proc)) _proc = null;
        _exits.add(TunExit(code, expected));
      });
      final idx = await _waitAdapter(proc);

      // 3. адрес, DNS, метрика
      await run('netsh.exe', ['interface', 'ipv4', 'set', 'address', 'name=$tunName', 'source=static', 'address=$tunAddr', 'mask=$tunMask']);
      await run('netsh.exe', ['interface', 'ipv4', 'set', 'dnsservers', 'name=$tunName', 'source=static', 'address=$dns', 'register=none', 'validate=no']);
      await run('netsh.exe', ['interface', 'ipv4', 'set', 'interface', 'interface=$tunName', 'metric=1']);

      // 4. весь IPv4-трафик в туннель
      await _addRoute4('0.0.0.0', '128.0.0.0', tunGw, _metric, idx);
      await _addRoute4('128.0.0.0', '128.0.0.0', tunGw, _metric, idx);

      // 5. IPv6 уходит в туннель и блокируется ядром; если система не даёт добавить маршрут, остаётся предупреждение
      for (final prefix in ['::/1', '8000::/1']) {
        try {
          await run('netsh.exe', ['interface', 'ipv6', 'add', 'route', 'prefix=$prefix', 'interface=$idx', 'metric=$_metric', 'store=active']);
          _routes.add(_Route.v6(prefix, idx));
        } catch (e) {
          log('tun', 'IPv6-маршрут $prefix не добавлен: ${e.toString().replaceFirst('Exception: ', '')}');
        }
      }
      log('tun', 'туннель поднят');
    } catch (e) {
      await stop();
      rethrow;
    }
  }

  Future<void> stop() async {
    _stopping = true;
    final routes = _routes.reversed.toList();
    _routes.clear();
    for (final r in routes) {
      try {
        if (r.v == 4) {
          await run('route.exe', ['delete', r.dest, 'mask', r.mask]);
        } else {
          await run('netsh.exe', ['interface', 'ipv6', 'delete', 'route', 'prefix=${r.prefix}', 'interface=${r.idx}']);
        }
      } catch (_) {/* маршрут уже исчез вместе с адаптером */}
    }
    final p = _proc;
    if (p != null) {
      unawaited(run('taskkill.exe', ['/PID', '${p.pid}', '/T', '/F']).then((_) => '', onError: (_) => ''));
      await p.exitCode.timeout(const Duration(seconds: 3), onTimeout: () => -1);
      if (identical(_proc, p)) _proc = null;
    }
  }

  /// Синхронная очистка при выходе из приложения.
  void stopSync() {
    _stopping = true;
    for (final r in _routes.reversed.toList()) {
      if (r.v == 4) {
        runSync('route.exe', ['delete', r.dest, 'mask', r.mask]);
      } else {
        runSync('netsh.exe', ['interface', 'ipv6', 'delete', 'route', 'prefix=${r.prefix}', 'interface=${r.idx}']);
      }
    }
    _routes.clear();
    final p = _proc;
    if (p != null) runSync('taskkill.exe', ['/PID', '${p.pid}', '/T', '/F']);
    _proc = null;
  }
}