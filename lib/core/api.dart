import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:pointycastle/export.dart';

import 'sub_parser.dart';
import 'system.dart';

const _base = 'https://pvpn.vitrinka.net';
const _auth = '/api/client/web';
// Панель выбирает формат ответа по User-Agent; браузерный даёт веб-страницу, поэтому у нас свой.
const subUa = 'PharmShopVPN/1.0 (Flutter; Xray-core)';
const _apiUa = 'PharmShopApp/1.0';

class AuthException implements Exception {
  final String message;
  AuthException(this.message);
  @override
  String toString() => message;
}

class ApiFail implements Exception {
  final String message;
  final bool captcha;
  ApiFail(this.message, {this.captcha = false});
  @override
  String toString() => message;
}

class HttpResult {
  final int code;
  final String text;
  final Map<String, String> headers;
  HttpResult(this.code, this.text, this.headers);
  bool get ok => code >= 200 && code < 300;
}

final _idRe = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
bool validId(String s) => _idRe.hasMatch(s);

class SubResult {
  final List<VpnServer> list;
  final bool fromCache;
  final SubMeta? meta;
  SubResult(this.list, this.fromCache, this.meta);
}

class VpnApi {
  final Store store;
  final void Function(String tag, String msg) log;
  String token = '';
  int tokenExp = 0;
  Future<void>? _refreshing;
  final http.Client _client = http.Client();

  VpnApi(this.store, [void Function(String, String)? log]) : log = log ?? ((_, __) {});

  Future<HttpResult> _send(String method, Uri url, {Map<String, String>? headers, String? body, bool follow = true}) async {
    final req = http.Request(method, url)..followRedirects = follow;
    if (headers != null) req.headers.addAll(headers);
    if (body != null) req.body = body;
    final res = await _client.send(req).timeout(const Duration(seconds: 20), onTimeout: () => throw TimeoutException('Превышено время ожидания ответа'));
    final text = await res.stream.bytesToString();
    return HttpResult(res.statusCode, text, res.headers);
  }

  Future<HttpResult> raw(String method, String path, {String? body, String? bearer, String? cookie, String? referer}) {
    final h = <String, String>{'Accept': 'application/json', 'User-Agent': _apiUa, 'Origin': _base, 'Referer': referer ?? '$_base/app/plans'};
    if (bearer != null) h['Authorization'] = 'Bearer $bearer';
    if (cookie != null) h['Cookie'] = 'client_refresh=$cookie';
    if (body != null) h['Content-Type'] = 'application/json';
    return _send(method, Uri.parse('$_base$path'), headers: h, body: body);
  }

  static String errOf(HttpResult r) {
    final t = r.text.trim();
    if (t.startsWith('{')) {
      try {
        final j = jsonDecode(t) as Map;
        for (final k in ['detail', 'error', 'message']) {
          if (j[k] != null) {
            final v = j[k] is String ? j[k] as String : jsonEncode(j[k]);
            return 'HTTP ${r.code}: ${v.length > 200 ? v.substring(0, 200) : v}';
          }
        }
      } catch (_) {}
    }
    return 'HTTP ${r.code}';
  }

  static ApiFail failOf(HttpResult r, String path) {
    if (r.code == 429) return ApiFail('Слишком много попыток. Подождите немного.');
    var code = '', reason = '', msg = '';
    try {
      final j = jsonDecode(r.text.trim()) as Map;
      code = (j['code'] ?? '').toString();
      reason = ((j['context'] as Map?)?['reason'] ?? '').toString();
      for (final k in ['message', 'detail', 'error']) {
        if (j[k] is String && (j[k] as String).isNotEmpty) {
          msg = j[k] as String;
          break;
        }
      }
    } catch (_) {}
    if (code == 'app.captcha') {
      final t = reason == 'captcha_replay'
          ? 'Проверка устарела. Попробуйте ещё раз.'
          : reason == 'captcha_missing'
              ? 'Проверка ещё не завершилась. Подождите секунду и повторите.'
              : 'Проверка не пройдена. Попробуйте ещё раз.';
      return ApiFail(t, captcha: true);
    }
    if (r.code == 404 || r.code == 405) return ApiFail('Сервер не знает адрес $path (HTTP ${r.code})');
    return ApiFail(msg.isNotEmpty ? '${msg.length > 200 ? msg.substring(0, 200) : msg} (HTTP ${r.code})' : 'Ошибка сервера (HTTP ${r.code})');
  }

