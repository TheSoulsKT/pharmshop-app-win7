import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/shop.dart';
import '../state/app_state.dart';
import 'speed_sheet.dart';
import 'theme.dart';
import 'widgets.dart';

/// Подписки (продление, трафик, устройства, смена тарифа, заморозка, ссылка) и покупка нового тарифа.
class PlansScreen extends StatefulWidget {
  const PlansScreen({super.key});
  @override
  State<PlansScreen> createState() => _PlansScreenState();
}

class _PlansScreenState extends State<PlansScreen> {
  int _tab = -1;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final s = context.read<AppState>();
      if (s.loggedIn) {
        s.loadCatalog();
        s.refreshBalance();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final tab = _tab >= 0 ? _tab : (s.subsAll.isNotEmpty ? 0 : 1);
    return ListView(padding: const EdgeInsets.all(16), children: [
      ErrorBanner(s.error),
      if (s.payPending.isNotEmpty) _PendingCard(s),
      SegmentedButton<int>(
        segments: const [ButtonSegment(value: 0, label: Text('Мои подписки'), icon: Icon(Icons.workspace_premium_outlined)), ButtonSegment(value: 1, label: Text('Купить'), icon: Icon(Icons.shopping_bag_outlined))],
        selected: {tab},
        onSelectionChanged: (v) => setState(() => _tab = v.first),
      ),
      const SizedBox(height: 12),
      if (tab == 0) _Mine(s, onBuy: () => setState(() => _tab = 1)) else _Buy(s),
    ]);
  }
}

// ---------------------------------------------------------------- ожидание оплаты

class _PendingCard extends StatelessWidget {
  final AppState s;
  const _PendingCard(this.s);
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                if (!s.payGaveUp) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                if (!s.payGaveUp) const SizedBox(width: 10),
                Expanded(child: Text(s.payNote.isEmpty ? 'Ждём подтверждение оплаты…' : s.payNote)),
              ]),
              const SizedBox(height: 10),
              Wrap(spacing: 8, children: [
                FilledButton(
                  onPressed: () async {
                    final r = await s.checkPayment().catchError((Object e) => 'err');
                    if (!context.mounted) return;
                    if (r == 'done') {
                      showSnack(context, 'Оплата подтверждена');
                    } else if (r == 'failed') {
                      showSnack(context, 'Платёж отменён или истёк');
                    } else {
                      s.startPayPoll(reset: true);
                    }
                  },
                  child: const Text('Проверить сейчас'),
                ),
                OutlinedButton(onPressed: s.cancelPayment, child: const Text('Не жду')),
              ]),
            ]),
          ),
        ),
      );
}

Future<void> _created(BuildContext context, bool opened) async {
  if (context.mounted) showSnack(context, opened ? 'Платёж создан. Оплатите в браузере' : 'Браузер не открылся, ссылка на оплату скопирована');
}

Future<PayMethod?> _pickMethod(BuildContext context, AppState s) async {
  final methods = await s.payMethods();
  if (!context.mounted) return null;
  final i = await listSheet(context, 'Способ оплаты', methods.map((m) => m.name).toList());
  return i == null ? null : methods[i];
}

// ---------------------------------------------------------------- мои подписки

class _Mine extends StatelessWidget {
  final AppState s;
  final VoidCallback onBuy;
  const _Mine(this.s, {required this.onBuy});

  Future<void> _topup(BuildContext context, [int prefillMinor = 0]) async {
    try {
      await s.payMethods();
    } catch (e) {
      if (context.mounted) showSnack(context, e.toString().replaceFirst('Exception: ', ''));
      return;
    }
    if (!context.mounted) return;
    final text = await inputSheet(context, 'Пополнить баланс', hint: 'сумма, ₽', type: TextInputType.number, initial: prefillMinor > 0 ? '${(prefillMinor + 99) ~/ 100}' : '');
    final n = int.tryParse((text ?? '').trim());
    if (text == null) return;
    if (n == null || n < 1 || n > 100000) {
      if (context.mounted) showSnack(context, 'Введите сумму в рублях: от 1 до 100000');
      return;
    }
    if (!context.mounted) return;
    final m = await _pickMethod(context, s).catchError((Object e) => null);
    if (m == null || !context.mounted) return;
    if (!await confirmSheet(context, 'Перейти к оплате?', 'Пополнение баланса: $n ₽', 'Продолжить') || !context.mounted) return;
    await run(context, () async => _created(context, await s.topup(n, m.id)));
  }

