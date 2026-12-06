import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/server_kind.dart';
import '../core/shop.dart';
import '../core/updater.dart';
import '../state/app_state.dart';
import 'country.dart';
import 'theme.dart';
import 'widgets.dart';

const _modeHints = {
  'system': 'Браузеры и большинство программ. Права администратора не нужны.',
  'tun': 'Весь трафик компьютера, включая игры и программы без поддержки прокси. Нужны права администратора.',
  'proxy': 'Только локальные SOCKS и HTTP-прокси: укажите их в нужных программах вручную.',
};

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final connected = s.status == VpnStatus.connected;
    final connecting = s.status == VpnStatus.connecting;
    final color = connected ? kGreen : (connecting ? kAmber : kAccent);
    final label = connected ? 'Подключено' : (connecting ? 'Подключение…' : 'Отключено');
    final locked = s.busy || connected;
    final win = Platform.isWindows;
    final mode = s.mode;
    final needTun = mode == 'tun' && win && !s.tun.available;
    final canConnect = !(s.busy || (!connected && (s.servers.isEmpty || !s.xray.available || !win || needTun)));

    return ListView(padding: const EdgeInsets.all(20), children: [
      _UpdateBanner(s),
      ErrorBanner(s.error),
      Center(
        child: GestureDetector(
          onTap: canConnect ? s.toggle : null,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 300),
            width: 160,
            height: 160,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(colors: [color.withValues(alpha: canConnect ? 1 : .4), color.withValues(alpha: canConnect ? .6 : .25)], begin: Alignment.topLeft, end: Alignment.bottomRight),
              boxShadow: [BoxShadow(color: color.withValues(alpha: canConnect ? .35 : .1), blurRadius: 40, spreadRadius: 4)],
            ),
            child: connecting ? const Center(child: CircularProgressIndicator(color: Colors.white)) : const Icon(Icons.power_settings_new, size: 72, color: Colors.white),
          ),
        ),
      ),
      const SizedBox(height: 16),
      Center(child: Text(label, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: color))),
      if (connected) Center(child: Padding(padding: const EdgeInsets.only(top: 4), child: Text('${cleanServerName(s.activeServer)} · ${_modeName(s.activeMode)}', style: const TextStyle(color: kMute)))),
      const SizedBox(height: 20),
      SegmentedButton<String>(
        segments: const [
          ButtonSegment(value: 'system', label: Text('Системный'), icon: Icon(Icons.desktop_windows_outlined)),
          ButtonSegment(value: 'tun', label: Text('TUN'), icon: Icon(Icons.bolt)),
          ButtonSegment(value: 'proxy', label: Text('Прокси'), icon: Icon(Icons.lan_outlined)),
        ],
        selected: {mode},
        onSelectionChanged: locked ? null : (v) => run(context, () async {
              if (!await s.setSettings({'mode': v.first})) throw Exception(s.error);
            }),
      ),
      Padding(padding: const EdgeInsets.fromLTRB(8, 8, 8, 0), child: Text(_modeHints[mode]!, textAlign: TextAlign.center, style: const TextStyle(color: kMute, fontSize: 12))),
      if (mode == 'tun' && win && !s.isAdminNow && !connected) const _Warn('При подключении Windows запросит права администратора, приложение перезапустится и подключится само.'),
      if (!win) const _Warn('Подключение работает только в Windows. Здесь доступен просмотр серверов.'),
      _CoreBanner(s),
      const SizedBox(height: 16),
      if (s.subInfo != null) _SubCard(s),
      if (s.custom)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Card(child: ListTile(leading: const Icon(Icons.link, color: kAccent), title: const Text('Своя подписка'), subtitle: const Text('Серверы взяты не из аккаунта', style: TextStyle(fontSize: 12)), trailing: TextButton(onPressed: locked ? null : s.customOff, child: const Text('Убрать')))),
        ),
      const SizedBox(height: 8),
      Row(children: [
        Expanded(child: Text('Серверы${s.fromCache ? ' · сохранённый список' : ''}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600))),
        IconButton(
          tooltip: 'Добавить свою подписку',
          onPressed: locked ? null : () => _addSub(context, s),
          icon: const Icon(Icons.add_link),
        ),
        IconButton(tooltip: 'Пинг', onPressed: s.servers.isEmpty ? null : s.pingAll, icon: const Icon(Icons.speed)),
        IconButton(tooltip: 'Обновить', onPressed: s.loading ? null : s.refresh, icon: const Icon(Icons.refresh)),
      ]),
      if (s.fromCache) const Padding(padding: EdgeInsets.only(bottom: 8), child: Text('Нет сети — показан сохранённый список', style: TextStyle(color: kAmber, fontSize: 12))),
      if (s.loading) const LinearProgressIndicator(),
      for (final sv in s.servers)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Card(
            child: ListTile(
              selected: sv.name == s.selected,
              selectedTileColor: kAccent.withValues(alpha: .10),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              leading: ServerFlag(sv.name),
              title: Text(cleanServerName(sv.name), maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(serverKind(sv), style: const TextStyle(color: kMute, fontSize: 12)),
              trailing: connected && sv.name == s.activeServer ? const Icon(Icons.check_circle, color: kGreen) : _Ping(sv.ping),
              onTap: () => s.select(sv.name),
            ),
          ),
        ),
      if (s.servers.isEmpty && !s.loading) const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('Серверов нет', style: TextStyle(color: kMute)))),
    ]);
  }

  static String _modeName(String m) => m == 'tun' ? 'TUN' : (m == 'proxy' ? 'прокси' : 'системный прокси');

  Future<void> _addSub(BuildContext context, AppState s) async {
    final t = await inputSheet(context, 'Своя подписка', hint: 'Ссылка подписки, ссылки на серверы или конфиг Xray', maxLines: 5, ok: 'Добавить');
    if (t == null || !context.mounted) return;
    await run(context, () => s.setCustomSub(t), 'Подписка добавлена');
  }
}

