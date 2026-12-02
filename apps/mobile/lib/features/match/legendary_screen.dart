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
///
/// Производительность: тяжёлые слои (карточка, бокс, прожектор, текстуры) строятся
/// один раз и лежат в RepaintBoundary; анимируются только дешёвые свойства
/// (Transform / FadeTransition). После раскрытия крутится лишь медленное «парение».
class LegendaryScreen extends ConsumerStatefulWidget {
  final String userId;
  const LegendaryScreen({super.key, required this.userId});

  @override
  ConsumerState<LegendaryScreen> createState() => _LegendaryScreenState();
}

const _flashAt = 0.6; // ~2.0 с

/// Лампа: выключена до вспышки, затем «зажигается с запинками» (ступенчато), потом горит.
double _lampOpacity(double s) {
  if (s < _flashAt) return 0;
  final k = (s - _flashAt) / 0.15;
  if (k >= 1) return 1;
  const steps = [0.0, 0.7, 0.1, 0.9, 0.4, 1.0];
  return steps[(k * steps.length).floor().clamp(0, steps.length - 1)];
}

/// Вспышка: нарастает 0.52→0.6, гаснет к 0.72.
double _flashCurve(double s) =>
    s < 0.52 ? 0.0 : (s < 0.6 ? (s - 0.52) / 0.08 : (1 - (s - 0.6) / 0.12).clamp(0.0, 1.0));

/// Animatable из чистой функции — чтобы гнать FadeTransition прямо от контроллера.
class _Fn extends Animatable<double> {
  final double Function(double) f;
  const _Fn(this.f);

  @override
  double transform(double t) => f(t);
}

class _LegendaryScreenState extends ConsumerState<LegendaryScreen> with TickerProviderStateMixin {
  DiscoveryCard? _card;
  ApiError? _error;

  // Сценарий появления: 0..1 за 3.3 с.
  late final AnimationController _seq = AnimationController(vsync: this, duration: const Duration(milliseconds: 3300));
  // Цикл раскрытия (тряска шара, блики фольги). Останавливается, когда карточка встала.
  late final AnimationController _loop = AnimationController(vsync: this, duration: const Duration(seconds: 6));
  // Медленное «парение» карточки и пылинки — единственное, что живёт после раскрытия.
  late final AnimationController _idle = AnimationController(vsync: this, duration: const Duration(seconds: 6));
  // Ступенчатое мерцание лампы: 1 ↔ 0.82, без setState.
  late final AnimationController _dip = AnimationController(vsync: this, value: 1);
  late final Animation<double> _lampOn = _seq.drive(const _Fn(_lampOpacity));
  // Появление кнопок внизу (FadeTransition вместо Opacity в AnimatedBuilder).
  late final Animation<double> _actionsFade =
      CurvedAnimation(parent: _seq, curve: const Interval(0.85, 1, curve: Curves.easeOut));
  bool _hapticDone = false;
  bool _reduce = false;
  Timer? _flicker;

