import 'package:flutter/material.dart';

const kBg = Color(0xFF121214);
const kCard = Color(0xFF1D1C21);
const kLine = Color(0xFF2B2A31);
const kText = Color(0xFFF2F2F4);
const kMute = Color(0xFF9A9DA3);
const kAccent = Color(0xFF3B8EF3);
const kAccent2 = Color(0xFF5B87F8);
const kGreen = Color(0xFF34C759);
const kAmber = Color(0xFFE0A030);
const kRed = Color(0xFFFF5A52);

ThemeData buildTheme() {
  final scheme = ColorScheme.fromSeed(seedColor: kAccent, brightness: Brightness.dark).copyWith(
    primary: kAccent,
    secondary: kAccent2,
    surface: kCard,
    error: kRed,
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: kBg,
    canvasColor: kBg,
    dividerColor: kLine,
    cardTheme: CardThemeData(
      color: kCard,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: const BorderSide(color: kLine)),
    ),
    navigationRailTheme: const NavigationRailThemeData(backgroundColor: kBg, indicatorColor: Color(0x333B8EF3)),
    navigationBarTheme: const NavigationBarThemeData(backgroundColor: kCard, indicatorColor: Color(0x333B8EF3)),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: kCard,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: kLine)),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: kLine)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)), padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 20)),
    ),
    textTheme: ThemeData.dark().textTheme.apply(bodyColor: kText, displayColor: kText),
  );
}

void showSnack(BuildContext c, String msg) =>
    ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating));

class ErrorBanner extends StatelessWidget {
  final String text;
  const ErrorBanner(this.text, {super.key});
  @override
  Widget build(BuildContext context) => text.isEmpty
      ? const SizedBox.shrink()
      : Container(
          width: double.infinity,
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: kRed.withValues(alpha: .12), borderRadius: BorderRadius.circular(12), border: Border.all(color: kRed.withValues(alpha: .4))),
          child: Text(text, style: const TextStyle(color: kRed, fontSize: 13)),
        );
}
