import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import '../core/api.dart';
import '../core/fetchcore.dart';
import '../core/shop.dart';
import '../core/speed.dart';
import '../core/sub_parser.dart';
import '../core/system.dart';
import '../core/tun.dart';
import '../core/updater.dart';
import '../core/xray_config.dart';

enum VpnStatus { disconnected, connecting, connected }

const vpnModes = ['system', 'tun', 'proxy'];
const cabinetUrl = 'https://pvpn.vitrinka.net/app/plans';

/// Срок и трафик подписки для показа (из кабинета или из заголовков чужой подписки).
class SubInfo {
  final String name, endDate;
  final int? daysLeft, used, limit;
  final bool active, frozen, lifetime;
  SubInfo({required this.name, this.endDate = '', this.daysLeft, this.used, this.limit, this.active = true, this.frozen = false, this.lifetime = false});
}

/// Подписка аккаунта вместе с признаками, нужными экрану «Подписки».
class SubView {
  final int idx;
  final SubInfo info;
  final bool selectable, current, manageable, renewable, hasLink, trial;
  final int devices, totalDays;
  final String linkHost, rotateAt;
  SubView(this.idx, this.info,
      {required this.selectable,
      required this.current,
      required this.manageable,
      required this.renewable,
      required this.hasLink,
      required this.trial,
      required this.devices,
      required this.totalDays,
      required this.linkHost,
      required this.rotateAt});
}

class CoreState {
  String status = 'idle'; // idle | working | done | error
  String text = '', error = '';
  double? fraction;
}

class SpeedState {
  final bool running;
  final String stage, error;
  final SpeedResult? result;
  const SpeedState({this.running = false, this.stage = '', this.result, this.error = ''});
}

class DevicesInfo {
  final List<Device> devices;
  final List<BlockedDevice> blocks;
  DevicesInfo(this.devices, this.blocks);
}

class UpgradeInfo {
  final int total, balance;
  final List<UpgradeOption> options;
  final String lastErr;
  UpgradeInfo(this.total, this.options, this.balance, this.lastErr);
}

class AppState extends ChangeNotifier {
  final Store store;
  late final VpnApi api;
  late final Xray xray;
  late final Tun tun;
  late final SysProxy sysproxy;
  late final Updater updater;
  late final Directory coreDir;
  String version = '';

  VpnStatus status = VpnStatus.disconnected;
  String error = '';
  bool busy = false, loading = false, fromCache = false, isAdminNow = false, quitting = false;
  List<VpnServer> servers = [];
  String activeServer = '', activeMode = '';
  SubInfo? subInfo;
  List<Map<String, dynamic>> subsAll = [];
  final List<String> logs = [];
  final CoreState core = CoreState();
  SpeedState speed = const SpeedState();
  Aborter? _speedCtl;

  /// Закрыть приложение (задаётся в main.dart: закрывает окно и процесс).
  Future<void> Function()? onQuit;

  // магазин
  Catalog? catalog;
  DateTime? _catalogAt;
  int balance = -1;
  DateTime? _balanceAt;
  String payPending = '', payNote = '';
  bool payGaveUp = false, _payLock = false;
  int _payTries = 0;
  Timer? _payTimer;

  AppState._(this.store);

  static Future<AppState> create({bool connectNow = false}) async {
    final store = await Store.open();
    final s = AppState._(store);
    s.api = VpnApi(store, s.log);
    final support = await appSupportDir();
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    s.coreDir = Directory(p.join(support.path, 'core'));
    final dirs = [p.join(exeDir, 'xray'), s.coreDir.path];
    s.xray = Xray(dirs.map(Directory.new).toList(), Directory(p.join(support.path, 'run')));
    s.tun = Tun(dirs: dirs, log: s.log);
    s.sysproxy = SysProxy(support);
    try {
      s.version = (await PackageInfo.fromPlatform()).version;
    } catch (_) {
      s.version = '1.0.0';
    }
    s.updater = Updater(version: s.version, dir: Directory(p.join(support.path, 'updates')), log: s.log, onChange: s.notifyListeners);

    s.xray.lines.listen((l) => s.log('xray', l));
    s.xray.exits.listen((expected) async {
      if (expected) return;
      s.log('xray', 'ядро завершилось');
      try {
        await s.tun.stop();
        await s.sysproxy.restore();
      } catch (_) {/* уже остановлено */}
      if (s.status != VpnStatus.disconnected) s._failNotify('Ядро Xray неожиданно остановилось.\n${s.xray.lastLines}');
    });
    s.tun.exits.listen((x) async {
      if (x.expected) return;
      s.log('tun', 'tun2socks завершился (код ${x.code})');
      try {
        await s.tun.stop();
        await s.xray.stop();
      } catch (_) {/* уже остановлено */}
      if (s.status != VpnStatus.disconnected) s._failNotify('Туннель TUN неожиданно остановился.\n${s.tun.lastLines}');
    });

    if (s.sysproxy.hasBackupSync) {
      await s.sysproxy.restore(); // после аварийного выхода прошлого запуска
      s.log('proxy', 'восстановлены настройки прокси после аварийного завершения');
    }
    unawaited(isAdmin().then((v) {
      s.isAdminNow = v;
      s.notifyListeners();
    }));

    s.payPending = store.get<String>('vpnPay');
    s.updater.schedule(() => store.get<bool>('autoUpdate'));
    if (!s.xray.available || (s.mode == 'tun' && !s.tun.available)) {
      s.log('xray', 'не хватает компонентов — докачиваем');
      unawaited(s.downloadCore());
    }
    if (s.hasSub) {
      // сразу показываем сохранённый список, свежий подтягиваем в фоне
      try {
        final cached = s.custom && !_isHttpUrl(store.get<String>('customSub')) ? store.get<String>('customSub') : store.get<String>('subRaw');
        if (cached.isNotEmpty) {
          s.servers = parseSubscription(cached);
          s.fromCache = true;
        }
      } catch (_) {/* копия повреждена */}
      final first = s.api.loggedIn ? s.syncAccount() : s.loadServersOrThrow();
      unawaited(first.catchError((Object e) => s.log('sub', _msg(e))).then((_) async {
        if ((store.get<bool>('autoConnect') || connectNow) && s.servers.isNotEmpty) await s.connect();
      }));
    }
    if (s.payPending.isNotEmpty && s.api.loggedIn) s.startPayPoll(reset: true);
    return s;
  }

