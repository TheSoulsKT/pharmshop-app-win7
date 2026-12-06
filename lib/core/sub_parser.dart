import 'dart:convert';

/// Один сервер из подписки: либо готовый outbound (из ссылки), либо полный Xray-конфиг (из JSON-подписки).
class VpnServer {
  final String name;
  final Map<String, dynamic>? outbound;
  final Map<String, dynamic>? full;
  int ping = 0; // 0 — не измерялся, -1 — нет ответа
  VpnServer(this.name, {this.outbound, this.full});

  Map<String, dynamic> toJson() => {'name': name, 'outbound': outbound, 'full': full};
  factory VpnServer.fromJson(Map<String, dynamic> j) => VpnServer(
        j['name'] as String,
        outbound: (j['outbound'] as Map?)?.cast<String, dynamic>(),
        full: (j['full'] as Map?)?.cast<String, dynamic>(),
      );

  List<Map<String, dynamic>> get _outbounds {
    if (outbound != null) return [outbound!];
    return ((full?['outbounds'] as List?) ?? []).whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
  }

  /// Адреса серверов (для пинга).
  List<(String, int)> get endpoints {
    final out = <(String, int)>[];
    for (final o in _outbounds) {
      if (const ['freedom', 'blackhole', 'dns', 'loopback'].contains(o['protocol'])) continue;
      final st = o['settings'];
      if (st is! Map) continue;
      final list = (st['vnext'] ?? st['servers'] ?? [st]) as List;
      for (final e in list) {
        if (e is Map && e['address'] != null && ((e['port'] as num?) ?? 0) > 0) {
          out.add((e['address'].toString(), (e['port'] as num).toInt()));
        }
      }
    }
    return out;
  }
}

class SubException implements Exception {
  final String message;
  SubException(this.message);
  @override
  String toString() => message;
}

class DeviceRejected extends SubException {
  DeviceRejected(int code) : super('Сервер не пустил это устройство (HTTP $code). Проверьте лимит устройств');
}

class DeviceLimit extends SubException {
  DeviceLimit() : super('Превышен лимит устройств');
}

/// Метаданные подписки из заголовков (subscription-userinfo, profile-title).
class SubMeta {
  final String name;
  final int? used, limit, expire; // байты / unix-секунды
  final int? daysLeft;
  SubMeta(this.name, this.used, this.limit, this.expire, this.daysLeft);
}

bool _isLimitStub(String name) {
  final n = name.toLowerCase();
  return (n.contains('лимит') && n.contains('устройств')) ||
      (n.contains('превышен') && n.contains('устройств')) ||
      n.contains('device limit') ||
      n.contains('devices limit') ||
      n.contains('max devices') ||
      (n.contains('hwid') && (n.contains('limit') || n.contains('лимит')));
}

String _dec(String s) {
  try {
    return Uri.decodeComponent(s); // «+» остаётся плюсом
  } catch (_) {
    return s;
  }
}

List<int> _b64(String s) {
  var t = s.trim().replaceAll('-', '+').replaceAll('_', '/').replaceAll(RegExp(r'[\r\n]'), '');
  while (t.length % 4 != 0) {
    t += '=';
  }
  return base64.decode(t);
}

String _b64s(String s) => utf8.decode(_b64(s), allowMalformed: true);

Map<String, String> _params(String q) {
  final m = <String, String>{};
  for (final part in q.split('&')) {
    final i = part.indexOf('=');
    if (i < 0) continue;
    m[part.substring(0, i)] = _dec(part.substring(i + 1));
  }
  return m;
}

(String, int) _hostPort(String hp) {
  String host;
  if (hp.startsWith('[')) {
    host = hp.substring(1, hp.indexOf(']'));
  } else {
    host = hp.substring(0, hp.lastIndexOf(':'));
  }
  final port = int.tryParse(hp.substring(hp.lastIndexOf(':') + 1).trim()) ?? 0;
  if (host.isEmpty || port <= 0 || port >= 65536) throw const FormatException('bad host:port');
  return (host, port);
}

class _Parts {
  final String user, host, name;
  final int port;
  final Map<String, String> q;
  _Parts(this.user, this.host, this.port, this.q, this.name);
}

_Parts _split(String l) {
  final body = l.substring(l.indexOf('://') + 3);
  final hashAt = body.indexOf('#');
  final name = hashAt >= 0 ? _dec(body.substring(hashAt + 1)) : '';
  final main = hashAt >= 0 ? body.substring(0, hashAt) : body;
  final qAt = main.indexOf('?');
  final q = qAt >= 0 ? _params(main.substring(qAt + 1)) : <String, String>{};
  final auth = (qAt >= 0 ? main.substring(0, qAt) : main).replaceAll(RegExp(r'/+$'), '');
  final at = auth.lastIndexOf('@');
  final user = at >= 0 ? _dec(auth.substring(0, at)) : '';
  final (host, port) = _hostPort(at >= 0 ? auth.substring(at + 1) : auth);
  return _Parts(user, host, port, q, name.isEmpty ? '$host:$port' : name);
}

