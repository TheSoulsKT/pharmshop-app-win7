import 'api.dart' show validId;

const providerNames = {
  'platega': 'СБП',
  'aurapay': 'СБП 2',
  'antilopay': 'СБП 3',
  'cryptobot': 'CryptoBot (через Telegram)',
  'xrocket': 'xRocket (через Telegram)',
  'lzt': 'LZT Market',
};
String providerName(String id) => providerNames[id] ?? id;

String planName(Object? name) {
  final n = (name ?? '').toString().trim();
  if (n.isEmpty) return n;
  return n[0].toUpperCase() + n.substring(1);
}

int _int(Object? v) => v is num ? v.truncate() : (int.tryParse('$v') ?? 0);

class Plan {
  final String uuid, name;
  final int days, devices, price; // price — копейки
  final bool popular, special;
  Plan(this.uuid, this.name, this.days, this.devices, this.price, this.popular, this.special);
}

class PayMethod {
  final String id, name;
  PayMethod(this.id, this.name);
}

class Catalog {
  final List<Plan> plans;
  final List<PayMethod> methods;
  Catalog(this.plans, this.methods);
}

/// Бессрочные тарифы не берём; порядок: по сроку, потом по цене.
Catalog buildCatalog(List plans, Map<String, dynamic>? prov) {
  final list = <Plan>[];
  for (final p in plans) {
    if (p is! Map || p['is_lifetime'] == true) continue;
    final uuid = (p['uuid'] ?? '').toString();
    if (!validId(uuid)) continue;
    list.add(Plan(uuid, planName(p['name']), _int(p['days']), _int(p['devices']), _int(p['total_price_display']), p['is_popular'] == true, p['is_special'] == true));
  }
  list.sort((a, b) {
    final c = a.days.compareTo(b.days);
    return c != 0 ? c : a.price.compareTo(b.price);
  });
  final methods = <PayMethod>[];
  for (final id in (prov?['providers'] as List? ?? [])) {
    if (id is String && validId(id) && !methods.any((m) => m.id == id)) methods.add(PayMethod(id, providerName(id)));
  }
  return Catalog(list, methods);
}

/// Итоги по способам оплаты (копейки, с комиссией).
Map<String, int> providerTotals(Map<String, dynamic> q) {
  final out = <String, int>{};
  final pt = q['provider_totals'];
  if (pt is Map) {
    pt.forEach((k, v) {
      if (v is num && v >= 0) out['$k'] = v.truncate();
    });
  }
  return out;
}

/// 0 ждём, 1 в работе, 2 готово, 3 отмена/ошибка, 4 неизвестно, 5 проверка.
int statusKind(Object? raw) {
  final s = (raw ?? '').toString().toLowerCase().trim();
  bool has(List<String> l) => l.any(s.contains);
  if (s.isEmpty) return 4;
  if (['completed', 'complete', 'done', 'delivered', 'success', 'succeeded', 'fulfilled', 'finished', 'sent'].contains(s)) return 2;
  if (has(['cancel', 'fail', 'expire', 'refund', 'reject', 'error'])) return 3;
  if (has(['complet', 'success', 'fulfil', 'finish'])) return 2;
  if (has(['review', 'moderat', 'verif', 'on_hold', 'onhold'])) return 5;
  if (has(['paid', 'process', 'progress', 'deliver', 'confirm', 'send', 'queue', 'work'])) return 1;
  if (has(['pend', 'wait', 'new', 'creat', 'unpaid', 'await'])) return 0;
  return 4;
}

/// Ответ /payments/{id}/status → 'done' | 'failed' | 'wait'.
String payState(Map<String, dynamic> j) {
  final k = statusKind(j['status']);
  if (j['fulfillment'] == 'done' || k == 2) return 'done';
  if (k == 3) return 'failed';
  return 'wait';
}

