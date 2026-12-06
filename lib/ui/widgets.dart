import 'package:flutter/material.dart';

import 'theme.dart';

/// Нижний лист со списком вариантов. Возвращает индекс выбранного или null.
Future<int?> listSheet(BuildContext context, String title, List<String> items) {
  return showModalBottomSheet<int>(
    context: context,
    backgroundColor: kCard,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (c) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(c).size.height * .8),
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 16, 16, 12), children: [
          Padding(padding: const EdgeInsets.only(bottom: 8, left: 4), child: Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
          for (var i = 0; i < items.length; i++)
            ListTile(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              title: Text(items[i]),
              trailing: const Icon(Icons.chevron_right, color: kMute),
              onTap: () => Navigator.pop(c, i),
            ),
        ]),
      ),
    ),
  );
}

/// Подтверждение действия. true — нажато «Да».
Future<bool> confirmSheet(BuildContext context, String title, String text, String ok, {bool danger = false}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      backgroundColor: kCard,
      title: Text(title),
      content: Text(text, style: const TextStyle(color: kMute)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Отмена')),
        FilledButton(
          style: danger ? FilledButton.styleFrom(backgroundColor: kRed) : null,
          onPressed: () => Navigator.pop(c, true),
          child: Text(ok),
        ),
      ],
    ),
  );
  return r == true;
}

/// Диалог с полем ввода. Возвращает введённый текст или null.
Future<String?> inputSheet(BuildContext context, String title, {String? hint, String initial = '', TextInputType? type, String ok = 'Продолжить', int maxLines = 1, String? error}) {
  final ctl = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      backgroundColor: kCard,
      title: Text(title),
      content: TextField(controller: ctl, autofocus: true, keyboardType: type, maxLines: maxLines, decoration: InputDecoration(hintText: hint), onSubmitted: maxLines == 1 ? (v) => Navigator.pop(c, v) : null),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, null), child: const Text('Отмена')),
        FilledButton(onPressed: () => Navigator.pop(c, ctl.text), child: Text(ok)),
      ],
    ),
  );
}

/// Выполняет действие, показывая ошибку во всплывающей подписи. true — без ошибки.
Future<bool> run(BuildContext context, Future<void> Function() f, [String? okText]) async {
  try {
    await f();
    if (okText != null && context.mounted) showSnack(context, okText);
    return true;
  } catch (e) {
    if (context.mounted) showSnack(context, e.toString().replaceFirst('Exception: ', ''));
    return false;
  }
}

class Section extends StatelessWidget {
  final String text;
  const Section(this.text, {super.key});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
        child: Text(text, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
      );
}

class Badge2 extends StatelessWidget {
  final String text;
  final Color color;
  const Badge2(this.text, this.color, {super.key});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(color: color.withValues(alpha: .15), borderRadius: BorderRadius.circular(8)),
        child: Text(text, style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600)),
      );
}

/// Плитка-действие (иконка и подпись).
class ActionTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback? onTap;
  const ActionTile(this.icon, this.label, this.color, this.onTap, {super.key});
  @override
  Widget build(BuildContext context) => InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
          decoration: BoxDecoration(color: color.withValues(alpha: .10), borderRadius: BorderRadius.circular(14), border: Border.all(color: color.withValues(alpha: .25))),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, color: color, size: 22),
            const SizedBox(height: 6),
            Text(label, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
          ]),
        ),
      );
}

class EmptyCard extends StatelessWidget {
  final String title, text, button;
  final VoidCallback? onTap;
  const EmptyCard(this.title, this.text, {super.key, this.button = '', this.onTap});
  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(children: [
            Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Text(text, textAlign: TextAlign.center, style: const TextStyle(color: kMute)),
            if (button.isNotEmpty && onTap != null) ...[const SizedBox(height: 12), FilledButton(onPressed: onTap, child: Text(button))],
          ]),
        ),
      );
}
