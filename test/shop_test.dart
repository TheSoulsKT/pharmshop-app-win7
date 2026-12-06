import 'package:flutter_test/flutter_test.dart';
import 'package:pharmshop_vpn/core/shop.dart';
import 'package:pharmshop_vpn/ui/country.dart';

void main() {
  test('валидация сроков, пакетов и сумм', () {
    expect(validDays(null), isNull);
    expect(validDays(30), 30);
    expect(() => validDays(2), throwsException);
    expect(() => validDays(366), throwsException);
    expect(validGb(10), 10);
    expect(() => validGb(0), throwsException);
    expect(topupMinor(5), 500);
    expect(() => topupMinor(0), throwsException);
    expect(() => topupMinor(100001), throwsException);
  });

  test('renewTotals, packsView, balanceOf', () {
    final q = renewTotals({'total_display_minor': 19900, 'provider_totals': {'platega': 20500, 'x': -1}, 'new_end_date': '2026-12-31T00:00:00Z'});
    expect(q.base, 19900);
    expect(q.byProvider, {'platega': 20500});
    expect(q.newEnd, startsWith('2026-12-31'));
    expect(renewTotals(null).base, -1);
    final packs = packsView([
      {'gb': 10, 'total_display': 9900},
      {'gb': 0, 'total_display': 1},
      'мусор'
    ]);
    expect(packs.length, 1);
    expect((packs.first.gb, packs.first.price), (10, 9900));
    expect(balanceOf({'balance_display_minor': 12345}), 12345);
    expect(balanceOf({}), -1);
  });

  test('upgradeCandidates: тот же срок, больше устройств, не текущий', () {
    final plans = [
      {'uuid': 'a', 'name': 'basic', 'days': 30, 'devices': 3},
      {'uuid': 'b', 'name': 'plus', 'days': 30, 'devices': 5},
      {'uuid': 'c', 'name': 'max', 'days': 30, 'devices': 10},
      {'uuid': 'd', 'name': 'year', 'days': 365, 'devices': 10},
      {'uuid': 'e', 'name': 'forever', 'days': 30, 'devices': 20, 'is_lifetime': true},
    ];
    final c = upgradeCandidates(plans, {'days': 30, 'devices': 3, 'plan_uuid': 'a'});
    expect(c.map((x) => x.uuid), ['b', 'c']);
    final o = upgradeView(c.first, {'charged_display_minor': 5000, 'enough_balance': false});
    expect((o.charge, o.enough), (5000, false));
  });

  test('deviceView, blockView, rotateWait', () {
    final d = deviceView({'id': '7', 'hwid': 'h', 'model': 'Pixel', 'os': 'Android'});
    expect((d.id, d.name, d.os), (7, 'Pixel', 'Android'));
    expect(deviceView(null).name, 'Устройство');
    expect(blockView({'hwid': 'h'}).name, 'Устройство');
    final now = DateTime.utc(2026, 1, 1, 12);
    expect(rotateWait('2026-01-02T00:00:00Z', now), '2026-01-02T00:00:00Z');
    expect(rotateWait('2025-12-31T00:00:00Z', now), '');
    expect(rotateWait(null, now), '');
  });

  test('склонения', () {
    expect(daysText(1), '1 день');
    expect(daysText(3), '3 дня');
    expect(daysText(11), '11 дней');
    expect(devicesText(1), '1 устройство');
    expect(devicesText(2), '2 устройства');
    expect(devicesText(5), '5 устройств');
  });

  test('countryOf: эмодзи, код, название', () {
    expect(countryOf('🇩🇪 Германия'), 'DE');
    expect(countryOf('NL-2 fast'), 'NL');
    expect(countryOf('Финляндия, Хельсинки'), 'FI');
    expect(countryOf('UK London'), 'GB');
    expect(countryOf('что-то странное'), isNull);
    expect(cleanServerName('🇩🇪 — Германия'), 'Германия');
  });
}
