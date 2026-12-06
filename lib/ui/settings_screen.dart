import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/updater.dart';
import '../core/xray_config.dart';
import '../state/app_state.dart';
import 'speed_sheet.dart';
import 'theme.dart';
import 'widgets.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final connected = s.status == VpnStatus.connected;
    final tun = s.mode == 'tun';
    final win = Platform.isWindows;

    Widget sw(String key, String title, {String? sub, bool enabled = true}) => SwitchListTile(
          title: Text(title),
          subtitle: sub == null ? null : Text(sub, style: const TextStyle(color: kMute, fontSize: 12)),
          value: s.setting<bool>(key),
          onChanged: enabled ? (v) => s.setSettings({key: v}) : null,
        );

    return ListView(padding: const EdgeInsets.all(12), children: [
      ErrorBanner(s.error),
      if (connected) const Padding(padding: EdgeInsets.all(8), child: Text('Изменения применятся при следующем подключении', style: TextStyle(color: kAmber, fontSize: 12))),

      const Section('Запуск'),
      if (win) sw('autostart', 'Запускать вместе с Windows'),
      if (win) sw('startHidden', 'Запускать свёрнутым в трей'),
      sw('autoConnect', 'Подключаться при запуске'),
      if (win) sw('closeToTray', 'Крестик сворачивает в трей'),
      sw('autoBest', 'Сразу лучший сервер', sub: 'Выбирать сервер с минимальным пингом'),

      const Section('Обновления'),
      _UpdateTile(s),
      sw('autoUpdate', 'Проверять обновления автоматически', sub: 'Раз в 6 часов, из GitHub'),

      const Section('Подписка'),
      sw('maskLink', 'Прятать ссылку подписки', sub: 'Показывается только после нажатия на неё'),
      sw('clipClear', 'Очищать буфер обмена после копирования ссылки', sub: 'Через минуту'),

      const Section('Настройки VPN'),
      sw('fragment', 'Фрагментация TLS', sub: 'Помогает обойти DPI'),
      sw('fragStrong', 'Сильная фрагментация'),
      sw('mux', 'Mux'),
      sw('ipv6', 'IPv6'),
      sw('bypassRu', 'Российские сайты напрямую',
          sub: !s.xray.geoAvailable ? 'Недоступно: рядом с ядром нет geoip.dat' : (tun ? 'В режиме TUN не работает: прямой трафик ушёл бы обратно в туннель' : 'Домены .ru, .su, .рф и IP России идут мимо VPN'),
          enabled: s.xray.geoAvailable && !tun),
      sw('adBlock', 'Блокировать рекламу', sub: s.xray.geoAvailable ? null : 'Недоступно: рядом с ядром нет geosite.dat', enabled: s.xray.geoAvailable),
      sw('allowLan', 'Доступ из локальной сети'),
      ListTile(
        title: const Text('DNS'),
        subtitle: Text(dnsPresets[s.setting<int>('dns').clamp(0, dnsPresets.length - 1)].note, style: const TextStyle(color: kMute, fontSize: 12)),
        trailing: DropdownButton<int>(
          value: s.setting<int>('dns').clamp(0, dnsPresets.length - 1),
          underline: const SizedBox.shrink(),
          items: [for (var i = 0; i < dnsPresets.length; i++) DropdownMenuItem(value: i, child: Text(dnsPresets[i].title))],
          onChanged: (v) => s.setSettings({'dns': v}),
        ),
      ),
      ListTile(
        title: const Text('Уровень журнала ядра'),
        trailing: DropdownButton<String>(
          value: s.setting<String>('logLevel'),
          underline: const SizedBox.shrink(),
          items: [for (final l in logLevels) DropdownMenuItem(value: l, child: Text(l))],
          onChanged: (v) => s.setSettings({'logLevel': v}),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Row(children: [
          Expanded(child: _PortField('SOCKS-порт', 'socksPort', s)),
          const SizedBox(width: 12),
          Expanded(child: _PortField('HTTP-порт', 'httpPort', s)),
        ]),
      ),
      _DirectField(s, enabled: !tun),

      const Section('Прочее'),
      ListTile(leading: const Icon(Icons.speed), title: const Text('Скорость и пинг'), onTap: () => showSpeedSheet(context)),
      if (win)
        ListTile(
          leading: const Icon(Icons.download_outlined),
          title: const Text('Скачать компоненты'),
          subtitle: Text(
            s.core.status == 'working' ? s.core.text : 'Ядро Xray, tun2socks и wintun: ${s.xray.available ? 'ядро есть' : 'ядра нет'}, ${s.tun.available ? 'TUN есть' : 'TUN-компонентов нет'}',
            style: const TextStyle(fontSize: 12, color: kMute),
          ),
          onTap: s.core.status == 'working' ? null : s.downloadCore,
        ),
      ListTile(leading: const Icon(Icons.article_outlined), title: const Text('Журнал'), onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const LogScreen()))),
      if (s.custom) ListTile(leading: const Icon(Icons.link_off), title: const Text('Отключить свою подписку'), onTap: s.customOff),
      ListTile(leading: const Icon(Icons.open_in_new), title: const Text('Личный кабинет на сайте'), onTap: s.openCabinet),
      if (win && s.quitting == false)
        ListTile(leading: const Icon(Icons.power_settings_new), title: const Text('Выйти из приложения'), subtitle: const Text('Отключит VPN и закроет программу', style: TextStyle(fontSize: 12, color: kMute)), onTap: () => s.onQuit?.call()),
      ListTile(leading: const Icon(Icons.logout, color: kRed), title: const Text('Выйти из аккаунта', style: TextStyle(color: kRed)), onTap: s.logout),
      Padding(padding: const EdgeInsets.all(16), child: Center(child: Text('PharmShop VPN ${s.version}', style: const TextStyle(color: kMute, fontSize: 12)))),
    ]);
  }
}