  @override
  void initState() {
    super.initState();
    _seq.addListener(() {
      if (!_hapticDone && _seq.value >= _flashAt) {
        _hapticDone = true;
        HapticFeedback.heavyImpact();
      }
    });
    _seq.addStatusListener((s) {
      if (s == AnimationStatus.completed) _settle();
    });
    _flicker = Timer.periodic(const Duration(milliseconds: 2300), (_) {
      if (!mounted || _reduce || math.Random().nextDouble() > 0.35) return;
      _dip.value = 0.82;
      Future.delayed(const Duration(milliseconds: 83), () {
        if (mounted) _dip.value = 1;
      });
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
    _reduce = MediaQuery.of(context).disableAnimations;
    if (_reduce) {
      _loop.stop();
      _idle.stop();
      _seq.value = 1;
      return;
    }
    _loop
      ..value = 0
      ..repeat();
    if (!_idle.isAnimating) _idle.repeat();
    _seq.forward(from: 0);
  }

  /// Раскрытие закончено: доводим цикл бликов до бесшовной точки (1.0 ≡ 0) и останавливаем.
  void _settle() {
    if (_reduce) {
      _loop.stop();
      return;
    }
    if (_loop.isAnimating) _loop.animateTo(1.0);
  }

  @override
  void dispose() {
    _flicker?.cancel();
    _seq.dispose();
    _loop.dispose();
    _idle.dispose();
    _dip.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(realtimeEventsProvider, (_, next) {
      final e = next.valueOrNull;
      if (e != null && e.name.startsWith('invitation.')) _reloadQuiet();
    });
    final vc = context.vc;
    final dark = context.isDark;
    final c = _card;
    return Scaffold(
      backgroundColor: dark ? const Color(0xFF0E0E12) : vc.bg,
      body: Stack(fit: StackFit.expand, children: [
        // Статичная часть сцены: виньетка и плафон — рисуются один раз.
        Positioned.fill(child: RepaintBoundary(child: CustomPaint(painter: _SpotlightBasePainter(dark: dark)))),
        // Луч прожектора (включается в момент вспышки): тяжёлый слой с размытием рисуется
        // один раз, анимируется только прозрачность.
        Positioned.fill(
          child: IgnorePointer(
            child: FadeTransition(
              opacity: _lampOn,
              child: FadeTransition(
                opacity: _dip,
                child: Stack(fit: StackFit.expand, children: [
                  RepaintBoundary(child: CustomPaint(painter: _SpotlightBeamPainter(dark: dark))),
                  if (dark) RepaintBoundary(child: CustomPaint(painter: _DustPainter(_idle))),
                ]),
              ),
            ),
          ),
        ),
        const Positioned.fill(child: GrainOverlay()),
        SafeArea(
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(VibinSpace.m, VibinSpace.s, VibinSpace.m, 0),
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
                      padding: const EdgeInsets.symmetric(horizontal: VibinSpace.m),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(VibinRadius.pill),
                        border: Border.all(color: vc.line2, width: 2),
                      ),
                      alignment: Alignment.center,
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.replay_rounded, size: 16, color: vc.text),
                        const SizedBox(width: VibinSpace.xs),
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
                            padding: const EdgeInsets.all(VibinSpace.xl),
                            child: Text(
                              _error!.status == 404 ? 'Легенда ускользнула — человек уже недоступен' : _error!.userMessage,
                              textAlign: TextAlign.center,
                              style: VibinType.display(VibinScale.h5, color: vc.text, weight: FontWeight.w700),
                            ),
                          ),
                        ))
                  : RepaintBoundary(child: _Stage(card: c, seq: _seq, loop: _loop, idle: _idle)),
            ),
            if (c != null)
              FadeTransition(
                opacity: _actionsFade,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(VibinSpace.m, 0, VibinSpace.m, VibinSpace.m),
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    InviteActions(card: c, onChanged: _reloadQuiet),
                    const SizedBox(height: VibinSpace.xs),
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
}

/// Показывает [child], только пока [show] истинно для значения [seq].
/// Пересборка на кадр — тривиальная: возвращается тот же экземпляр child.
class _SeqGate extends StatelessWidget {
  final Animation<double> seq;
  final bool Function(double) show;
  final Widget child;
  const _SeqGate({required this.seq, required this.show, required this.child});

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: seq,
        child: child,
        builder: (_, ch) => show(seq.value) ? ch! : const SizedBox.shrink(),
      );
}

bool _mysteryVisible(double v) => v < 0.62;
bool _cardVisible(double v) => v > 0.64;
bool _flashVisible(double v) => v > 0.52 && v < 0.72;

/// Сцена: шар-загадка, вспышка, карточка. Строится один раз; кадры двигают только
/// Transform/FadeTransition над закэшированными (RepaintBoundary) слоями.
class _Stage extends StatelessWidget {
  final DiscoveryCard card;
  final Animation<double> seq;
  final Animation<double> loop;
  final Animation<double> idle;
  const _Stage({required this.card, required this.seq, required this.loop, required this.idle});

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    final type = dominantCategory(card.commonInterests);
    final tint = categoryColor(type);
    final width = MediaQuery.sizeOf(context).width;
    // Шар: виден до 0.62, исчезает с увеличением.
    final mysteryOut = CurveTween(curve: const Interval(0.52, 0.62));

