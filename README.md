# PharmShop VPN — Flutter

Порт Electron-клиента (Xray) на Flutter/Dart. Всё из Electron-версии перенесено.

## Что есть

| Electron (JS) | Flutter (Dart) |
|---|---|
| `src/core/sub.js` | `lib/core/sub_parser.dart` |
| `src/core/config.js` | `lib/core/xray_config.dart` (в т. ч. подмена адресов серверов на IP для TUN) |
| `src/core/xray.js`, `ping.js`, `sysproxy.js`, `store.js` | `lib/core/system.dart` (+ автозапуск, перезапуск с правами администратора) |
| `src/core/tun.js` | `lib/core/tun.dart` (tun2socks + wintun, route.exe/netsh.exe — работает и в Windows 7) |
| `src/core/speed.js` | `lib/core/speed.dart` + `lib/ui/speed_sheet.dart` |
| `src/core/fetchcore.js`, `unzip.js` | `lib/core/fetchcore.dart`, `lib/core/unzip.dart` (докачка Xray 1.8.3, tun2socks 2.5.2, wintun с проверкой подписи) |
| `src/core/updater.js` | `lib/core/updater.dart` (GitHub Releases, sha256) |
| `src/core/api.js` (+ капча ALTCHA) | `lib/core/api.dart` |
| `src/core/shop.js` | `lib/core/shop.dart` |
| `main.js` (состояние, трей, автозапуск) | `lib/state/app_state.dart`, `lib/main.dart` (трей, один экземпляр, `--hidden`, `--connect`, `--relaunched`) |
| `renderer/*` | `lib/ui/*` |

Экраны: вход (Telegram / почта / ссылка), регистрация и сброс пароля, главная (режимы Системный / TUN / Прокси, серверы с флагами, докачка ядра, баннер обновления), подписки (продление, больше устройств, докупка трафика, устройства, заморозка, новая ссылка, пополнение баланса), покупка тарифа, настройки, тест скорости, журнал.

## Не перенесено
Анимации и темы оформления из Electron (`fx.js`, `theme.js`, `hero.js`, `splash.js`).

## Сборка (Windows)
CI (`.github/workflows/main.yml`) собирает на Flutter 3.19.6 — последней версии с поддержкой Windows 7.
```
flutter create . --platforms=windows   # создаст папку windows
flutter pub get
flutter test
flutter run -d windows
```
Ядро можно не класть: приложение докачает Xray, tun2socks и wintun в папку данных. Если у вас своя сборка, положите `xray.exe`, `geoip.dat`, `geosite.dat` (и `tun2socks.exe`, `wintun.dll`) в папку `xray` рядом с exe.

Запуск свёрнутым в трей: после `flutter create` в `windows/runner/flutter_window.cpp` уберите показ окна по первому кадру (`SetNextFrameCallback` → `Show()`), иначе окно на мгновение мелькнёт.

Для Windows 7 нужен Flutter с поддержкой Win7, Xray 1.8.3 и tun2socks 2.5.2 (версии закреплены в `fetchcore.dart`). Репозиторий релизов и суффикс тега для обновлений — в `updater.dart` (`updateRepo`, `updateTagSuffix`).

## Android
Системный прокси там не работает: нужен VpnService. Сейчас `connect()` на не-Windows вернёт понятную ошибку.
