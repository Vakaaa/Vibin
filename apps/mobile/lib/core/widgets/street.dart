// Стрит-кит Vibin во Flutter: бумага, зерно, рваные края, скотч, растр,
// «кипящие» маркерные линии, стикеры с пружинным появлением.
// Рисованный слой работает строго на 12 к/с (VibinMotion.paperFrame).

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/vibin_theme.dart';

/// Тикер 12 к/с для «рисованного» слоя. Возвращает номер кадра.
class PaperTicker extends StatefulWidget {
  final int frames;
  final Widget Function(BuildContext, int frame) builder;
  const PaperTicker({super.key, required this.frames, required this.builder});

  @override
  State<PaperTicker> createState() => _PaperTickerState();
}

class _PaperTickerState extends State<PaperTicker> {
  Timer? _t;
  int _f = 0;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(VibinMotion.paperFrame, (_) {
      if (!mounted) return;
      if (MediaQuery.of(context).disableAnimations) return;
      setState(() => _f = (_f + 1) % widget.frames);
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _f);
}

/// Газетная бумага с текстурой волокон.
class Newsprint extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final BorderRadius? radius;
  const Newsprint({super.key, required this.child, this.padding = const EdgeInsets.all(14), this.radius});

  @override
  Widget build(BuildContext context) => Container(
        padding: padding,
        decoration: BoxDecoration(
          color: VibinPalette.newsprint,
          borderRadius: radius,
          image: const DecorationImage(
            image: AssetImage('assets/textures/paper.png'),
            repeat: ImageRepeat.repeat,
            scale: 2,
          ),
        ),
        child: DefaultTextStyle.merge(style: const TextStyle(color: VibinPalette.newsInk), child: child),
      );
}

/// Зерно поверх экрана: тайл текстуры сдвигается рывками 12 к/с.
/// Сдвигаем выравнивание тайла, а не сам слой — по краям не остаётся пустых полос
/// (раньше они мерцали). Отдельный RepaintBoundary, чтобы не перерисовывать экран.
class GrainOverlay extends StatelessWidget {
  final double opacity;

  /// Живое зерно (12 к/с) — только на отдельных экранах. По умолчанию статичное:
  /// полноэкранная перерисовка 12 раз в секунду заметно снижает FPS.
  final bool animated;
  const GrainOverlay({super.key, this.opacity = 0.06, this.animated = false});

  static const _align = [Alignment(-1, -1), Alignment(0.37, -0.81), Alignment(-0.58, 0.44), Alignment(0.82, 0.13)];

  // scale = плотность пикселей экрана: одна крупинка = один физический пиксель.
  // При scale 1 крупинка занимала 3×3 пикселя и картинка «рябила».
  Widget _layer(int f, double dpr) => DecoratedBox(
        decoration: BoxDecoration(
          image: DecorationImage(
            image: const AssetImage('assets/textures/grain.png'),
            repeat: ImageRepeat.repeat,
            scale: dpr,
            alignment: _align[f],
            opacity: opacity,
            filterQuality: FilterQuality.none,
          ),
        ),
        child: const SizedBox.expand(),
      );

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: RepaintBoundary(
          child: Builder(builder: (context) {
            final dpr = MediaQuery.devicePixelRatioOf(context);
            return animated ? PaperTicker(frames: 4, builder: (_, f) => _layer(f, dpr)) : _layer(0, dpr);
          }),
        ),
      );
}

/// Рваный край бумаги.
class TornClipper extends CustomClipper<Path> {
  final int seed;
  final double jag;
  const TornClipper({this.seed = 1, this.jag = 4});

  @override
  Path getClip(Size s) {
    final r = math.Random(seed);
    final p = Path()..moveTo(0, r.nextDouble() * jag);
    const n = 14;
    for (var i = 1; i <= n; i++) {
      p.lineTo(s.width * i / n, r.nextDouble() * jag);
    }
    for (var i = 1; i <= n; i++) {
      p.lineTo(s.width - r.nextDouble() * jag / 2, s.height * i / n);
    }
    for (var i = n - 1; i >= 0; i--) {
      p.lineTo(s.width * i / n, s.height - r.nextDouble() * jag);
    }
    for (var i = n - 1; i > 0; i--) {
      p.lineTo(r.nextDouble() * jag / 2, s.height * i / n);
    }
    return p..close();
  }

  @override
  bool shouldReclip(TornClipper old) => old.seed != seed || old.jag != jag;
}

/// Газетная вырезка: бумага + рваный край + (опционально) скотч.
class Clipping extends StatelessWidget {
  final Widget child;
  final int seed;
  final bool tape;
  final double rotation; // в градусах
  final EdgeInsetsGeometry padding;
  const Clipping({
    super.key,
    required this.child,
    this.seed = 1,
    this.tape = true,
    this.rotation = -2,
    this.padding = const EdgeInsets.fromLTRB(16, 14, 16, 16),
  });

  @override
  Widget build(BuildContext context) => Transform.rotate(
        angle: rotation * math.pi / 180,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(boxShadow: [
                BoxShadow(color: Colors.black.withValues(alpha: 0.28), blurRadius: 14, offset: const Offset(0, 6)),
              ]),
              child: ClipPath(clipper: TornClipper(seed: seed), child: Newsprint(padding: padding, child: child)),
            ),
            if (tape) const Positioned(top: -9, left: 22, child: Tape(angle: -7)),
          ],
        ),
      );
}

