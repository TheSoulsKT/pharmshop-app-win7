import 'dart:convert';

import 'sub_parser.dart';

class DnsPreset {
  final String title, note;
  final List<String> servers;
  const DnsPreset(this.title, this.servers, this.note);
}

const dnsPresets = <DnsPreset>[
  DnsPreset('Cloudflare', ['1.1.1.1', '1.0.0.1'], 'Быстрый, без фильтрации'),
  DnsPreset('Google', ['8.8.8.8', '8.8.4.4'], 'Быстрый, без фильтрации'),
  DnsPreset('Quad9', ['9.9.9.9', '149.112.112.112'], 'Блокирует известные вредоносные домены'),
  DnsPreset('AdGuard', ['94.140.14.14', '94.140.15.15'], 'Блокирует рекламу и трекеры на уровне DNS'),
  DnsPreset('Яндекс', ['77.88.8.8', '77.88.8.1'], 'Быстрый отклик из России'),
  DnsPreset('Mullvad', ['194.242.2.2', '194.242.2.3'], 'Без журналов, приватный'),
];

const logLevels = ['none', 'error', 'warning', 'info'];

const _private = [
  '10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16', '127.0.0.0/8', '169.254.0.0/16', '100.64.0.0/10',
  'fc00::/7', 'fe80::/10', '::1/128',
];
const _nonProxy = ['freedom', 'blackhole', 'dns', 'loopback'];
const _fragTag = 'pharm-frag';

final _ipv4Re = RegExp(r'^(\d{1,3}\.){3}\d{1,3}(/\d{1,2})?$');
final _domainRe = RegExp(r'^[a-z0-9_-]+(\.[a-z0-9_-]+)+$', caseSensitive: false);

class DirectList {
  final List<String> domains, ips, bad;
  DirectList(this.domains, this.ips, this.bad);
}

/// Список «всегда напрямую»: домены и IPv4/подсети через пробел, запятую или с новой строки.
DirectList parseDirect(String text) {
  final domains = <String>{}, ips = <String>{}, bad = <String>[];
  for (var t in text.split(RegExp(r'[\s,;]+'))) {
    t = t.trim().toLowerCase().replaceFirst(RegExp(r'^https?://'), '').replaceFirst(RegExp(r'^\*\.'), '');
    if (!_ipv4Re.hasMatch(t)) t = t.replaceFirst(RegExp(r'/.*$'), '');
    if (t.isEmpty) continue;
    if (_ipv4Re.hasMatch(t)) {
      final parts = t.split('/');
      final okA = parts[0].split('.').every((x) => int.parse(x) <= 255);
      final okM = parts.length == 1 || int.parse(parts[1]) <= 32;
      if (okA && okM) {
        ips.add(t);
      } else {
        bad.add(t);
      }
    } else if (_domainRe.hasMatch(t) && t.length <= 253) {
      domains.add(t);
    } else {
      bad.add(t);
    }
  }
  return DirectList(domains.toList(), ips.toList(), bad);
}

Map<String, dynamic> _clone(Map<String, dynamic> o) => jsonDecode(jsonEncode(o)) as Map<String, dynamic>;
bool _isGeo(Object? v) => v is String && (v.startsWith('geoip:') || v.startsWith('geosite:') || v.startsWith('ext:'));

List<dynamic> _stripList(List arr) {
  final out = <dynamic>[];
  for (final v in arr) {
    if (v == 'geoip:private') {
      out.addAll(_private);
    } else if (!_isGeo(v)) {
      out.add(v);
    }
  }
  return out;
}

/// Убирает условия geoip:/geosite:/ext: из правил подписки: нестандартных тегов панели нет в .dat, ядро с ними не стартует.
void _stripGeo(Map<String, dynamic> cfg, List<String> dnsServers) {
  final routing = cfg['routing'];
  if (routing is Map && routing['rules'] is List) {
    final keep = <dynamic>[];
    for (final r in routing['rules'] as List) {
      if (r is! Map) continue;
      var has = false;
      for (final k in ['ip', 'source', 'domain']) {
        if (r[k] is! List) continue;
        final clean = _stripList(r[k] as List);
        if (clean.isEmpty) {
          r.remove(k);
        } else {
          r[k] = clean;
          has = true;
        }
      }
      for (final k in ['port', 'sourcePort', 'network', 'user', 'inboundTag', 'protocol', 'attrs', 'process']) {
        if (r[k] != null) has = true;
      }
      if (has) keep.add(r);
    }
    routing['rules'] = keep;
  }
  final dns = cfg['dns'];
  if (dns is Map && dns['servers'] is List) {
    final keep = <dynamic>[];
    for (final sv in dns['servers'] as List) {
      if (sv is! Map) {
        keep.add(sv);
        continue;
      }
      var drop = false;
      for (final k in ['domains', 'expectIPs', 'expectedIPs', 'unexpectedIPs']) {
        if (sv[k] is! List) continue;
        final clean = _stripList(sv[k] as List);
        if (clean.isEmpty && (sv[k] as List).isNotEmpty) {
          drop = true;
        } else {
          sv[k] = clean;
        }
      }
      if (!drop) keep.add(sv);
    }
    dns['servers'] = keep.isEmpty ? List<String>.from(dnsServers) : keep;
  }
}

