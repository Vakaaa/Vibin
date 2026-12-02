// 3D-слой Vibin: наклон за пальцем/гироскопом, блик, пластилиновые объекты.
// Это «физический» слой — всё плавно, 60 к/с.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:sensors_plus/sensors_plus.dart';

import '../theme/vibin_theme.dart';

/// Наклон, передаваемый вниз по дереву (для параллакса слоёв).
class TiltValue extends InheritedWidget {
  final double rx; // градусы вокруг X
  final double ry; // градусы вокруг Y
  const TiltValue({super.key, required this.rx, required this.ry, required super.child});

  static TiltValue? of(BuildContext c) => c.dependOnInheritedWidgetOfExactType<TiltValue>();

  @override
  bool updateShouldNotify(TiltValue old) => old.rx != rx || old.ry != ry;
}

/// Карточка, которая наклоняется за пальцем (и, если [gyro]=true, за наклоном телефона).
/// Даёт перспективу, бегущий блик и тень, смещающуюся против наклона.
class TiltCard extends StatefulWidget {
  final Widget child;
  final double maxTilt; // градусы
  final BorderRadius borderRadius;
  final bool gyro;
  final bool glare;
  final VoidCallback? onTap;
  const TiltCard({
    super.key,
    required this.child,
    this.maxTilt = 8,
    this.borderRadius = const BorderRadius.all(Radius.circular(VibinRadius.card)),
    this.gyro = false,
    this.glare = true,
    this.onTap,
  });

  @override
  State<TiltCard> createState() => _TiltCardState();
}

class _TiltCardState extends State<TiltCard> {
  double _rx = 0, _ry = 0;
  double _gx = 0, _gy = 0;
  bool _pressed = false;
  StreamSubscription<GyroscopeEvent>? _sub;
  final Stopwatch _since = Stopwatch()..start();

  @override
  void initState() {
    super.initState();
    if (widget.gyro) {
      _sub = gyroscopeEventStream(samplingPeriod: SensorInterval.gameInterval).listen((e) {
        if (!mounted) return;
        // Интегрируем угловую скорость с затуханием — мягкий «плавающий» наклон.
        // Поля обновляем на каждом событии, а перестраиваемся не чаще ~60 Гц
        // и только при заметном изменении (иначе дёргается/мерцает).
        final nx = (_gx * 0.92 + e.x * 1.4).clamp(-widget.maxTilt, widget.maxTilt);
        final ny = (_gy * 0.92 + e.y * 1.4).clamp(-widget.maxTilt, widget.maxTilt);
        final changed = (nx - _gx).abs() > 0.05 || (ny - _gy).abs() > 0.05;
        _gx = nx;
        _gy = ny;
        if (changed && _since.elapsedMilliseconds >= 16) {
          _since.reset();
          setState(() {});
        }
      });
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  void _move(Offset local, Size size) {
    final x = (local.dx / size.width - 0.5).clamp(-0.5, 0.5);
    final y = (local.dy / size.height - 0.5).clamp(-0.5, 0.5);
    setState(() {
      _ry = x * 2 * widget.maxTilt;
      _rx = -y * 2 * widget.maxTilt;
    });
  }

  void _reset() => setState(() {
        _rx = 0;
        _ry = 0;
        _pressed = false;
      });

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.of(context).disableAnimations;
    final rx = reduce ? 0.0 : _rx + _gx;
    final ry = reduce ? 0.0 : _ry + _gy;
    return LayoutBuilder(builder: (context, box) {
      final size = Size(box.maxWidth.isFinite ? box.maxWidth : 300, box.maxHeight.isFinite ? box.maxHeight : 300);
      // Listener, а не pan-жест: наклон «подглядывает» за пальцем, не участвуя в арене жестов,
      // поэтому прокрутка списков и свайп между вкладками всегда работают.
      return Listener(
        onPointerDown: (e) => setState(() {
          _pressed = true;
          _move(e.localPosition, size);
        }),
        onPointerMove: (e) => _move(e.localPosition, size),
        onPointerUp: (_) => _reset(),
        onPointerCancel: (_) => _reset(),
        child: GestureDetector(
        onTap: widget.onTap,
        child: TweenAnimationBuilder<Offset>(
          tween: Tween(end: Offset(rx, ry)),
          duration: VibinMotion.tilt,
          curve: VibinMotion.easeOut,
          builder: (context, v, child) {
            final m = Matrix4.identity()
              ..setEntry(3, 2, 0.0011)
              ..rotateX(v.dx * math.pi / 180)
              ..rotateY(v.dy * math.pi / 180);
            final scale = _pressed ? 0.985 : 1.0;
            return Transform(
              alignment: Alignment.center,
              transform: m..scale(scale, scale, 1),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: widget.borderRadius,
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.35),
                      blurRadius: 24,
                      offset: Offset(-v.dy * 1.4, 12 + v.dx * 1.4),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: widget.borderRadius,
                  child: Stack(children: [
                    TiltValue(rx: v.dx, ry: v.dy, child: child!),
                    if (widget.glare)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: RadialGradient(
                                center: Alignment(v.dy / widget.maxTilt, -v.dx / widget.maxTilt),
                                radius: 0.9,
                                colors: [Colors.white.withValues(alpha: 0.28), Colors.white.withValues(alpha: 0)],
                              ),
                            ),
                          ),
                        ),
                      ),
                  ]),
                ),
              ),
            );
          },
          child: widget.child,
        ),
        ),
      );
    });
  }
}

