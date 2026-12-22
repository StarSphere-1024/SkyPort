import 'package:flutter/material.dart';

const String kCodeFontFamily = 'MapleMonoNL';

extension CodeTextTheme on TextTheme {
  TextStyle get code => bodyMedium!.copyWith(fontFamily: kCodeFontFamily);
}

ThemeData getLightTheme(Color seedColor) {
  return ThemeData(
    colorScheme: ColorScheme.fromSeed(seedColor: seedColor),
    useMaterial3: true,
    fontFamily: kCodeFontFamily,
    fontFamilyFallback: const ['MapleMonoUI'],
  );
}

ThemeData getDarkTheme(Color seedColor) {
  return ThemeData(
    brightness: Brightness.dark,
    colorScheme: ColorScheme.fromSeed(
      seedColor: seedColor,
      brightness: Brightness.dark,
    ),
    useMaterial3: true,
    fontFamily: kCodeFontFamily,
    fontFamilyFallback: const ['MapleMonoUI'],
  );
}