/// Полоска скотча.
class Tape extends StatelessWidget {
  final double angle;
  final double width;
  const Tape({super.key, this.angle = -6, this.width = 62});

  @override
  Widget build(BuildContext context) => Transform.rotate(
        angle: angle * math.pi / 180,
        child: Container(
          width: width,
          height: 20,
          decoration: BoxDecoration(
            color: const Color(0x9EF0EBD2),
            boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.3), blurRadius: 2, offset: const Offset(0, 1))],
          ),
        ),
      );
}

/// Растровые точки (halftone).
class Halftone extends CustomPainter {
  final Color color;
  final double step;
  const Halftone(this.color, {this.step = 7});

  @override
  void paint(Canvas c, Size s) {
    final p = Paint()..color = color;
    for (double y = step / 2; y < s.height; y += step) {
      for (double x = step / 2; x < s.width; x += step) {
        c.drawCircle(Offset(x, y), 1.3, p);
      }
    }
  }

  @override
  bool shouldRepaint(Halftone old) => old.color != color;
}

/// Маркерная линия, которая «кипит»: 3 варианта контура, 12 к/с.
/// [pathFor] получает номер варианта 0..2 и размер, возвращает путь.
class BoilingStroke extends StatelessWidget {
  final Path Function(int variant, Size size) pathFor;
  final Color color;
  final double width;
  final Size size;
  const BoilingStroke({super.key, required this.pathFor, required this.color, required this.size, this.width = 3});

  @override
  Widget build(BuildContext context) => PaperTicker(
        frames: 3,
        builder: (_, f) => CustomPaint(size: size, painter: _StrokePainter(pathFor(f, size), color, width)),
      );
}

class _StrokePainter extends CustomPainter {
  final Path path;
  final Color color;
  final double width;
  _StrokePainter(this.path, this.color, this.width);

  @override
  void paint(Canvas c, Size s) => c.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round);

  @override
  bool shouldRepaint(_StrokePainter old) => old.path != path || old.color != color;
}

/// Готовые рисованные формы для BoilingStroke.
class Scribbles {
  /// Обводка-овал от руки (например, вокруг числа).
  static Path ellipse(int v, Size s) {
    final r = math.Random(10 + v);
    final p = Path();
    const n = 28;
    for (var i = 0; i <= n + 3; i++) {
      final t = 2 * math.pi * i / n - 0.4;
      final k = 1 + (r.nextDouble() - 0.5) * 0.1 + 0.04 * i / n;
      final pt = Offset(s.width / 2 + s.width / 2 * 0.95 * k * math.cos(t), s.height / 2 + s.height / 2 * 0.9 * k * math.sin(t));
      i == 0 ? p.moveTo(pt.dx, pt.dy) : p.lineTo(pt.dx, pt.dy);
    }
    return p;
  }

  /// Волнистое подчёркивание.
  static Path underline(int v, Size s) {
    final r = math.Random(20 + v);
    final p = Path()..moveTo(2, s.height / 2);
    for (double x = 2; x < s.width; x += 24) {
      p.relativeQuadraticBezierTo(12, -s.height / 2 + r.nextDouble() * 2, 24, (r.nextDouble() - 0.5) * 3);
    }
    return p;
  }

  /// Стрелка от руки (из правого верхнего в левый нижний угол).
  static Path arrow(int v, Size s) {
    final j = (v - 1) * 1.2;
    return Path()
      ..moveTo(s.width - 4, 6 + j)
      ..cubicTo(s.width * 0.6, 4 - j, s.width * 0.25, s.height * 0.35, s.width * 0.2 + j, s.height - 6)
      ..moveTo(4, s.height * 0.65 + j)
      ..lineTo(s.width * 0.2 + j, s.height - 4)
      ..lineTo(s.width * 0.42, s.height * 0.72 - j);
  }
}

/// Стикер/вырезка, которая один раз «вклеивается» при открытии экрана:
/// пружина с перелётом (физический слой — плавно).
class StickerIn extends StatelessWidget {
  final Widget child;
  final double rotation; // градусы
  final Duration delay;
  const StickerIn({super.key, required this.child, this.rotation = 0, this.delay = Duration.zero});

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.of(context).disableAnimations;
    final target = rotation * math.pi / 180;
    if (reduce) return Transform.rotate(angle: target, child: child);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: VibinMotion.enter + delay,
      curve: Interval(
        delay.inMilliseconds / (VibinMotion.enter + delay).inMilliseconds,
        1,
        curve: VibinMotion.spring,
      ),
      builder: (_, t, c) => Opacity(
        opacity: t.clamp(0.0, 1.0),
        child: Transform.translate(
          offset: Offset(0, -14 * (1 - t)),
          child: Transform.rotate(
            angle: target - (9 * math.pi / 180) * (1 - t),
            child: Transform.scale(scale: 1.12 - 0.12 * t, child: c),
          ),
        ),
      ),
      child: child,
    );
  }
}

/// Пометка маркером (Caveat).
class HandNote extends StatelessWidget {
  final String text;
  final double size;
  final double rotation;
  final Color? color;
  final int? maxLines;
  const HandNote(this.text, {super.key, this.size = 22, this.rotation = -4, this.color, this.maxLines});

  @override
  Widget build(BuildContext context) => Transform.rotate(
        angle: rotation * math.pi / 180,
        child: Text(text,
            maxLines: maxLines,
            overflow: maxLines == null ? null : TextOverflow.ellipsis,
            style: VibinType.hand(size, color: color ?? context.vc.signalText)),
      );
}