class _UpdateTile extends StatelessWidget {
  final AppState s;
  const _UpdateTile(this.s);
  @override
  Widget build(BuildContext context) {
    final u = s.updater.state;
    final String text;
    switch (u.status) {
      case UpdateStatus.checking:
        text = 'Проверяем…';
      case UpdateStatus.none:
        text = 'Установлена последняя версия';
      case UpdateStatus.available:
        text = 'Доступна версия ${u.version}';
      case UpdateStatus.downloading:
        text = 'Загрузка ${u.progress}%';
      case UpdateStatus.ready:
        text = 'Версия ${u.version} загружена';
      case UpdateStatus.error:
        text = u.error;
      case UpdateStatus.idle:
        text = 'Текущая версия ${s.version}';
    }
    return ListTile(
      leading: const Icon(Icons.system_update_alt),
      title: Text('Версия ${s.version}'),
      subtitle: Text(text, style: TextStyle(fontSize: 12, color: u.status == UpdateStatus.error ? kRed : kMute)),
      trailing: switch (u.status) {
        UpdateStatus.available => u.canInstall ? FilledButton(onPressed: s.updateDownload, child: const Text('Скачать')) : FilledButton(onPressed: s.updateOpen, child: const Text('Страница релиза')),
        UpdateStatus.ready => FilledButton(onPressed: s.updateInstall, child: const Text('Установить')),
        UpdateStatus.checking || UpdateStatus.downloading => const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
        _ => OutlinedButton(onPressed: s.updateCheck, child: const Text('Проверить')),
      },
    );
  }
}

class _PortField extends StatelessWidget {
  final String label, keyName;
  final AppState s;
  const _PortField(this.label, this.keyName, this.s);
  @override
  Widget build(BuildContext context) => TextFormField(
        initialValue: '${s.setting<int>(keyName)}',
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        decoration: InputDecoration(labelText: label),
        onChanged: (v) {
          final n = int.tryParse(v);
          if (n != null && n >= 1024 && n <= 65535) s.setSettings({keyName: n});
        },
      );
}

/// Список «всегда напрямую»: сохраняется кнопкой, чтобы ошибки разбора не мигали при наборе.
class _DirectField extends StatefulWidget {
  final AppState s;
  final bool enabled;
  const _DirectField(this.s, {required this.enabled});
  @override
  State<_DirectField> createState() => _DirectFieldState();
}

class _DirectFieldState extends State<_DirectField> {
  late final _ctl = TextEditingController(text: widget.s.setting<String>('customDirect'));

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(
            controller: _ctl,
            enabled: widget.enabled,
            maxLines: 3,
            decoration: InputDecoration(
              labelText: 'Всегда напрямую (домены и IPv4)',
              helperText: widget.enabled ? 'Эти сайты и адреса идут мимо VPN' : 'В режиме TUN не работает',
              alignLabelWithHint: true,
            ),
          ),
          if (widget.enabled)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () async {
                  final ok = await widget.s.setSettings({'customDirect': _ctl.text});
                  if (ok) {
                    _ctl.text = widget.s.setting<String>('customDirect');
                    if (context.mounted) showSnack(context, 'Сохранено');
                  }
                },
                child: const Text('Сохранить список'),
              ),
            ),
        ]),
      );
}

class LogScreen extends StatelessWidget {
  const LogScreen({super.key});
  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Журнал'),
        actions: [
          IconButton(
            icon: const Icon(Icons.copy),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: s.logsText));
              showSnack(context, 'Скопировано');
            },
          ),
        ],
      ),
      body: ListView.builder(
        padding: const EdgeInsets.all(12),
        itemCount: s.logs.length,
        itemBuilder: (_, i) => Text(s.logs[s.logs.length - 1 - i], style: const TextStyle(fontFamily: 'monospace', fontSize: 12, color: kMute)),
      ),
    );
  }
}