  // ---------- сессия ----------

  bool get loggedIn => store.refresh.isNotEmpty || (token.isNotEmpty && DateTime.now().millisecondsSinceEpoch < tokenExp);

  Future<void> logout() async {
    token = '';
    tokenExp = 0;
    await store.setRefresh('');
    await store.set({'subUrl': '', 'subRaw': '', 'subAt': 0, 'server': '', 'vpnPay': ''});
  }

  Future<void> _saveSession(Map<String, dynamic> j, Map<String, String> headers) async {
    final s = (j['session'] ?? j) as Map;
    if (s['access_token'] == null) throw Exception('Сервер не вернул токен');
    token = s['access_token'] as String;
    tokenExp = DateTime.now().millisecondsSinceEpoch + ((s['expires_in'] as num?)?.toInt() ?? 3600) * 1000;
    final m = RegExp(r'client_refresh=([^;,\s]+)').firstMatch(headers['set-cookie'] ?? '');
    if (m != null && m.group(1)!.isNotEmpty) await store.setRefresh(m.group(1)!);
  }

  /// Метод запроса у сайта не известен — пробуем по очереди, как в Android-версии.
  Future<void> _refreshToken() async {
    final rc = store.refresh;
    if (rc.isEmpty) throw AuthException('Нужно войти заново');
    var last = 0, denied = 0, other = 0;
    for (final (m, b) in [('POST', null), ('POST', '{}'), ('GET', null)]) {
      final r = await raw(m, '$_auth/auth/refresh', body: b, cookie: rc);
      if (r.ok) {
        await _saveSession(jsonDecode(r.text) as Map<String, dynamic>, r.headers);
        return;
      }
      last = r.code;
      final panelDenied = r.code == 401 || (r.code == 403 && r.text.trimLeft().startsWith('{'));
      if (panelDenied) {
        denied++;
      } else if (r.code != 404 && r.code != 405) {
        other++;
      }
    }
    if (denied > 0 && other == 0) {
      await logout();
      throw AuthException('Сессия истекла, войдите заново');
    }
    throw Exception(last == 403 ? 'Доступ к серверу VPN временно закрыт (код 403). Попробуйте позже' : 'Не удалось продлить сессию (код $last)');
  }

  Future<String> ensureToken() async {
    if (token.isNotEmpty && DateTime.now().millisecondsSinceEpoch < tokenExp - 60000) return token;
    _refreshing ??= _refreshToken().whenComplete(() => _refreshing = null);
    await _refreshing;
    return token;
  }

  Future<String> authed(String method, String path, [String? body]) async {
    var r = await raw(method, path, body: body, bearer: await ensureToken());
    if (r.code == 401) {
      tokenExp = 0;
      r = await raw(method, path, body: body, bearer: await ensureToken());
      if (r.code == 401) {
        await logout();
        throw AuthException('Сессия истекла, войдите заново');
      }
    }
    if (!r.ok) throw Exception(errOf(r));
    return r.text;
  }

  Future<dynamic> _j(String method, String path, [Object? body]) async =>
      jsonDecode(await authed(method, path, body == null ? null : jsonEncode(body)));

  // ---------- вход через Telegram ----------

  /// { poll_id, bot_url, number, expires_in }
  Future<Map<String, dynamic>> startTelegramLogin() async {
    final r = await raw('POST', '$_auth/telegram-login', body: jsonEncode({'slug': null}));
    if (!r.ok) throw Exception(errOf(r));
    return jsonDecode(r.text) as Map<String, dynamic>;
  }

