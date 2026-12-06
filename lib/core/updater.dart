import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'fetchcore.dart' show downloadFile, fetchText, sha256File;

// Обновления из GitHub Releases.
// Порядок: проверка → скачивание (с докачкой и проверкой sha256, если рядом лежит файл .sha256) → запуск установщика.
// Если в релизе нет подходящего установщика, остаётся ручной режим: показывается версия и ссылка на страницу релиза.

/// Репозиторий с релизами.
const updateRepo = 'TheSoulsKT/pharmshop-app-win7';

/// Релизы этой сборки отличаются суффиксом тега (в Electron-версии для Windows 7 это «-win7»). Пустая строка — любые релизы.
const updateTagSuffix = '-win7';

/// Аргументы установщика. Пусто — установщик откроется как обычно; для тихой установки NSIS подойдёт ['/S'].
const updateInstallerArgs = <String>[];

final _releaseUrlRe = RegExp('^https://github\\.com/${RegExp.escape(updateRepo)}/');

/// Сравнение версий вида 1.2.3 / v1.2.3-beta: >0, если a новее b. Суффикс после «-» считается более ранним релизом.
int cmpVersion(String a, String b) {
  ({List<int> n, bool pre}) parse(String v) {
    final s = v.trim().replaceFirst(RegExp('^v', caseSensitive: false), '');
    final i = s.indexOf('-');
    final core = i < 0 ? s : s.substring(0, i);
    return (n: core.split('.').map((x) => int.tryParse(x.replaceAll(RegExp(r'\D'), '')) ?? 0).toList(), pre: i >= 0);
  }

  final x = parse(a), y = parse(b);
  final len = x.n.length > y.n.length ? x.n.length : y.n.length;
  for (var i = 0; i < len; i++) {
    final d = (i < x.n.length ? x.n[i] : 0) - (i < y.n.length ? y.n[i] : 0);
    if (d != 0) return d;
  }
  return x.pre == y.pre ? 0 : (x.pre ? -1 : 1);
}

/// Версия без суффикса сборки: «1.2.0-win7» → «1.2.0».
String cleanVersion(String tag) {
  var v = tag.trim().replaceFirst(RegExp('^v', caseSensitive: false), '');
  if (updateTagSuffix.isNotEmpty && v.toLowerCase().endsWith(updateTagSuffix)) v = v.substring(0, v.length - updateTagSuffix.length);
  return v;
}

/// Описание релиза → короткий обычный текст (разметку и ссылки не показываем).
String plainNotes(Object? n) {
  final t = (n ?? '').toString().replaceAll(RegExp('<[^>]*>'), '').replaceAll(RegExp(r'[#*`>_]'), '').replaceAll('\r', '').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
  return t.length > 700 ? t.substring(0, 700) : t;
}

enum UpdateStatus { idle, checking, none, available, downloading, ready, error }

class UpdateState {
  UpdateStatus status = UpdateStatus.idle;
  String current, version = '', notes = '', error = '', url = '';
  int progress = 0;

  /// true — установщик можно скачать и запустить из приложения; false — только ссылка на страницу релиза.
  bool canInstall = false;
  UpdateState(this.current);
}

class Updater {
  final String version;
  final Directory dir;
  final void Function(String tag, String msg) log;
  final void Function() onChange;
  final UpdateState state;

  /// Подменяется в тестах: ответ API релизов как разобранный JSON.
  final Future<dynamic> Function(String url) fetchJson;
  Timer? _timer;
  String _assetUrl = '', _assetName = '', _sumUrl = '';
  File? _file;

  Updater({required this.version, required this.dir, required this.onChange, void Function(String, String)? log, Future<dynamic> Function(String)? fetchJson})
      : log = log ?? ((_, __) {}),
        fetchJson = fetchJson ?? _defaultJson,
        state = UpdateState(version);

  static Future<dynamic> _defaultJson(String url) async => jsonDecode(await fetchText(url));

  bool get busy => state.status == UpdateStatus.checking || state.status == UpdateStatus.downloading;

  void _set(void Function(UpdateState s) f) {
    f(state);
    onChange();
  }

  String _short(Object e) {
    final t = e.toString().replaceFirst('Exception: ', '').split('\n').first;
    return t.length > 200 ? t.substring(0, 200) : t;
  }

  /// Ссылка на страницу релиза (только наш репозиторий).
  String get pageUrl => _releaseUrlRe.hasMatch(state.url) ? state.url : 'https://github.com/$updateRepo/releases/latest';

