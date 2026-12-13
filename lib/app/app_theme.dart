import 'package:flutter/material.dart';

/// 全局视觉规范（深色 + 强调黄：全 App 统一用琥珀 #F59E0B，与首页“新建提示词”按钮一致）。
class AppColors {
  static const background = Color(0xFF1C1C1E);
  static const surface = Color(0xFF2C2C2E);
  static const surfaceHigh = Color(0xFF3A3A3C);
  static const accent = Color(0xFFF59E0B);
  static const accentYellow = Color(0xFFF59E0B);
  static const textPrimary = Colors.white;
  static const textSecondary = Color(0xB3FFFFFF);
  static const textTertiary = Color(0x66FFFFFF);
  static const danger = Color(0xFFFF453A);

  /// 主页浅色：浅灰底 + 白卡片 + 深灰字（拍摄页仍是深色）。
  static const homeBackground = Color(0xFFF2F2F7);
  static const homeCard = Colors.white;
  static const homeText = Color(0xFF2C2C2E);
  static const homeTextSecondary = Color(0xFF6E6E73);
  static const homeTextTertiary = Color(0xFF8E8E93);
}

ThemeData buildAppTheme() {
  final base = ThemeData(
    brightness: Brightness.dark,
    useMaterial3: true,
    scaffoldBackgroundColor: AppColors.background,
    colorScheme: ColorScheme.fromSeed(
      seedColor: AppColors.accent,
      brightness: Brightness.dark,
    ).copyWith(primary: AppColors.accent, surface: AppColors.background),
  );

  return base.copyWith(
    appBarTheme: const AppBarTheme(
      backgroundColor: AppColors.background,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: true,
      titleTextStyle: TextStyle(
        color: AppColors.textPrimary,
        fontSize: 17,
        fontWeight: FontWeight.w600,
      ),
      iconTheme: IconThemeData(color: AppColors.textPrimary),
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: AppColors.surfaceHigh,
      contentTextStyle: TextStyle(color: Colors.white, fontSize: 13),
      behavior: SnackBarBehavior.floating,
    ),
    listTileTheme: const ListTileThemeData(iconColor: AppColors.textSecondary),
    dividerTheme: const DividerThemeData(color: Color(0x1AFFFFFF), thickness: 1),
    textTheme: base.textTheme.apply(
      bodyColor: AppColors.textPrimary,
      displayColor: AppColors.textPrimary,
    ),
  );
}