    return Stack(alignment: Alignment.center, children: [
      _SeqGate(
        seq: seq,
        show: _mysteryVisible,
        child: FadeTransition(
          opacity: seq.drive(Tween<double>(begin: 1, end: 0).chain(mysteryOut)),
          child: ScaleTransition(
            scale: seq.drive(Tween<double>(begin: 1, end: 1.4).chain(mysteryOut)),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                AnimatedBuilder(
                  animation: Listenable.merge([seq, loop]),
                  child: RepaintBoundary(child: _MysteryBall(color: tint, loop: loop)),
                  builder: (_, ch) => Transform.rotate(
                    angle: math.sin(loop.value * 2 * math.pi * 9) * 0.09 * (seq.value < 0.5 ? 1 : 0.4),
                    child: ch,
                  ),
                ),
                const SizedBox(height: VibinSpace.xl),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: width - 32),
                  child: Text('Что-то легендарное',
                      textAlign: TextAlign.center, style: VibinType.display(VibinScale.h4, color: vc.text)),
                ),
                HandNote('совсем рядом…', rotation: -2, color: tint),
              ]),
            ),
          ),
        ),
      ),
      _SeqGate(
        seq: seq,
        show: _cardVisible,
        child: FadeTransition(
          opacity: seq.drive(CurveTween(curve: const Interval(0.64, 0.94))),
          child: AnimatedBuilder(
            animation: seq,
            builder: (_, ch) {
              final spring = VibinMotion.spring.transform(((seq.value - 0.64) / 0.3).clamp(0.0, 1.0));
              return Transform(
                alignment: Alignment.center,
                transform: Matrix4.identity()
                  ..setEntry(3, 2, 0.001)
                  ..rotateY((1 - spring) * math.pi)
                  ..scale(0.4 + 0.6 * spring),
                child: ch,
              );
            },
            // Карточка ~500 pt высотой: на 375×667 не помещается — уменьшаем целиком.
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text('ПОЯВИЛСЯ ЛЕГЕНДАРНЫЙ', style: VibinType.label(vc.muted)),
                const SizedBox(height: VibinSpace.xxs),
                Text('${archetype(type)}!', style: VibinType.display(VibinScale.h4, color: tint)),
                const SizedBox(height: VibinSpace.s),
                // Медленное парение: двигаем готовый слой, сам бокс не перерисовывается.
                AnimatedBuilder(
                  animation: idle,
                  builder: (_, ch) =>
                      Transform.translate(offset: Offset(0, math.sin(idle.value * 2 * math.pi) * 3), child: ch),
                  child: SizedBox(
                    width: math.min(300.0, width - 48),
                    child: RepaintBoundary(child: _Slab(card: card, type: type, loop: loop)),
                  ),
                ),
              ]),
            ),
          ),
        ),
      ),
      _SeqGate(
        seq: seq,
        show: _flashVisible,
        child: IgnorePointer(
          child: FadeTransition(
            opacity: seq.drive(const _Fn(_flashCurve)),
            child: RepaintBoundary(
              child: SizedBox.expand(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                        colors: [Colors.white, tint.withValues(alpha: 0.8), Colors.white.withValues(alpha: 0)],
                        stops: const [0, 0.4, 1]),
                  ),
                ),
              ),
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
/// Свечение — радиальный градиент вместо BoxShadow(blur 50): шар трясётся каждый кадр,
/// а размытие на движущемся слое дорого для GPU.
class _MysteryBall extends StatelessWidget {
  final Color color;
  final Animation<double> loop;
  const _MysteryBall({required this.color, required this.loop});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 190,
      height: 190,
      child: Stack(alignment: Alignment.center, clipBehavior: Clip.none, children: [
        Positioned(
          left: -80,
          top: -80,
          right: -80,
          bottom: -80,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    color.withValues(alpha: 0.6),
                    color.withValues(alpha: 0.6),
                    color.withValues(alpha: 0.22),
                    color.withValues(alpha: 0),
                  ],
                  stops: const [0, 0.56, 0.74, 1],
                ),
              ),
            ),
          ),
        ),
        ClipOval(
          child: Stack(children: [
            const Positioned.fill(child: Newsprint(child: SizedBox.expand())),
            Positioned.fill(
              child: RepaintBoundary(
                child: AnimatedBuilder(
                  animation: loop,
                  builder: (_, __) {
                    final a = loop.value * 2 * math.pi;
                    return DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: RadialGradient(
                          center: Alignment(-0.35 + 0.15 * math.cos(a), -0.45 + 0.1 * math.sin(a)),
                          radius: 0.95,
                          colors: [Colors.white.withValues(alpha: 0.55), Colors.transparent, Colors.black.withValues(alpha: 0.45)],
                          stops: const [0, 0.45, 1],
                        ),
                      ),
                    );
                  },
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
              child: Text('?', style: VibinType.display(VibinScale.hero, color: const Color(0xFF16171D))),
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
  final Animation<double> loop;
  const _Slab({required this.card, required this.type, required this.loop});

  @override
  Widget build(BuildContext context) {
    final tint = categoryColor(type);
    final grade = card.matchScore != null ? (card.matchScore! / 10).toStringAsFixed(1) : '${card.commonInterestCount}★';
    const ink = Color(0xFF16171D);
    return TiltCard(
      gyro: true,
      maxTilt: 12,
      borderRadius: BorderRadius.circular(VibinRadius.card),
      child: Container(
        padding: const EdgeInsets.all(VibinSpace.xs),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(VibinRadius.card),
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
              radius: BorderRadius.circular(VibinRadius.small),
              padding: const EdgeInsets.fromLTRB(VibinSpace.s, VibinSpace.xs, VibinSpace.s, VibinSpace.xs),
              child: Row(children: [
                Container(width: 5, height: 46, decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [VibinPalette.butter, tint]))),
                const SizedBox(width: VibinSpace.xs),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('2026 VIBIN · ЛЕГЕНДАРНЫЙ МЭТЧ', maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.ui(VibinScale.micro, color: ink, weight: FontWeight.w800)),
                    Text('${archetype(type).toUpperCase()} — HOLO', maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.ui(VibinScale.micro, color: ink, weight: FontWeight.w800)),
                    Text('1-Е ИЗДАНИЕ', maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.ui(VibinScale.micro, color: ink, weight: FontWeight.w800)),
                  ]),
                ),
                const SizedBox(width: VibinSpace.xs),
                Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Text('VIBIN GRADED', style: VibinType.stamp(9, color: ink)),
                  Text('VIBE $grade', style: VibinType.display(VibinScale.h6, color: ink)),
                ]),
              ]),
            ),
          ),
          const SizedBox(height: VibinSpace.xs),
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
  final Animation<double> loop;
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
      padding: const EdgeInsets.all(VibinSpace.xxs),
      decoration: BoxDecoration(
        // Концентрично с боксом: card − отступ бокса.
        borderRadius: BorderRadius.circular(VibinRadius.card - VibinSpace.xs),
        gradient: LinearGradient(colors: [tint, VibinPalette.lilac, const Color(0xFFF6F5F1), tint]),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(VibinRadius.small),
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
          // Бегущий блик по перламутру — свой слой, остальное не перерисовывается.
          Positioned.fill(
            child: IgnorePointer(child: RepaintBoundary(child: CustomPaint(painter: _SheenPainter(loop)))),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(VibinSpace.s, VibinSpace.xs, VibinSpace.s, VibinSpace.xs),
            child: DefaultTextStyle.merge(
              style: const TextStyle(color: ink),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
                Row(children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: VibinSpace.xxs, vertical: 2),
                    decoration: BoxDecoration(color: tint, borderRadius: BorderRadius.circular(VibinRadius.sticker), border: Border.all(color: ink, width: 1)),
                    child: Text('Ур. ${card.commonInterestCount.clamp(1, 9)}', style: VibinType.ui(VibinScale.micro, color: ink, weight: FontWeight.w800)),
                  ),
                  const SizedBox(width: VibinSpace.xs),
                  Expanded(
                    child: Text(card.displayName,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.news(17, color: ink, weight: FontWeight.w700)),
                  ),
                  Text(card.matchScore != null ? 'СОВП ' : 'ОБЩ ', style: VibinType.ui(VibinScale.micro, color: ink, weight: FontWeight.w800)),
                  Text(value, style: VibinType.news(20, color: ink)),
                  const SizedBox(width: VibinSpace.xxs),
                  Container(
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(color: tint, shape: BoxShape.circle, border: Border.all(color: ink, width: 1.5)),
                    child: Icon(typeIcon(type), size: 13, color: ink),
                  ),
                ]),
                const SizedBox(height: VibinSpace.xs),
                // Обложка + голо-фольга.
                Container(
                  height: 128,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(VibinRadius.small),
                    border: Border.all(color: VibinPalette.lilac, width: 3),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(VibinRadius.small - 3),
                    child: Stack(children: [
                      Positioned.fill(child: RepaintBoundary(child: CustomPaint(painter: _CoverPainter(type)))),
                      Positioned.fill(child: IgnorePointer(child: RepaintBoundary(child: CustomPaint(painter: _HoloPainter(loop))))),
                    ]),
                  ),
                ),
                const SizedBox(height: VibinSpace.xxs),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: VibinSpace.xs, vertical: 2),
                  decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.55), borderRadius: BorderRadius.circular(VibinRadius.pill)),
                  child: Text('Тип: ${categoryTitle(type)} · ${proximityTitle(card.proximity)} от тебя',
                      textAlign: TextAlign.center, style: VibinType.news(10, italic: true, weight: FontWeight.w400, color: ink)),
                ),
                _ability(tint, 'Сила вайба: $a1', 'Знает, с чего начать разговор именно про это.', 60),
                _ability(tint, a2, rest.isEmpty ? 'Ещё одна общая тема — разговор не закончится.' : 'А ещё: $rest.', 80),
                Container(
                  padding: const EdgeInsets.symmetric(vertical: VibinSpace.xxs),
                  decoration: BoxDecoration(border: Border(top: BorderSide(color: ink.withValues(alpha: 0.15)))),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Text('слабость: спойлеры', style: VibinType.ui(VibinScale.micro, color: ink, weight: FontWeight.w700)),
                      const SizedBox(width: VibinSpace.s),
                      Text('сопр.: паузы −30', style: VibinType.ui(VibinScale.micro, color: ink, weight: FontWeight.w700)),
                      const SizedBox(width: VibinSpace.s),
                      Text('до встречи: ●●●', style: VibinType.ui(VibinScale.micro, color: ink, weight: FontWeight.w700)),
                    ]),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: VibinSpace.xs, vertical: VibinSpace.xxs),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(VibinRadius.small),
                    border: Border.all(color: ink.withValues(alpha: 0.3)),
                  ),
                  child: Text(_flavor(type), style: VibinType.news(10, italic: true, weight: FontWeight.w400, color: ink)),
                ),
                const SizedBox(height: VibinSpace.xxs),
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Flexible(
                      child: Text('★★★ ЛЕГЕНДАРНЫЙ',
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.ui(VibinScale.micro, color: ink, weight: FontWeight.w800))),
                  const SizedBox(width: VibinSpace.xs),
                  Flexible(
                      child: Text('Илл.: Vibin Studio · ©2026',
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.ui(VibinScale.micro, color: ink, weight: FontWeight.w700))),
                ]),
              ]),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _ability(Color tint, String name, String desc, int power) => Container(
        padding: const EdgeInsets.symmetric(vertical: VibinSpace.xxs),
        decoration: BoxDecoration(border: Border(top: BorderSide(color: const Color(0xFF16171D).withValues(alpha: 0.15)))),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 20,
            height: 20,
            decoration: BoxDecoration(color: tint, shape: BoxShape.circle),
            child: Icon(typeIcon(type), size: 11, color: const Color(0xFF16171D)),
          ),
          const SizedBox(width: VibinSpace.xs),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.news(12, color: const Color(0xFF16171D))),
              Text(desc, maxLines: 2, overflow: TextOverflow.ellipsis, style: VibinType.ui(VibinScale.micro, color: const Color(0xFF30313B))),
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

