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

class _MapScreenState extends ConsumerState<MapScreen> with SingleTickerProviderStateMixin {
  late final AnimationController _pulse =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 2800))..repeat();
  LatLng? _me;
  String? _error;

  @override
  void initState() {
    super.initState();
    _locate();
  }

  @override
  void dispose() {
    _pulse.dispose();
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
    final reduce = MediaQuery.of(context).disableAnimations;

    return Scaffold(
      body: Stack(children: [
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
                  child: RepaintBoundary(
                    child: AnimatedBuilder(
                      animation: _pulse,
                      builder: (_, __) => _MePin(t: reduce ? 0.0 : _pulse.value, color: vc.signal),
                    ),
                  ),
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
                    padding: const EdgeInsets.all(24),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(_error!, textAlign: TextAlign.center, style: VibinType.ui(15, color: vc.text)),
                      const SizedBox(height: 14),
                      VibinButton('Повторить', onPressed: _locate, expand: false, kind: VibinButtonKind.outline),
                    ]),
                  ),
          ),
        const Positioned.fill(child: GrainOverlay(opacity: 0.25)),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Row(children: [
              Container(
                decoration: BoxDecoration(color: vc.bg, shape: BoxShape.circle),
                child: RoundIconButton(
                  icon: Icons.arrow_back_rounded,
                  label: 'Назад',
                  onTap: () => context.canPop() ? context.pop() : context.go('/radar'),
                ),
              ),
              const SizedBox(width: 12),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text.rich(TextSpan(children: [
                    TextSpan(text: 'Карта', style: VibinType.display(26, color: vc.text)),
                    TextSpan(text: '.', style: VibinType.display(26, color: vc.signal)),
                  ])),
                ),
              ),
            ]),
          ),
        ),
        Positioned(
          left: 16,
          right: 16,
          bottom: 24,
          child: SafeArea(
            top: false,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                decoration: BoxDecoration(
                  color: vc.bg.withValues(alpha: 0.92),
                  borderRadius: BorderRadius.circular(VibinRadius.pill),
                  border: Border.all(color: vc.line, width: 2),
                ),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.lock_outline_rounded, size: 14, color: vc.text),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text('Показываем зону, а не точку',
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.ui(12, color: vc.text, weight: FontWeight.w700)),
                  ),
                ]),
              ),
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(color: VibinPalette.lavender, borderRadius: BorderRadius.circular(VibinRadius.card)),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(radar.active ? '$count своих в радиусе' : 'Радар на паузе',
                          style: VibinType.display(18, color: vc.onPastel, weight: FontWeight.w700)),
                      const SizedBox(height: 2),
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
class _MePin extends StatelessWidget {
  final double t;
  final Color color;
  const _MePin({required this.t, required this.color});

  @override
  Widget build(BuildContext context) {
    Widget ring(double phase) {
      final v = (t + phase) % 1.0;
      // Прозрачность через цвет обводки, а не Opacity-слой на каждый кадр.
      return Transform.scale(
        scale: 0.3 + 0.7 * v,
        child: Container(
          width: 180,
          height: 180,
          decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: color.withValues(alpha: (1 - v).clamp(0.0, 1.0) * 0.9), width: 2.5)),
        ),
      );
    }

    return Stack(alignment: Alignment.center, children: [
      ring(0),
      ring(0.5),
      Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          boxShadow: [BoxShadow(color: context.vc.bg, spreadRadius: 4)],
        ),
        alignment: Alignment.center,
        child: Text('ты', style: VibinType.display(12, color: context.vc.onPastel)),
      ),
    ]);
  }
}