  /// "pending" | "confirmed" | другое состояние (например, истёк срок).
  Future<String> pollTelegramLogin(String pollId) async {
    if (!validId(pollId)) throw Exception('Неверный идентификатор входа');
    final r = await raw('GET', '$_auth/telegram-login/$pollId');
    if (!r.ok) throw Exception(errOf(r));
    final j = jsonDecode(r.text) as Map<String, dynamic>;
    if (j['state'] == 'confirmed') await _saveSession(j, r.headers);
    return (j['state'] ?? '').toString();
  }

  // ---------- вход по почте ----------

  Future<HttpResult> _authPost(String path, Map<String, dynamic> body, String referer, bool withCaptcha) async {
    if (withCaptcha) {
      final cap = await _solveCaptcha(referer);
      if (cap.isNotEmpty) body['captcha'] = cap;
    }
    final r = await raw('POST', path, body: jsonEncode(body), referer: referer);
    if (!r.ok) {
      log('vpn', '$path → HTTP ${r.code}');
      throw failOf(r, path);
    }
    return r;
  }

  Future<void> loginEmail(String email, String password) async {
    final ref = '$_base/login';
    HttpResult r;
    try {
      r = await _authPost('$_auth/auth/login', {'email': email, 'password': password}, ref, false);
    } on ApiFail catch (e) {
      if (!e.captcha) rethrow;
      r = await _authPost('$_auth/auth/login', {'email': email, 'password': password}, ref, true);
    }
    await _saveSession(jsonDecode(r.text) as Map<String, dynamic>, r.headers);
  }

  Future<void> registerRequest(String email, String password) =>
      _authPost('$_auth/auth/register/request', {'email': email, 'password': password, 'slug': null}, '$_base/register', true);

  Future<void> registerConfirm(String email, String code, String password) async {
    final r = await _authPost('$_auth/auth/register/confirm', {'email': email, 'code': code, 'password': password, 'slug': null}, '$_base/register', false);
    await _saveSession(jsonDecode(r.text) as Map<String, dynamic>, r.headers);
  }

  Future<void> resetRequest(String email) => _authPost('$_auth/auth/password/reset/request', {'email': email}, '$_base/reset', true);

