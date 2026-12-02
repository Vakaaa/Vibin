import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/api_error.dart';
import '../../core/models/models.dart';
import '../../core/providers.dart';
import '../../core/theme/vibin_theme.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/depth.dart';
import '../../core/widgets/street.dart';
import 'person_screen.dart';

/// Легендарный мэтч: загадочный бумажный шар → вспышка → коллекционная карточка
/// в акриловом боксе под прожектором. Физика плавная; мерцание лампы — ступенчатое.
class LegendaryScreen extends ConsumerStatefulWidget {
  final String userId;
  const LegendaryScreen({super.key, required this.userId});

  @override
  ConsumerState<LegendaryScreen> createState() => _LegendaryScreenState();
}

class _LegendaryScreenState extends ConsumerState<LegendaryScreen> with TickerProviderStateMixin {
  DiscoveryCard? _card;
  ApiError? _error;

  // Сценарий появления: 0..1 за 3.3 с.
  late final AnimationController _seq = AnimationController(vsync: this, duration: const Duration(milliseconds: 3300));
  // Постоянные плавные циклы: блики, пыль, тряска.
  late final AnimationController _loop = AnimationController(vsync: this, duration: const Duration(seconds: 6))..repeat();
  // Появление кнопок внизу (FadeTransition вместо Opacity в AnimatedBuilder).
  late final Animation<double> _actionsFade =
      CurvedAnimation(parent: _seq, curve: const Interval(0.85, 1, curve: Curves.easeOut));
  bool _hapticDone = false;
  bool _lampDip = false; // редкое мерцание лампы (ступенчатое)
  Timer? _flicker;

  static const _flashAt = 0.6; // ~2.0 с

  @override
  void initState() {
    super.initState();
    _seq.addListener(() {
      if (!_hapticDone && _seq.value >= _flashAt) {
        _hapticDone = true;
        HapticFeedback.heavyImpact();
      }
    });
    _flicker = Timer.periodic(const Duration(milliseconds: 2300), (_) {
      if (!mounted || math.Random().nextDouble() > 0.35) return;
      setState(() => _lampDip = true);
      Future.delayed(const Duration(milliseconds: 83), () => mounted ? setState(() => _lampDip = false) : null);
    });
    _load();
  }