/// Бегущий блик по перламутру. Шейдер создаётся один раз на размер; движение — сдвиг холста.
class _SheenPainter extends CustomPainter {
  final Animation<double> t;
  _SheenPainter(this.t) : super(repaint: t);

  final Paint _paint = Paint();
  Size? _for;

  @override
  void paint(Canvas canvas, Size s) {
    final rect = Offset.zero & s;
    if (_for != s) {
      _for = s;
      // Положение при t = 0: от (-1.5, -1) до (-0.5, 1); дальше — чистый сдвиг по X на 1.5·w·t.
      _paint.shader = LinearGradient(
        begin: const Alignment(-1.5, -1),
        end: const Alignment(-0.5, 1),
        colors: [Colors.white.withValues(alpha: 0), Colors.white.withValues(alpha: 0.55), Colors.white.withValues(alpha: 0)],
      ).createShader(rect);
    }
    final dx = 1.5 * s.width * t.value;
    canvas.save();
    canvas.translate(dx, 0);
    canvas.drawRect(rect.shift(Offset(-dx, 0)), _paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SheenPainter old) => old.t != t;
}

/// Голографическая «космо-фольга»: радужный перелив + мерцающие точки (плавно).
/// Без аллокаций на кадр: шейдер кэшируется по размеру и сдвигается холстом, Paint один.
class _HoloPainter extends CustomPainter {
  final Animation<double> t;
  _HoloPainter(this.t) : super(repaint: t);