  /// true — сайт сразу вошёл в аккаунт, false — нужно войти с новым паролем.
  Future<bool> resetConfirm(String email, String code, String newPassword) async {
    final r = await _authPost('$_auth/auth/password/reset/confirm', {'email': email, 'code': code, 'new_password': newPassword}, '$_base/reset', false);
    try {
      final j = jsonDecode(r.text) as Map<String, dynamic>;
      final s = (j['session'] ?? j) as Map;
      if (s['access_token'] == null) return false;
      await _saveSession(j, r.headers);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<String> _solveCaptcha(String referer) async {
    final r = await raw('GET', '/api/captcha/challenge', referer: referer);
    if (!r.ok) throw failOf(r, '/api/captcha/challenge');
    return solveChallengeText(r.text);
  }

  // ---------- подписки и кабинет ----------

  Future<List<dynamic>> subscriptions() async {
    final subs = await _j('GET', '/api/client/me/subscriptions');
    if (subs is! List) return [];
    await _syncUrl(subs);
    return subs;
  }

  static String subId(Map s) {
    for (final k in ['id', 'uuid', 'subscription_id', 'subscription_uuid']) {
      final v = s[k];
      if (v != null && '$v'.isNotEmpty && '$v' != 'null') return '$v';
    }
    return '';
  }

  Future<List<dynamic>> plans() async => (await _j('GET', '/api/client/plans')) as List;
  Future<Map<String, dynamic>> providers() async => (await _j('GET', '/api/client/payments/providers')) as Map<String, dynamic>;
  Future<Map<String, dynamic>> quote(String planUuid) async =>
      (await _j('GET', '/api/client/payments/quote?plan_uuid=${Uri.encodeComponent(planUuid)}')) as Map<String, dynamic>;

  /// Платёж: payment_id и invoice_url. Один ключ на оба захода — при повторе сервер не создаст дубль.
  Future<Map<String, dynamic>> intent(String planUuid, String provider) async {
    final r = Random.secure();
    final key = List.generate(12, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    final body = {'plan_uuid': planUuid, 'provider': provider, 'idempotency_key': key};
    Object? last;
    for (var i = 0; i < 2; i++) {
      try {
        return (await _j('POST', '/api/client/payments/intent', body)) as Map<String, dynamic>;
      } on SocketException catch (e) {
        last = e;
      } on TimeoutException catch (e) {
        last = e;
      }
    }
    throw last ?? Exception('Не удалось создать платёж');
  }

  Future<Map<String, dynamic>> paymentStatus(String id) async =>
      (await _j('GET', '/api/client/payments/${Uri.encodeComponent(id)}/status')) as Map<String, dynamic>;

  Future<Map<String, dynamic>> renewQuote(String subId, int? days) async =>
      (await _j('GET', '/api/client/subscriptions/${Uri.encodeComponent(subId)}/renew-quote${days != null ? '?days=$days' : ''}')) as Map<String, dynamic>;

  Future<Map<String, dynamic>> renew(String subId, String provider, int? days) async =>
      (await _j('POST', '/api/client/subscriptions/${Uri.encodeComponent(subId)}/renew', {'provider': provider, if (days != null) 'days': days})) as Map<String, dynamic>;

  Future<List<dynamic>> devices(String subId) async =>
      (await _j('GET', '/api/client/subscriptions/${Uri.encodeComponent(subId)}/devices')) as List;

  Future<void> disconnectDevice(String subId, Object deviceId) =>
      authed('DELETE', '/api/client/subscriptions/${Uri.encodeComponent(subId)}/devices/${Uri.encodeComponent('$deviceId')}');

  Future<Map<String, dynamic>> rotateLink(String subId) async =>
      (await _j('POST', '/api/client/subscriptions/${Uri.encodeComponent(subId)}/rotate-link', {})) as Map<String, dynamic>;

  Future<Map<String, dynamic>> freeze(String subId) async =>
      (await _j('POST', '/api/client/subscriptions/${Uri.encodeComponent(subId)}/freeze', {})) as Map<String, dynamic>;

  Future<Map<String, dynamic>> unfreeze(String subId) async =>
      (await _j('POST', '/api/client/subscriptions/${Uri.encodeComponent(subId)}/unfreeze', {})) as Map<String, dynamic>;

  /// Отключённые устройства: hwid, name, blocked_at.
  Future<List<dynamic>> deviceBlocks(String subId) async =>
      (await _j('GET', '/api/client/subscriptions/${Uri.encodeComponent(subId)}/device-blocks')) as List;

  Future<void> unblockDevice(String subId, String hwid) =>
      authed('POST', '/api/client/subscriptions/${Uri.encodeComponent(subId)}/device-blocks/unblock', jsonEncode({'hwid': hwid}));

  /// Пакеты докупки трафика: gb, total_display (копейки, с комиссией).
  Future<List<dynamic>> trafficPacks(String subId) async {
    final j = await _j('GET', '/api/client/subscriptions/${Uri.encodeComponent(subId)}/traffic/packs');
    return j is Map && j['packs'] is List ? j['packs'] as List : [];
  }

  /// Платёж за пакет трафика: payment_id и invoice_url.
  Future<Map<String, dynamic>> trafficIntent(String subId, int gb, String provider) async =>
      (await _j('POST', '/api/client/subscriptions/${Uri.encodeComponent(subId)}/traffic-intent', {'gb_amount': gb, 'provider': provider})) as Map<String, dynamic>;

  /// Расчёт смены тарифа: charged_display_minor (доплата, копейки), enough_balance.
  Future<Map<String, dynamic>> upgradeQuote(String subId, String newPlanUuid) async =>
      (await _j('POST', '/api/client/subscriptions/${Uri.encodeComponent(subId)}/upgrade/quote', {'new_plan_uuid': newPlanUuid})) as Map<String, dynamic>;

  /// Меняет тариф: доплата сразу списывается с баланса.
  Future<Map<String, dynamic>> upgrade(String subId, String newPlanUuid) async =>
      (await _j('POST', '/api/client/subscriptions/${Uri.encodeComponent(subId)}/upgrade', {'new_plan_uuid': newPlanUuid})) as Map<String, dynamic>;

  Future<Map<String, dynamic>> topup(int amountMinor, String provider) async =>
      (await _j('POST', '/api/client/payments/topup', {'amount_display_minor': amountMinor, 'provider': provider})) as Map<String, dynamic>;

  Future<Map<String, dynamic>> profile() async => (await _j('GET', '/api/client/me/profile')) as Map<String, dynamic>;

  /// Если сохранённая ссылка больше не числится в кабинете (перевыпуск), берём ссылку действующей подписки.
  Future<void> _syncUrl(List subs) async {
    final cur = store.get<String>('subUrl');
    if (cur.isEmpty) return;
    String? fresh;
    for (final s in subs) {
      final u = s is Map ? s['subscription_url'] as String? : null;
      if (u == null || u.isEmpty) continue;
      if (u == cur) return;
      if (fresh == null && s['is_active'] == true && s['is_frozen'] != true) fresh = u;
    }
    if (fresh != null) await store.set({'subUrl': fresh, 'subRaw': '', 'subAt': 0});
  }

  // ---------- загрузка подписки ----------

  /// До 5 редиректов вручную; HWID уходит только на исходный хост.
  Future<({String text, Map<String, String> headers})> downloadSubFull(String url) async {
    Uri u;
    try {
      u = Uri.parse(url);
      if (!u.hasScheme) throw const FormatException();
    } catch (_) {
      throw SubException('Некорректная ссылка подписки');
    }
    if (u.scheme != 'https' && u.scheme != 'http') throw SubException('Ссылка подписки должна начинаться с https://');
    final origin = u.authority;
    for (var i = 0; i <= 5; i++) {
      final h = <String, String>{'User-Agent': subUa, 'Accept': '*/*'};
      if (u.authority == origin) {
        h['x-hwid'] = store.get<String>('hwid');
        h['x-device-os'] = Platform.isWindows ? 'Windows' : Platform.operatingSystem;
        h['x-ver-os'] = Platform.operatingSystemVersion.replaceAll(RegExp(r'[^\x20-\x7e]'), '').substring(0, min(64, Platform.operatingSystemVersion.length));
        h['x-device-model'] = 'Flutter ${Platform.operatingSystem}';
      }
      final r = await _send('GET', u, headers: h, follow: false);
      if ([301, 302, 303, 307, 308].contains(r.code) && r.headers['location'] != null) {
        u = u.resolve(r.headers['location']!);
        continue;
      }
      if (r.code == 401 || r.code == 403) throw DeviceRejected(r.code);
      if (!r.ok) {
        throw SubException(r.code == 404
            ? 'Подписка не найдена. Возможно, ссылка была перевыпущена'
            : r.code == 429
                ? 'Слишком много запросов, попробуйте через минуту'
                : 'Ошибка сервера подписки (HTTP ${r.code})');
      }
      return (text: r.text, headers: r.headers);
    }
    throw SubException('Слишком много перенаправлений');
  }

  Future<String> downloadSub(String url) async => (await downloadSubFull(url)).text;

  /// Свежий список серверов; без сети — последняя сохранённая копия.
  Future<SubResult> loadServers(String url) async {
    try {
      final d = await downloadSubFull(url);
      final list = parseSubscription(d.text);
      await store.set({'subRaw': d.text, 'subAt': DateTime.now().millisecondsSinceEpoch});
      return SubResult(list, false, parseSubMeta(d.headers));
    } catch (e) {
      final net = e is SocketException || e is TimeoutException || e is http.ClientException;
      final cached = store.get<String>('subRaw');
      if (net && cached.isNotEmpty) return SubResult(parseSubscription(cached), true, null);
      rethrow;
    }
  }
}

// ---------------------------------------------------------------- капча ALTCHA (PBKDF2)

/// Вырезает объект по ключу «как есть»: подпись капчи считается по порядку полей.
String rawObject(String text, String key) {
  final k = text.indexOf('"$key"');
  if (k < 0) throw Exception('Капча: в ответе нет поля $key');
  final start = text.indexOf('{', k);
  if (start < 0) throw Exception('Капча: не удалось разобрать ответ');
  var depth = 0;
  var inStr = false, esc = false;
  for (var i = start; i < text.length; i++) {
    final ch = text[i];
    if (inStr) {
      if (esc) {
        esc = false;
      } else if (ch == r'\') {
        esc = true;
      } else if (ch == '"') {
        inStr = false;
      }
    } else if (ch == '"') {
      inStr = true;
    } else if (ch == '{') {
      depth++;
    } else if (ch == '}') {
      depth--;
      if (depth == 0) return text.substring(start, i + 1);
    }
  }
  throw Exception('Капча: не удалось разобрать ответ');
}

Uint8List _hex(String s) => Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);
String _toHex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

Digest _digest(String algo) {
  switch (algo) {
    case 'PBKDF2/SHA-256':
      return SHA256Digest();
    case 'PBKDF2/SHA-384':
      return SHA384Digest();
    case 'PBKDF2/SHA-512':
      return SHA512Digest();
  }
  throw Exception('Капча: неизвестный алгоритм $algo');
}

void _worker(List<dynamic> a) {
  final SendPort out = a[0];
  final String algo = a[1];
  final int cost = a[2], keyLen = a[3], start = a[4], step = a[5], maxMs = a[6];
  final String prefix = a[7];
  final Uint8List nonce = a[8], salt = a[9];
  final sw = Stopwatch()..start();
  final d = _digest(algo);
  final kd = PBKDF2KeyDerivator(HMac(d, d.byteLength == 32 ? 64 : 128))..init(Pbkdf2Parameters(salt, cost, keyLen));
  var c = start;
  while (sw.elapsedMilliseconds < maxMs) {
    final pwd = Uint8List(nonce.length + 4)..setRange(0, nonce.length, nonce);
    ByteData.sublistView(pwd).setUint32(nonce.length, c, Endian.big); // счётчик — 4 байта, старший первым
    final k = _toHex(kd.process(pwd));
    if (k.startsWith(prefix)) {
      out.send([c, k, sw.elapsedMilliseconds]);
      return;
    }
    c += step;
  }
  out.send(null);
}

/// Решает задачу из ответа /api/captcha/challenge. Пустая строка — капча выключена.
Future<String> solveChallengeText(String text, {int maxMs = 90000}) async {
  final j = jsonDecode(text) as Map<String, dynamic>;
  if (j.containsKey('enabled') && j['enabled'] == false) return '';
  final p = j['parameters'] as Map<String, dynamic>?;
  if (p == null) throw Exception('Капча: в ответе нет поля parameters');
  final rawParams = rawObject(text, 'parameters');
  final algo = (p['algorithm'] ?? 'PBKDF2/SHA-256') as String;
  _digest(algo); // проверка алгоритма
  final workers = max(1, min(8, Platform.numberOfProcessors - 1));
  final port = ReceivePort();
  final isolates = <Isolate>[];
  for (var i = 0; i < workers; i++) {
    isolates.add(await Isolate.spawn(_worker, [
      port.sendPort, algo, p['cost'], (p['keyLength'] ?? 32), i, workers, maxMs,
      (p['keyPrefix'] as String).toLowerCase(), _hex(p['nonce'] as String), _hex(p['salt'] as String),
    ]));
  }
  List? hit;
  var done = 0;
  await for (final m in port) {
    done++;
    if (m != null) {
      hit = m as List;
      break;
    }
    if (done == workers) break;
  }
  port.close();
  for (final i in isolates) {
    i.kill(priority: Isolate.immediate);
  }
  if (hit == null) throw Exception('Не удалось пройти проверку за 90 секунд');
  final solution = '{"counter":${hit[0]},"derivedKey":"${hit[1]}","time":${hit[2]}}';
  final payload = '{"challenge":{"parameters":$rawParams,"signature":${jsonEncode(j['signature'])}},"solution":$solution}';
  return base64.encode(utf8.encode(payload));
}