  Future<void> _load() async {
    try {
      final c = await ref.read(apiProvider).discoveryUser(widget.userId);
      if (!mounted) return;
      setState(() {
        _card = c;
        _error = null;
      });
      _play();
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  void _play() {
    _hapticDone = false;
    if (MediaQuery.of(context).disableAnimations) {
      _seq.value = 1;
    } else {
      _seq.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _seq.dispose();
    _loop.dispose();
    _flicker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(realtimeEventsProvider, (_, next) {
      final e = next.valueOrNull;
      if (e != null && e.name.startsWith('invitation.')) _reloadQuiet();
    });
    final vc = context.vc;
    final c = _card;
    return Scaffold(
      backgroundColor: context.isDark ? const Color(0xFF0E0E12) : vc.bg,
      body: Stack(children: [
        // Прожектор (включается в момент вспышки).
        Positioned.fill(
          child: RepaintBoundary(
            child: AnimatedBuilder(
              animation: Listenable.merge([_seq, _loop]),
              builder: (_, __) => CustomPaint(
                painter: _SpotlightPainter(
                  on: _lampOpacity(_seq.value) * (_lampDip ? 0.82 : 1),
                  t: _loop.value,
                  dark: context.isDark,
                ),
              ),
            ),
          ),
        ),
        const Positioned.fill(child: GrainOverlay(opacity: 0.25)),
        SafeArea(
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Row(children: [
                RoundIconButton(
                    icon: Icons.close_rounded,
                    label: 'Закрыть',
                    onTap: () => context.canPop() ? context.pop() : context.go('/radar')),
                const Spacer(),
                if (c != null)
                  GestureDetector(
                    onTap: _play,
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 44),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(VibinRadius.pill),
                        border: Border.all(color: vc.line2, width: 2),
                      ),
                      alignment: Alignment.center,
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.replay_rounded, size: 16, color: vc.text),
                        const SizedBox(width: 6),
                        Text('Ещё раз', style: VibinType.ui(13, color: vc.text, weight: FontWeight.w800)),
                      ]),
                    ),
                  ),
              ]),
            ),
            Expanded(
              child: c == null
                  ? (_error == null
                      ? const Center(child: CircularProgressIndicator())
                      : Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              _error!.status == 404 ? 'Легенда ускользнула — человек уже недоступен' : _error!.userMessage,
                              textAlign: TextAlign.center,
                              style: VibinType.display(18, color: vc.text, weight: FontWeight.w700),
                            ),
                          ),
                        ))
                  : RepaintBoundary(
                      child: AnimatedBuilder(
                        animation: Listenable.merge([_seq, _loop]),
                        builder: (_, __) => _Stage(card: c, seq: _seq.value, loop: _loop.value),
                      ),
                    ),
            ),
            if (c != null)
              FadeTransition(
                opacity: _actionsFade,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    InviteActions(card: c, onChanged: _reloadQuiet),
                    const SizedBox(height: 8),
                    VibinButton('Подробнее', kind: VibinButtonKind.outline, onPressed: () => context.push('/person/${c.userId}')),
                  ]),
                ),
              ),
          ]),
        ),
      ]),
    );
  }

  Future<void> _reloadQuiet() async {
    try {
      final c = await ref.read(apiProvider).discoveryUser(widget.userId);
      if (mounted) setState(() => _card = c);
    } catch (_) {}
  }

  /// Лампа: выключена до вспышки, затем «зажигается с запинками» (ступенчато), потом горит.
  double _lampOpacity(double s) {
    if (s < _flashAt) return 0;
    final k = (s - _flashAt) / 0.15;
    if (k >= 1) return 1;
    const steps = [0.0, 0.7, 0.1, 0.9, 0.4, 1.0];
    return steps[(k * steps.length).floor().clamp(0, steps.length - 1)];
  }
}

/// Сцена: шар-загадка, вспышка, карточка.
class _Stage extends StatelessWidget {
  final DiscoveryCard card;
  final double seq;
  final double loop;
  const _Stage({required this.card, required this.seq, required this.loop});

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    // Шар: виден до 0.62, исчезает с увеличением.
    final mysteryOut = ((seq - 0.52) / 0.1).clamp(0.0, 1.0);
    final flash = seq < 0.52 ? 0.0 : (seq < 0.6 ? (seq - 0.52) / 0.08 : (1 - (seq - 0.6) / 0.12).clamp(0.0, 1.0));
    final cardT = ((seq - 0.64) / 0.3).clamp(0.0, 1.0);
    final cardSpring = VibinMotion.spring.transform(cardT);
    final type = dominantCategory(card.commonInterests);

