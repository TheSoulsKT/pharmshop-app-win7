import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pharmshop_vpn/core/sub_parser.dart';
import 'package:pharmshop_vpn/core/xray_config.dart';

void main() {
  test('vless reality ссылка', () {
    final l = parseSubscription('vless://uuid-1@example.com:443?type=tcp&security=reality&sni=ya.ru&pbk=KEY&sid=ab&flow=xtls-rprx-vision#%D0%A1%D0%B5%D1%80%D0%B2%D0%B5%D1%80');
    expect(l, hasLength(1));
    expect(l.first.name, 'Сервер');
    expect(l.first.endpoints.first, ('example.com', 443));
    expect(l.first.outbound!['streamSettings']['realitySettings']['publicKey'], 'KEY');
  });

  test('base64-подписка и заглушка лимита устройств', () {
    final body = base64.encode(utf8.encode('trojan://pass@h.example:8443#A\nvless://u@1.2.3.4:1#Превышен лимит устройств'));
    final l = parseSubscription(body);
    expect(l.map((e) => e.name), ['A']);
  });

  test('конфиг собирается и содержит локальные входы', () {
    final s = parseSubscription('trojan://pass@h.example:8443#A').first;
    final cfg = jsonDecode(buildXrayConfig(s, BuildOptions(fragment: true))) as Map;
    expect((cfg['inbounds'] as List).map((i) => i['tag']), ['socks-in', 'http-in']);
    expect((cfg['outbounds'] as List).any((o) => o['tag'] == 'pharm-frag'), isTrue);
  });
}
