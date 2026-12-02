// 3D-слой Vibin: наклон за пальцем/гироскопом, блик, пластилиновые объекты.
// Это «физический» слой — всё плавно, 60 к/с.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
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

/// Наклон телефона относительно того, как его сейчас держат (градусы: x — вперёд/назад, y — влево/вправо).
/// Один акселерометр на всё приложение: карточки подписываются, пока видны.
/// «Нулевая» поза плавно подстраивается (~2 с), поэтому эффект работает и лёжа, и стоя,
/// а не только при вращении — в отличие от сырого гироскопа, который возвращается в ноль.
class DeviceTilt {
  DeviceTilt._();
  static final ValueNotifier<Offset> value = ValueNotifier(Offset.zero);
  static StreamSubscription<AccelerometerEvent>? _sub;
  static int _users = 0;
  static double _p = 0, _r = 0;
  static double? _bp, _br;

  static void acquire() {
    if (_users++ > 0) return;
    try {
      _sub = accelerometerEventStream(samplingPeriod: SensorInterval.gameInterval).listen(_on, onError: (_) {});
    } catch (_) {
      // Нет датчика (симулятор) — просто без наклона.
    }
  }

  static void release() {
    if (--_users > 0) return;
    _users = 0;
    _sub?.cancel();
    _sub = null;
    _bp = _br = null;
    value.value = Offset.zero;
  }

  static void _on(AccelerometerEvent e) {
    final n = math.sqrt(e.x * e.x + e.y * e.y + e.z * e.z);
    if (n < 1) return;
    const deg = 180 / math.pi;
    final pitch = math.atan2(e.y, e.z) * deg;
    final roll = math.asin((e.x / n).clamp(-1.0, 1.0)) * deg;
    // Сглаживание дрожи руки.
    _p = _bp == null ? pitch : _p + (pitch - _p) * 0.25;
    _r = _br == null ? roll : _r + (roll - _r) * 0.25;
    _bp ??= _p;
    _br ??= _r;
    // Медленно «забываем» позу — наклон считается от неё.
    _bp = _bp! + (_p - _bp!) * 0.008;
    _br = _br! + (_r - _br!) * 0.008;
    final next = Offset((_p - _bp!).clamp(-25.0, 25.0), (_r - _br!).clamp(-25.0, 25.0));
    if ((next - value.value).distance > 0.1) value.value = next;
  }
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
    this.gyro = true,
    this.glare = true,
    this.onTap,
  });

  @override
  State<TiltCard> createState() => _TiltCardState();
}

class _TiltCardState extends State<TiltCard> {
  double _rx = 0, _ry = 0;
  bool _pressed = false;
  bool _listening = false;
  ValueListenable<bool>? _visible;

  // Наклон телефона даёт до 70% от максимального угла пальца — фон «живой», но не качается.
  double get _gx => (DeviceTilt.value.value.dx * 0.5).clamp(-widget.maxTilt * 0.7, widget.maxTilt * 0.7);
  double get _gy => (-DeviceTilt.value.value.dy * 0.5).clamp(-widget.maxTilt * 0.7, widget.maxTilt * 0.7);

  void _onTilt() {
    if (mounted) setState(() {});
  }

  // Слушаем датчик, только пока карточка видна (вкладка активна, экран не перекрыт).
  void _sync() {
    final want = widget.gyro && (_visible?.value ?? true) && !MediaQuery.of(context).disableAnimations;
    if (want == _listening) return;
    _listening = want;
    if (want) {
      DeviceTilt.acquire();
      DeviceTilt.value.addListener(_onTilt);
    } else {
      DeviceTilt.value.removeListener(_onTilt);
      DeviceTilt.release();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final v = TickerMode.getNotifier(context);
    if (!identical(v, _visible)) {
      _visible?.removeListener(_sync);
      _visible = v..addListener(_sync);
    }
    _sync();
  }

  @override
  void didUpdateWidget(covariant TiltCard old) {
    super.didUpdateWidget(old);
    if (old.gyro != widget.gyro) _sync();
  }

  @override
  void dispose() {
    _visible?.removeListener(_sync);
    if (_listening) {
      DeviceTilt.value.removeListener(_onTilt);
      DeviceTilt.release();
    }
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
    final rx = reduce ? 0.0 : _rx + (_listening ? _gx : 0.0);
    final ry = reduce ? 0.0 : _ry + (_listening ? _gy : 0.0);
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
                  // passthrough: содержимое получает размеры карточки, а не сжимается до текста
                  // (иначе справа оставалась пустая полоса — см. плитку «Совпадение»).
                  child: Stack(fit: StackFit.passthrough, children: [
                    TiltValue(rx: v.dx, ry: v.dy, child: child!),
                    // Блик только под пальцем (как в дизайне): в покое карточка матовая.
                    if (widget.glare)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: AnimatedOpacity(
                          opacity: _pressed ? 1 : 0,
                          duration: Duration(milliseconds: _pressed ? 120 : 320),
                          curve: VibinMotion.easeOut,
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