/// Ссылка на страницу оплаты: только https.
String safeUrl(Object? u) {
  final p = Uri.tryParse((u ?? '').toString());
  return p != null && p.scheme == 'https' ? p.toString() : '';
}

String rub(int minor) {
  final v = minor / 100;
  return v == v.roundToDouble() ? '${v.round()} ₽' : '${v.toStringAsFixed(2)} ₽';
}

String periodText(int days) {
  if (days % 30 == 0 && days >= 30) {
    final m = days ~/ 30;
    return m == 1 ? '1 месяц' : (m < 5 ? '$m месяца' : '$m месяцев');
  }
  return '$days дн.';
}

String bytesText(int b) {
  const u = ['Б', 'КБ', 'МБ', 'ГБ', 'ТБ'];
  var v = b.toDouble();
  var i = 0;
  while (v >= 1024 && i < u.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(i == 0 ? 0 : 1)} ${u[i]}';
}

// ---------------------------------------------------------------- продление, трафик, баланс, смена тарифа, устройства

String _str(Object? v, [int n = 80]) => v is String ? (v.length > n ? v.substring(0, n) : v) : '';

/// Итоги продления: цена по способам оплаты (копейки) и новая дата окончания.
class RenewQuote {
  final int base;
  final Map<String, int> byProvider;
  final String newEnd;
  RenewQuote(this.base, this.byProvider, this.newEnd);
}

RenewQuote renewTotals(Map<String, dynamic>? q) {
  final b = q?['total_display_minor'];
  final end = q?['new_end_date'];
  return RenewQuote(b is num && b.isFinite ? b.truncate() : -1, q == null ? <String, int>{} : providerTotals(q), end is String ? (end.length > 40 ? end.substring(0, 40) : end) : '');
}

/// Срок продления: null — «1 месяц», иначе целое от 3 до 365.
int? validDays(int? v) {
  if (v == null) return null;
  if (v < 3 || v > 365) throw Exception('Срок продления: от 3 до 365 дней');
  return v;
}

/// Размер пакета трафика: целое число ГБ от 1 до 100000.
int validGb(int v) {
  if (v < 1 || v > 100000) throw Exception('Неверный размер пакета');
  return v;
}

/// Сумма пополнения в рублях (1–100000) → копейки.
int topupMinor(int rubles) {
  if (rubles < 1 || rubles > 100000) throw Exception('Сумма пополнения: от 1 до 100000 ₽');
  return rubles * 100;
}

/// Баланс аккаунта в копейках; -1, если сервер его не дал.
int balanceOf(Map<String, dynamic>? profile) {
  final v = profile?['balance_display_minor'];
  return v is num && v.isFinite ? v.truncate() : -1;
}

class TrafficPack {
  final int gb, price;
  TrafficPack(this.gb, this.price);
}

/// Пакеты докупки трафика: только с понятным размером и ценой.
List<TrafficPack> packsView(List packs) {
  final out = <TrafficPack>[];
  for (final p in packs) {
    if (p is! Map) continue;
    final gb = _int(p['gb']);
    if (gb > 0 && gb <= 100000) out.add(TrafficPack(gb, _int(p['total_display'])));
  }
  return out;
}

class UpgradeCandidate {
  final String uuid, name;
  final int devices;
  UpgradeCandidate(this.uuid, this.name, this.devices);
}

class UpgradeOption {
  final String uuid, name;
  final int devices, charge; // charge — доплата в копейках
  final bool enough; // хватает ли баланса
  UpgradeOption(this.uuid, this.name, this.devices, this.charge, this.enough);
}

/// Тарифы для «Больше устройств»: тот же срок, устройств больше, не текущий и не бессрочный; по числу устройств.
List<UpgradeCandidate> upgradeCandidates(List plans, Map<String, dynamic> sub) {
  final days = _int(sub['days']), devices = _int(sub['devices']), cur = (sub['plan_uuid'] ?? '').toString();
  final out = <UpgradeCandidate>[];
  for (final p in plans) {
    if (p is! Map || p['is_lifetime'] == true) continue;
    final uuid = (p['uuid'] ?? '').toString();
    if (!validId(uuid) || uuid == cur) continue;
    if (_int(p['days']) == days && _int(p['devices']) > devices) out.add(UpgradeCandidate(uuid, planName(p['name']), _int(p['devices'])));
  }
  out.sort((a, b) => a.devices.compareTo(b.devices));
  return out;
}

