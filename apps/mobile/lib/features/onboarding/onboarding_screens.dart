// Онбординг после входа: шаг 2 — имя и интересы, шаг 3 — геолокация.
// Контракт: FRONTEND_API_GUIDE.md §6 (PATCH /me, PUT /me/interests) и §7 (разрешение на геопозицию).

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/api_error.dart';
import '../../core/location/location_service.dart';
import '../../core/models/models.dart';
import '../../core/providers.dart';
import '../../core/theme/vibin_theme.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/street.dart';

const _ink = Color(0xFF16171D);
const _maxInterests = 20;

class _StepHeader extends StatelessWidget {
  final int step;
  final VoidCallback? onBack;
  const _StepHeader({required this.step, this.onBack});

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 48,
        child: Row(children: [
          if (onBack != null) RoundIconButton(icon: Icons.arrow_back_rounded, label: 'Назад', onTap: onBack),
          const Spacer(),
          Semantics(
            label: 'Шаг $step из 3',
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: List.generate(3, (i) {
                final n = i + 1;
                return Container(
                  margin: const EdgeInsets.only(left: VibinSpace.xs),
                  width: n == step ? 28 : 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: n <= step ? context.vc.signal : context.vc.line2,
                    borderRadius: BorderRadius.circular(VibinRadius.pill),
                  ),
                );
              }),
            ),
          ),
        ]),
      );
}

// ─────────────────────────── Шаг 2: имя и интересы ───────────────────────────

class ProfileSetupScreen extends ConsumerStatefulWidget {
  const ProfileSetupScreen({super.key});

  @override
  ConsumerState<ProfileSetupScreen> createState() => _ProfileSetupScreenState();
}

