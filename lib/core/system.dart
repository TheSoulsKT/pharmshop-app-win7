import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

// ---------------------------------------------------------------- ping

/// Одно TCP-соединение, мс. -1 — сервер не ответил.
Future<int> tcpOnce(String host, int port, Duration timeout) async {
  final sw = Stopwatch()..start();
  try {
    final s = await Socket.connect(host, port, timeout: timeout);
    s.destroy();
    return sw.elapsedMilliseconds;
  } catch (_) {
    return -1;
  }
}

/// Лучшее из трёх соединений, мс.
Future<int> pingHost(String host, int port) async {
  var best = -1;
  for (var i = 0; i < 3; i++) {
    final v = await tcpOnce(host, port, const Duration(seconds: 2));
    if (v < 0) {
      if (best < 0) return -1;
      continue;
    }
    best = best < 0 ? v : min(best, v);
  }
  return best;
}

// ---------------------------------------------------------------- store

/// Настройки в JSON-файле; ключ входа (refresh) — в защищённом хранилище ОС (DPAPI на Windows).
class Store {
  static const defaults = <String, dynamic>{
    'mode': 'system', 'autostart': false, 'startHidden': false, 'autoUpdate': true, 'maskLink': false, 'clipClear': false,
    'dns': 0, 'fragment': false, 'ipv6': false, 'bypassRu': false,
    'socksPort': 10808, 'httpPort': 10809,
    'adBlock': false, 'mux': false, 'allowLan': false, 'fragStrong': false,
    'autoBest': false, 'logLevel': 'warning', 'customDirect': '',
    'autoConnect': false, 'closeToTray': true,
    'customSub': '', 'server': '', 'subUrl': '', 'subRaw': '', 'subAt': 0, 'hwid': '', 'vpnPay': '',
  };

  late final File _file;
  final Map<String, dynamic> data = Map.of(defaults);
  final _secure = const FlutterSecureStorage();
  String refresh = '';

  Store._();

  static Future<Store> open() async {
    final s = Store._();
    final dir = await getApplicationSupportDirectory();
    s._file = File(p.join(dir.path, 'settings.json'));
    try {
      final t = jsonDecode(await s._file.readAsString());
      if (t is Map) s.data.addAll(t.cast<String, dynamic>());
    } catch (_) {/* первый запуск */}
    if ((s.data['hwid'] as String).isEmpty) {
      final r = Random.secure();
      s.data['hwid'] = List.generate(8, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
      await s.save();
    }
    try {
      s.refresh = await s._secure.read(key: 'refresh') ?? '';
    } catch (_) {}
    return s;
  }

  T get<T>(String k) => data[k] as T;

  Future<void> set(Map<String, dynamic> m) async {
    data.addAll(m);
    await save();
  }

  Future<void> save() async {
    try {
      await _file.parent.create(recursive: true);
      final tmp = File('${_file.path}.tmp');
      await tmp.writeAsString(const JsonEncoder.withIndent('  ').convert(data));
      await tmp.rename(_file.path);
    } catch (_) {/* диск недоступен — не роняем приложение */}
  }

  Future<void> setRefresh(String v) async {
    refresh = v;
    try {
      if (v.isEmpty) {
        await _secure.delete(key: 'refresh');
      } else {
        await _secure.write(key: 'refresh', value: v);
      }
    } catch (_) {}
  }
}

// ---------------------------------------------------------------- system proxy (Windows WinINET)

class SysProxy {
  static const _key = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings';
  static const _names = ['ProxyEnable', 'ProxyServer', 'ProxyOverride', 'AutoConfigURL'];
  static const _override = 'localhost;127.*;10.*;172.16.*;172.17.*;172.18.*;172.19.*;172.20.*;172.21.*;172.22.*;172.23.*;'
      '172.24.*;172.25.*;172.26.*;172.27.*;172.28.*;172.29.*;172.30.*;172.31.*;192.168.*;<local>';
  static const _refresh = r'''
Add-Type -Namespace W -Name N -MemberDefinition '[DllImport("wininet.dll", SetLastError=true)] public static extern bool InternetSetOption(IntPtr h, int o, IntPtr b, int l);'
[void][W.N]::InternetSetOption([IntPtr]::Zero, 39, [IntPtr]::Zero, 0)
[void][W.N]::InternetSetOption([IntPtr]::Zero, 37, [IntPtr]::Zero, 0)
''';

  final File _backup;
  SysProxy(Directory dir) : _backup = File(p.join(dir.path, 'sysproxy-backup.json'));

  static bool get supported => Platform.isWindows;

  /// Остался файл с прежними настройками: прошлый запуск закрылся аварийно.
  bool get hasBackupSync => _backup.existsSync();

  Future<String> _run(String exe, List<String> args) async {
    final r = await Process.run(exe, args, runInShell: false).timeout(const Duration(seconds: 15));
    if (r.exitCode != 0) throw Exception((r.stderr as String).trim());
    return r.stdout as String;
  }