  @override
  Widget build(BuildContext context) {
    final subs = s.subViews;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (subs.isEmpty)
        EmptyCard('Подписок пока нет', 'Выберите тариф — ключ появится здесь сразу после оплаты.', button: 'Выбрать тариф', onTap: onBuy)
      else ...[
        Section(subs.length > 1 ? 'Мои подписки (${subs.length})' : 'Моя подписка'),
        for (final v in subs) Padding(padding: const EdgeInsets.only(bottom: 12), child: _SubCard(s, v, onTopup: (m) => _topup(context, m))),
      ],
      const Section('Аккаунт'),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (s.loggedIn)
              Row(children: [
                const Icon(Icons.account_balance_wallet_outlined, color: kGreen),
                const SizedBox(width: 10),
                const Text('Баланс', style: TextStyle(color: kMute)),
                const Spacer(),
                Text(s.balance >= 0 ? rub(s.balance) : '…', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              ]),
            const SizedBox(height: 12),
            Row(children: [
              if (s.loggedIn) Expanded(child: ActionTile(Icons.add_card, 'Пополнить баланс', kGreen, () => _topup(context))),
              if (s.loggedIn) const SizedBox(width: 10),
              Expanded(child: ActionTile(Icons.speed, 'Скорость и пинг', Colors.cyan, () => showSpeedSheet(context))),
            ]),
          ]),
        ),
      ),
      const SizedBox(height: 12),
      Wrap(spacing: 8, children: [
        OutlinedButton(
          onPressed: s.loading ? null : () async {
            await s.refresh();
            await s.refreshBalance(force: true);
            if (context.mounted) showSnack(context, 'Список обновлён');
          },
          child: Text(s.loading ? 'Обновляем…' : 'Обновить список'),
        ),
        OutlinedButton(onPressed: s.openCabinet, child: const Text('Личный кабинет')),
      ]),
    ]);
  }
}

class _SubCard extends StatefulWidget {
  final AppState s;
  final SubView v;
  final void Function(int needMinor) onTopup;
  const _SubCard(this.s, this.v, {required this.onTopup});
  @override
  State<_SubCard> createState() => _SubCardState();
}

class _SubCardState extends State<_SubCard> {
  bool _busy = false, _devOpen = false, _shown = false;
  DevicesInfo? _dev;
  String _devErr = '';
  bool _devLoading = false;

  AppState get s => widget.s;
  SubView get v => widget.v;
  SubInfo get i => v.info;