  static final List<Offset> _dots = () {
    final r = math.Random(4);
    return [for (var i = 0; i < 26; i++) Offset(r.nextDouble(), r.nextDouble())];
  }();

  final Paint _sweep = Paint()..blendMode = BlendMode.softLight;
  final Paint _dot = Paint();
  Size? _for;

  @override
  void paint(Canvas canvas, Size s) {
    final rect = Offset.zero & s;
    if (_for != s) {
      _for = s;
      // Развёртка с центром в (0, 0) локальных координат.
      _sweep.shader = const SweepGradient(
        colors: [
          Color(0x668584E8),
          Color(0x6683CDB5),
          Color(0x66F5D77E),
          Color(0x66F3AFA4),
          Color(0x668584E8),
        ],
      ).createShader(Rect.fromCenter(center: Offset.zero, width: s.width, height: s.height));
    }
    final a = t.value * 2 * math.pi;
    final center = rect.center + Offset(math.cos(a) * 0.6 * s.width / 2, math.sin(a) * 0.6 * s.height / 2);
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.drawRect(rect.shift(-center), _sweep);
    canvas.restore();
    for (var i = 0; i < _dots.length; i++) {
      final p = Offset(_dots[i].dx * s.width, _dots[i].dy * s.height);
      final tw = (math.sin(a * 3 + i) + 1) / 2;
      _dot.color = Colors.white.withValues(alpha: 0.25 + 0.6 * tw);
      canvas.drawCircle(p, 1 + tw * 1.4, _dot);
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

/// Сцена, статичная часть: виньетка по краям и плафон. Рисуется один раз.
class _SpotlightBasePainter extends CustomPainter {
  final bool dark;
  const _SpotlightBasePainter({required this.dark});

  @override
  void paint(Canvas canvas, Size s) {
    final rect = Offset.zero & s;
    canvas.drawRect(
        rect,
        Paint()
          ..shader = RadialGradient(
            center: const Alignment(0, -0.1),
            radius: 0.9,
            colors: [Colors.transparent, (dark ? Colors.black : const Color(0xFF30313B)).withValues(alpha: dark ? 0.55 : 0.22)],
            stops: const [0.45, 1],
          ).createShader(rect));
    final lamp = Offset(s.width / 2, 4);
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: lamp, width: 70, height: 34), const Radius.circular(20)),
        Paint()..color = const Color(0xFF0B0B0F));
  }