  // ---------- геттеры ----------
  bool get loggedIn => api.loggedIn;
  bool get hasSub => store.get<String>('subUrl').isNotEmpty || store.get<String>('customSub').isNotEmpty;
  bool get custom => store.get<String>('customSub').isNotEmpty;
  String get selected => store.get<String>('server');
  String get mode {
    final m = store.get<String>('mode');
    return vpnModes.contains(m) ? m : 'system';
  }

  T setting<T>(String k) => store.get<T>(k);
  String get logsText => logs.join('\n');
  static bool _isHttpUrl(String t) => RegExp(r'^https?://\S+$', caseSensitive: false).hasMatch(t.trim());

  void log(String tag, String msg) {
    final t = DateTime.now();
    final hh = '${t.hour}'.padLeft(2, '0'), mm = '${t.minute}'.padLeft(2, '0'), ss = '${t.second}'.padLeft(2, '0');
    logs.add('$hh:$mm:$ss [$tag] ${msg.length > 500 ? msg.substring(0, 500) : msg}');
    if (logs.length > 300) logs.removeAt(0);
    notifyListeners();
  }

  /// Подключение не удалось или оборвалось: показываем ошибку, состояние — «отключено».
  void _fail(Object e) {
    error = _msg(e);
    status = VpnStatus.disconnected;
    activeServer = '';
    activeMode = '';
    log('vpn', error.split('\n').first);
  }

  void _failNotify(Object e) {
    _fail(e);
    notifyListeners();
  }

  static String _msg(Object e) => e.toString().replaceFirst('Exception: ', '');

  Future<T?> _guard<T>(Future<T> Function() f) async {
    try {
      error = '';
      return await f();
    } catch (e) {
      error = _msg(e);
      log('err', error);
    } finally {
      notifyListeners();
    }
    return null;
  }

  /// Вызовы кабинета: если сессия кончилась, приложение узнаёт об этом сразу (экран входа).
  Future<T> _acct<T>(Future<T> Function() f) async {
    try {
      return await f();
    } on AuthException {
      catalog = null;
      subsAll = [];
      notifyListeners();
      rethrow;
    }
  }

  // ---------- вход ----------