  Future<Map<String, String>?> _read(String name) async {
    try {
      final out = await _run('reg.exe', ['query', _key, '/v', name]);
      final m = RegExp(r'^\s*\S+\s+(REG_\w+)\s+(.*)$', multiLine: true).firstMatch(out);
      if (m == null) return null;
      return {'type': m.group(1)!, 'data': m.group(2)!.trim()};
    } catch (_) {
      return null;
    }
  }

  Future<void> _write(String name, Map<String, dynamic>? v) async {
    if (v == null) {
      try {
        await _run('reg.exe', ['delete', _key, '/v', name, '/f']);
      } catch (_) {}
      return;
    }
    var data = v['data'] as String;
    if (v['type'] == 'REG_DWORD') data = (int.tryParse(data.replaceFirst('0x', ''), radix: 16) ?? 0).toString();
    await _run('reg.exe', ['add', _key, '/v', name, '/t', v['type'] as String, '/d', data, '/f']);
  }

  Future<void> _notify() async {
    try {
      await _run('powershell.exe', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', _refresh]);
    } catch (_) {}
  }

  /// Перед включением снимается копия прежних значений — чтобы вернуть их даже после аварийного выхода.
  Future<void> enable(int httpPort) async {
    if (!supported) throw Exception('Системный прокси поддерживается только в Windows');
    if (!await _backup.exists()) {
      final snap = <String, dynamic>{};
      for (final n in _names) {
        snap[n] = await _read(n);
      }
      await _backup.parent.create(recursive: true);
      await _backup.writeAsString(jsonEncode(snap));
    }
    await _write('ProxyEnable', {'type': 'REG_DWORD', 'data': '1'});
    await _write('ProxyServer', {'type': 'REG_SZ', 'data': '127.0.0.1:$httpPort'});
    await _write('ProxyOverride', {'type': 'REG_SZ', 'data': _override});
    await _write('AutoConfigURL', null);
    await _notify();
  }

  Future<void> restore() async {
    if (!supported || !await _backup.exists()) return;
    try {
      final snap = jsonDecode(await _backup.readAsString()) as Map<String, dynamic>;
      for (final n in _names) {
        final v = snap[n];
        await _write(n, v == null ? null : (v as Map).cast<String, dynamic>());
      }
      await _backup.delete();
    } catch (_) {}
    await _notify();
  }

  /// Синхронный возврат настроек на выходе из приложения (асинхронные вызовы там уже не успеют).
  void restoreSync() {
    if (!supported || !_backup.existsSync()) return;
    try {
      final snap = jsonDecode(_backup.readAsStringSync()) as Map<String, dynamic>;
      for (final n in _names) {
        final v = snap[n];
        if (v == null) {
          Process.runSync('reg.exe', ['delete', _key, '/v', n, '/f']);
        } else {
          final m = (v as Map).cast<String, dynamic>();
          var data = m['data'] as String;
          if (m['type'] == 'REG_DWORD') data = (int.tryParse(data.replaceFirst('0x', ''), radix: 16) ?? 0).toString();
          Process.runSync('reg.exe', ['add', _key, '/v', n, '/t', m['type'] as String, '/d', data, '/f']);
        }
      }
      _backup.deleteSync();
    } catch (_) {/* реестр недоступен */}
  }
}

// ---------------------------------------------------------------- xray process

class Xray {
  final List<Directory> dirs;
  final Directory runDir;
  Process? _proc;
  bool _stopping = false;
  File? _cfgFile;
  final List<String> tail = [];
  final _lines = StreamController<String>.broadcast();
  final _exits = StreamController<bool>.broadcast(); // true — ожидаемая остановка

  Xray(this.dirs, this.runDir);

  Stream<String> get lines => _lines.stream;
  Stream<bool> get exits => _exits.stream;
  bool get running => _proc != null;
  String get _exe => Platform.isWindows ? 'xray.exe' : 'xray';

  Directory? get binDir {
    for (final d in dirs) {
      if (File(p.join(d.path, _exe)).existsSync()) return d;
    }
    return null;
  }

  bool get available => binDir != null;
  bool get geoAvailable => binDir != null && File(p.join(binDir!.path, 'geoip.dat')).existsSync();
  String get lastLines => tail.length > 12 ? tail.sublist(tail.length - 12).join('\n') : tail.join('\n');

  void _push(List<int> chunk) {
    for (final l in utf8.decode(chunk, allowMalformed: true).split(RegExp(r'\r?\n'))) {
      final t = l.trim();
      if (t.isEmpty) continue;
      tail.add(t);
      if (tail.length > 200) tail.removeAt(0);
      _lines.add(t);
    }
  }

