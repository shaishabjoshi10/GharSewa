import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'screens/login.dart';

const kPrimaryGreen = Color(0xFF1E7145);
const kAccentGreen = Color(0xFF2F9E5B);
const kDarkText = Color(0xFF1B2B34);
const kLightGreenBg = Color(0xFFE8F4EC);

void main() {
  runApp(const GharSewaApp());
}

class GharSewaApp extends StatelessWidget {
  const GharSewaApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'GharSewa',
      debugShowCheckedModeBanner: false,
      theme: _appTheme(),
      home: const LoginPage(),
    );
  }
}

/// App-wide typography: Medium for ordinary text, Bold for headings and buttons.
ThemeData _appTheme() {
  // google_fonts registers every weight as its own family, so a heavier face
  // has to be asked for by name; `fontWeight` alone would draw Regular.
  final medium = GoogleFonts.workSans(fontWeight: FontWeight.w500).fontFamily;
  final bold = GoogleFonts.workSans(fontWeight: FontWeight.w700).fontFamily;

  final base = ThemeData(
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(
      seedColor: kPrimaryGreen,
      primary: kPrimaryGreen,
    ),
    scaffoldBackgroundColor: Colors.white,
    fontFamily: medium,
  );

  final t = base.textTheme;
  TextStyle? body(TextStyle? style, [double? size]) =>
      style?.copyWith(fontFamily: medium, fontWeight: FontWeight.w500, fontSize: size);
  TextStyle? heading(TextStyle? style, [double? size]) =>
      style?.copyWith(fontFamily: bold, fontWeight: FontWeight.w700, fontSize: size);

  const secondary = Color(0xFF424242);
  final textTheme = t.copyWith(
    displayLarge: heading(t.displayLarge),
    displayMedium: heading(t.displayMedium),
    displaySmall: heading(t.displaySmall),
    headlineLarge: heading(t.headlineLarge),
    headlineMedium: heading(t.headlineMedium),
    headlineSmall: heading(t.headlineSmall),
    titleLarge: heading(t.titleLarge),
    titleMedium: heading(t.titleMedium),
    titleSmall: heading(t.titleSmall),
    bodyLarge: body(t.bodyLarge),
    bodyMedium: body(t.bodyMedium),
    bodySmall: body(t.bodySmall, 13),
    labelLarge: heading(t.labelLarge),
    labelMedium: body(t.labelMedium, 13),
    labelSmall: body(t.labelSmall, 12),
  );

  return base.copyWith(
    textTheme: textTheme,
    inputDecorationTheme: InputDecorationTheme(
      labelStyle: TextStyle(fontFamily: medium, color: secondary),
      hintStyle: TextStyle(fontFamily: medium, color: const Color(0xFF616161)),
      helperStyle: TextStyle(fontFamily: medium, color: secondary, fontSize: 13),
    ),
    listTileTheme: ListTileThemeData(
      subtitleTextStyle: TextStyle(fontFamily: medium, color: secondary, fontSize: 14),
    ),
    navigationBarTheme: NavigationBarThemeData(
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return TextStyle(
          fontFamily: selected ? bold : medium,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          fontSize: 13,
          color: selected ? const Color(0xFF1B1B1B) : secondary,
        );
      }),
    ),
  );
}