Map<String, dynamic> _stream(Map<String, String> q, String defSec) {
  var net = q['type'] ?? 'tcp';
  if (net == 'splithttp') net = 'xhttp';
  final sec = (q['security'] ?? '').isEmpty ? defSec : q['security']!;
  final s = <String, dynamic>{'network': net, 'security': sec};
  final sni = q['sni'] ?? '', host = q['host'] ?? '', path = q['path'] ?? '';
  if (sec == 'tls') {
    final t = <String, dynamic>{};
    if (sni.isNotEmpty) t['serverName'] = sni;
    if ((q['fp'] ?? '').isNotEmpty) t['fingerprint'] = q['fp'];
    if ((q['alpn'] ?? '').isNotEmpty) t['alpn'] = q['alpn']!.split(',');
    if (q['allowInsecure'] == '1') t['allowInsecure'] = true;
    s['tlsSettings'] = t;
  } else if (sec == 'reality') {
    s['realitySettings'] = {
      'serverName': sni,
      'fingerprint': (q['fp'] ?? '').isEmpty ? 'chrome' : q['fp'],
      'publicKey': q['pbk'] ?? '',
      'shortId': q['sid'] ?? '',
      'spiderX': q['spx'] ?? '',
    };
  }
  switch (net) {
    case 'ws':
      s['wsSettings'] = {
        'path': path.isEmpty ? '/' : path,
        if (host.isNotEmpty) 'headers': {'Host': host},
      };
      break;
    case 'grpc':
      s['grpcSettings'] = {'serviceName': q['serviceName'] ?? path, 'multiMode': q['mode'] == 'multi'};
      break;
    case 'httpupgrade':
      s['httpupgradeSettings'] = {'path': path.isEmpty ? '/' : path, 'host': host};
      break;
    case 'xhttp':
      final x = <String, dynamic>{'path': path.isEmpty ? '/' : path, 'host': host, 'mode': q['mode'] ?? 'auto'};
      final extra = q['extra'] ?? '';
      if (extra.startsWith('{')) {
        try {
          x['extra'] = jsonDecode(extra);
        } catch (_) {}
      }
      s['xhttpSettings'] = x;
      break;
    case 'tcp':
      if (q['headerType'] == 'http') {
        s['tcpSettings'] = {
          'header': {
            'type': 'http',
            'request': {
              'path': [path.isEmpty ? '/' : path],
              'headers': {
                'Host': [host]
              },
            },
          },
        };
      }
      break;
  }
  return s;
}

VpnServer _vless(String l) {
  final p = _split(l);
  final user = <String, dynamic>{'id': p.user, 'encryption': (p.q['encryption'] ?? '').isEmpty ? 'none' : p.q['encryption']};
  if ((p.q['flow'] ?? '').isNotEmpty) user['flow'] = p.q['flow'];
  return VpnServer(p.name, outbound: {
    'protocol': 'vless',
    'settings': {
      'vnext': [
        {'address': p.host, 'port': p.port, 'users': [user]}
      ]
    },
    'streamSettings': _stream(p.q, 'none'),
  });
}

VpnServer _trojan(String l) {
  final p = _split(l);
  return VpnServer(p.name, outbound: {
    'protocol': 'trojan',
    'settings': {
      'servers': [
        {'address': p.host, 'port': p.port, 'password': p.user}
      ]
    },
    'streamSettings': _stream(p.q, 'tls'),
  });
}

VpnServer _vmess(String l) {
  final j = jsonDecode(_b64s(l.replaceFirst('vmess://', '').split('#')[0])) as Map<String, dynamic>;
  final host = (j['add'] ?? '').toString();
  final port = int.tryParse('${j['port']}') ?? 0;
  final tls = (j['tls'] ?? '').toString();
  final q = <String, String>{
    'type': (j['net'] ?? 'tcp').toString(),
    'security': tls.isEmpty ? 'none' : tls,
    'sni': (j['sni'] ?? '').toString(),
    'host': (j['host'] ?? '').toString(),
    'path': (j['path'] ?? '').toString(),
    'alpn': (j['alpn'] ?? '').toString(),
    'fp': (j['fp'] ?? '').toString(),
    'headerType': (j['type'] ?? '').toString(),
  };
  final user = {'id': (j['id'] ?? '').toString(), 'alterId': int.tryParse('${j['aid']}') ?? 0, 'security': (j['scy'] ?? 'auto').toString()};
  return VpnServer((j['ps'] ?? '$host:$port').toString(), outbound: {
    'protocol': 'vmess',
    'settings': {
      'vnext': [
        {'address': host, 'port': port, 'users': [user]}
      ]
    },
    'streamSettings': _stream(q, 'none'),
  });
}