  Future<void> check() async {
    if (busy || state.status == UpdateStatus.ready) return;
    _set((s) {
      s.status = UpdateStatus.checking;
      s.error = '';
    });
    try {
      final list = await fetchJson('https://api.github.com/repos/$updateRepo/releases?per_page=30');
      if (list is! List) throw Exception('GitHub вернул неожиданный ответ');
      Map? best;
      for (final r in list) {
        if (r is! Map || r['draft'] == true || r['prerelease'] == true) continue;
        final tag = (r['tag_name'] ?? '').toString();
        if (updateTagSuffix.isNotEmpty && !tag.toLowerCase().endsWith(updateTagSuffix)) continue;
        if (best == null || cmpVersion(cleanVersion(tag), cleanVersion((best['tag_name'] ?? '').toString())) > 0) best = r;
      }
      if (best == null || cmpVersion(cleanVersion((best['tag_name'] ?? '').toString()), version) <= 0) {
        _set((s) {
          s.status = UpdateStatus.none;
          s.version = '';
        });
        return;
      }
      final rel = best;
      final assets = ((rel['assets'] as List?) ?? []).whereType<Map>().toList();
      Map? pick;
      bool exe(Map a) => (a['name'] ?? '').toString().toLowerCase().endsWith('.exe');
      for (final a in assets) {
        if (exe(a) && RegExp('setup|install', caseSensitive: false).hasMatch((a['name'] ?? '').toString())) pick = a;
      }
      pick ??= assets.where(exe).firstOrNull;
      _assetUrl = '';
      _assetName = '';
      _sumUrl = '';
      if (pick != null) {
        final u = (pick['browser_download_url'] ?? '').toString();
        if (u.startsWith('https://github.com/$updateRepo/')) {
          _assetUrl = u;
          _assetName = p.basename(Uri.parse(u).path);
          final sum = assets.where((a) => (a['name'] ?? '').toString().toLowerCase() == '${_assetName.toLowerCase()}.sha256').firstOrNull;
          _sumUrl = sum == null ? '' : (sum['browser_download_url'] ?? '').toString();
        }
      }
      final html = (rel['html_url'] ?? '').toString();
      _set((s) {
        s.status = UpdateStatus.available;
        s.version = cleanVersion((rel['tag_name'] ?? '').toString());
        s.notes = plainNotes(rel['body']);
        s.url = _releaseUrlRe.hasMatch(html) ? html : 'https://github.com/$updateRepo/releases/latest';
        s.canInstall = _assetUrl.isNotEmpty;
        s.progress = 0;
      });
    } catch (e) {
      _set((s) {
        s.status = UpdateStatus.error;
        s.error = _short(e);
      });
    }
  }

  Future<void> download() async {
    if (state.status != UpdateStatus.available || _assetUrl.isEmpty) return;
    _set((s) {
      s.status = UpdateStatus.downloading;
      s.progress = 0;
      s.error = '';
    });
    try {
      final f = File(p.join(dir.path, _assetName));
      var last = -1;
      await downloadFile(_assetUrl, f, progress: (got, total) {
        if (total == null || total == 0) return;
        final pc = (got * 100 / total).round();
        if (pc != last) {
          last = pc;
          _set((s) => s.progress = pc);
        }
      });
      if (_sumUrl.isNotEmpty) {
        final m = RegExp(r'[0-9a-f]{64}', caseSensitive: false).firstMatch(await fetchText(_sumUrl));
        if (m != null && m.group(0)!.toLowerCase() != sha256File(f)) {
          f.deleteSync();
          throw Exception('Контрольная сумма обновления не совпала. Загрузка отменена');
        }
      } else {
        log('update', 'в релизе нет файла .sha256: проверка суммы пропущена');
      }
      _file = f;
      _set((s) {
        s.status = UpdateStatus.ready;
        s.progress = 100;
      });
    } catch (e) {
      _set((s) {
        s.status = UpdateStatus.error;
        s.error = _short(e);
      });
    }
  }

  /// Запускает установщик отдельным процессом. true — запущен, приложение нужно закрыть.
  Future<bool> install() async {
    final f = _file;
    if (state.status != UpdateStatus.ready || f == null || !f.existsSync()) return false;
    try {
      await Process.start(f.path, updateInstallerArgs, mode: ProcessStartMode.detached);
      return true;
    } catch (e) {
      _set((s) {
        s.status = UpdateStatus.error;
        s.error = 'Не удалось запустить установщик: ${_short(e)}';
      });
      return false;
    }
  }

  /// Периодическая проверка: через 8 с после старта и далее каждые 6 часов.
  void schedule(bool Function() enabled) {
    void run() {
      if (enabled()) check();
    }

    Timer(const Duration(seconds: 8), run);
    _timer = Timer.periodic(const Duration(hours: 6), (_) => run());
  }

  void dispose() => _timer?.cancel();
}