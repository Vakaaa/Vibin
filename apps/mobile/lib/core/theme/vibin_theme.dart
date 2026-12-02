import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// Дизайн-токены Vibin. Источник: макет «Vibin — дизайн» (страница «Дизайн-система»).
///
/// Правило текста на пастели: всегда тёмный ([VibinPalette.onPastel]),
/// белый на пастельных цветах не проходит контраст.
class VibinPalette {
  // Основные
  static const lavender = Color(0xFF8584E8); // primary
  static const mint = Color(0xFF83CDB5); // secondary
  static const coral = Color(0xFFF3AFA4); // tertiary
  static const butter = Color(0xFFF5D77E); // accent / сигнал радара

  // Дополнительные
  static const lilac = Color(0xFFB9B1F2);
  static const sky = Color(0xFFA9D9E8);
  static const peach = Color(0xFFF4C2A6);
  static const sage = Color(0xFFB9D6A2);

  // Газета
  static const newsprint = Color(0xFFEDE8DC);
  static const newsInk = Color(0xFF141414);

  // Акценты для мелкого текста/фокуса на светлом фоне
  static const deepLavender = Color(0xFF4F4EC0);
  static const focus = Color(0xFF6B6AD8);
}

/// Цвета, зависящие от темы.
@immutable
class VibinColors extends ThemeExtension<VibinColors> {
  final Color bg;
  final Color surface;
  final Color line;
  final Color line2;
  final Color text;
  final Color muted;
  final Color onPastel; // текст на пастельных карточках
  final Color signal; // сигнальный цвет (радар, «ты»)
  final Color signalText; // сигнальный цвет для мелкого текста
  final Color navBg; // пилюля таббара

  const VibinColors({
    required this.bg,
    required this.surface,
    required this.line,
    required this.line2,
    required this.text,
    required this.muted,
    required this.onPastel,
    required this.signal,
    required this.signalText,
    required this.navBg,
  });

  static const dark = VibinColors(
    bg: Color(0xFF16171D),
    surface: Color(0xFF23242C),
    line: Color(0xFF30313B),
    line2: Color(0xFF454652),
    text: Color(0xFFF6F5F1),
    muted: Color(0xFFA3A3AE),
    onPastel: Color(0xFF16171D),
    signal: VibinPalette.butter,
    signalText: VibinPalette.butter,
    navBg: Color(0xFFF6F5F1),
  );

  /// Светлая тема: песок + белый.
  static const light = VibinColors(
    bg: Color(0xFFF3EDE2), // Sand
    surface: Color(0xFFFFFFFF),
    line: Color(0xFFE0D5C2), // Dune
    line2: Color(0xFFD3C5AE),
    text: Color(0xFF30313B), // Graphite
    muted: Color(0xFF6F604B), // Clay text, 5.2:1 на песке
    onPastel: Color(0xFF22232B),
    signal: VibinPalette.lavender,
    signalText: VibinPalette.deepLavender,
    navBg: Color(0xFFFFFFFF),
  );

  @override
  VibinColors copyWith() => this;

  @override
  VibinColors lerp(ThemeExtension<VibinColors>? other, double t) {
    if (other is! VibinColors) return this;
    Color l(Color a, Color b) => Color.lerp(a, b, t)!;
    return VibinColors(
      bg: l(bg, other.bg),
      surface: l(surface, other.surface),
      line: l(line, other.line),
      line2: l(line2, other.line2),
      text: l(text, other.text),
      muted: l(muted, other.muted),
      onPastel: l(onPastel, other.onPastel),
      signal: l(signal, other.signal),
      signalText: l(signalText, other.signalText),
      navBg: l(navBg, other.navBg),
    );
  }
}

/// Скругления: 99 — пилюли, 24 — карточки, 12 — мелкие элементы.
class VibinRadius {
  static const pill = 99.0;
  static const card = 24.0;
  static const small = 12.0;
  static const sticker = 4.0; // наклейки-штампы, бейджи редкости
}

/// Отступы — шаг 4: 4 / 8 / 12 / 16 / 20 / 24 / 32.
class VibinSpace {
  static const xxs = 4.0;
  static const xs = 8.0;
  static const s = 12.0;
  static const m = 16.0;
  static const l = 20.0;
  static const xl = 24.0;
  static const xxl = 32.0;

  /// Горизонтальный отступ экрана.
  static const screen = 20.0;
}

/// Шкала заголовков Unbounded (display): 52 / 40 / 32 / 28 / 22 / 18 / 14.
/// Текст интерфейса (Manrope): 17 / 15 / 13 / 11 — минимум 11.
/// Штампы (Rubik Mono One): не меньше 9.
class VibinScale {
  static const hero = 52.0;
  static const h1 = 40.0;
  static const h2 = 32.0;
  static const h3 = 28.0;
  static const h4 = 22.0;
  static const h5 = 18.0;
  static const h6 = 14.0;
  static const body = 15.0;
  static const bodyL = 17.0;
  static const caption = 13.0;
  static const micro = 11.0;
}