class _ProfileSetupScreenState extends ConsumerState<ProfileSetupScreen> {
  final _name = TextEditingController();
  final _bio = TextEditingController();
  final Set<String> _selected = {};
  bool _prefilled = false;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // Предзаполнение из профиля — вне build, чтобы не менять контроллеры во время сборки.
    ref.read(myProfileProvider.future).then((p) {
      if (mounted) setState(() => _prefill(p));
    }).catchError((_) {});
  }

  @override
  void dispose() {
    _name.dispose();
    _bio.dispose();
    super.dispose();
  }

  void _prefill(MyProfile p) {
    if (_prefilled) return;
    _prefilled = true;
    _name.text = p.displayName;
    _bio.text = p.bio;
    _selected.addAll(p.interests.map((e) => e.id));
  }

  String get _trimmedName => _name.text.trim();
  bool get _nameOk => _trimmedName.isNotEmpty && _trimmedName.length <= 50;
  bool get _canSubmit => _nameOk && _selected.isNotEmpty && _bio.text.length <= 300 && !_saving;

  void _toggle(String id) {
    setState(() {
      if (_selected.contains(id)) {
        _selected.remove(id);
      } else if (_selected.length < _maxInterests) {
        _selected.add(id);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Можно выбрать до 20 интересов.')),
        );
      }
    });
  }

  Future<void> _submit() async {
    if (!_canSubmit) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _error = null;
    });
    final api = ref.read(apiProvider);
    try {
      final bio = _bio.text.trim();
      await api.updateMe(displayName: _trimmedName, bio: bio.isEmpty ? null : bio);
      final r = await api.setMyInterests(_selected.toList());
      ref.invalidate(myProfileProvider);
      if (!mounted) return;
      if (r.profileComplete) {
        // Сначала переходим на шаг 3 (разрешён и в needsProfile), затем отмечаем профиль заполненным —
        // роутер не перебивает /onboarding/location.
        context.go('/onboarding/location');
        ref.read(authProvider.notifier).markProfileComplete();
      } else {
        setState(() => _error = 'Заполни имя и выбери хотя бы один интерес.');
      }
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.userMessage);
    } catch (_) {
      if (mounted) setState(() => _error = 'Что-то пошло не так.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    final catalog = ref.watch(interestsCatalogProvider);

    final n = _selected.length;

    return Scaffold(
      body: Stack(fit: StackFit.expand, children: [
        SafeArea(
          child: Column(children: [
            Expanded(
              child: CustomScrollView(
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                    sliver: SliverList.list(children: [
                      _StepHeader(step: 2, onBack: () => ref.read(authProvider.notifier).logout()),
                      const SizedBox(height: 20),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text('Что тебе\nпо кайфу?', style: VibinType.display(VibinScale.h2, color: vc.text)),
                      ),
                      const SizedBox(height: 8),
                      HandNote('выбери хотя бы 1 — по ним найдём своих', size: 20, color: vc.muted, rotation: -2),
                      const SizedBox(height: VibinSpace.xl),
                      _label(context, 'КАК ТЕБЯ ЗОВУТ'),
                      TextField(
                        controller: _name,
                        maxLength: 50,
                        textCapitalization: TextCapitalization.words,
                        autofillHints: const [AutofillHints.givenName],
                        style: VibinType.ui(16, color: vc.text, weight: FontWeight.w700),
                        decoration: const InputDecoration(hintText: 'Имя', counterText: ''),
                      ),
                      const SizedBox(height: VibinSpace.m),
                      _label(context, 'ПАРУ СЛОВ О СЕБЕ · НЕОБЯЗАТЕЛЬНО'),
                      TextField(
                        controller: _bio,
                        maxLength: 300,
                        minLines: 1,
                        maxLines: 3,
                        style: VibinType.ui(15, color: vc.text),
                        decoration: InputDecoration(
                          hintText: 'Например: люблю джаз и настолки',
                          counterStyle: VibinType.ui(11, color: vc.muted),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(VibinRadius.card),
                            borderSide: BorderSide(color: vc.line, width: 2),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(VibinRadius.card),
                            borderSide: BorderSide(color: vc.line, width: 2),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(VibinRadius.card),
                            borderSide: const BorderSide(color: VibinPalette.focus, width: 2),
                          ),
                        ),
                      ),
                      const SizedBox(height: VibinSpace.m),
                      Row(children: [
                        Expanded(child: _label(context, 'ИНТЕРЕСЫ')),
                        Padding(
                          padding: const EdgeInsets.only(right: VibinSpace.xs, bottom: VibinSpace.xs),
                          child: Text('$n/$_maxInterests', style: VibinType.label(vc.muted)),
                        ),
                      ]),
                    ]),
                  ),
                  ...catalog.when(
                    loading: () => [
                      const SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.all(40),
                          child: Center(child: CircularProgressIndicator()),
                        ),
                      ),
                    ],
                    error: (e, _) => [
                      SliverToBoxAdapter(
                        child: ErrorState(error: e, onRetry: () => ref.invalidate(interestsCatalogProvider)),
                      ),
                    ],
                    data: (items) => [
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                        sliver: SliverList.list(children: _categoryCards(items)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: VibinSpace.s),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(_error!,
                          textAlign: TextAlign.center,
                          style: VibinType.ui(14, color: VibinPalette.coral, weight: FontWeight.w700)),
                    ),
                  ),
                // Ввод в полях перестраивает только кнопку, а не весь экран с каталогом.
                ListenableBuilder(
                  listenable: Listenable.merge([_name, _bio]),
                  builder: (context, _) {
                    final ctaLabel = !_nameOk
                        ? 'Напиши, как тебя зовут'
                        : n == 0
                            ? 'Выбери хотя бы один интерес'
                            : 'Дальше · выбрано $n';
                    return VibinButton(ctaLabel, loading: _saving, onPressed: _canSubmit ? _submit : null);
                  },
                ),
              ]),
            ),
          ]),
        ),
        const Positioned.fill(child: GrainOverlay()),
      ]),
    );
  }

  Widget _label(BuildContext context, String t) => Padding(
        padding: const EdgeInsets.only(left: VibinSpace.xs, bottom: VibinSpace.xs),
        child: Text(t, style: VibinType.label(context.vc.muted)),
      );

  List<Widget> _categoryCards(List<Interest> items) {
    final out = <Widget>[];
    for (final cat in InterestCategory.values) {
      final group = items.where((e) => e.category == cat).toList();
      if (group.isEmpty) continue;
      final chosen = group.where((e) => _selected.contains(e.id)).length;
      out.add(Padding(
        padding: const EdgeInsets.only(bottom: VibinSpace.s),
        child: PastelCard(
          color: categoryColor(cat),
          padding: const EdgeInsets.fromLTRB(VibinSpace.m, VibinSpace.s, VibinSpace.m, VibinSpace.m),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text(categoryTitle(cat).toUpperCase(), style: VibinType.label(_ink))),
              Text('$chosen/${group.length}', style: VibinType.display(VibinScale.h6, color: _ink, weight: FontWeight.w700)),
            ]),
            const SizedBox(height: 8),
            Wrap(
              spacing: VibinSpace.xs,
              runSpacing: VibinSpace.xs,
              children: [
                for (final it in group)
                  InterestChip(label: it.name, selected: _selected.contains(it.id), onTap: () => _toggle(it.id)),
              ],
            ),
          ]),
        ),
      ));
    }
    return out;
  }
}