VpnServer _ss(String l) {
  final body = l.replaceFirst('ss://', '');
  final hashAt = body.indexOf('#');
  final name = hashAt >= 0 ? _dec(body.substring(hashAt + 1)) : '';
  final main = (hashAt >= 0 ? body.substring(0, hashAt) : body).split('?')[0].replaceAll(RegExp(r'/+$'), '');
  String method, pass, hp;
  if (main.contains('@')) {
    final at = main.lastIndexOf('@');
    final ui = main.substring(0, at);
    final d = ui.contains(':') ? _dec(ui) : _b64s(ui);
    method = d.substring(0, d.indexOf(':'));
    pass = d.substring(d.indexOf(':') + 1);
    hp = main.substring(at + 1);
  } else {
    final d = _b64s(main);
    method = d.substring(0, d.indexOf(':'));
    final rest = d.substring(d.indexOf(':') + 1);
    pass = rest.substring(0, rest.lastIndexOf('@'));
    hp = d.substring(d.lastIndexOf('@') + 1);
  }
  final (host, port) = _hostPort(hp);
  return VpnServer(name.isEmpty ? '$host:$port' : name, outbound: {
    'protocol': 'shadowsocks',
    'settings': {
      'servers': [
        {'address': host, 'port': port, 'method': method, 'password': pass}
      ]
    },
  });
}

List<VpnServer> _parseLinks(String text) {
  final out = <VpnServer>[];
  for (final line in text.split(RegExp(r'\r?\n'))) {
    final l = line.trim();
    if (l.isEmpty) continue;
    try {
      if (l.startsWith('vless://')) {
        out.add(_vless(l));
      } else if (l.startsWith('trojan://')) {
        out.add(_trojan(l));
      } else if (l.startsWith('vmess://')) {
        out.add(_vmess(l));
      } else if (l.startsWith('ss://')) {
        out.add(_ss(l));
      }
    } catch (_) {/* битую строку пропускаем */}
  }
  return out;
}

VpnServer? _jsonConfig(dynamic o, String def) {
  if (o is! Map || o['outbounds'] is! List) return null;
  final m = Map<String, dynamic>.from(o);
  return VpnServer((m['remarks'] ?? def).toString(), full: m);
}

/// Разбор тела подписки: JSON-конфиги или список ссылок (в том числе в base64).
List<VpnServer> parseSubscription(String raw) {
  final t = raw.trim().replaceFirst('\uFEFF', '');
  if (t.isEmpty) throw SubException('Подписка вернула пустой ответ');
  if (t.startsWith('<')) throw SubException('Сервер вернул веб-страницу вместо конфига');
  List<VpnServer> list;
  try {
    if (t.startsWith('[')) {
      final arr = jsonDecode(t) as List;
      list = [for (var i = 0; i < arr.length; i++) _jsonConfig(arr[i], 'Сервер ${i + 1}')].whereType<VpnServer>().toList();
    } else if (t.startsWith('{')) {
      final c = _jsonConfig(jsonDecode(t), 'Сервер');
      list = c == null ? [] : [c];
    } else {
      list = _parseLinks(t.contains('://') ? t : _b64s(t));
    }
  } on SubException {
    rethrow;
  } catch (_) {
    throw SubException('Не удалось разобрать подписку');
  }
  if (list.isEmpty) throw SubException('В подписке нет поддерживаемых серверов');
  final real = list.where((s) => !_isLimitStub(s.name)).toList();
  if (real.isEmpty) throw DeviceLimit();
  return real;
}

SubMeta? parseSubMeta(Map<String, String> headers, {DateTime? now}) {
  final ui = headers['subscription-userinfo'] ?? '';
  var name = (headers['profile-title'] ?? '').trim();
  if (name.toLowerCase().startsWith('base64:')) {
    try {
      name = utf8.decode(_b64(name.substring(7)));
    } catch (_) {
      name = '';
    }
  } else {
    name = _dec(name);
  }
  name = name.replaceAll(RegExp(r'[\u0000-\u001f]'), '');
  if (name.length > 80) name = name.substring(0, 80);
  final m = <String, double>{};
  for (final part in ui.split(';')) {
    final i = part.indexOf('=');
    if (i > 0) {
      final v = double.tryParse(part.substring(i + 1).trim());
      if (v != null && v >= 0) m[part.substring(0, i).trim().toLowerCase()] = v;
    }
  }
  if (m.isEmpty && name.isEmpty) return null;
  final used = (m.containsKey('upload') || m.containsKey('download')) ? ((m['upload'] ?? 0) + (m['download'] ?? 0)).toInt() : null;
  final limit = (m['total'] ?? 0) > 0 ? m['total']!.toInt() : null;
  final expire = (m['expire'] ?? 0) > 0 ? m['expire']!.toInt() : null;
  int? days;
  if (expire != null) {
    final ms = expire * 1000 - (now ?? DateTime.now()).millisecondsSinceEpoch;
    days = ms <= 0 ? 0 : (ms / 86400000).ceil();
  }
  return SubMeta(name, used, limit, expire, days);
}