  Future<void> _act(Future<void> Function() f, String ok) async {
    if (_busy) return;
    setState(() => _busy = true);
    await run(context, f, ok);
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _renew() async {
    const opts = ['1 месяц', '7 дней', '14 дней', '60 дней', '90 дней', 'Свой срок…'];
    const vals = <int?>[null, 7, 14, 60, 90, -1];
    final k = await listSheet(context, 'На сколько продлить?', opts);
    if (k == null || !mounted) return;
    int? days = vals[k];
    if (days == -1) {
      final t = await inputSheet(context, 'Свой срок, дней', hint: 'от 3 до 365', type: TextInputType.number);
      if (t == null) return;
      final n = int.tryParse(t.trim());
      if (n == null || n < 3 || n > 365) {
        if (mounted) showSnack(context, 'Введите число от 3 до 365');
        return;
      }
      days = n;
    }
    if (!mounted) return;
    showSnack(context, 'Считаем цену…');
    try {
      final q = await s.renewQuote(v.idx, days);
      final methods = await s.payMethods();
      if (!mounted) return;
      final items = [for (final m in methods) (q.byProvider[m.id] ?? -1) >= 0 ? '${m.name} — ${rub(q.byProvider[m.id]!)}' : m.name];
      final title = q.newEnd.length >= 10 ? 'Продлить до ${dateText(q.newEnd)}' : 'Продлить подписку';
      final pick = await listSheet(context, title, items);
      if (pick == null || !mounted) return;
      final opened = await s.renew(v.idx, methods[pick].id, days);
      await _created(context, opened);
    } catch (e) {
      if (mounted) showSnack(context, e.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _traffic() async {
    showSnack(context, 'Загружаем пакеты…');
    try {
      await s.payMethods();
      final packs = await s.trafficPacks(v.idx);
      if (!mounted) return;
      if (packs.isEmpty) {
        showSnack(context, 'Пакетов трафика сейчас нет');
        return;
      }
      final items = packs.map((p) => '${p.gb} ГБ — ${rub(p.price)}').toList();
      final k = await listSheet(context, 'Докупить трафик', items);
      if (k == null || !mounted) return;
      final m = await _pickMethod(context, s);
      if (m == null || !mounted) return;
      if (!await confirmSheet(context, 'Перейти к оплате?', 'Докупить трафик: ${items[k]}', 'Продолжить') || !mounted) return;
      final opened = await s.trafficPay(v.idx, packs[k].gb, m.id);
      await _created(context, opened);
    } catch (e) {
      if (mounted) showSnack(context, e.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _upgrade() async {
    showSnack(context, 'Считаем доплату…');
    UpgradeInfo r;
    try {
      r = await s.upgradeOptions(v.idx);
    } catch (e) {
      if (mounted) showSnack(context, 'Не удалось загрузить тарифы: ${e.toString().replaceFirst('Exception: ', '')}');
      return;
    }
    if (!mounted) return;
    if (r.total == 0) {
      showSnack(context, 'Тарифов с большим числом устройств нет');
      return;
    }
    if (r.options.isEmpty) {
      showSnack(context, 'Не удалось посчитать доплату: ${r.lastErr}');
      return;
    }
    final items = r.options.map((o) => '${o.name} · ${devicesText(o.devices)} — доплата ${rub(o.charge)}').toList();
    final k = await listSheet(context, 'Больше устройств', items);
    if (k == null || !mounted) return;
    final o = r.options[k];
    if (!o.enough) {
      final have = r.balance >= 0 ? 'На балансе ${rub(r.balance)}.' : '';
      if (await confirmSheet(context, 'Не хватает баланса', 'Нужно ${rub(o.charge)}. $have Пополните баланс и повторите.', 'Пополнить') && mounted) {
        final need = r.balance >= 0 ? o.charge - r.balance : o.charge;
        widget.onTopup(need > 0 ? need : o.charge);
      }
      return;
    }
    final name = '${o.name} · ${devicesText(o.devices)}';
    if (!await confirmSheet(context, 'Перейти на «$name»?', 'С баланса спишется ${rub(o.charge)}. Срок подписки не изменится.', 'Перейти') || !mounted) return;
    await _act(() => s.upgrade(v.idx, o.uuid), 'Тариф изменён');
  }

  Future<void> _freeze() async {
    if (!i.frozen && !await confirmSheet(context, 'Заморозить подписку?', 'Подписка будет приостановлена, VPN отключится. Разморозить её можно в любой момент.', 'Заморозить')) return;
    await _act(() => s.freeze(v.idx, !i.frozen), i.frozen ? 'Подписка разморожена' : 'Подписка заморожена');
  }

  Future<void> _rotate() async {
    if (v.rotateAt.isNotEmpty) {
      showSnack(context, 'Ссылку можно обновить с ${whenText(v.rotateAt)}');
      return;
    }
    if (!await confirmSheet(context, 'Обновить ссылку?', 'Старая ссылка перестанет работать, и по ней больше никто не подключится. Кто уже подключился по ней, останется до конца срока подписки.', 'Обновить') || !mounted) return;
    await _act(() => s.rotate(v.idx), 'Ссылка обновлена');
  }

  Future<void> _loadDevices() async {
    setState(() {
      _devLoading = true;
      _devErr = '';
    });
    try {
      _dev = await s.devices(v.idx);
    } catch (e) {
      _devErr = e.toString().replaceFirst('Exception: ', '');
    }
    if (mounted) setState(() => _devLoading = false);
  }

  Widget _link() {
    final masked = s.setting<bool>('maskLink');
    final host = v.linkHost.isEmpty ? '…' : v.linkHost;
    String text;
    try {
      text = masked && !_shown ? 'https://$host/••••••••••••' : s.linkOf(v.idx);
    } catch (_) {
      text = '';
    }
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.only(left: 12),
      decoration: BoxDecoration(color: kBg, borderRadius: BorderRadius.circular(10), border: Border.all(color: kLine)),
      child: Row(children: [
        Expanded(
          child: GestureDetector(
            onTap: masked ? () => setState(() => _shown = !_shown) : null,
            child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontFamily: 'monospace', fontSize: 12, color: kMute)),
          ),
        ),
        IconButton(
          tooltip: 'Копировать ссылку',
          icon: const Icon(Icons.copy, size: 18),
          onPressed: () async {
            await run(context, () async {
              final clear = await s.copyLink(v.idx);
              if (mounted) showSnack(context, clear ? 'Ссылка скопирована, буфер очистится через минуту' : 'Ссылка скопирована');
            });
          },
        ),
      ]),
    );
  }

  Widget _devices() {
    if (_devLoading) return const Padding(padding: EdgeInsets.all(12), child: Text('Загружаем устройства…', style: TextStyle(color: kMute)));
    if (_devErr.isNotEmpty) {
      return Padding(
        padding: const EdgeInsets.all(8),
        child: Row(children: [Expanded(child: Text('Не удалось загрузить: $_devErr', style: const TextStyle(color: kRed, fontSize: 13))), TextButton(onPressed: _loadDevices, child: const Text('Повторить'))]),
      );
    }
    final d = _dev;
    if (d == null) return const SizedBox.shrink();
    Future<void> act(Future<void> Function() f, String ok) async {
      if (await run(context, f, ok)) await _loadDevices();
    }

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Устройства: ${d.devices.length}', style: const TextStyle(fontWeight: FontWeight.w700)),
        if (d.devices.isEmpty) const Padding(padding: EdgeInsets.only(top: 4), child: Text('Пока ни одно устройство не подключено', style: TextStyle(color: kMute, fontSize: 13))),
        for (final x in d.devices)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.devices_other, color: kMute),
            title: Text(x.name),
            subtitle: Text([x.os, x.ip, if (x.lastSeen.isNotEmpty) 'был ${whenText(x.lastSeen)}'].where((t) => t.isNotEmpty).join(' · '), style: const TextStyle(fontSize: 12)),
            trailing: x.id == null
                ? null
                : TextButton(
                    onPressed: () async {
                      if (await confirmSheet(context, 'Отключить «${x.name}»?', 'Устройство потеряет доступ. Вернуть его можно в списке отключённых.', 'Отключить', danger: true)) {
                        await act(() => s.deviceOff(v.idx, x.id!), 'Устройство отключено');
                      }
                    },
                    child: const Text('Отключить'),
                  ),
          ),
        if (d.blocks.isNotEmpty) ...[
          const Padding(padding: EdgeInsets.only(top: 8), child: Text('Отключённые', style: TextStyle(color: kMute, fontSize: 12))),
          for (final b in d.blocks)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.block, color: kMute),
              title: Text(b.name),
              subtitle: b.blockedAt.isEmpty ? null : Text('отключено ${whenText(b.blockedAt)}', style: const TextStyle(fontSize: 12)),
              trailing: TextButton(onPressed: () => act(() => s.deviceOn(v.idx, b.hwid), 'Устройство возвращено'), child: const Text('Вернуть')),
            ),
        ],
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ok = i.active && !i.frozen;
    final state = i.frozen ? 'Заморожена' : (i.active ? 'Активна' : 'Не активна');
    final left = i.lifetime ? 'Бессрочная' : (i.daysLeft != null ? 'Осталось ${daysText(i.daysLeft!)}' : '');
    final until = !i.lifetime && i.endDate.isNotEmpty ? 'до ${dateText(i.endDate)}' : '';
    final hasLimit = i.limit != null && i.limit! > 0 && i.used != null;
    final f = hasLimit ? (i.used! / i.limit!).clamp(0.0, 1.0) : 0.0;
    final tone = i.frozen ? Colors.cyan : (ok ? kGreen : kRed);

    final tiles = <Widget>[];
    if (s.loggedIn && v.manageable) {
      if (v.renewable && !i.lifetime) tiles.add(ActionTile(Icons.autorenew, 'Продлить', kGreen, _busy ? null : _renew));
      if (!v.trial && !i.lifetime) tiles.add(ActionTile(Icons.group_add_outlined, 'Больше устройств', Colors.deepPurpleAccent, _busy ? null : _upgrade));
      if (hasLimit) tiles.add(ActionTile(Icons.data_usage, 'Докупить трафик', Colors.orange, _busy ? null : _traffic));
      tiles.add(ActionTile(Icons.devices, 'Мои устройства', kAccent, () {
        setState(() => _devOpen = !_devOpen);
        if (_devOpen && _dev == null && !_devLoading) _loadDevices();
      }));
      tiles.add(ActionTile(i.frozen ? Icons.wb_sunny_outlined : Icons.ac_unit, i.frozen ? 'Разморозить' : 'Заморозить', i.frozen ? kAmber : Colors.cyan, _busy ? null : _freeze));
      if (v.hasLink) tiles.add(ActionTile(Icons.link, 'Новая ссылка', Colors.pinkAccent, _busy ? null : _rotate));
    }

    return Card(
      child: Container(
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), border: Border(left: BorderSide(color: tone, width: 3))),
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(i.frozen ? Icons.ac_unit : (i.lifetime ? Icons.star : Icons.workspace_premium), color: tone),
            const SizedBox(width: 10),
            Expanded(child: Text(i.name.isEmpty ? 'Подписка' : planName(i.name), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
            Badge2(state, tone),
          ]),
          const SizedBox(height: 6),
          Text([left, until].where((t) => t.isNotEmpty).join(' · '), style: const TextStyle(color: kMute, fontSize: 13)),
          if (v.devices > 0) Padding(padding: const EdgeInsets.only(top: 4), child: Text(devicesText(v.devices), style: const TextStyle(color: kMute, fontSize: 13))),
          if (hasLimit) ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(value: f, color: f > .9 ? kRed : kAccent, backgroundColor: kLine, borderRadius: BorderRadius.circular(4)),
            const SizedBox(height: 4),
            Text('${bytesText(i.used!)} из ${bytesText(i.limit!)}', style: const TextStyle(color: kMute, fontSize: 12)),
          ] else if (i.used != null)
            Padding(padding: const EdgeInsets.only(top: 6), child: Text('Трафик: ${bytesText(i.used!)} (без лимита)', style: const TextStyle(color: kMute, fontSize: 12))),
          const SizedBox(height: 10),
          Row(children: [
            if (v.current)
              const Badge2('Выбрана', kGreen)
            else if (v.selectable)
              OutlinedButton(
                onPressed: () => run(context, () => s.useSub(v.idx), 'Подписка выбрана'),
                child: const Text('Использовать'),
              )
            else
              const Text('Нет ссылки', style: TextStyle(color: kMute, fontSize: 12)),
          ]),
          if (v.hasLink) _link(),
          if (tiles.isNotEmpty) ...[
            const SizedBox(height: 12),
            LayoutBuilder(builder: (c, box) {
              final w = (box.maxWidth - 20) / 3;
              return Wrap(spacing: 10, runSpacing: 10, children: [for (final t in tiles) SizedBox(width: w, child: t)]);
            }),
          ],
          if (_devOpen) _devices(),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------- покупка

class _Buy extends StatefulWidget {
  final AppState s;
  const _Buy(this.s);
  @override
  State<_Buy> createState() => _BuyState();
}

class _BuyState extends State<_Buy> {
  Plan? _plan;
  String _method = '';
  Map<String, int>? _totals;
  String _quoteErr = '';
  String _quoteFor = '';
  bool _paying = false;