  @override
  bool shouldRepaint(_SpotlightBasePainter old) => old.dark != dark;
}

/// Луч прожектора на полной яркости: лампа, тёплый конус, пятно на полу.
/// Рисуется один раз (размытие дорогое); включение и мерцание — FadeTransition сверху.
class _SpotlightBeamPainter extends CustomPainter {
  final bool dark;
  const _SpotlightBeamPainter({required this.dark});

  @override
  void paint(Canvas canvas, Size s) {
    final w = s.width, h = s.height;
    final rect = Offset.zero & s;
    final warm = dark ? const Color(0xFFFFF6DC) : Colors.white;
    final lamp = Offset(w / 2, 4);
    canvas.drawOval(Rect.fromCenter(center: lamp + const Offset(0, 14), width: 34, height: 9),
        Paint()..color = warm.withValues(alpha: 0.95));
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
            colors: [warm.withValues(alpha: dark ? 0.42 : 0.6), warm.withValues(alpha: dark ? 0.12 : 0.25), warm.withValues(alpha: 0)],
            stops: const [0, 0.5, 1],
          ).createShader(rect));
    // Пятно на «полу».
    canvas.drawOval(
        Rect.fromCenter(center: Offset(w / 2, h * 0.76), width: w * 1.05, height: 120),
        Paint()
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12)
          ..color = warm.withValues(alpha: dark ? 0.26 : 0.5));
  }

  @override
  bool shouldRepaint(_SpotlightBeamPainter old) => old.dark != dark;
}

/// Пылинки в луче (только тёмная тема): 8 точек, свой слой, без аллокаций на кадр.
class _DustPainter extends CustomPainter {
  final Animation<double> t;
  _DustPainter(this.t) : super(repaint: t);

  static const _warm = Color(0xFFFFF6DC);
  static final List<Offset> _motes = () {
    final r = math.Random(9);
    return [for (var i = 0; i < 8; i++) Offset(0.3 + r.nextDouble() * 0.4, 0.15 + r.nextDouble() * 0.55)];
  }();

  final Paint _paint = Paint();

  @override
  void paint(Canvas canvas, Size s) {
    for (var i = 0; i < _motes.length; i++) {
      final phase = (t.value + i / _motes.length) % 1.0;
      final p = Offset(s.width * _motes[i].dx + math.sin(phase * 2 * math.pi) * 10, s.height * _motes[i].dy - phase * 60);
      _paint.color = _warm.withValues(alpha: 0.55 * math.sin(phase * math.pi));
      canvas.drawCircle(p, 1.4, _paint);
    }
  }

  @override
  bool shouldRepaint(_DustPainter old) => old.t != t;
}