UpgradeOption upgradeView(UpgradeCandidate c, Map<String, dynamic> q) =>
    UpgradeOption(c.uuid, c.name, c.devices, _int(q['charged_display_minor']), q['enough_balance'] != false);

class Device {
  final int? id;
  final String hwid, name, os, ip, lastSeen;
  Device(this.id, this.hwid, this.name, this.os, this.ip, this.lastSeen);
}

class BlockedDevice {
  final String hwid, name, blockedAt;
  BlockedDevice(this.hwid, this.name, this.blockedAt);
}

Device deviceView(Object? d) {
  final o = d is Map ? d : const {};
  final raw = o['id'];
  final id = raw is int ? raw : (raw is num ? raw.truncate() : int.tryParse('${raw ?? ''}'));
  final name = _str(o['name']).isNotEmpty ? _str(o['name']) : (_str(o['model']).isNotEmpty ? _str(o['model']) : 'Устройство');
  return Device(id, _str(o['hwid'], 128), name, _str(o['os']), _str(o['ip'], 64), _str(o['last_seen'], 40));
}

BlockedDevice blockView(Object? b) {
  final o = b is Map ? b : const {};
  return BlockedDevice(_str(o['hwid'], 128), _str(o['name']).isNotEmpty ? _str(o['name']) : 'Устройство', _str(o['blocked_at'], 40));
}

/// Можно ли сейчас обновить ссылку. Если рано — строка со временем, когда станет можно, иначе ''.
String rotateWait(Object? availableAt, [DateTime? now]) {
  final a = availableAt is String ? availableAt : '';
  if (a.length < 19 || a == 'null') return '';
  final cur = (now ?? DateTime.now()).toUtc().toIso8601String().substring(0, 19);
  return a.substring(0, 19).compareTo(cur) > 0 ? a : '';
}

DateTime? parseWhen(String s) {
  if (s.isEmpty) return null;
  final hasZone = RegExp(r'(Z|[+-]\d\d:?\d\d)$').hasMatch(s);
  return DateTime.tryParse(hasZone ? s : '${s}Z')?.toLocal();
}

String _two(int n) => n.toString().padLeft(2, '0');

/// «12.03.2026 14:05» (по местному времени); если разобрать нельзя — как есть.
String whenText(String s) {
  final d = parseWhen(s);
  return d == null ? s : '${_two(d.day)}.${_two(d.month)}.${d.year} ${_two(d.hour)}:${_two(d.minute)}';
}

const _months = ['января', 'февраля', 'марта', 'апреля', 'мая', 'июня', 'июля', 'августа', 'сентября', 'октября', 'ноября', 'декабря'];

/// «12 марта 2026».
String dateText(String s) {
  final d = parseWhen(s);
  return d == null ? s : '${d.day} ${_months[d.month - 1]} ${d.year}';
}

String daysWord(int n) {
  final m10 = n % 10, m100 = n % 100;
  if (m10 == 1 && m100 != 11) return 'день';
  if (m10 >= 2 && m10 <= 4 && (m100 < 10 || m100 >= 20)) return 'дня';
  return 'дней';
}

String daysText(int n) => '$n ${daysWord(n)}';

String devicesText(int n) {
  final m10 = n % 10, m100 = n % 100;
  final w = (m10 == 1 && m100 != 11) ? 'устройство' : (m10 >= 2 && m10 <= 4 && (m100 < 10 || m100 >= 20)) ? 'устройства' : 'устройств';
  return '$n $w';
}
