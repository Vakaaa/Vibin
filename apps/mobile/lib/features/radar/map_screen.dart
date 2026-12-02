import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import '../../core/location/location_service.dart';
import '../../core/theme/vibin_theme.dart';
import '../../core/widgets/common.dart';
import 'map_style.dart';
import 'radar_controller.dart';

/// 3D-карта вокруг тебя: только СВОЯ точка и круг радиуса поиска.
/// Других людей на карте нет — API не отдаёт их координаты (и это правильно).
/// Статичный 2.5D-вид: фиксированный наклон и поворот, как изометрия.
/// Камера всегда смотрит на тебя; можно только приближать/отдалять — и масштаб
/// считается от центра экрана (свой жест), поэтому пин никогда не отрывается от зоны.
class MapScreen extends ConsumerStatefulWidget {
  const MapScreen({super.key});

  @override
  ConsumerState<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends ConsumerState<MapScreen> {
  LatLng? _me;
  String? _error;
  MapLibreMapController? _map;
  bool _styleReady = false;
  int? _drawnRadius;

  // Масштаб ведём сами: щипок нативной карты зумит к точке между пальцами и уводит центр.
  double _zoomStart = 16;
  DateTime _lastZoom = DateTime(0);

  static const _pitch = 50.0;
  static const _bearing = 45.0; // улицы «ромбом» — изометрический вид

  @override
  void initState() {
    super.initState();
    _locate();
  }

  Future<void> _locate() async {
    setState(() => _error = null);
    final perm = await LocationService.check(request: true);
    if (!mounted) return;
    if (perm != GeoPermission.granted) {
      setState(() => _error = perm == GeoPermission.serviceOff
          ? 'Включи геолокацию на телефоне'
          : 'Нужен доступ к геопозиции, чтобы показать карту');
      return;
    }
    try {
      final p = await LocationService.current();
      if (mounted) setState(() => _me = LatLng(p.latitude, p.longitude));
    } catch (_) {
      if (mounted) setState(() => _error = 'Не удалось получить геопозицию');
    }
  }

  static double _zoomFor(int radius) => radius >= 1000 ? 14.6 : (radius >= 300 ? 15.6 : 16.8);

  static String _hex(Color c) => '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

  /// Круг радиуса как полигон — лежит на земле и правильно наклоняется вместе с картой.
  static Map<String, dynamic> _circle(LatLng c, double meters) {
    const n = 72;
    final latR = meters / 111320.0;
    final lngR = meters / (111320.0 * math.cos(c.latitude * math.pi / 180));
    final ring = [
      for (var i = 0; i <= n; i++)
        [c.longitude + lngR * math.cos(2 * math.pi * i / n), c.latitude + latR * math.sin(2 * math.pi * i / n)],
    ];
    return {
      'type': 'FeatureCollection',
      'features': [
        {
          'type': 'Feature',
          'properties': <String, dynamic>{},
          'geometry': {
            'type': 'Polygon',
            'coordinates': [ring],
          },
        },
      ],
    };
  }

  Future<void> _drawRadius() async {
    final map = _map, me = _me;
    if (map == null || me == null || !_styleReady || !mounted) return;
    final radius = ref.read(radarProvider).radiusMeters;
    final dark = context.isDark;
    final color = _hex(context.vc.signal);
    final data = _circle(me, radius.toDouble());
    if (_drawnRadius == null) {
      await map.addGeoJsonSource('vibin-radius', data);
      // Под зданиями: дома «встают» поверх зоны — видно объём.
      await map.addFillLayer('vibin-radius', 'vibin-radius-fill',
          FillLayerProperties(fillColor: color, fillOpacity: dark ? 0.16 : 0.2), belowLayerId: 'buildings-3d');
      await map.addLineLayer('vibin-radius', 'vibin-radius-line',
          LineLayerProperties(lineColor: color, lineWidth: 3, lineDasharray: [2, 1.5]), belowLayerId: 'buildings-3d');
    } else if (_drawnRadius != radius) {
      await map.setGeoJsonSource('vibin-radius', data);
      map.animateCamera(CameraUpdate.newCameraPosition(
          CameraPosition(target: me, zoom: _zoomFor(radius), tilt: _pitch, bearing: _bearing)));
    }
    _drawnRadius = radius;
  }

  /// Наклон и поворот задаём явно: на iOS плагин игнорирует tilt/bearing из initialCameraPosition,
  /// а при выключенных жестах наклона карта оставалась видом сверху.
  Future<void> _applyCamera() async {
    final map = _map, me = _me;
    if (map == null || me == null) return;
    final cam = CameraPosition(target: me, zoom: _zoom, tilt: _pitch, bearing: _bearing);
    await map.moveCamera(CameraUpdate.newCameraPosition(cam));
    // Повтор после первого кадра стиля — на некоторых версиях первый вызов съедается загрузкой.
    await Future<void>.delayed(const Duration(milliseconds: 250));
    if (mounted) await map.moveCamera(CameraUpdate.newCameraPosition(cam));
  }

  double get _zoom => _map?.cameraPosition?.zoom ?? _zoomFor(ref.read(radarProvider).radiusMeters);

  void _scaleStart(ScaleStartDetails _) => _zoomStart = _zoom;

  void _scaleUpdate(ScaleUpdateDetails d) {
    final map = _map;
    if (map == null || d.pointerCount < 2) return;
    final now = DateTime.now();
    if (now.difference(_lastZoom).inMilliseconds < 16) return;
    _lastZoom = now;
    final z = (_zoomStart + math.log(d.scale) / math.ln2).clamp(13.0, 18.5);
    map.moveCamera(CameraUpdate.newCameraPosition(CameraPosition(target: _me!, zoom: z, tilt: _pitch, bearing: _bearing)));
  }

  void _doubleTap() => _map?.animateCamera(CameraUpdate.newCameraPosition(
      CameraPosition(target: _me!, zoom: (_zoom + 1).clamp(13.0, 18.5), tilt: _pitch, bearing: _bearing)));

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    final radar = ref.watch(radarProvider);
    final radius = radar.radiusMeters.toDouble();
    final count = radar.matchingUsersCount;
    final dark = context.isDark;
    // Радиус сменили на главной / переключили тему — перерисуем зону.
    if (_styleReady && (_drawnRadius != radar.radiusMeters)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _drawRadius());
    }

