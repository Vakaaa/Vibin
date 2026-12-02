import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import '../../core/location/location_service.dart';
import '../../core/theme/vibin_theme.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/depth.dart';
import 'map_style.dart';
import 'radar_controller.dart';

/// 3D-карта вокруг тебя: только СВОЯ точка и круг радиуса поиска.
/// Других людей на карте нет — API не отдаёт их координаты (и это правильно).
/// Камера всегда смотрит на тебя: можно вращать, наклонять и приближать, но не уезжать.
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

  // Наклон телефона слегка поворачивает камеру (если не трогают пальцем).
  CameraPosition? _base;
  bool _touching = false;
  DateTime _lastTouch = DateTime(0);
  DateTime _lastGyro = DateTime(0);
  bool _tiltOn = false;

  static const _pitch = 55.0;
  static const _bearing = -18.0;

  @override
  void initState() {
    super.initState();
    _locate();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final want = !MediaQuery.of(context).disableAnimations;
    if (want && !_tiltOn) {
      _tiltOn = true;
      DeviceTilt.acquire();
      DeviceTilt.value.addListener(_onTilt);
    }
  }

  @override
  void dispose() {
    if (_tiltOn) {
      DeviceTilt.value.removeListener(_onTilt);
      DeviceTilt.release();
    }
    super.dispose();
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
      map.animateCamera(CameraUpdate.zoomTo(_zoomFor(radius)));
    }
    _drawnRadius = radius;
  }

  void _onTilt() {
    final map = _map, base = _base, me = _me;
    if (map == null || base == null || me == null || _touching) return;
    if (DateTime.now().difference(_lastTouch).inMilliseconds < 1500) return;
    final now = DateTime.now();
    if (now.difference(_lastGyro).inMilliseconds < 33) return; // ~30 Гц хватает для камеры
    _lastGyro = now;
    final t = DeviceTilt.value.value;
    map.moveCamera(CameraUpdate.newCameraPosition(CameraPosition(
      target: me,
      zoom: base.zoom,
      tilt: (base.tilt + t.dx * 0.8).clamp(0.0, 60.0),
      bearing: base.bearing - t.dy * 1.5,
    )));
  }

  void _onIdle() {
    final map = _map, me = _me;
    final pos = map?.cameraPosition;
    if (map == null || me == null || pos == null) return;
    final byUser = _touching || DateTime.now().difference(_lastTouch).inMilliseconds < 1500;
    if (_base == null || byUser) {
      final t = DeviceTilt.value.value;
      _base = CameraPosition(target: me, zoom: pos.zoom, tilt: pos.tilt - t.dx * 0.8, bearing: pos.bearing + t.dy * 1.5);
    }
    // Щипок мог сдвинуть центр — возвращаем камеру к тебе.
    final dLat = (pos.target.latitude - me.latitude).abs(), dLng = (pos.target.longitude - me.longitude).abs();
    if (dLat > 0.00005 || dLng > 0.00005) map.animateCamera(CameraUpdate.newLatLng(me));
  }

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
          Listener(
            onPointerDown: (_) => _touching = true,
            onPointerUp: (_) {
              _touching = false;
              _lastTouch = DateTime.now();
            },
            onPointerCancel: (_) {
              _touching = false;
              _lastTouch = DateTime.now();
            },
            child: MapLibreMap(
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
                _base = null;
              },
              onStyleLoadedCallback: () {
                _styleReady = true;
                _drawRadius();
              },
              onCameraIdle: _onIdle,
              trackCameraPosition: true,
              compassEnabled: false,
              scrollGesturesEnabled: false,
              rotateGesturesEnabled: true,
              tiltGesturesEnabled: true,
              zoomGesturesEnabled: true,
              minMaxZoomPreference: const MinMaxZoomPreference(13, 18.5),
              attributionButtonPosition: AttributionButtonPosition.topRight,
            ),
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