    return Stack(alignment: Alignment.center, children: [
      if (mysteryOut < 1)
        Opacity(
          opacity: 1 - mysteryOut,
          child: Transform.scale(
            scale: 1 + mysteryOut * 0.4,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
              Transform.rotate(
                angle: math.sin(loop * 2 * math.pi * 9) * 0.09 * (seq < 0.5 ? 1 : 0.4),
                child: _MysteryBall(color: categoryColor(type), loop: loop),
              ),
              const SizedBox(height: 22),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width - 32),
                child: Text('Что-то легендарное', textAlign: TextAlign.center, style: VibinType.display(22, color: vc.text)),
              ),
              HandNote('совсем рядом…', rotation: -2, color: categoryColor(type)),
            ]),
            ),
          ),
        ),
      if (cardT > 0)
        Opacity(
          opacity: cardT.clamp(0.0, 1.0),
          child: Transform(
            alignment: Alignment.center,
            transform: Matrix4.identity()
              ..setEntry(3, 2, 0.001)
              ..rotateY((1 - cardSpring) * math.pi)
              ..scale(0.4 + 0.6 * cardSpring),
            // Карточка ~500 pt высотой: на 375×667 не помещается — уменьшаем целиком.
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text('ПОЯВИЛСЯ ЛЕГЕНДАРНЫЙ', style: VibinType.label(vc.muted)),
                const SizedBox(height: 2),
                Text('${archetype(type)}!', style: VibinType.display(20, color: categoryColor(type))),
                const SizedBox(height: 12),
                SizedBox(
                    width: math.min(300.0, MediaQuery.sizeOf(context).width - 48),
                    child: _Slab(card: card, type: type, loop: loop)),
              ]),
            ),
          ),
        ),
      if (flash > 0)
        IgnorePointer(
          child: Opacity(
            opacity: flash,
            child: Container(
              decoration: BoxDecoration(
                gradient: RadialGradient(colors: [Colors.white, categoryColor(type).withValues(alpha: 0.8), Colors.white.withValues(alpha: 0)], stops: const [0, 0.4, 1]),
              ),
            ),
          ),
        ),
    ]);
  }
}

/// Категория, в которой больше всего общих интересов.
InterestCategory dominantCategory(List<Interest> list) {
  if (list.isEmpty) return InterestCategory.music;
  final counts = <InterestCategory, int>{};
  for (final i in list) {
    counts[i.category] = (counts[i.category] ?? 0) + 1;
  }
  return counts.entries.reduce((a, b) => b.value > a.value ? b : a).key;
}

String archetype(InterestCategory c) => switch (c) {
      InterestCategory.music => 'Ночной меломан',
      InterestCategory.movies => 'Синефил-призрак',
      InterestCategory.books => 'Книжный странник',
      InterestCategory.hobbies => 'Уличный летун',
    };

IconData typeIcon(InterestCategory c) => switch (c) {
      InterestCategory.music => Icons.music_note_rounded,
      InterestCategory.movies => Icons.movie_outlined,
      InterestCategory.books => Icons.menu_book_rounded,
      InterestCategory.hobbies => Icons.skateboarding_rounded,
    };

/// Бумажный шар-загадка: радиальное затенение, вращающийся блик, клочок с «?».
class _MysteryBall extends StatelessWidget {
  final Color color;
  final double loop;
  const _MysteryBall({required this.color, required this.loop});

  @override
  Widget build(BuildContext context) {
    final a = loop * 2 * math.pi;
    return SizedBox(
      width: 190,
      height: 190,
      child: Stack(alignment: Alignment.center, children: [
        Container(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            boxShadow: [BoxShadow(color: color.withValues(alpha: 0.6), blurRadius: 50, spreadRadius: 4)],
          ),
        ),
        ClipOval(
          child: Stack(children: [
            const Positioned.fill(child: Newsprint(child: SizedBox.expand())),
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: Alignment(-0.35 + 0.15 * math.cos(a), -0.45 + 0.1 * math.sin(a)),
                    radius: 0.95,
                    colors: [Colors.white.withValues(alpha: 0.55), Colors.transparent, Colors.black.withValues(alpha: 0.45)],
                    stops: const [0, 0.45, 1],
                  ),
                ),
              ),
            ),
          ]),
        ),
        Transform.rotate(angle: -0.4, child: const Tape(width: 214)),
        Transform.rotate(angle: 0.48, child: const Tape(width: 214)),
        Transform.rotate(
          angle: -0.1,
          child: ClipPath(
            clipper: const TornClipper(seed: 7, jag: 6),
            child: Container(
              width: 62,
              height: 78,
              color: color,
              alignment: Alignment.center,
              child: Text('?', style: VibinType.display(52, color: const Color(0xFF16171D))),
            ),
          ),
        ),
      ]),
    );
  }
}

/// Акриловый бокс с этикеткой «VIBIN GRADED» и карточкой внутри.
class _Slab extends StatelessWidget {
  final DiscoveryCard card;
  final InterestCategory type;
  final double loop;
  const _Slab({required this.card, required this.type, required this.loop});