    return Scaffold(
      backgroundColor: vc.bg,
      body: Stack(fit: StackFit.expand, children: [
        if (_me != null)
          MapLibreMap(
              // Ключ по теме: при смене темы карта пересоздаётся со своим стилем.
              key: ValueKey(dark),
              styleString: vibinMapStyle(dark: dark),
              initialCameraPosition: CameraPosition(
                target: _me!,
                zoom: _zoomFor(radar.radiusMeters),
                tilt: _pitch,
                bearing: _bearing,
              ),
              onMapCreated: (c) {
                _map = c;
                _styleReady = false;
                _drawnRadius = null;
              },
              onStyleLoadedCallback: () {
                _styleReady = true;
                _applyCamera();
                _drawRadius();
              },
              trackCameraPosition: true,
              compassEnabled: false,
              // Все нативные жесты выключены — вид статичный, масштаб ведёт слой ниже.
              scrollGesturesEnabled: false,
              rotateGesturesEnabled: false,
              tiltGesturesEnabled: false,
              zoomGesturesEnabled: false,
              doubleClickZoomEnabled: false,
              minMaxZoomPreference: const MinMaxZoomPreference(13, 18.5),
              attributionButtonPosition: AttributionButtonPosition.topRight,
            )
        else
          Center(
            child: _error == null
                ? const CircularProgressIndicator()
                : Padding(
                    padding: const EdgeInsets.all(VibinSpace.xl),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(_error!, textAlign: TextAlign.center, style: VibinType.ui(15, color: vc.text)),
                      const SizedBox(height: VibinSpace.m),
                      VibinButton('Повторить', onPressed: _locate, expand: false, kind: VibinButtonKind.outline),
                    ]),
                  ),
          ),
        // Щипок и двойной тап → масштаб от центра.
        if (_me != null)
          GestureDetector(
            behavior: HitTestBehavior.translucent,
            onScaleStart: _scaleStart,
            onScaleUpdate: _scaleUpdate,
            onDoubleTap: _doubleTap,
          ),
        // Камера всегда нацелена на тебя, а цель камеры — центр экрана: пин просто по центру.
        if (_me != null)
          IgnorePointer(
            child: Center(child: RepaintBoundary(child: _MePin(color: vc.signal))),
          ),
        // StackFit.expand даёт жёсткие ограничения — прижимаем шапку к верху.
        SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: Padding(
            padding: const EdgeInsets.fromLTRB(VibinSpace.m, VibinSpace.s, VibinSpace.m, 0),
            child: Row(children: [
              Container(
                decoration: BoxDecoration(color: vc.bg, shape: BoxShape.circle),
                child: RoundIconButton(
                  icon: Icons.arrow_back_rounded,
                  label: 'Назад',
                  onTap: () => context.canPop() ? context.pop() : context.go('/radar'),
                ),
              ),
              const SizedBox(width: VibinSpace.s),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text.rich(TextSpan(children: [
                    TextSpan(text: 'Карта', style: VibinType.display(VibinScale.h3, color: vc.text)),
                    TextSpan(text: '.', style: VibinType.display(VibinScale.h3, color: vc.signal)),
                  ])),
                ),
              ),
            ]),
          ),
          ),
        ),
        Positioned(
          left: VibinSpace.m,
          right: VibinSpace.m,
          bottom: VibinSpace.xl,
          child: SafeArea(
            top: false,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: VibinSpace.s, vertical: VibinSpace.xs),
                decoration: BoxDecoration(
                  color: vc.bg.withValues(alpha: 0.92),
                  borderRadius: BorderRadius.circular(VibinRadius.pill),
                  border: Border.all(color: vc.line, width: 2),
                ),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.lock_outline_rounded, size: 14, color: vc.text),
                  const SizedBox(width: VibinSpace.xs),
                  Flexible(
                    child: Text('Показываем зону, а не точку',
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.ui(12, color: vc.text, weight: FontWeight.w700)),
                  ),
                ]),
              ),
              const SizedBox(height: VibinSpace.s),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(VibinSpace.m),
                decoration: BoxDecoration(color: VibinPalette.lavender, borderRadius: BorderRadius.circular(VibinRadius.card)),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(radar.active ? '$count своих в радиусе' : 'Радар на паузе',
                          style: VibinType.display(VibinScale.h5, color: vc.onPastel, weight: FontWeight.w700)),
                      const SizedBox(height: VibinSpace.xxs),
                      Text(
                          radar.active
                              ? 'радиус ${radius >= 1000 ? '1 км' : '${radius.toInt()} м'} · точное место других не показываем'
                              : 'включи радар на главной',
                          style: VibinType.ui(12, color: vc.onPastel, weight: FontWeight.w700)),
                      const SizedBox(height: VibinSpace.xxs),
                      Text('карта © OpenStreetMap · OpenFreeMap',
                          style: VibinType.ui(VibinScale.micro, color: vc.onPastel.withValues(alpha: 0.6))),
                    ]),
                  ),
                ]),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}