  Future<void> start(String configJson, int probePort) async {
    if (_proc != null) await stop();
    final dir = binDir;
    if (dir == null) throw Exception('Не найден $_exe. Положите ядро Xray рядом с приложением (папка xray)');
    final exe = p.join(dir.path, _exe);
    await runDir.create(recursive: true);
    _cfgFile = File(p.join(runDir.path, 'config.json'));
    await _cfgFile!.writeAsString(configJson);
    final env = {...Platform.environment, 'XRAY_LOCATION_ASSET': dir.path};
    tail.clear();

    final test = await Process.run(exe, ['run', '-test', '-config', _cfgFile!.path], workingDirectory: dir.path, environment: env)
        .timeout(const Duration(seconds: 20));
    if (test.exitCode != 0) {
      await _cleanup();
      final out = '${test.stdout}${test.stderr}'.trim().split(RegExp(r'\r?\n'));
      throw Exception('Ядро отклонило конфиг:\n${out.skip(max(0, out.length - 6)).join('\n')}');
    }

    _stopping = false;
    final proc = await Process.start(exe, ['run', '-config', _cfgFile!.path], workingDirectory: dir.path, environment: env);
    _proc = proc;
    proc.stdout.listen(_push);
    proc.stderr.listen(_push);
    proc.exitCode.then((_) async {
      final was = _stopping;
      if (identical(_proc, proc)) _proc = null;
      await _cleanup();
      _exits.add(was);
    });

    final t0 = DateTime.now();
    while (DateTime.now().difference(t0).inMilliseconds < 6000) {
      if (!identical(_proc, proc)) throw Exception('Ядро завершилось сразу после запуска:\n${lastLines.isEmpty ? 'без вывода' : lastLines}');
      if (await tcpOnce('127.0.0.1', probePort, const Duration(milliseconds: 300)) >= 0) return;
      await Future.delayed(const Duration(milliseconds: 150));
    }
    await stop();
    throw Exception('Ядро не открыло локальный порт за 6 секунд:\n${lastLines.isEmpty ? 'без вывода' : lastLines}');
  }

  Future<void> _cleanup() async {
    try {
      await _cfgFile?.delete(); // в конфиге ключи сервера
    } catch (_) {}
  }

  Future<void> stop() async {
    final pr = _proc;
    if (pr == null) {
      await _cleanup();
      return;
    }
    _stopping = true;
    if (Platform.isWindows) {
      await Process.run('taskkill', ['/PID', '${pr.pid}', '/T', '/F']);
    } else {
      pr.kill(ProcessSignal.sigterm);
    }
    await pr.exitCode.timeout(const Duration(seconds: 3), onTimeout: () {
      pr.kill(ProcessSignal.sigkill);
      return -1;
    });
  }

  /// Синхронная остановка на выходе из приложения.
  void stopSync() {
    final pr = _proc;
    if (pr == null) return;
    _stopping = true;
    try {
      if (Platform.isWindows) {
        Process.runSync('taskkill', ['/PID', '${pr.pid}', '/T', '/F']);
      } else {
        pr.kill(ProcessSignal.sigkill);
      }
    } catch (_) {/* уже завершён */}
    _proc = null;
    try {
      _cfgFile?.deleteSync();
    } catch (_) {}
  }
}

// ---------------------------------------------------------------- автозапуск и права администратора

/// Автозапуск с Windows: значение в HKCU\...\Run (права администратора не нужны). Запускается свёрнутым в трей.
class Autostart {
  static const _key = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';
  static const _name = 'PharmShopVPN';

  static Future<void> set(bool on) async {
    if (!Platform.isWindows) return;
    final r = on
        ? await Process.run('reg.exe', ['add', _key, '/v', _name, '/t', 'REG_SZ', '/d', '"${Platform.resolvedExecutable}" --hidden', '/f'])
        : await Process.run('reg.exe', ['delete', _key, '/v', _name, '/f']);
    // при выключении «нет такого значения» ошибкой не считаем
    if (on && r.exitCode != 0) throw Exception('Не удалось включить автозапуск: ${(r.stderr as String).trim()}');
  }

  static Future<bool> get enabled async {
    if (!Platform.isWindows) return false;
    final r = await Process.run('reg.exe', ['query', _key, '/v', _name]);
    return r.exitCode == 0;
  }
}

/// Запускает копию приложения с правами администратора (окно UAC) для режима TUN.
/// true — копия запущена, эту можно закрывать; новая сама подключится (--connect).
Future<bool> relaunchElevated() async {
  if (!Platform.isWindows) return false;
  String q(String x) => "'${x.replaceAll("'", "''")}'";
  final script = "\$ErrorActionPreference = 'Stop'; Start-Process -FilePath ${q(Platform.resolvedExecutable)} -ArgumentList ${q('--relaunched')},${q('--connect')} -Verb RunAs";
  try {
    final r = await Process.run('powershell.exe', ['-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden', '-Command', script]).timeout(const Duration(minutes: 2));
    return r.exitCode == 0;
  } catch (_) {
    return false;
  }
}

Future<Directory> appSupportDir() => getApplicationSupportDirectory();
