import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/app_state.dart';
import 'theme.dart';
import 'widgets.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _email = TextEditingController();
  final _pass = TextEditingController();
  final _sub = TextEditingController();
  Timer? _poll;
  String? _tgNumber;
  bool _tgWait = false;
  int _tab = 0;

  @override
  void dispose() {
    _poll?.cancel();
    _email.dispose();
    _pass.dispose();
    _sub.dispose();
    super.dispose();
  }

  void _stopTg() {
    _poll?.cancel();
    if (mounted) setState(() => _tgWait = false);
  }

  Future<void> _telegram() async {
    final s = context.read<AppState>();
    final r = await s.tgStart();
    if (r == null || !mounted) return;
    setState(() {
      _tgWait = true;
      _tgNumber = r['number']?.toString();
    });
    await s.tgReopen();
    final id = r['poll_id'].toString();
    final until = DateTime.now().add(Duration(seconds: (r['expires_in'] as num?)?.toInt() ?? 300));
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 2), (t) async {
      if (DateTime.now().isAfter(until)) {
        t.cancel();
        _stopTg();
        return;
      }
      if (await s.tgPoll(id)) t.cancel();
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Center(child: Image.asset('assets/logo.png', width: 72, height: 72)),
              const SizedBox(height: 16),
              const Text('PharmShop VPN', textAlign: TextAlign.center, style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
              const SizedBox(height: 20),
              SegmentedButton<int>(
                segments: const [
                  ButtonSegment(value: 0, label: Text('Telegram'), icon: Icon(Icons.send)),
                  ButtonSegment(value: 1, label: Text('Почта'), icon: Icon(Icons.mail_outline)),
                  ButtonSegment(value: 2, label: Text('Ссылка'), icon: Icon(Icons.link)),
                ],
                selected: {_tab},
                onSelectionChanged: (v) => setState(() => _tab = v.first),
              ),
              const SizedBox(height: 20),
              ErrorBanner(s.error),
              if (_tab == 0) ...[
                if (!_tgWait)
                  FilledButton.icon(onPressed: _telegram, icon: const Icon(Icons.send), label: const Text('Войти через Telegram'))
                else ...[
                  const Text('Подтвердите вход в Telegram. Код:', textAlign: TextAlign.center, style: TextStyle(color: kMute)),
                  if (_tgNumber != null) Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(_tgNumber!, textAlign: TextAlign.center, style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w800, letterSpacing: 4))),
                  const LinearProgressIndicator(),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(child: OutlinedButton(onPressed: s.tgReopen, child: const Text('Открыть бота снова'))),
                    const SizedBox(width: 8),
                    TextButton(onPressed: _stopTg, child: const Text('Отмена')),
                  ]),
                ],
              ] else if (_tab == 1) ...[
                TextField(controller: _email, keyboardType: TextInputType.emailAddress, autofillHints: const [AutofillHints.username], decoration: const InputDecoration(labelText: 'Почта')),
                const SizedBox(height: 12),
                TextField(controller: _pass, obscureText: true, autofillHints: const [AutofillHints.password], onSubmitted: (_) => s.loginEmail(_email.text, _pass.text), decoration: const InputDecoration(labelText: 'Пароль')),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: s.busy ? null : () => s.loginEmail(_email.text, _pass.text),
                  child: s.busy ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Войти'),
                ),
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  TextButton(onPressed: () => showRegisterSheet(context, _email.text), child: const Text('Регистрация')),
                  TextButton(onPressed: () => showResetSheet(context, _email.text), child: const Text('Забыли пароль?')),
                ]),
              ] else ...[
                TextField(controller: _sub, decoration: const InputDecoration(labelText: 'Ссылка подписки (https://…)')),
                const SizedBox(height: 16),
                FilledButton(onPressed: () async => s.loginWithLink(_sub.text), child: const Text('Добавить')),
              ],
              const SizedBox(height: 12),
              TextButton(onPressed: s.openCabinet, child: const Text('Открыть личный кабинет на сайте')),
            ]),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- регистрация и сброс пароля (почта → код из письма → пароль)

Future<void> showRegisterSheet(BuildContext context, String email) => _authFlow(context, email, reset: false);
Future<void> showResetSheet(BuildContext context, String email) => _authFlow(context, email, reset: true);

Future<void> _authFlow(BuildContext context, String email, {required bool reset}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: kCard,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (c) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(c).viewInsets.bottom),
      child: ChangeNotifierProvider.value(value: context.read<AppState>(), child: _AuthFlow(email, reset)),
    ),
  );
}

class _AuthFlow extends StatefulWidget {
  final String email;
  final bool reset;
  const _AuthFlow(this.email, this.reset);
  @override
  State<_AuthFlow> createState() => _AuthFlowState();
}

class _AuthFlowState extends State<_AuthFlow> {
  late final _email = TextEditingController(text: widget.email);
  final _code = TextEditingController();
  final _pass = TextEditingController();
  bool _sent = false, _busy = false;
  String _err = '';

  @override
  void dispose() {
    _email.dispose();
    _code.dispose();
    _pass.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    final s = context.read<AppState>();
    setState(() {
      _busy = true;
      _err = '';
    });
    try {
      if (!_sent) {
        if (widget.reset) {
          await s.resetRequest(_email.text);
        } else {
          await s.regRequest(_email.text, _pass.text);
        }
        if (mounted) setState(() => _sent = true);
      } else if (widget.reset) {
        final signed = await s.resetConfirm(_email.text, _code.text, _pass.text);
        if (!mounted) return;
        Navigator.pop(context);
        if (!signed) showSnack(context, 'Пароль изменён. Войдите с новым паролем');
      } else {
        await s.regConfirm(_email.text, _code.text, _pass.text);
        if (mounted) Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) setState(() => _err = e.toString().replaceFirst('Exception: ', ''));
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final reset = widget.reset;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(reset ? 'Сброс пароля' : 'Регистрация', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Text(
          !_sent ? (reset ? 'Укажите почту — отправим код для смены пароля.' : 'Укажите почту и придумайте пароль — отправим код подтверждения.') : 'Введите код из письма${reset ? ' и новый пароль' : ''}.',
          style: const TextStyle(color: kMute, fontSize: 13),
        ),
        const SizedBox(height: 14),
        ErrorBanner(_err),
        TextField(controller: _email, enabled: !_sent, keyboardType: TextInputType.emailAddress, decoration: const InputDecoration(labelText: 'Почта')),
        if (!reset || _sent) ...[
          const SizedBox(height: 12),
          TextField(controller: _pass, obscureText: true, decoration: InputDecoration(labelText: reset ? 'Новый пароль' : 'Пароль (от 6 символов)')),
        ],
        if (_sent) ...[
          const SizedBox(height: 12),
          TextField(controller: _code, decoration: const InputDecoration(labelText: 'Код из письма')),
        ],
        const SizedBox(height: 16),
        FilledButton(
          onPressed: _busy ? null : _go,
          child: _busy ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2)) : Text(!_sent ? (reset ? 'Отправить код' : 'Получить код') : (reset ? 'Сменить пароль' : 'Зарегистрироваться')),
        ),
      ]),
    );
  }
}
