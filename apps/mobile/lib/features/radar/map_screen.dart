import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';

import '../../core/location/location_service.dart';
import '../../core/theme/vibin_theme.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/street.dart';
import 'radar_controller.dart';

/// Карта: только СВОЯ точка и круг радиуса поиска.
/// Других людей на карте нет — API не отдаёт их координаты (и это правильно).
class MapScreen extends ConsumerStatefulWidget {
  const MapScreen({super.key});

  @override
  ConsumerState<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends ConsumerState<MapScreen> {
  LatLng? _me;
  String? _error;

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

  // Тонирование тайлов OSM под тему: тёмная — инверсия с приглушением, светлая — песочная сепия.
  static const _darkMatrix = <double>[
    -0.55, -0.35, -0.10, 0, 235, //
    -0.30, -0.55, -0.10, 0, 232, //
    -0.25, -0.30, -0.30, 0, 230, //
    0, 0, 0, 1, 0,
  ];
  static const _sandMatrix = <double>[
    0.42, 0.40, 0.12, 0, 22, //
    0.36, 0.40, 0.11, 0, 16, //
    0.29, 0.33, 0.10, 0, 4, //
    0, 0, 0, 1, 0,
  ];

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    final radar = ref.watch(radarProvider);
    final radius = radar.radiusMeters.toDouble();
    final count = radar.matchingUsersCount;

    return Scaffold(
      body: Stack(fit: StackFit.expand, children: [
        if (_me != null)
          FlutterMap(
            options: MapOptions(
              initialCenter: _me!,
              initialZoom: radius >= 1000 ? 14.0 : (radius >= 300 ? 15.5 : 17.0),
              interactionOptions: const InteractionOptions(flags: InteractiveFlag.all & ~InteractiveFlag.rotate),
            ),
            children: [
              TileLayer(
                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'uz.vibin.app',
                tileBuilder: (context, tile, _) => ColorFiltered(
                  colorFilter: ColorFilter.matrix(context.isDark ? _darkMatrix : _sandMatrix),
                  child: tile,
                ),
              ),
              CircleLayer(circles: [
                CircleMarker(
                  point: _me!,
                  radius: radius,
                  useRadiusInMeter: true,
                  color: vc.signal.withValues(alpha: 0.12),
                  borderColor: vc.signal,
                  borderStrokeWidth: 2.5,
                ),
              ]),
              MarkerLayer(markers: [
                Marker(
                  point: _me!,
                  width: 180,
                  height: 180,
                  // Пульс живёт в своём виджете и слое: FlutterMap кадрами не пересобирается.
                  child: RepaintBoundary(child: _MePin(color: vc.signal)),
                ),
              ]),
              const RichAttributionWidget(
                alignment: AttributionAlignment.bottomLeft,
                attributions: [TextSourceAttribution('OpenStreetMap')],
              ),
            ],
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
        const Positioned.fill(child: GrainOverlay()),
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