  @override
  Widget build(BuildContext context) {
    final tint = categoryColor(type);
    final grade = card.matchScore != null ? (card.matchScore! / 10).toStringAsFixed(1) : '${card.commonInterestCount}★';
    const ink = Color(0xFF16171D);
    return TiltCard(
      gyro: true,
      maxTilt: 12,
      borderRadius: BorderRadius.circular(22),
      child: Container(
        padding: const EdgeInsets.all(9),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(22),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Colors.white.withValues(alpha: 0.55), Colors.white.withValues(alpha: 0.18), Colors.white.withValues(alpha: 0.4)],
          ),
          border: Border.all(color: Colors.white.withValues(alpha: 0.7), width: 1.5),
        ),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          // Этикетка.
          DepthLayer(
            depth: 0.4,
            child: Newsprint(
              radius: BorderRadius.circular(8),
              padding: const EdgeInsets.fromLTRB(10, 7, 10, 7),
              child: Row(children: [
                Container(width: 5, height: 40, decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [VibinPalette.butter, tint]))),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('2026 VIBIN · ЛЕГЕНДАРНЫЙ МЭТЧ', maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.ui(9, color: ink, weight: FontWeight.w800)),
                    Text('${archetype(type).toUpperCase()} — HOLO', maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.ui(9, color: ink, weight: FontWeight.w800)),
                    Text('1-Е ИЗДАНИЕ', maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.ui(9, color: ink, weight: FontWeight.w800)),
                  ]),
                ),
                const SizedBox(width: 6),
                Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Text('VIBIN GRADED', style: VibinType.stamp(8, color: ink)),
                  Text('VIBE $grade', style: VibinType.display(14, color: ink)),
                ]),
              ]),
            ),
          ),
          const SizedBox(height: 8),
          DepthLayer(depth: 0.8, child: _TcgCard(card: card, type: type, loop: loop)),
        ]),
      ),
    );
  }
}

/// Коллекционная карточка (своя раскладка Vibin, перламутр).
class _TcgCard extends StatelessWidget {
  final DiscoveryCard card;
  final InterestCategory type;
  final double loop;
  const _TcgCard({required this.card, required this.type, required this.loop});