/// Своя точка с медленными кольцами-пингами (физический слой — плавно).
/// Свой контроллер и свой слой: на кадр перерисовываются только два кольца (CustomPainter),
/// точка «ты» и карта под ней не трогаются.
class _MePin extends StatefulWidget {
  final Color color;
  const _MePin({required this.color});

  @override
  State<_MePin> createState() => _MePinState();
}

class _MePinState extends State<_MePin> with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 2800));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.of(context).disableAnimations) {
      _pulse
        ..stop()
        ..value = 0;
    } else if (!_pulse.isAnimating) {
      _pulse.repeat();
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    return Stack(alignment: Alignment.center, children: [
      RepaintBoundary(
        child: CustomPaint(size: const Size.square(180), painter: _PulsePainter(_pulse, widget.color)),
      ),
      Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          color: widget.color,
          shape: BoxShape.circle,
          boxShadow: [BoxShadow(color: vc.bg, spreadRadius: 4)],
        ),
        alignment: Alignment.center,
        child: Text('ты', style: VibinType.display(VibinScale.h6, color: vc.onPastel)),
      ),
    ]);
  }
}

/// Два расходящихся кольца. Прозрачность — через цвет обводки, Paint переиспользуется.
class _PulsePainter extends CustomPainter {
  final Animation<double> t;
  final Color color;
  _PulsePainter(this.t, this.color) : super(repaint: t);

  final Paint _ring = Paint()..style = PaintingStyle.stroke;

  @override
  void paint(Canvas canvas, Size s) {
    final c = s.center(Offset.zero);
    // Как Container 180×180 с Border.all(2.5), отмасштабированный Transform.scale.
    final r0 = s.width / 2 - 1.25;
    for (final phase in const [0.0, 0.5]) {
      final v = (t.value + phase) % 1.0;
      final k = 0.3 + 0.7 * v;
      _ring
        ..strokeWidth = 2.5 * k
        ..color = color.withValues(alpha: (1 - v).clamp(0.0, 1.0) * 0.9);
      canvas.drawCircle(c, r0 * k, _ring);
    }
  }

  @override
  bool shouldRepaint(_PulsePainter old) => old.t != t || old.color != color;
}