  AppState get s => widget.s;

  void _pickPlan(Plan p) {
    setState(() {
      _plan = p;
      _totals = null;
      _quoteErr = '';
    });
    _quote(p);
  }

  Future<void> _quote(Plan p) async {
    _quoteFor = p.uuid;
    try {
      final t = await s.quote(p.uuid);
      if (!mounted || _quoteFor != p.uuid) return;
      setState(() => _totals = t);
    } catch (e) {
      if (!mounted || _quoteFor != p.uuid) return;
      setState(() => _quoteErr = e.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _pay() async {
    final p = _plan;
    if (p == null || _method.isEmpty || _paying) return;
    final m = s.catalog!.methods.firstWhere((x) => x.id == _method);
    final total = _totals?[_method];
    final txt = '${planName(p.name)} · ${periodText(p.days)} · ${devicesText(p.devices)}${total != null ? ' — ${rub(total)}' : ''}\n${m.name}';
    if (!await confirmSheet(context, 'Перейти к оплате?', txt, 'Оплатить') || !mounted) return;
    setState(() => _paying = true);
    await run(context, () async => _created(context, await s.pay(p.uuid, _method)));
    if (mounted) setState(() => _paying = false);
  }

  @override
  Widget build(BuildContext context) {
    if (!s.loggedIn) {
      return EmptyCard('Нужен вход в аккаунт', 'Покупка работает после входа через Telegram или по почте. Сейчас приложение использует ссылку подписки.', button: 'Открыть личный кабинет', onTap: s.openCabinet);
    }
    final cat = s.catalog;
    if (cat == null) {
      return s.error.isNotEmpty
          ? Column(children: [FilledButton(onPressed: () => s.loadCatalog(force: true), child: const Text('Повторить'))])
          : const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()));
    }
    if (cat.plans.isEmpty || cat.methods.isEmpty) return const EmptyCard('Покупка сейчас недоступна', 'Загляните позже.');

    final plan = _plan ?? (cat.plans.where((p) => p.popular).firstOrNull ?? cat.plans.first);
    if (_plan == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _plan == null) _pickPlan(plan);
      });
    }
    if (_method.isEmpty || !cat.methods.any((m) => m.id == _method)) _method = cat.methods.first.id;