// ─────────────────────────── Шаг 3: геолокация ───────────────────────────

class LocationPermissionScreen extends ConsumerStatefulWidget {
  const LocationPermissionScreen({super.key});

  @override
  ConsumerState<LocationPermissionScreen> createState() => _LocationPermissionScreenState();
}

class _LocationPermissionScreenState extends ConsumerState<LocationPermissionScreen> {
  bool _busy = false;
  GeoPermission? _result;

  Future<void> _request() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final r = await LocationService.check(request: true);
      if (!mounted) return;
      if (r == GeoPermission.granted) {
        context.go('/radar');
        return;
      }
      setState(() => _result = r);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String? get _explain => switch (_result) {
        GeoPermission.denied => 'Без геолокации радар не найдёт людей рядом. Можно разрешить позже в профиле.',
        GeoPermission.deniedForever => 'Доступ к геолокации запрещён. Включи его в настройках телефона.',
        GeoPermission.serviceOff => 'Геолокация на телефоне выключена. Включи её в настройках.',
        _ => null,
      };

  bool get _needsSettings => _result == GeoPermission.deniedForever || _result == GeoPermission.serviceOff;

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    return Scaffold(
      body: Stack(fit: StackFit.expand, children: [
        SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: MediaQuery.of(context).size.height -
                    MediaQuery.of(context).padding.vertical -
                    32,
              ),
              child: IntrinsicHeight(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const _StepHeader(step: 3),
                    const SizedBox(height: 12),
                    // 230 pt + борта не влезают в 375 pt с крупным шрифтом — ужимаем по ширине.
                    const Center(
                        child: FittedBox(fit: BoxFit.scaleDown, child: ExcludeSemantics(child: _SonarDish(size: 230)))),
                    const SizedBox(height: 8),
                    Text('Включим радар?',
                        textAlign: TextAlign.center, style: VibinType.display(VibinScale.h3, color: vc.text)),
                    const SizedBox(height: VibinSpace.xs),
                    Text('Нужна геолокация, чтобы понять, кто рядом.',
                        textAlign: TextAlign.center, style: VibinType.ui(15, color: vc.muted)),
                    const SizedBox(height: VibinSpace.m),
                    const _Promise(
                      icon: Icons.place_outlined,
                      color: VibinPalette.mint,
                      title: 'Зона, а не точка',
                      text: 'Другие видят только «рядом» или «в пределах 1 км».',
                    ),
                    const _Promise(
                      icon: Icons.person_outline_rounded,
                      color: VibinPalette.lavender,
                      title: 'Только имя и общие вкусы',
                      text: 'Без фамилии и почты, фото по желанию.',
                    ),
                    const _Promise(
                      icon: Icons.power_settings_new_rounded,
                      color: VibinPalette.coral,
                      title: 'Выключается одной кнопкой',
                      text: 'Хочешь побыть один — нажми паузу.',
                    ),
                    if (_explain != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4, bottom: 8),
                        child: Semantics(
                          liveRegion: true,
                          child: Text(_explain!,
                              textAlign: TextAlign.center,
                              style: VibinType.ui(14, color: VibinPalette.coral, weight: FontWeight.w700)),
                        ),
                      ),
                    const Spacer(),
                    const SizedBox(height: 12),
                    if (_needsSettings)
                      VibinButton(
                        'Открыть настройки',
                        icon: const Icon(Icons.settings_outlined),
                        onPressed: () async {
                          await LocationService.openSettings();
                          // После возврата из настроек можно нажать ещё раз.
                          if (mounted) setState(() => _result = null);
                        },
                      )
                    else
                      VibinButton(
                        'Разрешить геолокацию',
                        icon: const Icon(Icons.arrow_forward_rounded),
                        loading: _busy,
                        onPressed: _busy ? null : _request,
                      ),
                    const SizedBox(height: VibinSpace.xs),
                    Semantics(
                      button: true,
                      child: InkWell(
                        onTap: () => context.go('/radar'),
                        borderRadius: BorderRadius.circular(VibinRadius.small),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 44),
                          child: Center(
                            child: Text('Позже', style: VibinType.ui(14, color: vc.muted, weight: FontWeight.w800)),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const Positioned.fill(child: GrainOverlay()),
      ]),
    );
  }
}