  @override
  Widget build(BuildContext context) {
    const ink = Color(0xFF16171D);
    final tint = categoryColor(type);
    final interests = card.commonInterests;
    final a1 = interests.isNotEmpty ? interests[0].name : 'Первый аккорд';
    final a2 = interests.length > 1 ? interests[1].name : 'Общий вайб';
    final rest = interests.skip(2).map((e) => e.name).join(', ');
    final value = card.matchScore != null ? '${card.matchScore}' : '${card.commonInterestCount}';

    return Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: LinearGradient(colors: [tint, VibinPalette.lilac, const Color(0xFFF6F5F1), tint]),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(11),
        child: Stack(children: [
          // Перламутр.
          const Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xFFFBFAF6), Color(0xFFEAE6FA), Color(0xFFDDF1EA), Color(0xFFFBE7E2), Color(0xFFF8EFCF), Color(0xFFECE9FB)],
                ),
              ),
            ),
          ),
          // Бегущий блик по перламутру.
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment(-1.5 + 3 * loop, -1),
                    end: Alignment(-0.5 + 3 * loop, 1),
                    colors: [Colors.white.withValues(alpha: 0), Colors.white.withValues(alpha: 0.55), Colors.white.withValues(alpha: 0)],
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            child: DefaultTextStyle.merge(
              style: const TextStyle(color: ink),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
                Row(children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                    decoration: BoxDecoration(color: tint, borderRadius: BorderRadius.circular(4), border: Border.all(color: ink, width: 1)),
                    child: Text('Ур. ${card.commonInterestCount.clamp(1, 9)}', style: VibinType.ui(9, color: ink, weight: FontWeight.w800)),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(card.displayName,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.news(17, color: ink, weight: FontWeight.w700)),
                  ),
                  Text(card.matchScore != null ? 'СОВП ' : 'ОБЩ ', style: VibinType.ui(9, color: ink, weight: FontWeight.w800)),
                  Text(value, style: VibinType.news(20, color: ink)),
                  const SizedBox(width: 4),
                  Container(
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(color: tint, shape: BoxShape.circle, border: Border.all(color: ink, width: 1.5)),
                    child: Icon(typeIcon(type), size: 13, color: ink),
                  ),
                ]),
                const SizedBox(height: 6),
                // Обложка + голо-фольга.
                Container(
                  height: 128,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: VibinPalette.lilac, width: 3),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(5),
                    child: Stack(children: [
                      Positioned.fill(child: CustomPaint(painter: _CoverPainter(type))),
                      Positioned.fill(child: IgnorePointer(child: CustomPaint(painter: _HoloPainter(loop)))),
                    ]),
                  ),
                ),
                const SizedBox(height: 4),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.55), borderRadius: BorderRadius.circular(99)),
                  child: Text('Тип: ${categoryTitle(type)} · ${proximityTitle(card.proximity)} от тебя',
                      textAlign: TextAlign.center, style: VibinType.news(10, italic: true, weight: FontWeight.w400, color: ink)),
                ),
                _ability(tint, 'Сила вайба: $a1', 'Знает, с чего начать разговор именно про это.', 60),
                _ability(tint, a2, rest.isEmpty ? 'Ещё одна общая тема — разговор не закончится.' : 'А ещё: $rest.', 80),
                Container(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  decoration: BoxDecoration(border: Border(top: BorderSide(color: ink.withValues(alpha: 0.15)))),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Text('слабость: спойлеры', style: VibinType.ui(9, color: ink, weight: FontWeight.w700)),
                      const SizedBox(width: 10),
                      Text('сопр.: паузы −30', style: VibinType.ui(9, color: ink, weight: FontWeight.w700)),
                      const SizedBox(width: 10),
                      Text('до встречи: ●●●', style: VibinType.ui(9, color: ink, weight: FontWeight.w700)),
                    ]),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: ink.withValues(alpha: 0.3)),
                  ),
                  child: Text(_flavor(type), style: VibinType.news(10, italic: true, weight: FontWeight.w400, color: ink)),
                ),
                const SizedBox(height: 4),
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Flexible(
                      child: Text('★★★ ЛЕГЕНДАРНЫЙ',
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.ui(9, color: ink, weight: FontWeight.w800))),
                  const SizedBox(width: 6),
                  Flexible(
                      child: Text('Илл.: Vibin Studio · ©2026',
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.ui(9, color: ink, weight: FontWeight.w700))),
                ]),
              ]),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _ability(Color tint, String name, String desc, int power) => Container(
        padding: const EdgeInsets.symmetric(vertical: 4),
        decoration: BoxDecoration(border: Border(top: BorderSide(color: const Color(0xFF16171D).withValues(alpha: 0.15)))),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 20,
            height: 20,
            decoration: BoxDecoration(color: tint, shape: BoxShape.circle),
            child: Icon(typeIcon(type), size: 11, color: const Color(0xFF16171D)),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.news(12, color: const Color(0xFF16171D))),
              Text(desc, maxLines: 2, overflow: TextOverflow.ellipsis, style: VibinType.ui(10, color: const Color(0xFF30313B))),
            ]),
          ),
          Text('$power', style: VibinType.news(15, color: const Color(0xFF16171D))),
        ]),
      );

  String _flavor(InterestCategory c) => switch (c) {
        InterestCategory.music => 'Чаще всего встречается в кофейнях после заката.',
        InterestCategory.movies => 'Обитает в последних рядах кинозалов, выходит на свет к титрам.',
        InterestCategory.books => 'Замечен(а) между стеллажами и в тихих сквериках.',
        InterestCategory.hobbies => 'Появляется у скейт-парков, когда солнце садится за многоэтажки.',
      };
}