/// Два слоя движения:
/// * физика (карточки, боксы, свет, переходы) — плавно, 60 к/с, пружины;
/// * бумага/рисунок (зерно, дрожание маркера, переворот клочков) — строго 12 к/с.
class VibinMotion {
  static const spring = Cubic(0.34, 1.56, 0.64, 1); // появление с перелётом
  static const easeOut = Cubic(0.2, 0.8, 0.2, 1);
  static const enter = Duration(milliseconds: 550);
  static const press = Duration(milliseconds: 90);
  static const tilt = Duration(milliseconds: 220);
  static const sonarTurn = Duration(seconds: 4);

  /// Один кадр «рисованного» слоя: 12 кадров в секунду.
  static const paperFrame = Duration(microseconds: 83333);
}

/// Типографика: Unbounded — заголовки и цифры, Manrope — интерфейс,
/// Caveat — маркерные пометки, PT Serif — газета, Rubik Mono One — штампы.
class VibinType {
  /// Масштаб крупной типографики под ширину экрана (база — 390 pt, iPhone 14/15/16).
  /// Выставляется в MaterialApp.builder через [VibinType.adaptTo]. Мелкий текст не масштабируем:
  /// за него отвечает системный размер шрифта (ограничен в app.dart).
  static double scale = 1.0;

  static void adaptTo(Size screen) {
    final shortest = screen.shortestSide;
    scale = (shortest / 390).clamp(0.86, 1.05);
  }

  static TextStyle display(double size, {Color? color, FontWeight weight = FontWeight.w900}) {
    final s = size >= 18 ? size * scale : size;
    return GoogleFonts.unbounded(fontSize: s, fontWeight: weight, color: color, letterSpacing: -s * 0.035, height: 1.05);
  }

  static TextStyle ui(double size, {Color? color, FontWeight weight = FontWeight.w600}) =>
      GoogleFonts.manrope(fontSize: size, fontWeight: weight, color: color, height: 1.4);

  static TextStyle hand(double size, {Color? color}) =>
      GoogleFonts.caveat(fontSize: size >= 20 ? size * scale : size, fontWeight: FontWeight.w700, color: color, height: 1.05);

  static TextStyle news(double size, {Color? color, bool italic = false, FontWeight weight = FontWeight.w700}) =>
      GoogleFonts.ptSerif(
          fontSize: size, fontWeight: weight, fontStyle: italic ? FontStyle.italic : FontStyle.normal, color: color);

  static TextStyle stamp(double size, {Color? color}) =>
      GoogleFonts.rubikMonoOne(fontSize: size, color: color, letterSpacing: 0.5);

  static TextStyle label(Color color) =>
      GoogleFonts.manrope(fontSize: 12, fontWeight: FontWeight.w800, color: color, letterSpacing: 0.6);
}

ThemeData buildVibinTheme(Brightness b) {
  final c = b == Brightness.dark ? VibinColors.dark : VibinColors.light;
  final base = ThemeData(brightness: b, useMaterial3: true);
  return base.copyWith(
    scaffoldBackgroundColor: c.bg,
    colorScheme: ColorScheme.fromSeed(
      seedColor: VibinPalette.lavender,
      brightness: b,
      surface: c.surface,
      primary: VibinPalette.lavender,
      onPrimary: c.onPastel,
      secondary: VibinPalette.mint,
      tertiary: VibinPalette.coral,
    ),
    textTheme: GoogleFonts.manropeTextTheme(base.textTheme).apply(bodyColor: c.text, displayColor: c.text),
    extensions: [c],
    splashFactory: NoSplash.splashFactory,
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: c.surface,
      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      hintStyle: VibinType.ui(15, color: c.muted),
      border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(VibinRadius.pill), borderSide: BorderSide(color: c.line, width: 2)),
      enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(VibinRadius.pill), borderSide: BorderSide(color: c.line, width: 2)),
      focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(VibinRadius.pill),
          borderSide: const BorderSide(color: VibinPalette.focus, width: 2)),
      errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(VibinRadius.pill),
          borderSide: const BorderSide(color: VibinPalette.coral, width: 2)),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: c.text,
      contentTextStyle: VibinType.ui(14, color: c.bg, weight: FontWeight.w700),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(VibinRadius.small)),
    ),
  );
}

extension VibinThemeX on BuildContext {
  VibinColors get vc => Theme.of(this).extension<VibinColors>()!;
  bool get isDark => Theme.of(this).brightness == Brightness.dark;
}