class _Promise extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String text;
  const _Promise({required this.icon, required this.color, required this.title, required this.text});

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        padding: const EdgeInsets.fromLTRB(VibinSpace.s, VibinSpace.s, VibinSpace.m, VibinSpace.s),
        decoration: BoxDecoration(
          color: vc.surface,
          borderRadius: BorderRadius.circular(VibinRadius.card),
          border: Border.all(color: vc.line, width: 2),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            child: Icon(icon, size: 18, color: _ink),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: VibinType.ui(15, color: vc.text, weight: FontWeight.w800)),
              const SizedBox(height: 2),
              Text(text, style: VibinType.ui(13, color: vc.muted)),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// Наклонённая тарелка сонара: толстый борт, вращающийся луч, вспыхивающие отметки.
/// Физический слой — плавно, AnimationController.
class _SonarDish extends StatefulWidget {
  final double size;
  const _SonarDish({required this.size});

  @override
  State<_SonarDish> createState() => _SonarDishState();
}

class _SonarDishState extends State<_SonarDish> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: VibinMotion.sonarTurn);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.of(context).disableAnimations) {
      _c.stop();
      _c.value = 0.15;
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Matrix4 _tilt({double dy = 0}) => Matrix4.identity()
    ..setEntry(3, 2, 0.0012)
    ..translate(0.0, dy, 0.0)
    ..rotateX(52 * math.pi / 180);

  @override
  Widget build(BuildContext context) {
    final s = widget.size;
    final rimColor = HSLColor.fromColor(VibinPalette.peach).withLightness(0.62).toColor();
    return RepaintBoundary(
      child: SizedBox(
      width: s + 20,
      height: s * 0.82,
      child: Stack(alignment: Alignment.center, clipBehavior: Clip.none, children: [
        // Тень на «полу».
        Positioned(
          bottom: 6,
          child: Container(
            width: s * 0.9,
            height: s * 0.16,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.all(Radius.elliptical(s * 0.45, s * 0.08)),
              boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.35), blurRadius: 24, spreadRadius: 2)],
            ),
          ),
        ),
        // Борт: несколько слоёв всё темнее.
        for (var i = 4; i >= 1; i--)
          Transform(
            alignment: Alignment.center,
            transform: _tilt(dy: i * 3.5),
            child: Container(
              width: s,
              height: s,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: HSLColor.fromColor(rimColor).withLightness((0.62 - i * 0.04).clamp(0.0, 1.0)).toColor(),
              ),
            ),
          ),
        // Лицевая сторона тарелки: статичная подложка рисуется один раз,
        // в каждом кадре перерисовывается только слой луча (repaint: _c, без rebuild виджетов).
        Transform(
          alignment: Alignment.center,
          transform: _tilt(),
          child: SizedBox.square(
            dimension: s,
            child: Stack(fit: StackFit.expand, children: [
              const RepaintBoundary(child: CustomPaint(painter: _DishBasePainter())),
              RepaintBoundary(child: CustomPaint(painter: _DishSweepPainter(_c))),
            ]),
          ),
        ),
        // «Ты» стоит вертикально над центром.
        Positioned(
          top: s * 0.41 - 46,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: _ink,
                boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.35), blurRadius: 10, offset: const Offset(0, 6))],
              ),
              alignment: Alignment.center,
              child: Text('ты', style: VibinType.display(VibinScale.h6, color: VibinPalette.butter)),
            ),
            Container(width: 3, height: 16, color: _ink),
          ]),
        ),
      ]),
      ),
    );
  }
}