  static final _mailRe = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]{2,}$');

  static String needEmail(String v) {
    final e = v.trim();
    if (!_mailRe.hasMatch(e) || e.length > 200) throw Exception('Проверьте адрес почты');
    return e;
  }

  static String needPass(String v, [int min = 6]) {
    if (v.length < min || v.length > 200) throw Exception('Пароль слишком короткий');
    return v;
  }

  static String needCode(String v) {
    final c = v.trim();
    if (c.isEmpty || c.length > 32) throw Exception('Введите код из письма');
    return c;
  }

  Future<bool> loginEmail(String email, String pass) async {
    busy = true;
    notifyListeners();
    final r = await _guard(() async {
      if (email.trim().isEmpty || pass.isEmpty) throw Exception('Введите почту и пароль');
      await api.loginEmail(email.trim(), pass);
      log('auth', 'вход выполнен');
      await _afterLogin();
      return true;
    });
    busy = false;
    notifyListeners();
    return r == true;
  }

  /// Вход уже выполнен, даже если подписку получить не удалось.
  Future<void> _afterLogin() async {
    try {
      await syncAccount();
    } finally {
      notifyListeners();
    }
  }

  String _lastBotUrl = '';

  Future<Map<String, dynamic>?> tgStart() => _guard(() async {
        final j = await api.startTelegramLogin();
        final url = (j['bot_url'] ?? '').toString();
        _lastBotUrl = RegExp(r'^https://(t\.me|telegram\.me)/').hasMatch(url) || url.startsWith('tg://') ? url : '';
        return j;
      });

  Future<void> tgReopen() async {
    if (_lastBotUrl.isNotEmpty) await launchUrl(Uri.parse(_lastBotUrl), mode: LaunchMode.externalApplication);
  }

  String get tgBotUrl => _lastBotUrl;

  /// Опрашивает вход через Telegram; возвращает true после подтверждения.
  Future<bool> tgPoll(String id) async {
    final r = await _guard(() async {
      final st = await api.pollTelegramLogin(id);
      if (st == 'confirmed') {
        log('auth', 'вход через Telegram выполнен');
        await _afterLogin();
        return 'confirmed';
      }
      return st;
    });
    return r == 'confirmed';
  }

  /// Вход без аккаунта: только ссылка подписки.
  Future<bool> loginWithLink(String url) async {
    final r = await _guard(() async {
      final u = url.trim();
      final uri = Uri.tryParse(u);
      if (uri == null || !uri.hasScheme) throw Exception('Это не похоже на ссылку');
      if (uri.scheme != 'https' && uri.scheme != 'http') throw Exception('Ссылка должна начинаться с https://');
      await store.set({'subUrl': u, 'subRaw': '', 'subAt': 0, 'server': '', 'customSub': ''});
      subInfo = null;
      subsAll = [];
      try {
        await loadServersOrThrow();
      } catch (e) {
        await store.set({'subUrl': ''});
        servers = [];
        rethrow;
      }
      return true;
    });
    return r == true;
  }

  // регистрация и сброс пароля по почте (каждый шаг бросает понятную ошибку)
  Future<void> regRequest(String email, String password) async => api.registerRequest(needEmail(email), needPass(password));

  Future<void> regConfirm(String email, String code, String password) async {
    await api.registerConfirm(needEmail(email), needCode(code), needPass(password));
    log('auth', 'регистрация выполнена');
    await _afterLogin();
  }

  Future<void> resetRequest(String email) async => api.resetRequest(needEmail(email));

  /// true — сайт сразу вошёл в аккаунт, false — нужно войти с новым паролем.
  Future<bool> resetConfirm(String email, String code, String password) async {
    final signed = await api.resetConfirm(needEmail(email), needCode(code), needPass(password));
    log('auth', signed ? 'пароль изменён, вход выполнен' : 'пароль изменён');
    if (signed) await _afterLogin();
    return signed;
  }

  Future<void> logout() async {
    await disconnect(silent: true);
    await api.logout();
    await store.set({'customSub': ''});
    catalog = null;
    servers = [];
    subsAll = [];
    subInfo = null;
    status = VpnStatus.disconnected;
    error = '';
    notifyListeners();
  }

  // ---------- подписки и серверы ----------

  Map<String, dynamic>? _pickSub(List<Map<String, dynamic>> subs) {
    bool link(Map s) => (s['subscription_url'] ?? '').toString().isNotEmpty;
    for (final s in subs) {
      if (link(s) && s['is_active'] == true && s['is_frozen'] != true) return s;
    }
    for (final s in subs) {
      if (link(s)) return s;
    }
    return null;
  }

  static String _s(Object? v) => v is String ? (v.length > 80 ? v.substring(0, 80) : v) : '';
  static int? _n(Object? v) => v is num && v.isFinite ? v.toInt() : null;

  SubInfo? _infoOf(Map? s) {
    if (s == null) return null;
    return SubInfo(
      name: _s(s['plan_name']).isNotEmpty ? _s(s['plan_name']) : _s(s['name']),
      endDate: _s(s['end_date']),
      daysLeft: _n(s['days_left']),
      active: s['is_active'] == true,
      frozen: s['is_frozen'] == true || s['frozen'] == true,
      lifetime: s['is_lifetime'] == true,
      used: _n(s['used_traffic_bytes']),
      limit: _n(s['traffic_limit_bytes']),
    );
  }

  /// Срок и трафик из заголовков чужой подписки в том же виде, что и у нашей. null — панель ничего не прислала.
  SubInfo? _metaInfo(SubMeta? m) {
    if (m == null || (m.used == null && m.limit == null && m.expire == null)) return null;
    return SubInfo(
      name: m.name.isEmpty ? 'Своя подписка' : m.name,
      endDate: m.expire == null ? '' : DateTime.fromMillisecondsSinceEpoch(m.expire! * 1000, isUtc: true).toIso8601String(),
      daysLeft: m.daysLeft,
      active: m.daysLeft == null || m.daysLeft! > 0,
      used: m.used,
      limit: m.limit,
    );
  }

  List<SubView> get subViews {
    final cur = store.get<String>('subUrl');
    final isCustom = custom;
    final out = <SubView>[];
    for (var i = 0; i < subsAll.length; i++) {
      final x = subsAll[i];
      final url = (x['subscription_url'] ?? '').toString();
      final okId = validId(VpnApi.subId(x));
      out.add(SubView(
        i,
        _infoOf(x)!,
        selectable: url.isNotEmpty,
        current: !isCustom && url.isNotEmpty && url == cur,
        manageable: okId,
        renewable: okId,
        hasLink: url.startsWith('https://'),
        trial: x['is_trial'] == true,
        devices: _n(x['devices']) ?? 0,
        totalDays: _n(x['days']) ?? 0,
        linkHost: Uri.tryParse(url)?.host ?? '',
        rotateAt: rotateWait(x['link_rotation_available_at']),
      ));
    }
    return out;
  }

  void _applyList(List<VpnServer> list, bool cache) {
    final old = {for (final s in servers) s.name: s.ping};
    for (final s in list) {
      s.ping = old[s.name] ?? 0;
    }
    servers = list;
    fromCache = cache;
    if (list.isNotEmpty && !list.any((s) => s.name == selected)) store.set({'server': list.first.name});
    log('sub', 'серверов: ${list.length}${cache ? ' (из сохранённой копии)' : ''}');
  }

  /// Загружает список серверов. Ошибки уходят в баннер.
  Future<void> loadServers() => _guard(loadServersOrThrow);

  Future<void> loadServersOrThrow() async {
    final cs = store.get<String>('customSub').trim();
    if (cs.isNotEmpty && !_isHttpUrl(cs)) {
      // своя подписка из ссылок или конфига: сети не нужно
      subInfo = null;
      _applyList(parseSubscription(cs), false);
      notifyListeners();
      return;
    }
    final url = cs.isNotEmpty ? cs : store.get<String>('subUrl');
    if (url.isEmpty) {
      servers = [];
      subInfo = null;
      notifyListeners();
      return;
    }
    loading = true;
    notifyListeners();
    try {
      final r = await api.loadServers(url);
      _applyList(r.list, r.fromCache);
      if ((cs.isNotEmpty || !api.loggedIn) && !r.fromCache) subInfo = _metaInfo(r.meta);
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  /// Подписки кабинета + список серверов выбранной.
  Future<void> syncAccount() async {
    final list = await api.subscriptions();
    subsAll = list.whereType<Map>().map((m) => m.cast<String, dynamic>()).toList();
    if (custom) {
      notifyListeners();
      await loadServersOrThrow(); // выбрана своя подписка: аккаунт её не подменяет
      return;
    }
    final cur = store.get<String>('subUrl');
    final s = subsAll.where((x) => cur.isNotEmpty && (x['subscription_url'] ?? '') == cur).firstOrNull ?? _pickSub(subsAll);
    subInfo = _infoOf(s);
    final url = (s?['subscription_url'] ?? '').toString();
    if (s != null && url != cur) await store.set({'subUrl': url, 'subRaw': '', 'subAt': 0});
    if (s == null) {
      servers = [];
      log('sub', 'в кабинете нет подписок');
      notifyListeners();
      return;
    }
    if (subInfo!.frozen) {
      servers = []; // у замороженной подписки серверов нет
      log('sub', 'подписка заморожена');
      notifyListeners();
      return;
    }
    await loadServersOrThrow();
  }

  /// Кнопка «Обновить»: подписки аккаунта или просто список серверов.
  Future<void> refresh() => _guard(() => api.loggedIn ? syncAccount() : loadServersOrThrow());

  Future<void> useSub(int idx) async {
    final x = idx >= 0 && idx < subsAll.length ? subsAll[idx] : null;
    final url = (x?['subscription_url'] ?? '').toString();
    if (x == null || url.isEmpty) throw Exception('У этой подписки нет ссылки: её нельзя выбрать');
    if (busy || status == VpnStatus.connected) throw Exception('Чтобы сменить подписку, сначала отключите VPN');
    await store.set({'subUrl': url, 'subRaw': '', 'subAt': 0, 'server': '', 'customSub': ''});
    subInfo = _infoOf(x);
    notifyListeners();
    await loadServersOrThrow();
  }

  /// Своя подписка: ссылка, список ссылок на серверы или конфиг Xray. Сначала проверяем, что получаются серверы, потом сохраняем.
  Future<void> setCustomSub(String text) async {
    final t = text.trim();
    if (t.isEmpty) throw Exception('Вставьте ссылку подписки или код сервера');
    if (t.length > 200000) throw Exception('Слишком длинный текст');
    if (busy || status == VpnStatus.connected) throw Exception('Чтобы сменить подписку, сначала отключите VPN');
    final prev = store.get<String>('customSub');
    if (_isHttpUrl(t)) {
      if (t.contains('\n')) throw Exception('Ссылка должна быть одна');
      parseSubscription(await api.downloadSub(t));
    } else {
      parseSubscription(t);
    }
    await store.set({'customSub': t, 'subRaw': '', 'subAt': 0, 'server': ''});
    try {
      await loadServersOrThrow();
    } catch (e) {
      await store.set({'customSub': prev});
      rethrow;
    }
    log('sub', 'добавлена своя подписка');
  }

  Future<void> customOff() async {
    if (busy || status == VpnStatus.connected) {
      error = 'Сначала отключите VPN';
      notifyListeners();
      return;
    }
    await store.set({'customSub': '', 'server': ''});
    servers = [];
    subInfo = null;
    if (api.loggedIn) {
      await _guard(syncAccount);
    } else {
      await _guard(loadServersOrThrow);
    }
    notifyListeners();
  }

  Future<void> select(String name) async {
    if (!servers.any((s) => s.name == name)) return;
    await store.set({'server': name});
    notifyListeners();
    // VPN уже включён: переключаемся на выбранный сервер, иначе туннель так и останется на прежнем
    if (status == VpnStatus.connected && !busy && activeServer != name) {
      log('vpn', 'смена сервера: $activeServer → $name');
      await disconnect(silent: true);
      await connect(manual: true);
    }
  }

  Future<void> pingAll() async {
    final items = [...servers];
    var next = 0;
    Future<void> worker() async {
      while (next < items.length) {
        final s = items[next++];
        final ep = s.endpoints;
        s.ping = ep.isEmpty ? -1 : await pingHost(ep.first.$1, ep.first.$2);
        notifyListeners();
      }
    }

    await Future.wait([worker(), worker(), worker(), worker()]);
  }

  // ---------- докачка ядра и TUN-компонентов ----------

  Future<void> downloadCore() async {
    if (!Platform.isWindows || core.status == 'working') return;
    final need = CoreNeed(xray: !xray.available, tun: !tun.available);
    if (!need.xray && !need.tun) return;
    void set(String st, {String? text, double? fraction, String? err}) {
      core.status = st;
      if (text != null) core.text = text;
      core.fraction = fraction;
      if (err != null) core.error = err;
      notifyListeners();
    }

    set('working', text: 'Подготовка…', err: '');
    try {
      final notes = await ensureCore(dir: coreDir, need: need, log: log, onStep: (t, f) => set('working', text: t, fraction: f));
      log('core', notes.isEmpty ? 'докачка завершена' : 'докачка завершена с замечаниями: ${notes.join('; ')}');
      set('done', text: '', err: notes.join('\n'));
    } catch (e) {
      log('core', 'докачка не удалась: ${_msg(e)}');
      set('error', text: '', err: _msg(e));
    }
  }

  // ---------- подключение ----------

  BuildOptions _opts(bool tunMode) => BuildOptions(
        dns: setting('dns'),
        ipv6: setting('ipv6'),
        fragment: setting('fragment'),
        bypassRu: setting('bypassRu'),
        geoAvailable: xray.geoAvailable,
        adBlock: setting('adBlock'),
        mux: setting('mux'),
        allowLan: setting('allowLan'),
        fragStrong: setting('fragStrong'),
        socksPort: setting('socksPort'),
        httpPort: setting('httpPort'),
        logLevel: setting('logLevel'),
        customDirect: setting('customDirect'),
        tun: tunMode,
      );

  Future<void> _stopAll() async {
    await tun.stop(); // сначала маршруты: трафик снова идёт напрямую
    await xray.stop();
    await sysproxy.restore();
  }

  /// Для TUN нужны права администратора: запускаем копию через UAC и закрываем эту.
  Future<void> _elevate() async {
    busy = true;
    error = '';
    status = VpnStatus.connecting;
    notifyListeners();
    log('tun', 'для режима TUN нужны права администратора, запрашиваю у Windows');
    final ok = await relaunchElevated();
    if (ok) {
      quitting = true;
      await onQuit?.call(); // новая копия сама подключится (--connect)
      return;
    }
    busy = false;
    _fail('Для режима TUN нужны права администратора. Запрос Windows отклонён.');
    notifyListeners();
  }

  Future<void> connect({bool manual = false}) async {
    if (busy || status == VpnStatus.connected) return;
    final m = mode;
    if (m == 'tun' && Platform.isWindows && !await isAdmin()) return _elevate();
    busy = true;
    error = '';
    status = VpnStatus.connecting;
    notifyListeners();
    try {
      if (!SysProxy.supported) throw Exception('Подключение работает только в Windows');
      if (servers.isEmpty) await loadServersOrThrow();
      if (servers.isEmpty) throw Exception('Нет серверов: добавьте подписку');
      var server = servers.firstWhere((s) => s.name == selected, orElse: () => servers.first);
      if (setting<bool>('autoBest') && servers.length > 1 && !manual) {
        if (!servers.any((s) => s.ping > 0)) {
          try {
            await pingAll();
          } catch (_) {/* без пинга остаётся выбранный */}
        }
        final ok = servers.where((s) => s.ping > 0).toList()..sort((a, b) => a.ping.compareTo(b.ping));
        if (ok.isNotEmpty) server = ok.first;
      }
      final o = _opts(m == 'tun');
      if (m == 'tun') {
        if (!tun.available) {
          throw Exception('Для режима TUN не найдены tun2socks.exe и wintun.dll. Нажмите «Скачать компоненты» в настройках или выберите другой режим');
        }
        final hosts = server.endpoints.map((e) => e.$1).toList();
        if (hosts.isEmpty) throw Exception('Не удалось определить адрес сервера для режима TUN');
        o.pins = await tun.resolveHosts(hosts); // имя сервера нельзя резолвить уже внутри туннеля
      }
      await xray.start(buildXrayConfig(server, o), o.socksPort);
      if (m == 'system') {
        try {
          await sysproxy.enable(o.httpPort);
        } catch (e) {
          throw Exception('Не удалось включить системный прокси: ${_msg(e)}');
        }
      } else if (m == 'tun') {
        await tun.start(socksPort: o.socksPort, ips: o.pins.values.toList(), dns: dnsPresets[o.dns.clamp(0, dnsPresets.length - 1)].servers.first);
      }
      status = VpnStatus.connected;
      activeServer = server.name;
      activeMode = m;
      log('vpn', 'подключено: ${server.name} ($m)');
    } catch (e) {
      try {
        await _stopAll();
      } catch (_) {/* уже остановлено */}
      _fail(e);
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<void> disconnect({bool silent = false}) async {
    if (busy && !silent) return;
    if (status == VpnStatus.disconnected && !xray.running && !tun.running) return;
    busy = true;
    notifyListeners();
    try {
      await _stopAll();
    } catch (e) {
      log('vpn', 'ошибка при отключении: $e');
    }
    status = VpnStatus.disconnected;
    activeServer = '';
    activeMode = '';
    busy = false;
    if (!silent) log('vpn', 'отключено');
    notifyListeners();
  }

  Future<void> toggle() => status == VpnStatus.connected ? disconnect() : connect(manual: true);

  /// Синхронная остановка на выходе из приложения.
  void stopAllSync() {
    tun.stopSync();
    xray.stopSync();
    sysproxy.restoreSync();
  }

  Future<void> shutdown() async {
    quitting = true;
    _payTimer?.cancel();
    updater.dispose();
    speedStop();
    try {
      await disconnect(silent: true);
    } catch (_) {}
    stopAllSync();
  }

  // ---------- настройки ----------

  /// Применяет настройки с проверкой, как в Electron-версии. Ошибка уходит в баннер; true — всё применено.
  Future<bool> setSettings(Map<String, dynamic> patch) async {
    final r = await _guard(() async {
      final next = <String, dynamic>{};
      if (patch.containsKey('mode')) {
        if (!vpnModes.contains(patch['mode'])) throw Exception('Неизвестный режим');
        if (busy || status == VpnStatus.connected) throw Exception('Режим можно менять только при отключённом VPN');
        next['mode'] = patch['mode'];
      }
      final dns = patch['dns'];
      if (dns is int && dns >= 0 && dns < dnsPresets.length) next['dns'] = dns;
      for (final k in ['fragment', 'ipv6', 'bypassRu', 'adBlock', 'mux', 'allowLan', 'fragStrong', 'autoBest', 'autostart', 'startHidden', 'autoConnect', 'closeToTray', 'autoUpdate', 'maskLink', 'clipClear']) {
        if (patch[k] is bool) next[k] = patch[k];
      }
      if (patch.containsKey('logLevel')) {
        if (!logLevels.contains(patch['logLevel'])) throw Exception('Неизвестный уровень журнала');
        next['logLevel'] = patch['logLevel'];
      }
      if (patch.containsKey('customDirect')) {
        final text = patch['customDirect'];
        if (text is! String || text.length > 6000) throw Exception('Список слишком длинный');
        final d = parseDirect(text);
        if (d.bad.isNotEmpty) {
          throw Exception('Не получилось разобрать: ${d.bad.take(3).join(', ')}. Нужны домены (example.com) или IPv4 (1.2.3.4, 10.0.0.0/8)');
        }
        if (d.domains.length + d.ips.length > 300) throw Exception('Не больше 300 записей');
        next['customDirect'] = [...d.domains, ...d.ips].join('\n');
      }
      if (patch.containsKey('socksPort') || patch.containsKey('httpPort')) {
        final sp = patch['socksPort'] ?? setting<int>('socksPort'), hp = patch['httpPort'] ?? setting<int>('httpPort');
        bool ok(Object? v) => v is int && v >= 1024 && v <= 65535;
        if (!ok(sp) || !ok(hp)) throw Exception('Порт должен быть числом от 1024 до 65535');
        if (sp == hp) throw Exception('Порты SOCKS и HTTP должны отличаться');
        next['socksPort'] = sp;
        next['httpPort'] = hp;
      }
      if (next.containsKey('autostart')) await Autostart.set(next['autostart'] as bool);
      await store.set(next);
      if (next['mode'] == 'tun' && !tun.available) unawaited(downloadCore());
      return true;
    });
    notifyListeners();
    return r == true;
  }

  // ---------- скорость и пинг ----------

  Future<void> speedStart() async {
    if (speed.running) return;
    final ctl = Aborter();
    _speedCtl = ctl;
    speed = const SpeedState(running: true, stage: 'Запуск…');
    notifyListeners();
    // в системном режиме и в режиме «прокси» запросы идут через HTTP-порт ядра; в TUN и без VPN — напрямую
    final port = status == VpnStatus.connected && activeMode != 'tun' ? setting<int>('httpPort') : null;
    final net = HttpSpeedNet(proxyPort: port);
    try {
      final r = await runSpeedTest(net, ctl, (res, stage) {
        speed = SpeedState(running: true, stage: stage, result: res);
        notifyListeners();
      });
      speed = SpeedState(result: ctl.aborted ? null : r);
    } catch (e) {
      log('speed', _msg(e));
      speed = SpeedState(error: _msg(e));
    } finally {
      net.close();
      _speedCtl = null;
      notifyListeners();
    }
  }

  void speedStop() => _speedCtl?.abort();

  // ---------- обновления ----------

  Future<void> updateCheck() => updater.check();
  Future<void> updateDownload() => updater.download();

  Future<void> updateInstall() async {
    if (await updater.install()) {
      quitting = true;
      await onQuit?.call();
    }
  }

  Future<void> updateOpen() => launchUrl(Uri.parse(updater.pageUrl), mode: LaunchMode.externalApplication);
  Future<void> openCabinet() => launchUrl(Uri.parse(cabinetUrl), mode: LaunchMode.externalApplication);

  // ---------- покупка и продление ----------

  static const _catalogTtl = Duration(minutes: 3);

  Future<Catalog> catalogGet({bool force = false}) async {
    if (!force && catalog != null && _catalogAt != null && DateTime.now().difference(_catalogAt!) < _catalogTtl) return catalog!;
    final r = await _acct(() async => buildCatalog(await api.plans(), await api.providers()));
    catalog = r;
    _catalogAt = DateTime.now();
    notifyListeners();
    return r;
  }

  Future<void> loadCatalog({bool force = false}) async {
    await _guard(() async {
      await catalogGet(force: force);
      await refreshBalance(force: true);
    });
  }

  /// Способы оплаты; бросает ошибку, если оплата недоступна.
  Future<List<PayMethod>> payMethods() async {
    final c = await catalogGet();
    if (c.methods.isEmpty) throw Exception('Оплата сейчас недоступна');
    return c.methods;
  }

  void _needProvider(String id) {
    if (!validId(id)) throw Exception('Неверный способ оплаты');
    final c = catalog;
    if (c != null && !c.methods.any((m) => m.id == id)) throw Exception('Такого способа оплаты нет');
  }

  Future<Map<String, int>> quote(String planUuid) async {
    if (!validId(planUuid)) throw Exception('Неверный тариф');
    return providerTotals(await _acct(() => api.quote(planUuid)));
  }

  /// Платёж создан: запоминаем номер, открываем страницу оплаты. true — браузер открылся, false — ссылка скопирована.
  Future<bool> _openInvoice(Map<String, dynamic> r) async {
    final id = (r['payment_id'] ?? '').toString();
    final url = safeUrl(r['invoice_url']);
    if (validId(id)) {
      payPending = id;
      await store.set({'vpnPay': id});
      notifyListeners();
      startPayPoll(reset: true);
    }
    if (url.isEmpty) throw Exception('Сайт не вернул ссылку на оплату');
    log('shop', 'платёж создан, открываю страницу оплаты');
    try {
      if (await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication)) return true;
    } catch (_) {/* ниже ссылка уйдёт в буфер обмена */}
    await Clipboard.setData(ClipboardData(text: url));
    return false;
  }

  Future<bool> _createPayment(Future<Map<String, dynamic>> Function() make) async {
    if (_payLock) throw Exception('Платёж уже создаётся, подождите секунду');
    _payLock = true;
    try {
      return await _openInvoice(await _acct(make));
    } finally {
      _payLock = false;
    }
  }

  Future<bool> pay(String planUuid, String provider) async {
    if (!validId(planUuid)) throw Exception('Неверный тариф');
    _needProvider(provider);
    return _createPayment(() => api.intent(planUuid, provider));
  }

  String _subId(int idx) {
    final x = idx >= 0 && idx < subsAll.length ? subsAll[idx] : null;
    final id = x == null ? '' : VpnApi.subId(x);
    if (x == null || !validId(id)) throw Exception('У этой подписки нет номера: управлять ею здесь нельзя. Откройте личный кабинет');
    return id;
  }

  Future<RenewQuote> renewQuote(int idx, int? days) async {
    final sid = _subId(idx), d = validDays(days);
    try {
      return renewTotals(await _acct(() => api.renewQuote(sid, d)));
    } on AuthException {
      rethrow;
    } catch (_) {
      return renewTotals(null); // цену узнать не вышло: продлить всё равно можно
    }
  }

  Future<bool> renew(int idx, String provider, int? days) async {
    final sid = _subId(idx), d = validDays(days);
    _needProvider(provider);
    return _createPayment(() => api.renew(sid, provider, d));
  }

  Future<List<TrafficPack>> trafficPacks(int idx) async => packsView(await _acct(() => api.trafficPacks(_subId(idx))));

  Future<bool> trafficPay(int idx, int gb, String provider) async {
    final sid = _subId(idx);
    validGb(gb);
    _needProvider(provider);
    return _createPayment(() => api.trafficIntent(sid, gb, provider));
  }

  Future<bool> topup(int rubles, String provider) async {
    final minor = topupMinor(rubles);
    _needProvider(provider);
    return _createPayment(() => api.topup(minor, provider));
  }

  Future<void> refreshBalance({bool force = false}) async {
    if (!api.loggedIn) return;
    if (!force && _balanceAt != null && DateTime.now().difference(_balanceAt!) < const Duration(seconds: 30)) return;
    _balanceAt = DateTime.now();
    try {
      balance = balanceOf(await _acct(api.profile));
    } catch (_) {
      _balanceAt = null;
    }
    notifyListeners();
  }

  Future<UpgradeInfo> upgradeOptions(int idx) async {
    final sid = _subId(idx), x = subsAll[idx];
    final cands = upgradeCandidates(await _acct(api.plans), x);
    final options = <UpgradeOption>[];
    var lastErr = '';
    for (final c in cands) {
      try {
        options.add(upgradeView(c, await _acct(() => api.upgradeQuote(sid, c.uuid))));
      } on AuthException {
        rethrow;
      } catch (e) {
        lastErr = _msg(e);
      }
    }
    var bal = -1;
    try {
      bal = balanceOf(await _acct(api.profile));
    } on AuthException {
      rethrow;
    } catch (_) {/* баланс не обязателен */}
    return UpgradeInfo(cands.length, options, bal, lastErr);
  }

  Future<void> upgrade(int idx, String planUuid) async {
    final sid = _subId(idx);
    if (!validId(planUuid)) throw Exception('Неверный тариф');
    await _acct(() => api.upgrade(sid, planUuid));
    log('shop', 'тариф изменён');
    _balanceAt = null;
    await _refreshAccount();
  }

  /// Обновляет подписки после действия. Сбой загрузки серверов не отменяет сделанное.
  Future<void> _refreshAccount() async {
    try {
      await syncAccount();
    } on AuthException {
      rethrow;
    } catch (e) {
      log('sub', _msg(e));
    } finally {
      notifyListeners();
    }
  }

  /// 'done' | 'failed' | 'wait' | ''. Сбой сети — просто «ждём дальше»; оплачено — обновляем подписки.
  Future<String> checkPayment() async {
    if (payPending.isEmpty) return '';
    var res = 'wait';
    try {
      res = payState(await _acct(() => api.paymentStatus(payPending)));
    } on AuthException {
      rethrow;
    } catch (_) {/* сеть: ждём дальше */}
    if (res != 'wait') {
      payPending = '';
      payNote = '';
      await store.set({'vpnPay': ''});
      log('shop', res == 'done' ? 'оплата подтверждена' : 'платёж отменён или истёк');
      if (res == 'done') {
        _balanceAt = null;
        await _refreshAccount();
      }
    }
    notifyListeners();
    return res;
  }

  /// Опрос оплаты: раз в 4 секунды, не дольше 60 попыток; потом — кнопка «Проверить».
  void startPayPoll({bool reset = false}) {
    _payTimer?.cancel();
    if (reset) {
      _payTries = 0;
      payGaveUp = false;
    }
    if (payPending.isEmpty) return;
    payNote = reset ? 'Проверяем оплату…' : 'Ждём подтверждение оплаты…';
    notifyListeners();

    Future<void> tick() async {
      try {
        if (await checkPayment() != 'wait') return;
      } catch (e) {
        payGaveUp = true;
        payNote = _msg(e);
        notifyListeners();
        return;
      }
      if (++_payTries >= 60) {
        payGaveUp = true;
        payNote = 'Оплата пока не подтвердилась. Нажмите «Проверить» после оплаты.';
        notifyListeners();
        return;
      }
      _payTimer = Timer(const Duration(seconds: 4), tick);
    }

    _payTimer = Timer(reset ? Duration.zero : const Duration(seconds: 4), tick);
  }

  Future<void> cancelPayment() async {
    _payTimer?.cancel();
    payPending = '';
    payNote = '';
    await store.set({'vpnPay': ''});
    notifyListeners();
  }

  // ---------- управление подпиской ----------

  Future<void> freeze(int idx, bool on) async {
    final sid = _subId(idx), x = subsAll[idx];
    final url = (x['subscription_url'] ?? '').toString();
    if (on && url.isNotEmpty && url == store.get<String>('subUrl') && (status == VpnStatus.connected || busy)) {
      if (busy) throw Exception('Подождите, идёт подключение');
      await disconnect(silent: true); // замороженная подписка не работает: VPN отключаем
    }
    await _acct(() => on ? api.freeze(sid) : api.unfreeze(sid));
    log('shop', on ? 'подписка заморожена' : 'подписка разморожена');
    await _refreshAccount();
  }

  Future<void> rotate(int idx) async {
    final sid = _subId(idx), x = subsAll[idx];
    final wait = rotateWait(x['link_rotation_available_at']);
    if (wait.isNotEmpty) throw Exception('Ссылку можно обновить с ${whenText(wait)}');
    final url = (x['subscription_url'] ?? '').toString();
    final cur = url.isNotEmpty && url == store.get<String>('subUrl');
    if (cur && (busy || status == VpnStatus.connected)) throw Exception('Чтобы обновить ссылку, сначала отключите VPN');
    final r = await _acct(() => api.rotateLink(sid));
    final nu = (r['subscription_url'] ?? '').toString();
    if (cur && nu.startsWith('https://')) await store.set({'subUrl': nu, 'subRaw': '', 'subAt': 0});
    log('shop', 'ссылка подписки обновлена');
    await _refreshAccount();
  }

  Future<DevicesInfo> devices(int idx) async {
    final sid = _subId(idx);
    final ds = (await _acct(() => api.devices(sid))).map(deviceView).toList();
    var bs = <BlockedDevice>[];
    try {
      bs = (await _acct(() => api.deviceBlocks(sid))).map(blockView).toList();
    } on AuthException {
      rethrow;
    } catch (_) {/* список отключённых не загрузился — остальное показываем */}
    return DevicesInfo(ds, bs);
  }

  Future<void> deviceOff(int idx, int deviceId) async {
    await _acct(() => api.disconnectDevice(_subId(idx), deviceId));
    log('shop', 'устройство отключено');
  }

  Future<void> deviceOn(int idx, String hwid) async {
    if (hwid.isEmpty || hwid.length > 128) throw Exception('Неверный идентификатор устройства');
    await _acct(() => api.unblockDevice(_subId(idx), hwid));
    log('shop', 'устройство возвращено');
  }

  String linkOf(int idx) {
    final x = idx >= 0 && idx < subsAll.length ? subsAll[idx] : null;
    final u = (x?['subscription_url'] ?? '').toString();
    if (!u.startsWith('https://')) throw Exception('У этой подписки нет ссылки');
    return u;
  }

  /// Копирует ссылку; true — буфер обмена очистится сам через минуту.
  Future<bool> copyLink(int idx) async {
    final u = linkOf(idx);
    await Clipboard.setData(ClipboardData(text: u));
    final clear = setting<bool>('clipClear');
    if (clear) {
      Timer(const Duration(minutes: 1), () async {
        try {
          final cur = await Clipboard.getData(Clipboard.kTextPlain); // чистим, только если там всё ещё наша ссылка
          if (cur?.text == u) await Clipboard.setData(const ClipboardData(text: ''));
        } catch (_) {/* буфер занят */}
      });
    }
    return clear;
  }
}