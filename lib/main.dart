import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import 'state/app_state.dart';
import 'ui/home_screen.dart';
import 'ui/login_screen.dart';
import 'ui/plans_screen.dart';
import 'ui/settings_screen.dart';
import 'ui/theme.dart';

/// Порт для проверки «приложение уже запущено»: вторая копия просит первую показать окно и закрывается.
const _lockPort = 47381;
ServerSocket? _lock;

bool get _desktop => Platform.isWindows || Platform.isLinux || Platform.isMacOS;

/// true — эта копия первая. Копия, перезапущенная с правами администратора, ждёт, пока закроется прежняя.
Future<bool> _takeLock(bool relaunched, void Function() onShow) async {
  for (var i = 0; i < (relaunched ? 25 : 1); i++) {
    try {
      _lock = await ServerSocket.bind(InternetAddress.loopbackIPv4, _lockPort);
      _lock!.listen((c) {
        c.listen((_) => onShow(), onError: (_) {}, cancelOnError: true);
      }, onError: (_) {});
      return true;
    } catch (_) {
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
  }
  if (!relaunched) {
    try {
      final c = await Socket.connect(InternetAddress.loopbackIPv4, _lockPort, timeout: const Duration(seconds: 1));
      c.add(utf8.encode('show'));
      await c.flush();
      await c.close();
    } catch (_) {/* первая копия не отвечает */}
  }
  return false;
}

Future<void> _showWindow() async {
  if (!_desktop) return;
  if (await windowManager.isMinimized()) await windowManager.restore();
  await windowManager.show();
  await windowManager.focus();
}

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final hidden = args.contains('--hidden');
  final relaunched = args.contains('--relaunched');
  final connectNow = args.contains('--connect');

  if (_desktop && !await _takeLock(relaunched, () => unawaited(_showWindow()))) exit(0);

  final state = await AppState.create(connectNow: connectNow);
  if (_desktop) {
    await windowManager.ensureInitialized();
    // на выходе обязательно останавливаем ядро и возвращаем системный прокси
    await windowManager.setPreventClose(true);
    final showNow = relaunched || !(hidden || state.setting<bool>('startHidden'));
    await windowManager.waitUntilReadyToShow(
      const WindowOptions(size: Size(980, 680), minimumSize: Size(420, 600), center: true, title: 'PharmShop VPN'),
      () async {
        if (showNow) {
          await windowManager.show();
          await windowManager.focus();
        } else {
          await windowManager.hide();
        }
      },
    );
  }
  runApp(ChangeNotifierProvider.value(value: state, child: const PharmApp()));
}

class PharmApp extends StatefulWidget {
  const PharmApp({super.key});
  @override
  State<PharmApp> createState() => _PharmAppState();
}

class _PharmAppState extends State<PharmApp> with WindowListener, TrayListener {
  late final AppState _s = context.read<AppState>();
  String _trayKey = '';

  @override
  void initState() {
    super.initState();
    _s.onQuit = _quit;
    if (_desktop) {
      windowManager.addListener(this);
      trayManager.addListener(this);
      _s.addListener(_updateTray);
      unawaited(_initTray());
    }
  }

  @override
  void dispose() {
    if (_desktop) {
      windowManager.removeListener(this);
      trayManager.removeListener(this);
      _s.removeListener(_updateTray);
    }
    super.dispose();
  }

  // ---------- трей ----------

  Future<void> _initTray() async {
    try {
      await trayManager.setIcon(Platform.isWindows ? 'assets/app_icon.ico' : 'assets/logo.png');
      _trayKey = '';
      await _updateTray();
    } catch (e) {
      _s.log('tray', 'значок в трее не создан: $e');
    }
  }

  Future<void> _updateTray() async {
    final on = _s.status == VpnStatus.connected;
    final key = '${_s.status.index}|${_s.busy}|${_s.servers.isEmpty}|${_s.activeServer}';
    if (key == _trayKey) return;
    _trayKey = key;
    try {
      await trayManager.setToolTip(on ? 'PharmShop VPN: подключено (${_s.activeServer})' : 'PharmShop VPN: отключено');
      await trayManager.setContextMenu(Menu(items: [
        MenuItem(key: 'open', label: 'Открыть'),
        MenuItem(key: 'toggle', label: on ? 'Отключить' : 'Подключить', disabled: _s.busy || (!on && _s.servers.isEmpty)),
        MenuItem.separator(),
        MenuItem(key: 'quit', label: 'Выход'),
      ]));
    } catch (_) {/* трей недоступен */}
  }

  @override
  void onTrayIconMouseDown() => unawaited(_showWindow());

  @override
  void onTrayIconRightMouseDown() => trayManager.popUpContextMenu();

  @override
  void onTrayMenuItemClick(MenuItem item) {
    switch (item.key) {
      case 'open':
        unawaited(_showWindow());
      case 'toggle':
        unawaited(_s.toggle());
      case 'quit':
        unawaited(_quit());
    }
  }

  // ---------- закрытие ----------

  bool _closing = false;

  /// Отключает VPN (возвращает прокси и маршруты) и закрывает приложение.
  Future<void> _quit() async {
    if (_closing) return;
    _closing = true;
    _s.quitting = true;
    try {
      await _s.shutdown().timeout(const Duration(seconds: 10));
    } catch (_) {
      _s.stopAllSync();
    }
    try {
      await trayManager.destroy();
    } catch (_) {}
    await _lock?.close();
    if (_desktop) await windowManager.destroy();
    exit(0);
  }

  @override
  void onWindowClose() async {
    if (!_s.quitting && _s.setting<bool>('closeToTray')) {
      await windowManager.hide();
      return;
    }
    await _quit();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    return MaterialApp(
      title: 'PharmShop VPN',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      home: (s.loggedIn || s.hasSub) ? const Shell() : const LoginScreen(),
    );
  }
}

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int _i = 0;
  static const _pages = [HomeScreen(), PlansScreen(), SettingsScreen()];
  static const _items = [
    (Icons.shield_outlined, Icons.shield, 'Главная'),
    (Icons.workspace_premium_outlined, Icons.workspace_premium, 'Подписки'),
    (Icons.settings_outlined, Icons.settings, 'Настройки'),
  ];

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.of(context).size.width >= 720;
    final body = IndexedStack(index: _i, children: _pages);
    if (wide) {
      return Scaffold(
        body: Row(children: [
          NavigationRail(
            selectedIndex: _i,
            onDestinationSelected: (v) => setState(() => _i = v),
            labelType: NavigationRailLabelType.all,
            leading: Padding(padding: const EdgeInsets.symmetric(vertical: 16), child: Image.asset('assets/logo.png', width: 40, height: 40)),
            destinations: [for (final it in _items) NavigationRailDestination(icon: Icon(it.$1), selectedIcon: Icon(it.$2), label: Text(it.$3))],
          ),
          const VerticalDivider(width: 1),
          Expanded(child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: body))),
        ]),
      );
    }
    return Scaffold(
      body: SafeArea(child: body),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _i,
        onDestinationSelected: (v) => setState(() => _i = v),
        destinations: [for (final it in _items) NavigationDestination(icon: Icon(it.$1), selectedIcon: Icon(it.$2), label: it.$3)],
      ),
    );
  }
}
