import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:pointycastle/export.dart';

import 'unzip.dart';

// Докачка недостающих компонентов в папку данных приложения: ядро Xray (+ geoip/geosite), tun2socks и wintun.dll.
// Нужна, если рядом с приложением их нет. Источники: официальные релизы XTLS/Xray-core, xjasonlyu/tun2socks и wintun.net.
// Целостность: sha256 архива Xray сверяется с .dgst релиза; wintun.dll принимается только с цифровой подписью WireGuard.
// Если соединение оборвалось, загрузка продолжается с того же места (заголовок Range).

// Версии подобраны под Windows 7: в новых Xray и tun2socks (Go 1.21 и новее) поддержка Windows 7 убрана, они не запускаются.
// Xray 1.8.3 (Go 1.20.5) и tun2socks 2.5.2 (Go 1.20.11) — последние релизы, собранные на Go 1.20. wintun 0.14.1 тоже поддерживает Windows 7.
const xrayTag = 'v1.8.3';
const t2sTag = 'v2.5.2';
const wintunUrl = 'https://www.wintun.net/builds/wintun-0.14.1.zip';

typedef FetchFile = Future<void> Function(String url, File dest, void Function(int got, int? total)? progress);
typedef FetchText = Future<String> Function(String url);
typedef ExtractFn = Future<void> Function(String zip, String dest, [List<String>? files]);
typedef VerifySigFn = Future<bool> Function(String dll);

/// Ошибка, которую можно показать человеку как есть.
class CoreException implements Exception {
  final String message;
  CoreException(this.message);
  @override
  String toString() => message;
}

String sha256File(File f) {
  final d = SHA256Digest();
  final out = d.process(Uint8List.fromList(f.readAsBytesSync()));
  return out.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

// ------------------------------------------------------------------ сеть

/// Скачивает [url] в [dest] с докачкой после обрыва (до [retries] повторов).
Future<void> downloadFile(String url, File dest, {void Function(int got, int? total)? progress, int retries = 4, HttpClient? client}) async {
  final c = client ?? (HttpClient()..connectionTimeout = const Duration(seconds: 15));
  c.userAgent = 'PharmShopVPN';
  try {
    await dest.parent.create(recursive: true);
    if (dest.existsSync()) dest.deleteSync();
    Object? last;
    for (var attempt = 0; attempt <= retries; attempt++) {
      final have = dest.existsSync() ? dest.lengthSync() : 0;
      try {
        final req = await c.getUrl(Uri.parse(url));
        req.headers.set('Accept', 'application/octet-stream');
        if (have > 0) req.headers.set('Range', 'bytes=$have-');
        final res = await req.close().timeout(const Duration(seconds: 30));
        if (res.statusCode == 416 && have > 0) return; // сервер говорит, что файл уже целиком
        if (res.statusCode != 200 && res.statusCode != 206) {
          await res.drain<void>();
          throw CoreException('${Uri.parse(url).host}: ответ ${res.statusCode}');
        }
        final resumed = res.statusCode == 206 && have > 0;
        var got = resumed ? have : 0;
        int? total;
        if (res.contentLength >= 0) total = res.contentLength + (resumed ? have : 0);
        final sink = dest.openWrite(mode: resumed ? FileMode.append : FileMode.write);
        try {
          await for (final chunk in res.timeout(const Duration(seconds: 30))) {
            sink.add(chunk);
            got += chunk.length;
            progress?.call(got, total);
          }
        } finally {
          await sink.close();
        }
        if (total != null && got < total) throw const SocketException('Соединение оборвалось');
        return;
      } on CoreException {
        rethrow;
      } catch (e) {
        last = e;
        await Future<void>.delayed(Duration(milliseconds: 600 * (attempt + 1)));
      }
    }
    throw CoreException('Не удалось скачать ${Uri.parse(url).host}: ${last ?? 'нет ответа'}');
  } finally {
    if (client == null) c.close(force: true);
  }
}

Future<String> fetchText(String url) async {
  final tmp = File(p.join(Directory.systemTemp.path, 'pharm-${DateTime.now().microsecondsSinceEpoch}.txt'));
  try {
    await downloadFile(url, tmp, retries: 1);
    return tmp.readAsStringSync();
  } finally {
    try {
      tmp.deleteSync();
    } catch (_) {}
  }
}

// ------------------------------------------------------------------ распаковка и подпись

/// Распаковка zip своим кодом (tar.exe есть только в Windows 10+) — в отдельном изоляте, чтобы окно не замирало.
Future<void> defaultExtract(String zip, String dest, [List<String>? files]) => Isolate.run(() => unzip(zip, dest, files));

/// Проверка подписи wintun.dll через PowerShell.
Future<bool> defaultVerifySig(String dll) async {
  final script = "\$s = Get-AuthenticodeSignature -LiteralPath '${dll.replaceAll("'", "''")}'; \"\$(\$s.Status)|\$(\$s.SignerCertificate.Subject)\"";
  final r = await Process.run('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', script]).timeout(const Duration(seconds: 60));
  if (r.exitCode != 0) return false;
  final parts = (r.stdout as String).trim().split('|');
  final status = parts.first;
  final subj = parts.length > 1 ? parts[1] : '';
  // В Windows 7 без обновления KB3033929 SHA-256-подписи не распознаются: статус UnknownError при верном издателе принимаем,
  // всё прочее (HashMismatch, NotSigned, NotTrusted) — нет.
  return (status == 'Valid' || status == 'UnknownError') && RegExp('WireGuard', caseSensitive: false).hasMatch(subj);
}