String? _proxyTag(Map<String, dynamic> cfg) {
  for (final o in (cfg['outbounds'] as List? ?? [])) {
    if (o is! Map || _nonProxy.contains(o['protocol'])) continue;
    if (o['tag'] != null) return o['tag'] as String;
  }
  return null;
}

void _ensureOutbound(List obs, String tag, String protocol) {
  if (!obs.any((o) => o is Map && o['tag'] == tag)) obs.add({'tag': tag, 'protocol': protocol});
}

/// Обход DPI: ClientHello режется на куски через отдельный freedom-исходящий с fragment.
void _applyFragment(Map<String, dynamic> cfg, bool strong) {
  final obs = cfg['outbounds'] as List;
  var used = false;
  for (final o in obs) {
    if (o is! Map || _nonProxy.contains(o['protocol'])) continue;
    final st = o['streamSettings'];
    if (st is! Map) continue;
    if (st['security'] != 'tls' && st['security'] != 'reality') continue;
    if (['kcp', 'mkcp', 'quic'].contains(st['network'] ?? 'tcp')) continue;
    final sock = (st['sockopt'] ??= <String, dynamic>{}) as Map;
    if (sock['dialerProxy'] != null) continue;
    sock['dialerProxy'] = _fragTag;
    used = true;
  }
  if (used && !obs.any((o) => o is Map && o['tag'] == _fragTag)) {
    obs.add({
      'tag': _fragTag,
      'protocol': 'freedom',
      'settings': {
        'fragment': strong
            ? {'packets': 'tlshello', 'length': '10-30', 'interval': '5-10'}
            : {'packets': 'tlshello', 'length': '100-200', 'interval': '10-20'},
      },
    });
  }
}

/// Mux: не трогаем Vision, grpc, xhttp и UDP-транспорты.
void _applyMux(Map<String, dynamic> cfg) {
  for (final o in (cfg['outbounds'] as List)) {
    if (o is! Map || !['vless', 'vmess', 'trojan', 'shadowsocks'].contains(o['protocol']) || o['mux'] != null) continue;
    final net = (o['streamSettings'] is Map ? o['streamSettings']['network'] : null) ?? 'tcp';
    if (['grpc', 'xhttp', 'kcp', 'mkcp', 'quic'].contains(net)) continue;
    final vnext = (o['settings'] is Map ? o['settings']['vnext'] : null) as List?;
    final users = vnext == null ? [] : vnext.expand((v) => (v['users'] as List?) ?? []).toList();
    if (users.any((u) => u is Map && RegExp('vision', caseSensitive: false).hasMatch((u['flow'] ?? '').toString()))) continue;
    o['mux'] = {'enabled': true, 'concurrency': 8};
  }
}

/// В режиме TUN имя сервера нельзя резолвить уже внутри туннеля (петля), поэтому адрес заменяется на заранее
/// найденный IP. Чтобы не сломать TLS и Host, прежнее имя переносится в serverName и заголовки.
void _pinAddresses(Map<String, dynamic> cfg, Map<String, String> pins) {
  for (final o in (cfg['outbounds'] as List? ?? [])) {
    if (o is! Map || _nonProxy.contains(o['protocol']) || o['settings'] is! Map) continue;
    final st0 = o['settings'] as Map;
    final list = (st0['vnext'] ?? st0['servers'] ?? [st0]) as List;
    for (final e in list) {
      if (e is! Map || e['address'] == null) continue;
      final host = e['address'].toString();
      final ip = pins[host];
      if (ip == null || ip == host) continue;
      e['address'] = ip;
      final st = o['streamSettings'];
      if (st is! Map) continue;
      if (st['security'] == 'tls') {
        final t = (st['tlsSettings'] ??= <String, dynamic>{}) as Map;
        if ((t['serverName'] ?? '').toString().isEmpty) t['serverName'] = host;
      }
      if (st['security'] == 'reality' && st['realitySettings'] is Map) {
        final r = st['realitySettings'] as Map;
        if ((r['serverName'] ?? '').toString().isEmpty) r['serverName'] = host;
      }
      if (st['wsSettings'] is Map) {
        final w = st['wsSettings'] as Map;
        final h = (w['headers'] ??= <String, dynamic>{}) as Map;
        if ((h['Host'] ?? '').toString().isEmpty) h['Host'] = host;
      }
      for (final k in ['httpupgradeSettings', 'xhttpSettings']) {
        final v = st[k];
        if (v is Map && (v['host'] ?? '').toString().isEmpty) v['host'] = host;
      }
    }
  }
}

class BuildOptions {
  int dns;
  bool ipv6, fragment, bypassRu, geoAvailable, adBlock, mux, allowLan, fragStrong;
  int socksPort, httpPort;
  String logLevel, customDirect;