/// Голографическая «космо-фольга»: радужный перелив + мерцающие точки (плавно).
class _HoloPainter extends CustomPainter {
  final double t;
  _HoloPainter(this.t);

  @override
  void paint(Canvas canvas, Size s) {
    final rect = Offset.zero & s;
    canvas.drawRect(
        rect,
        Paint()
          ..blendMode = BlendMode.softLight
          ..shader = SweepGradient(
            center: Alignment(math.cos(t * 2 * math.pi) * 0.6, math.sin(t * 2 * math.pi) * 0.6),
            colors: const [
              Color(0x668584E8),
              Color(0x6683CDB5),
              Color(0x66F5D77E),
              Color(0x66F3AFA4),
              Color(0x668584E8),
            ],
          ).createShader(rect));
    final r = math.Random(4);
    for (var i = 0; i < 26; i++) {
      final p = Offset(r.nextDouble() * s.width, r.nextDouble() * s.height);
      final tw = (math.sin(t * 2 * math.pi * 3 + i) + 1) / 2;
      canvas.drawCircle(p, 1 + tw * 1.4, Paint()..color = Colors.white.withValues(alpha: 0.25 + 0.6 * tw));
    }
  }

  @override
  bool shouldRepaint(_HoloPainter old) => old.t != t;
}

/// Обложки по типу: винил под луной, призрак в луче проектора, книга со звёздами, скейт на закате.
class _CoverPainter extends CustomPainter {
  final InterestCategory type;
  _CoverPainter(this.type);

