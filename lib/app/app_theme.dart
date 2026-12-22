import 'package:flutter/material.dart';

/// Shared capture and library colors.
class AppColors {
  static const background = Color(0xFF1C1C1E);
  static const surface = Color(0xFF2C2C2E);
  static const surfaceHigh = Color(0xFF3A3A3C);
  static const accent = Color(0xFFFFC914);
  static const accentYellow = Color(0xFFFFC914);
  static const textPrimary = Colors.white;
  static const textSecondary = Color(0xB3FFFFFF);
  static const textTertiary = Color(0x66FFFFFF);
  static const danger = Color(0xFFFF453A);

  /// 主页浅色：浅灰底 + 白卡片 + 深灰字（拍摄页仍是深色）。
  static const homeBackground = Color(0xFFD4D4D6);
  static const homeCard = Color(0xD9FFFFFF);
  static const lightControl = Color(0xFFFCFAF6);
  static const creamYellow = Color(0xFFFFD66E);
  static const coral = Color(0xFFFF6B5E);
  static const graphite = Color(0xFF555557);
  static final toolStyle = IconButton.styleFrom(
    backgroundColor: lightControl, foregroundColor: homeText,
    side: const BorderSide(color: Color(0x35FFFFFF)),
    minimumSize: const Size.square(44),
  );
  static const cardShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(22)),
    side: BorderSide(color: Color(0xC0FFFFFF)),
  );
  static const homeText = Color(0xFF2C2C2E);
  static const homeTextSecondary = Color(0xFF4C4C51);
  static const homeTextTertiary = Color(0xFF606064);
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


/// Icon-style mint-to-peach gradient behind light pages.
class GradientBackground extends StatelessWidget {
  const GradientBackground({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFB2E6D4), Color(0xFFF0F2E2), Color(0xFFFCDEC9)],
        ),
      ),
      child: child,
    );
  }
}

abstract final class AppGlass {
  static const media = LinearGradient(
    begin: Alignment.topCenter, end: Alignment.bottomCenter,
    colors: [Color(0xFFF9FFFD), Color(0xE0F1F5F3), Color(0xEAFDF8F2)],
    stops: [0, .24, 1],
  );
  static const mediaCircle = ShapeDecoration(
    gradient: media, shape: CircleBorder(side: edge), shadows: shadows);
  static const mediaPill = ShapeDecoration(
    gradient: media, shape: StadiumBorder(side: edge), shadows: shadows);
  static const gold = Color(0xFFF2B70E);
  static const silver = LinearGradient(
    begin: Alignment.topCenter, end: Alignment.bottomCenter,
    colors: [Color(0xE6FFFFFF), Color(0x91F7F9F9), Color(0x86F7F8F9), Color(0xBDFFFFFF)],
    stops: [0, .13, .92, 1],
  );
  static const warm = LinearGradient(
    begin: Alignment.topCenter, end: Alignment.bottomCenter,
    colors: [Color(0xFFFFFBE7), Color(0xFFFFF0BC), Color(0xFFFFEBAC), Color(0xFFFFF5D6)],
    stops: [0, .20, .76, 1],
  );
  static const shadows = [
    BoxShadow(color: Color(0x190E1E2A), blurRadius: 10, offset: Offset(0, 4)),
  ];
  static const edge = BorderSide(color: Color(0xD9FFFFFF), width: .85);
  static const pill = ShapeDecoration(
    gradient: silver, shape: StadiumBorder(side: edge), shadows: shadows);
  static const selected = ShapeDecoration(
    gradient: warm, shape: StadiumBorder(side: BorderSide(
      color: Color(0xEDFFFFFF), width: .95)), shadows: shadows);
  static const circle = ShapeDecoration(
    gradient: silver, shape: CircleBorder(side: edge), shadows: shadows);
  static BoxDecoration card([double radius = 22]) => BoxDecoration(
    gradient: silver, borderRadius: BorderRadius.circular(radius),
    border: Border.fromBorderSide(edge), boxShadow: shadows);
}

class GlassCard extends StatelessWidget {
  const GlassCard({super.key, required this.child, this.radius = 22, this.textStyle});
  final Widget child;
  final double radius;
  final TextStyle? textStyle;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: AppGlass.card(radius),
    child: Material(
      color: Colors.transparent, textStyle: textStyle,
      borderRadius: BorderRadius.circular(radius), clipBehavior: Clip.antiAlias,
      child: child,
    ),
  );
}

class GlassAction extends StatelessWidget {
  const GlassAction({super.key, required this.child, this.primary = false,
    this.enabled = true, this.overMedia = false});
  final Widget child;
  final bool primary;
  final bool enabled;
  final bool overMedia;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: primary && enabled ? AppGlass.selected
        : overMedia ? AppGlass.mediaPill : AppGlass.pill,
    child: child,
  );
}

class GlassBack extends StatelessWidget {
  const GlassBack({super.key});
  @override
  Widget build(BuildContext context) => Center(
    child: DecoratedBox(
      decoration: AppGlass.circle,
      child: BackButton(color: AppColors.homeText),
    ),
  );
}