  /// Режим TUN: адреса серверов заменяются на IP из [pins], прямые списки отключены.
  bool tun;

  /// host → IPv4, найденные заранее (имя сервера нельзя резолвить уже внутри туннеля).
  Map<String, String> pins;
  BuildOptions({
    this.dns = 0,
    this.ipv6 = false,
    this.fragment = false,
    this.bypassRu = false,
    this.geoAvailable = false,
    this.adBlock = false,
    this.mux = false,
    this.allowLan = false,
    this.fragStrong = false,
    this.socksPort = 10808,
    this.httpPort = 10809,
    this.logLevel = 'warning',
    this.customDirect = '',
    this.tun = false,
    Map<String, String>? pins,
  }) : pins = pins ?? <String, String>{};
}

/// Сборка конфига Xray для выбранного сервера. Поднимаются локальные SOCKS и HTTP, системный прокси указывает на них.
String buildXrayConfig(VpnServer server, BuildOptions o) {
  final dnsServers = (dnsPresets[o.dns.clamp(0, dnsPresets.length - 1)]).servers;
  Map<String, dynamic> cfg;
  if (server.full != null) {
    cfg = _clone(server.full!)..remove('remarks');
  } else {
    cfg = {
      'outbounds': [
        {..._clone(server.outbound!), 'tag': 'proxy'},
        {'tag': 'direct', 'protocol': 'freedom'},
        {'tag': 'block', 'protocol': 'blackhole'},
      ],
      'routing': {
        'domainStrategy': 'AsIs',
        'rules': [
          {'type': 'field', 'ip': List<String>.from(_private), 'outboundTag': 'direct'}
        ],
      },
    };
  }
  _stripGeo(cfg, dnsServers);
  cfg['dns'] ??= {'servers': List<String>.from(dnsServers), 'queryStrategy': o.ipv6 ? 'UseIP' : 'UseIPv4'};
  cfg['outbounds'] ??= <dynamic>[];
  if (o.tun) _pinAddresses(cfg, o.pins);
  if (o.fragment) _applyFragment(cfg, o.fragStrong);
  if (o.mux) _applyMux(cfg);

  final obs = cfg['outbounds'] as List;
  final routing = (cfg['routing'] ??= <String, dynamic>{}) as Map;
  final add = <Map<String, dynamic>>[];
  final proxy = _proxyTag(cfg);
  if (!o.ipv6) {
    _ensureOutbound(obs, 'pharm-block', 'blackhole');
    add.add({'type': 'field', 'ip': ['2000::/3'], 'outboundTag': 'pharm-block'});
  }
  if (o.adBlock && o.geoAvailable && proxy != null) {
    _ensureOutbound(obs, 'pharm-block', 'blackhole');
    add.add({'type': 'field', 'domain': ['geosite:category-ads-all'], 'outboundTag': 'pharm-block'});
  }
  final direct = parseDirect(o.customDirect);
  if ((direct.domains.isNotEmpty || direct.ips.isNotEmpty) && !o.tun && proxy != null) {
    _ensureOutbound(obs, 'pharm-direct', 'freedom');
    if (direct.domains.isNotEmpty) {
      add.add({'type': 'field', 'domain': direct.domains.map((d) => 'domain:$d').toList(), 'outboundTag': 'pharm-direct'});
    }
    if (direct.ips.isNotEmpty) add.add({'type': 'field', 'ip': direct.ips, 'outboundTag': 'pharm-direct'});
  }
  if (o.bypassRu && o.geoAvailable && !o.tun && proxy != null) {
    _ensureOutbound(obs, 'pharm-direct', 'freedom');
    add.add({'type': 'field', 'domain': [r'regexp:\.ru$', r'regexp:\.su$', r'regexp:\.xn--p1ai$'], 'outboundTag': 'pharm-direct'});
    add.add({'type': 'field', 'ip': ['geoip:ru'], 'outboundTag': 'pharm-direct'});
    if ((routing['domainStrategy'] ?? 'AsIs') == 'AsIs') routing['domainStrategy'] = 'IPIfNonMatch';
  }
  routing['rules'] = [...add, ...((routing['rules'] as List?) ?? [])];

  cfg['log'] = {'loglevel': logLevels.contains(o.logLevel) ? o.logLevel : 'warning'};
  final lan = o.allowLan ? '0.0.0.0' : '127.0.0.1';
  final sniff = {'enabled': true, 'routeOnly': true, 'destOverride': ['http', 'tls', 'quic']};
  cfg['inbounds'] = [
    {'tag': 'socks-in', 'listen': lan, 'port': o.socksPort, 'protocol': 'socks', 'settings': {'auth': 'noauth', 'udp': true}, 'sniffing': sniff},
    {'tag': 'http-in', 'listen': lan, 'port': o.httpPort, 'protocol': 'http', 'settings': {}, 'sniffing': sniff},
  ];
  return jsonEncode(cfg);
}