  @override
  void paint(Canvas canvas, Size s) {
    final rect = Offset.zero & s;
    final w = s.width, h = s.height;
    const ink = Color(0xFF16171D);
    const paper = Color(0xFFF6F5F1);
    switch (type) {
      case InterestCategory.music:
        canvas.drawRect(rect, Paint()..shader = const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFF23224F), VibinPalette.lavender]).createShader(rect));
        canvas.drawCircle(Offset(w * 0.78, h * 0.27), 20, Paint()..color = VibinPalette.butter);
        canvas.drawCircle(Offset(w * 0.82, h * 0.23), 18, Paint()..color = const Color(0xFF2F2E66));
        final c = Offset(w * 0.42, h * 0.66);
        canvas.drawCircle(c, h * 0.42, Paint()..color = ink);
        final groove = Paint()
          ..color = const Color(0xFF3A3B48)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2;
        for (final k in [0.36, 0.3, 0.24, 0.18]) {
          canvas.drawCircle(c, h * k, groove);
        }
        canvas.drawCircle(c, h * 0.12, Paint()..color = VibinPalette.coral);
        canvas.drawCircle(c, 3, Paint()..color = ink);
        for (var i = 0; i < 6; i++) {
          canvas.drawCircle(Offset(w * (0.1 + i * 0.15), h * (0.12 + (i % 2) * 0.1)), 1.4, Paint()..color = paper);
        }
      case InterestCategory.movies:
        canvas.drawRect(rect, Paint()..shader = const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFF2E1E1C), Color(0xFF7A4A3C)]).createShader(rect));
        canvas.drawPath(Path()..moveTo(w * 0.06, h * 0.22)..lineTo(w, 0)..lineTo(w, h * 0.75)..close(), Paint()..color = VibinPalette.peach.withValues(alpha: 0.35));
        final g = Path()
          ..moveTo(w * 0.47, h * 0.78)
          ..cubicTo(w * 0.45, h * 0.3, w * 0.5, h * 0.12, w * 0.58, h * 0.12)
          ..cubicTo(w * 0.66, h * 0.12, w * 0.71, h * 0.3, w * 0.69, h * 0.78)
          ..lineTo(w * 0.65, h * 0.72)
          ..lineTo(w * 0.62, h * 0.78)
          ..lineTo(w * 0.58, h * 0.72)
          ..lineTo(w * 0.54, h * 0.78)
          ..lineTo(w * 0.51, h * 0.72)
          ..close();
        canvas.drawPath(g, Paint()..color = paper);
        canvas.drawCircle(Offset(w * 0.55, h * 0.36), 4, Paint()..color = ink);
        canvas.drawCircle(Offset(w * 0.62, h * 0.36), 4, Paint()..color = ink);
        canvas.drawRect(Rect.fromLTWH(0, h * 0.8, w, h * 0.2), Paint()..color = ink);
        for (double x = 6; x < w; x += 22) {
          canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, h * 0.83, 10, 6), const Radius.circular(1)), Paint()..color = VibinPalette.peach);
          canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, h * 0.92, 10, 6), const Radius.circular(1)), Paint()..color = VibinPalette.peach);
        }
      case InterestCategory.books:
        canvas.drawRect(rect, Paint()..shader = const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFF14332C), Color(0xFF4F9C84)]).createShader(rect));
        for (final p in [Offset(w * 0.22, h * 0.25), Offset(w * 0.78, h * 0.18), Offset(w * 0.5, h * 0.1)]) {
          _star(canvas, p, 7, VibinPalette.butter);
        }
        final dash = Paint()
          ..color = VibinPalette.butter
          ..strokeWidth = 2
          ..style = PaintingStyle.stroke;
        for (var i = 0; i < 6; i++) {
          final y = h * 0.62 - i * h * 0.08;
          canvas.drawLine(Offset(w * 0.5 + math.sin(i.toDouble()) * 8, y), Offset(w * 0.5 + math.sin(i + 0.5) * 8, y - h * 0.04), dash);
        }
        final book = Path()
          ..moveTo(w * 0.18, h * 0.68)
          ..quadraticBezierTo(w * 0.34, h * 0.6, w * 0.5, h * 0.7)
          ..quadraticBezierTo(w * 0.66, h * 0.6, w * 0.82, h * 0.68)
          ..lineTo(w * 0.82, h * 0.95)
          ..quadraticBezierTo(w * 0.66, h * 0.87, w * 0.5, h * 0.97)
          ..quadraticBezierTo(w * 0.34, h * 0.87, w * 0.18, h * 0.95)
          ..close();
        canvas.drawPath(book, Paint()..color = paper);
        canvas.drawLine(Offset(w * 0.5, h * 0.7), Offset(w * 0.5, h * 0.97), Paint()
          ..color = ink
          ..strokeWidth = 2);
      case InterestCategory.hobbies:
        canvas.drawRect(rect, Paint()..shader = const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFF3A1C26), Color(0xFFC9776E)]).createShader(rect));
        canvas.drawCircle(Offset(w * 0.72, h * 0.4), h * 0.24, Paint()..color = VibinPalette.butter);
        final city = Paint()..color = ink.withValues(alpha: 0.85);
        for (final b in [
          [0.0, 0.62, 0.13], [0.15, 0.52, 0.1], [0.27, 0.66, 0.11], [0.68, 0.57, 0.1], [0.8, 0.47, 0.09], [0.9, 0.64, 0.1],
        ]) {
          canvas.drawRect(Rect.fromLTWH(w * b[0], h * b[1], w * b[2], h * (1 - b[1])), city);
        }
        canvas.save();
        canvas.translate(w * 0.46, h * 0.46);
        canvas.rotate(-0.32);
        final deck = RRect.fromRectAndRadius(Rect.fromCenter(center: Offset.zero, width: w * 0.48, height: 18), const Radius.circular(9));
        canvas.drawRRect(deck, Paint()..color = VibinPalette.coral);
        canvas.drawRRect(deck, Paint()
          ..color = ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3);
        for (final x in [-w * 0.14, w * 0.14]) {
          canvas.drawCircle(Offset(x, 16), 7, Paint()..color = paper);
          canvas.drawCircle(Offset(x, 16), 7, Paint()
            ..color = ink
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3);
        }
        canvas.restore();
        final speed = Paint()
          ..color = paper
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round;
        canvas.drawLine(Offset(w * 0.06, h * 0.4), Offset(w * 0.2, h * 0.4), speed);
        canvas.drawLine(Offset(w * 0.04, h * 0.5), Offset(w * 0.16, h * 0.5), speed);
    }
  }

  void _star(Canvas c, Offset p, double r, Color color) {
    final path = Path();
    for (var i = 0; i < 10; i++) {
      final rr = i.isEven ? r : r * 0.45;
      final a = -math.pi / 2 + i * math.pi / 5;
      final pt = p + Offset(math.cos(a), math.sin(a)) * rr;
      i == 0 ? path.moveTo(pt.dx, pt.dy) : path.lineTo(pt.dx, pt.dy);
    }
    c.drawPath(path..close(), Paint()..color = color);
  }

  @override
  bool shouldRepaint(_CoverPainter old) => old.type != type;
}