/// Слой внутри TiltCard, сдвигающийся с параллаксом (depth: 0..1).
class DepthLayer extends StatelessWidget {
  final double depth;
  final Widget child;
  const DepthLayer({super.key, required this.depth, required this.child});

  @override
  Widget build(BuildContext context) {
    final t = TiltValue.of(context);
    if (t == null) return child;
    return Transform.translate(offset: Offset(t.ry * depth * 1.2, -t.rx * depth * 1.2), child: child);
  }
}

/// Пластилиновая звёздочка с объёмом: стопка тёмных копий (выдавливание) + лицевая с градиентом.
class ClayAsterisk extends StatefulWidget {
  final double size;
  final Color color;
  final bool float;
  const ClayAsterisk({super.key, this.size = 150, this.color = VibinPalette.butter, this.float = true});

  @override
  State<ClayAsterisk> createState() => _ClayAsteriskState();
}

class _ClayAsteriskState extends State<ClayAsterisk> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(seconds: 7))..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.of(context).disableAnimations || !widget.float;
    // Звёздочка рисуется ОДИН раз (вместе с размытой тенью) и кэшируется слоем;
    // покачивание — только трансформация готового слоя, без перерисовки каждый кадр.
    final painted = RepaintBoundary(
      child: CustomPaint(size: Size.square(widget.size), painter: _ClayPainter(widget.color, 0)),
    );
    Widget frame(double t) => Transform.translate(
          offset: Offset(0, -6 * math.sin(t * math.pi)),
          child: Transform(
            alignment: Alignment.center,
            transform: Matrix4.identity()
              ..setEntry(3, 2, 0.0012)
              ..rotateY((t - 0.5) * 0.22)
              ..rotateZ(0.2),
            child: painted,
          ),
        );
    if (reduce) return frame(0.5);
    return AnimatedBuilder(
      animation: _c,
      builder: (_, __) => frame(Curves.easeInOut.transform(_c.value)),
    );
  }
}

class _ClayPainter extends CustomPainter {
  final Color color;
  final double ry;
  _ClayPainter(this.color, this.ry);

  Path _shape(Size s) {
    final c = s.center(Offset.zero);
    final w = s.width * 0.22, h = s.width * 0.48;
    final p = Path();
    for (var i = 0; i < 6; i++) {
      final m = Matrix4.identity()
        ..translate(c.dx, c.dy)
        ..rotateZ(i * math.pi / 3)
        ..translate(-c.dx, -c.dy);
      final petal = Path()
        ..addRRect(RRect.fromRectAndRadius(
            Rect.fromLTWH(c.dx - w / 2, c.dy - h, w, h), Radius.circular(w / 2)));
      p.addPath(petal.transform(m.storage), Offset.zero);
    }
    p.addOval(Rect.fromCircle(center: c, radius: s.width * 0.15));
    return p;
  }

  @override
  void paint(Canvas canvas, Size s) {
    final shape = _shape(s);
    // Тень на «полу».
    canvas.drawPath(
        shape.shift(Offset(10 - ry * 40, 16)),
        Paint()
          ..color = Colors.black.withValues(alpha: 0.28)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10));
    // Выдавливание: 6 слоёв всё темнее.
    final hsl = HSLColor.fromColor(color);
    for (var i = 6; i >= 1; i--) {
      final dark = hsl.withLightness((hsl.lightness - 0.05 * i).clamp(0.0, 1.0)).toColor();
      canvas.drawPath(shape.shift(Offset(1.2 * i - ry * 10, 1.4 * i)), Paint()..color = dark);
    }
    // Лицевая сторона.
    final rect = Offset.zero & s;
    canvas.drawPath(
        shape,
        Paint()
          ..shader = RadialGradient(
            center: const Alignment(-0.35, -0.45),
            radius: 0.95,
            colors: [
              hsl.withLightness((hsl.lightness + 0.15).clamp(0.0, 1.0)).toColor(),
              color,
              hsl.withLightness((hsl.lightness - 0.12).clamp(0.0, 1.0)).toColor(),
            ],
            stops: const [0, 0.5, 1],
          ).createShader(rect));
    // Блик.
    canvas.drawOval(
        Rect.fromCenter(center: Offset(s.width * 0.43, s.height * 0.2), width: s.width * 0.08, height: s.width * 0.16),
        Paint()..color = Colors.white.withValues(alpha: 0.5));
  }

  @override
  bool shouldRepaint(_ClayPainter old) => old.ry != ry || old.color != color;
}