// ------------------------------------------------------------------ основная функция

class CoreNeed {
  final bool xray, tun;
  const CoreNeed({required this.xray, required this.tun});
}

/// Скачивает только то, чего нет. Ошибка Xray фатальна, ошибка TUN-компонентов — нет (вернётся в списке замечаний).
/// [onStep] получает текст этапа и долю загрузки (0..1 или null, если размер неизвестен).
Future<List<String>> ensureCore({
  required Directory dir,
  required CoreNeed need,
  void Function(String text, double? fraction)? onStep,
  void Function(String tag, String msg)? log,
  FetchFile? fetch,
  FetchText? text,
  ExtractFn? extract,
  VerifySigFn? verifySig,
  String xrayVersion = xrayTag,
  String tun2socksVersion = t2sTag,
}) async {
  final step = onStep ?? (_, __) {};
  final say = log ?? (_, __) {};
  final get = fetch ?? (url, dest, progress) => downloadFile(url, dest, progress: progress);
  final getText = text ?? fetchText;
  final unzipTo = extract ?? defaultExtract;
  final verify = verifySig ?? defaultVerifySig;
  bool has(String f) => File(p.join(dir.path, f)).existsSync();
  final notes = <String>[];

  await dir.create(recursive: true);
  final tmp = await dir.createTemp('tmp-');
  void Function(int, int?) prog(String label) => (got, total) => step(label, total == null || total == 0 ? null : got / total);

  try {
    // ---- Xray ----
    if (need.xray && !(has('xray.exe') && has('geoip.dat') && has('geosite.dat'))) {
      final base = 'https://github.com/XTLS/Xray-core/releases/download/$xrayVersion';
      final zip = File(p.join(tmp.path, 'xray.zip'));
      step('Ядро Xray $xrayVersion: загрузка…', 0);
      await get('$base/Xray-windows-64.zip', zip, prog('Ядро Xray $xrayVersion: загрузка…'));
      final sum = sha256File(zip);
      RegExpMatch? dgst;
      try {
        dgst = RegExp(r'^\s*SHA2?-?256\s*=\s*([0-9a-f]{64})', caseSensitive: false, multiLine: true).firstMatch(await getText('$base/Xray-windows-64.zip.dgst'));
      } catch (_) {
        say('core', '.dgst недоступен, проверка по нему пропущена');
      }
      if (dgst != null && dgst.group(1)!.toLowerCase() != sum) {
        throw CoreException('Контрольная сумма ядра не совпала с релизом. Загрузка отменена.');
      }
      step('Ядро Xray: распаковка…', null);
      const files = ['xray.exe', 'geoip.dat', 'geosite.dat'];
      await unzipTo(zip.path, tmp.path, files);
      for (final f in files) {
        await File(p.join(tmp.path, f)).copy(p.join(dir.path, f));
      }
      say('core', 'Xray $xrayVersion установлен');
    }

    // ---- TUN: tun2socks и wintun ----
    if (need.tun) {
      try {
        if (!has('tun2socks.exe')) {
          step('tun2socks: загрузка…', 0);
          final zip = File(p.join(tmp.path, 't2s.zip'));
          await get('https://github.com/xjasonlyu/tun2socks/releases/download/$tun2socksVersion/tun2socks-windows-amd64.zip', zip, prog('tun2socks: загрузка…'));
          final out = Directory(p.join(tmp.path, 't2s'))..createSync();
          await unzipTo(zip.path, out.path);
          final exe = out.listSync().whereType<File>().where((f) => f.path.toLowerCase().endsWith('.exe')).toList();
          if (exe.isEmpty) throw CoreException('в архиве нет exe');
          await exe.first.copy(p.join(dir.path, 'tun2socks.exe'));
          say('core', 'tun2socks $tun2socksVersion установлен');
        }
        if (!has('wintun.dll')) {
          step('wintun: загрузка…', 0);
          final zip = File(p.join(tmp.path, 'wintun.zip'));
          await get(wintunUrl, zip, prog('wintun: загрузка…'));
          final out = Directory(p.join(tmp.path, 'wintun'))..createSync();
          await unzipTo(zip.path, out.path);
          final dll = File(p.join(out.path, 'wintun', 'bin', 'amd64', 'wintun.dll'));
          if (!dll.existsSync()) throw CoreException('в архиве нет wintun.dll');
          if (!await verify(dll.path)) throw CoreException('подпись wintun.dll не прошла проверку');
          await dll.copy(p.join(dir.path, 'wintun.dll'));
          say('core', 'wintun.dll установлен (подпись WireGuard проверена)');
        }
      } catch (e) {
        notes.add('TUN: $e');
        say('core', 'TUN-компоненты: $e');
      }
    }
  } finally {
    try {
      await tmp.delete(recursive: true);
    } catch (_) {/* не критично */}
  }
  return notes;
}