class _Warn extends StatelessWidget {
  final String text;
  const _Warn(this.text);
  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: kAmber.withValues(alpha: .10), borderRadius: BorderRadius.circular(12), border: Border.all(color: kAmber.withValues(alpha: .35))),
        child: Text(text, style: const TextStyle(color: kAmber, fontSize: 13)),
      );
}

/// Докачка ядра Xray и компонентов TUN (tun2socks, wintun.dll).
class _CoreBanner extends StatelessWidget {
  final AppState s;
  const _CoreBanner(this.s);
  @override
  Widget build(BuildContext context) {
    if (!Platform.isWindows) return const SizedBox.shrink();
    final needXray = !s.xray.available;
    final needTun = s.mode == 'tun' && !s.tun.available;
    final c = s.core;
    if (c.status == 'working') {
      return Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(c.text.isEmpty ? 'Подготовка…' : c.text),
              const SizedBox(height: 8),
              LinearProgressIndicator(value: c.fraction),
            ]),
          ),
        ),
      );
    }
    if (!needXray && !needTun && c.error.isEmpty) return const SizedBox.shrink();
    final what = needXray ? 'ядро Xray' : (needTun ? 'компоненты TUN (tun2socks, wintun)' : '');
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (what.isNotEmpty) Text('Не хватает: $what. Скачать с официальных страниц релизов?'),
            if (c.error.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(c.error, style: const TextStyle(color: kRed, fontSize: 12))),
            if (what.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 10), child: FilledButton(onPressed: s.downloadCore, child: const Text('Скачать'))),
          ]),
        ),
      ),
    );
  }
}

/// Автообновление: проверка, скачивание, запуск установщика.
class _UpdateBanner extends StatelessWidget {
  final AppState s;
  const _UpdateBanner(this.s);
  @override
  Widget build(BuildContext context) {
    final u = s.updater.state;
    if (u.status != UpdateStatus.available && u.status != UpdateStatus.downloading && u.status != UpdateStatus.ready) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(u.status == UpdateStatus.ready ? 'Обновление ${u.version} загружено' : 'Доступна версия ${u.version}', style: const TextStyle(fontWeight: FontWeight.w700)),
            if (u.notes.isNotEmpty && u.status == UpdateStatus.available) Padding(padding: const EdgeInsets.only(top: 6), child: Text(u.notes, maxLines: 5, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kMute, fontSize: 12))),
            if (u.status == UpdateStatus.downloading) Padding(padding: const EdgeInsets.only(top: 10), child: LinearProgressIndicator(value: u.progress / 100)),
            const SizedBox(height: 10),
            Wrap(spacing: 8, children: [
              if (u.status == UpdateStatus.available && u.canInstall) FilledButton(onPressed: s.updateDownload, child: const Text('Скачать')),
              if (u.status == UpdateStatus.available && !u.canInstall) FilledButton(onPressed: s.updateOpen, child: const Text('Открыть страницу релиза')),
              if (u.status == UpdateStatus.ready) FilledButton(onPressed: s.updateInstall, child: const Text('Установить и перезапустить')),
            ]),
          ]),
        ),
      ),
    );
  }
}

class _Ping extends StatelessWidget {
  final int ms;
  const _Ping(this.ms);
  @override
  Widget build(BuildContext context) {
    if (ms == 0) return const SizedBox.shrink();
    if (ms < 0) return const Text('—', style: TextStyle(color: kRed));
    return Text('$ms мс', style: TextStyle(color: ms < 120 ? kGreen : (ms < 300 ? kAmber : kRed)));
  }
}

class _SubCard extends StatelessWidget {
  final AppState s;
  const _SubCard(this.s);
  @override
  Widget build(BuildContext context) {
    final i = s.subInfo!;
    final ok = i.active && !i.frozen;
    final frac = (i.used != null && i.limit != null && i.limit! > 0) ? (i.used! / i.limit!).clamp(0.0, 1.0) : null;
    final line = i.lifetime ? 'Бессрочная' : (i.daysLeft != null ? 'Осталось ${daysText(i.daysLeft!)}' : '');
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(i.name.isEmpty ? 'Подписка' : planName(i.name), style: const TextStyle(fontWeight: FontWeight.w700))),
            Badge2(i.frozen ? 'Заморожена' : (ok ? 'Активна' : 'Не активна'), i.frozen ? Colors.cyan : (ok ? kGreen : kRed)),
          ]),
          if (line.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(line, style: const TextStyle(color: kMute))),
          if (i.used != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(i.limit != null && i.limit! > 0 ? 'Трафик: ${bytesText(i.used!)} из ${bytesText(i.limit!)}' : 'Трафик: ${bytesText(i.used!)} (без лимита)', style: const TextStyle(color: kMute)),
            ),
          if (frac != null) Padding(padding: const EdgeInsets.only(top: 8), child: LinearProgressIndicator(value: frac, color: frac > .9 ? kRed : kAccent, backgroundColor: kLine, borderRadius: BorderRadius.circular(4))),
        ]),
      ),
    );
  }
}