/// Статичная часть тарелки: фон и кольца. Не перерисовывается при вращении луча.
class _DishBasePainter extends CustomPainter {
  const _DishBasePainter();

  static final _fill = Paint()..color = VibinPalette.peach;
  static final _ring = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 3
    ..color = _ink.withValues(alpha: 0.45);
  static final _rim = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 3
    ..color = _ink.withValues(alpha: 0.6);

  @override
  void paint(Canvas canvas, Size s) {
    final c = s.center(Offset.zero);
    final r = s.width / 2;
    canvas.drawCircle(c, r, _fill);
    canvas.drawCircle(c, r * 0.78, _ring);
    canvas.drawCircle(c, r * 0.45, _ring);
    canvas.drawCircle(c, r - 1.5, _rim);
  }

  @override
  bool shouldRepaint(_DishBasePainter old) => false;
}

/// Луч и отметки. Перерисовывается по [repaint] (контроллер), без пересоздания виджетов;
/// Paint и шейдер переиспользуются между кадрами.
class _DishSweepPainter extends CustomPainter {
  final Animation<double> t; // 0..1 — положение луча
  _DishSweepPainter(this.t) : super(repaint: t);

  static const _blips = [
    (angle: 315.0, r: 0.62, color: VibinPalette.coral, size: 13.0),
    (angle: 130.0, r: 0.55, color: VibinPalette.mint, size: 11.0),
    (angle: 220.0, r: 0.8, color: VibinPalette.lilac, size: 8.0),
  ];

  static final _beam = Paint()
    ..color = _ink
    ..strokeWidth = 3
    ..strokeCap = StrokeCap.round;
  static final _blip = Paint();
  static final _trail = Paint();
  static double _trailRadius = -1;

  @override
  void paint(Canvas canvas, Size s) {
    final c = s.center(Offset.zero);
    final r = s.width / 2;

    // Шейдер шлейфа зависит только от радиуса — создаём один раз, вращаем канвас.
    if (_trailRadius != r) {
      _trailRadius = r;
      _trail.shader = SweepGradient(
        startAngle: 0,
        endAngle: 2 * math.pi,
        colors: [
          _ink.withValues(alpha: 0),
          _ink.withValues(alpha: 0),
          _ink.withValues(alpha: 0.06),
          _ink.withValues(alpha: 0.38),
        ],
        stops: const [0, 0.75, 0.8, 1],
      ).createShader(Rect.fromCircle(center: Offset.zero, radius: r - 4));
    }

    final v = t.value;
    final angle = v * 2 * math.pi;
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(angle - math.pi / 2);
    canvas.drawCircle(Offset.zero, r - 4, _trail);
    canvas.drawLine(Offset.zero, Offset(r - 4, 0), _beam);
    canvas.restore();

    // Отметки вспыхивают, когда луч проходит над ними, и плавно гаснут.
    final sweepDeg = (v * 360) % 360;
    for (final b in _blips) {
      final since = (sweepDeg - b.angle + 360) % 360; // градусов после прохода луча
      final glow = since < 270 ? 1 - since / 270 : 0.0;
      final a = (b.angle - 90) * math.pi / 180; // 0° — вверх, по часовой
      final p = c + Offset(math.cos(a), math.sin(a)) * (r * b.r);
      final double scale = 1.0 + 0.25 * math.max(0.0, 1 - since / 30);
      canvas.drawCircle(p, b.size * scale + 3, _blip..color = _ink.withValues(alpha: 0.22 + 0.78 * glow));
      canvas.drawCircle(p, b.size * scale, _blip..color = b.color.withValues(alpha: 0.22 + 0.78 * glow));
    }
  }

  @override
  bool shouldRepaint(_DishSweepPainter old) => old.t != t;
}