/// Сценический прожектор: плафон, тёплый конус, пятно на полу, пылинки, виньетка.
class _SpotlightPainter extends CustomPainter {
  final double on; // 0..1 (ступенчатое включение и мерцание)
  final double t; // 0..1 цикл для пылинок
  final bool dark;
  _SpotlightPainter({required this.on, required this.t, required this.dark});

  @override
  void paint(Canvas canvas, Size s) {
    final w = s.width, h = s.height;
    final rect = Offset.zero & s;
    // Виньетка по краям.
    canvas.drawRect(
        rect,
        Paint()
          ..shader = RadialGradient(
            center: const Alignment(0, -0.1),
            radius: 0.9,
            colors: [Colors.transparent, (dark ? Colors.black : const Color(0xFF30313B)).withValues(alpha: dark ? 0.55 : 0.22)],
            stops: const [0.45, 1],
          ).createShader(rect));
    // Плафон.
    final lamp = Offset(w / 2, 4);
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: lamp, width: 70, height: 34), const Radius.circular(20)),
        Paint()..color = const Color(0xFF0B0B0F));
    if (on <= 0) return;
    final warm = dark ? const Color(0xFFFFF6DC) : Colors.white;
    canvas.drawOval(Rect.fromCenter(center: lamp + const Offset(0, 14), width: 34, height: 9),
        Paint()..color = warm.withValues(alpha: 0.95 * on));
    // Конус света.
    final cone = Path()
      ..moveTo(w / 2 - 22, 18)
      ..lineTo(w / 2 + 22, 18)
      ..lineTo(w * 1.05, h * 0.82)
      ..lineTo(-w * 0.05, h * 0.82)
      ..close();
    canvas.drawPath(
        cone,
        Paint()
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 14)
          ..shader = RadialGradient(
            center: const Alignment(0, -1),
            radius: 1.1,
            colors: [warm.withValues(alpha: (dark ? 0.42 : 0.6) * on), warm.withValues(alpha: (dark ? 0.12 : 0.25) * on), warm.withValues(alpha: 0)],
            stops: const [0, 0.5, 1],
          ).createShader(rect));
    // Пятно на «полу».
    canvas.drawOval(
        Rect.fromCenter(center: Offset(w / 2, h * 0.76), width: w * 1.05, height: 120),
        Paint()
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12)
          ..color = warm.withValues(alpha: (dark ? 0.26 : 0.5) * on));
    // Пылинки в луче (плавный дрейф).
    if (!dark) return;
    final r = math.Random(9);
    for (var i = 0; i < 8; i++) {
      final x0 = w * (0.3 + r.nextDouble() * 0.4);
      final y0 = h * (0.15 + r.nextDouble() * 0.55);
      final phase = (t + i / 8) % 1.0;
      final p = Offset(x0 + math.sin(phase * 2 * math.pi) * 10, y0 - phase * 60);
      canvas.drawCircle(p, 1.4, Paint()..color = warm.withValues(alpha: 0.55 * on * math.sin(phase * math.pi)));
    }
  }

  @override
  bool shouldRepaint(_SpotlightPainter old) => old.on != on || old.t != t || old.dark != dark;
}