    final dayVals = cat.plans.map((p) => p.days).toSet().toList()..sort();
    final inDays = cat.plans.where((p) => p.days == plan.days).toList();
    final total = _totals?[_method];

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Section('На какой срок'),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final d in dayVals)
          ChoiceChip(
            label: Text(periodText(d)),
            selected: d == plan.days,
            onSelected: (_) {
              final list = cat.plans.where((p) => p.days == d).toList();
              _pickPlan(list.where((p) => p.name == plan.name).firstOrNull ?? list.where((p) => p.popular).firstOrNull ?? list.first);
            },
          ),
      ]),
      const Section('Тариф'),
      for (final p in inDays)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Card(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: p.uuid == plan.uuid ? kAccent : kLine, width: p.uuid == plan.uuid ? 2 : 1)),
            child: ListTile(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              leading: CircleAvatar(backgroundColor: kAccent.withValues(alpha: .15), child: Text('${p.devices}', style: const TextStyle(color: kAccent, fontWeight: FontWeight.w700))),
              title: Row(children: [
                Flexible(child: Text(p.name.isEmpty ? 'Тариф' : p.name, style: const TextStyle(fontWeight: FontWeight.w600))),
                if (p.special || p.popular) Padding(padding: const EdgeInsets.only(left: 8), child: Badge2(p.special ? 'Особый' : 'Популярный', kAmber)),
              ]),
              subtitle: Text(devicesText(p.devices), style: const TextStyle(color: kMute)),
              trailing: Text(rub(p.price), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              onTap: () => _pickPlan(p),
            ),
          ),
        ),
      const Section('Способ оплаты'),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final m in cat.methods) ChoiceChip(label: Text(m.name), selected: m.id == _method, onSelected: (_) => setState(() => _method = m.id)),
      ]),
      const SizedBox(height: 8),
      const Text('Комиссия способа оплаты уже учтена в сумме ниже. Оплата откроется в браузере.', style: TextStyle(color: kMute, fontSize: 12)),
      const SizedBox(height: 16),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('К оплате', style: TextStyle(color: kMute, fontSize: 12)),
                Text(total != null ? rub(total) : (_quoteErr.isNotEmpty ? '—' : rub(plan.price)), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                if (_quoteErr.isNotEmpty) Text(_quoteErr, style: const TextStyle(color: kRed, fontSize: 12)),
              ]),
            ),
            FilledButton(onPressed: _paying ? null : _pay, child: Text(_paying ? 'Создаём…' : 'Оплатить')),
          ]),
        ),
      ),
    ]);
  }
}
