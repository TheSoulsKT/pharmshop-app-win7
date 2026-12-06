import 'sub_parser.dart';

/// Короткая подпись сервера: протокол, защита, транспорт («VLESS · Reality»). Показывается под названием.
String serverKind(VpnServer s) {
  Map? o = s.outbound;
  if (o == null && s.full != null) {
    for (final b in (s.full!['outbounds'] as List? ?? [])) {
      if (b is Map && !const ['freedom', 'blackhole', 'dns', 'loopback'].contains(b['protocol'])) {
        o = b;
        break;
      }
    }
  }
  if (o == null) return 'Xray';
  const names = {'vless': 'VLESS', 'vmess': 'VMess', 'trojan': 'Trojan', 'shadowsocks': 'Shadowsocks'};
  final proto = names[o['protocol']] ?? (o['protocol'] ?? '').toString();
  final ss = o['streamSettings'] is Map ? o['streamSettings'] as Map : const {};
  final sec = ss['security'] == 'reality' ? 'Reality' : (ss['security'] == 'tls' ? 'TLS' : '');
  final netw = ss['network'] != null && ss['network'] != 'tcp' ? ss['network'].toString().toUpperCase() : '';
  return [proto.length > 16 ? proto.substring(0, 16) : proto, sec, netw.length > 12 ? netw.substring(0, 12) : netw].where((x) => x.isNotEmpty).join(' · ');
}