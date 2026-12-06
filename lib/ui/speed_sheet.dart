import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/speed.dart';
import '../state/app_state.dart';
import 'theme.dart';

/// Тест пинга и скорости. Идёт через VPN, если он включён в режиме «системный» или «прокси» (в TUN весь трафик и так в туннеле).
Future<void> showSpeedSheet(BuildContext context) {
  final s = context.read<AppState>();
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: kCard,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (_) => ChangeNotifierProvider.value(value: s, child: const _SpeedBody()),
  ).whenComplete(s.speedStop);
}

class _SpeedBody extends StatelessWidget {
  const _SpeedBody();

  String _ping(int ping, int jitter) => ping < 0 ? '—' : '$ping мс${jitter >= 0 ? ' · дрожание $jitter мс' : ''}';
  String _mbps(double v) => v < 0 ? '—' : '${v.toStringAsFixed(v < 10 ? 2 : 1)} Мбит/с';

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final sp = s.speed;
    final r = sp.result;
    final via = s.status == VpnStatus.connected ? (s.activeMode == 'tun' ? 'через туннель TUN' : 'через VPN') : 'без VPN';
    Widget row(String title, String value, IconData ic) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(children: [
            Icon(ic, color: kAccent, size: 20),
            const SizedBox(width: 12),
            Expanded(child: Text(title, style: const TextStyle(color: kMute))),
            Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
          ]),
        );
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Скорость и пинг', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 2),
          Text('Замер $via', style: const TextStyle(color: kMute, fontSize: 13)),
          const SizedBox(height: 12),
          if (r != null) ...[
            row('Пинг до сайта VPN', _ping(r.vpnPing, r.vpnJitter), Icons.shield_outlined),
            row('Пинг до интернета', _ping(r.netPing, r.netJitter), Icons.public),
            row('Скачивание', _mbps(r.down), Icons.south),
            row('Отдача', _mbps(r.up), Icons.north),
          ] else if (!sp.running)
            const Padding(padding: EdgeInsets.symmetric(vertical: 16), child: Text('Нажмите «Начать»: проверка занимает около 20 секунд.', style: TextStyle(color: kMute))),
          if (sp.running) ...[const SizedBox(height: 8), const LinearProgressIndicator(), const SizedBox(height: 8), Text(sp.stage, style: const TextStyle(color: kMute, fontSize: 13))],
          if (sp.error.isNotEmpty) Text(sp.error, style: const TextStyle(color: kRed)),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: FilledButton(
                onPressed: sp.running ? s.speedStop : s.speedStart,
                child: Text(sp.running ? 'Остановить' : (r != null ? 'Повторить' : 'Начать')),
              ),
            ),
          ]),
        ]),
      ),
    );
  }
}
