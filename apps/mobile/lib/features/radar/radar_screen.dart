import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../../core/api/api_error.dart';
import '../../core/location/location_service.dart';
import '../../core/models/models.dart';
import '../../core/providers.dart';
import '../../core/theme/vibin_theme.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/depth.dart';
import '../../core/widgets/street.dart';
import 'radar_controller.dart';

/// Главная: радар (бенто). Доступность 30 мин, позиция каждые 25 с, поиск.
class RadarScreen extends ConsumerStatefulWidget {
  const RadarScreen({super.key});

  @override
  ConsumerState<RadarScreen> createState() => _RadarScreenState();
}

class _RadarScreenState extends ConsumerState<RadarScreen> {
  late final AppLifecycleListener _life;
  StreamSubscription<RadarNav>? _nav;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onResume: () {
      ref.read(radarProvider.notifier).load();
      _loadInvites();
    });
    _nav = ref.read(radarProvider.notifier).navSignal.stream.listen((n) {
      if (n == RadarNav.completeProfile && mounted) context.go('/onboarding/profile');
    });
    Future.microtask(_loadInvites);
  }

  @override
  void dispose() {
    _life.dispose();
    _nav?.cancel();
    super.dispose();
  }

  Future<void> _loadInvites() async {
    try {
      final p = await ref.read(apiProvider).invitations(incoming: true, status: InvitationStatus.pending);
      if (!mounted) return;
      ref.read(incomingInvitesProvider.notifier).state = p.items.where((i) => i.isPending).length;
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(realtimeEventsProvider, (_, next) {
      final e = next.valueOrNull;
      if (e == null) return;
      if (e.name.startsWith('invitation.')) {
        _loadInvites();
        ref.read(radarProvider.notifier).refreshDiscovery();
      }
    });
    final s = ref.watch(radarProvider);
    final ctl = ref.read(radarProvider.notifier);
    final profile = ref.watch(myProfileProvider).valueOrNull;
    final vc = context.vc;

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: RefreshIndicator(
          onRefresh: () async {
            await ctl.load();
            await _loadInvites();
          },
          child: ListView(
            // Низ: высота плавающего таббара (extendBody даёт её в padding.bottom) + запас.
            padding: EdgeInsets.fromLTRB(VibinSpace.m, VibinSpace.m, VibinSpace.m, math.max(110.0, MediaQuery.paddingOf(context).bottom + 20)),
            children: [
              _Header(name: profile?.displayName ?? '', id: profile?.id ?? '', avatarUrl: profile?.avatarUrl,
                  invites: ref.watch(incomingInvitesProvider)),
              const SizedBox(height: VibinSpace.m),
              if (s.loading)
                const Padding(padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator()))
              else ...[
                _Hero(state: s, onToggle: s.active ? ctl.pause : ctl.turnOn),
                const SizedBox(height: VibinSpace.m),
                _RadiusPills(selected: s.radiusMeters, enabled: !s.busy, onPick: ctl.setRadius),
                const SizedBox(height: VibinSpace.m),
                ..._statusBanners(context, s, ctl),
                _Bento(state: s),
                const SizedBox(height: VibinSpace.l),
                if (s.active && s.searched && s.cards.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: VibinSpace.xl),
                    child: Column(children: [
                      Text('Никого рядом', style: VibinType.display(VibinScale.h4, color: vc.text)),
                      const SizedBox(height: VibinSpace.xs),
                      Text('Попробуй радиус побольше или загляни позже.',
                          textAlign: TextAlign.center, style: VibinType.ui(14, color: vc.muted)),
                    ]),
                  ),
                if (s.cards.isNotEmpty) ...[
                  Text('ВСЕ, КТО РЯДОМ', style: VibinType.label(vc.muted)),
                  const SizedBox(height: VibinSpace.s),
                  for (final c in s.cards) _PersonRow(card: c),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _statusBanners(BuildContext context, RadarState s, RadarController ctl) {
    final out = <Widget>[];
    void add(String title, String text, {String? action, VoidCallback? onAction}) {
      out.add(Padding(
        padding: const EdgeInsets.only(bottom: VibinSpace.m),
        child: Container(
          padding: const EdgeInsets.all(VibinSpace.m),
          decoration: BoxDecoration(
            color: context.vc.surface,
            borderRadius: BorderRadius.circular(VibinRadius.card),
            border: Border.all(color: context.vc.line, width: 2),
          ),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: VibinType.ui(15, color: context.vc.text, weight: FontWeight.w800)),
                const SizedBox(height: VibinSpace.xxs),
                Text(text, style: VibinType.ui(13, color: context.vc.muted)),
              ]),
            ),
            if (action != null) ...[
              const SizedBox(width: VibinSpace.s),
              VibinButton(action, onPressed: onAction, expand: false, kind: VibinButtonKind.outline),
            ],
          ]),
        ),
      ));
    }

    if (s.permission == GeoPermission.serviceOff) {
      add('Геолокация выключена', 'Включи службы геолокации на телефоне, чтобы радар нашёл своих.',
          action: 'Готово', onAction: ctl.retryLocation);
    } else if (s.permission == GeoPermission.deniedForever) {
      add('Нет доступа к геопозиции', 'Разреши доступ в настройках. Мы показываем другим только зону, а не точку.',
          action: 'Настройки', onAction: LocationService.openSettings);
    } else if (s.permission == GeoPermission.denied) {
      add('Нужна геопозиция', 'Без неё радар не может искать людей рядом.',
          action: 'Разрешить', onAction: ctl.retryLocation);
    }
    if (s.active && s.location == LocationSyncState.inaccurate && s.approximate) {
      add('Включи точную геопозицию', 'Сейчас телефон отдаёт только примерное место — радар так никого не найдёт. Настройки → Vibin → Геопозиция → «Точная».',
          action: 'Настройки', onAction: LocationService.openSettings);
    } else if (s.active && s.location == LocationSyncState.inaccurate) {
      add('Уточняем геопозицию', 'Пока ты невидим для других. Включи Wi-Fi и отойди к окну — обычно хватает полминуты.',
          action: 'Ещё раз', onAction: ctl.retryLocation);
    } else if (s.active && s.location == LocationSyncState.stale) {
      add('Нужна свежая позиция', 'Не удалось получить актуальную геопозицию.',
          action: 'Ещё раз', onAction: ctl.retryLocation);
    }
    if (s.expired && !s.active) {
      add('Радар выключился', 'Прошло 30 минут. Включи снова, чтобы продолжить.',
          action: 'Включить', onAction: ctl.turnOn);
    }
    final err = s.error;
    if (err != null) {
      add(err.isNetwork ? 'Нет сети' : 'Ошибка', err.userMessage, action: 'Повторить', onAction: ctl.load);
    }
    return out;
  }
}

class _Header extends StatelessWidget {
  final String name;
  final String id;
  final String? avatarUrl;
  final int invites;
  const _Header({required this.name, required this.id, required this.avatarUrl, required this.invites});

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    final date = DateFormat('EEEE, d MMMM', 'ru').format(DateTime.now());
    return Row(children: [
      Semantics(
        button: true,
        label: 'Мой профиль',
        child: GestureDetector(
          onTap: () => context.go('/profile'),
          child: VibinAvatar(id: id, name: name, url: avatarUrl, size: 48, ring: vc.text),
        ),
      ),
      const SizedBox(width: VibinSpace.s),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(name.isEmpty ? 'Привет!' : 'Привет, $name',
              maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.display(VibinScale.h5, color: vc.text, weight: FontWeight.w700)),
          Text(date, style: VibinType.ui(13, color: vc.muted)),
        ]),
      ),
      RoundIconButton(
        icon: Icons.notifications_none_rounded,
        label: 'Приглашения',
        onTap: () => context.push('/invitations'),
        badge: invites > 0 ? CountBadge(invites) : null,
      ),
    ]);
  }
}

class _Hero extends StatelessWidget {
  final RadarState state;
  final VoidCallback onToggle;
  const _Hero({required this.state, required this.onToggle});

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    final active = state.active;
    final n = state.matchingUsersCount;
    final exp = state.availability?.expiresAt;
    final headline = !active
        ? 'Радар на паузе'
        : n == 0
            ? 'Ищем своих…'
            : '$n ${_plural(n, 'свой', 'своих', 'своих')} рядом';
    final stack = state.cards.take(2).toList();
    final rest = math.max(0, n - stack.length);

    // Минимум 172, но растёт по содержимому (крупный системный шрифт, узкие экраны).
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 172),
      child: TiltCard(
        maxTilt: 8,
        child: Container(
          color: VibinPalette.lavender,
          child: Stack(clipBehavior: Clip.none, children: [
            const Positioned(right: -18, top: -14, child: ClayAsterisk(size: 140)),
            Padding(
              padding: const EdgeInsets.fromLTRB(VibinSpace.l, VibinSpace.l, VibinSpace.l, VibinSpace.m),
              child: DepthLayer(
                depth: 0.6,
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(
                    // Доля ширины, а не 210 pt: место под звёздочку справа на любом экране.
                    width: math.min(260.0, MediaQuery.sizeOf(context).width * 0.56),
                    child: Text(headline,
                        maxLines: 2, overflow: TextOverflow.ellipsis, style: VibinType.display(VibinScale.h3, color: vc.onPastel)),
                  ),
                  const SizedBox(height: VibinSpace.xs),
                  // Обратный отсчёт тикает сам по себе — экран раз в секунду не пересобирается.
                  _SessionSub(
                      active: active,
                      expiresAt: exp,
                      style: VibinType.ui(13, color: vc.onPastel, weight: FontWeight.w700)),
                  const SizedBox(height: VibinSpace.m),
                  Row(children: [
                    if (active && stack.isNotEmpty)
                      DepthLayer(
                        depth: 1,
                        child: SizedBox(
                          height: 34,
                          width: 34.0 + (stack.length - 1 + (rest > 0 ? 1 : 0)) * 24,
                          child: Stack(children: [
                            for (var i = 0; i < stack.length; i++)
                              Positioned(
                                left: i * 24.0,
                                child: VibinAvatar(
                                    id: stack[i].userId,
                                    name: stack[i].displayName,
                                    url: stack[i].avatarUrl,
                                    size: 34,
                                    ring: VibinPalette.lavender),
                              ),
                            if (rest > 0)
                              Positioned(
                                left: stack.length * 24.0,
                                child: Container(
                                  width: 34,
                                  height: 34,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: vc.onPastel,
                                    border: Border.all(color: VibinPalette.lavender, width: 3),
                                  ),
                                  alignment: Alignment.center,
                                  child: Text('+$rest',
                                      style: VibinType.ui(11, color: VibinColors.dark.text, weight: FontWeight.w800)),
                                ),
                              ),
                          ]),
                        ),
                      ),
                    if (active && stack.isNotEmpty) const SizedBox(width: VibinSpace.s),
                    Semantics(
                      button: true,
                      label: active ? 'Поставить радар на паузу' : 'Включить радар',
                      child: GestureDetector(
                        onTap: state.busy ? null : onToggle,
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 40),
                          padding: const EdgeInsets.symmetric(horizontal: VibinSpace.m),
                          decoration: BoxDecoration(
                            color: active ? Colors.transparent : vc.onPastel,
                            borderRadius: BorderRadius.circular(VibinRadius.pill),
                            border: Border.all(color: vc.onPastel, width: 2),
                          ),
                          alignment: Alignment.center,
                          child: state.busy
                              ? SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2, color: active ? vc.onPastel : VibinPalette.butter))
                              : Text(active ? 'Пауза' : 'Включить',
                                  style: VibinType.ui(13,
                                      color: active ? vc.onPastel : VibinPalette.butter, weight: FontWeight.w800)),
                        ),
                      ),
                    ),
                  ]),
                ]),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

String _plural(int n, String one, String few, String many) {
  final m10 = n % 10, m100 = n % 100;
  if (m10 == 1 && m100 != 11) return one;
  if (m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14)) return few;
  return many;
}

class _RadiusPills extends StatelessWidget {
  final int selected;
  final bool enabled;
  final ValueChanged<int> onPick;
  const _RadiusPills({required this.selected, required this.enabled, required this.onPick});

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    return Row(
      children: [
        for (final r in kRadiusOptions)
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(right: r == kRadiusOptions.last ? 0 : VibinSpace.xs),
              child: Semantics(
                button: true,
                selected: r == selected,
                label: 'Радиус ${r >= 1000 ? '1 км' : '$r м'}',
                child: GestureDetector(
                  onTap: enabled ? () => onPick(r) : null,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    height: 58,
                    decoration: BoxDecoration(
                      color: r == selected ? vc.text : Colors.transparent,
                      borderRadius: BorderRadius.circular(VibinRadius.pill),
                      border: Border.all(color: r == selected ? vc.text : vc.line2, width: 2),
                    ),
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(horizontal: VibinSpace.xs),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Text('радиус',
                          style: VibinType.ui(VibinScale.micro, color: (r == selected ? vc.bg : vc.text).withValues(alpha: 0.7))),
                      Text(r >= 1000 ? '1 км' : '$r м',
                          style: VibinType.display(VibinScale.h6, color: r == selected ? vc.bg : vc.text, weight: FontWeight.w700)),
                    ]),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _Bento extends StatelessWidget {
  final RadarState state;
  const _Bento({required this.state});

  @override
  Widget build(BuildContext context) {
    final best = state.best;
    return SizedBox(
      height: 290,
      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(
          child: TiltCard(
            maxTilt: 5,
            onTap: () => context.push('/radar/map'),
            child: Container(
              color: VibinPalette.peach,
              padding: const EdgeInsets.all(VibinSpace.s),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('РАДАР', maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.label(context.vc.onPastel)),
                Expanded(
                  child: Center(
                    // На узких экранах (375 pt) колонка уже 150 — масштабируем вниз.
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Sonar(
                        people: state.active ? state.cards : const [],
                        active: state.active,
                        size: 150,
                      ),
                    ),
                  ),
                ),
                HandNote(state.active ? 'нажми — откроется карта' : 'включи радар',
                    size: 19, color: context.vc.onPastel, maxLines: 2),
              ]),
            ),
          ),
        ),
        const SizedBox(width: VibinSpace.s),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(child: _BestTile(card: best)),
            const SizedBox(height: VibinSpace.s),
            Expanded(
              child: Clipping(
                seed: 3,
                rotation: -2.5,
                tape: false,
                padding: const EdgeInsets.all(VibinSpace.s),
                // Текст вырезки целиком ужимается под высоту плитки, а не вылезает за неё.
                child: LayoutBuilder(builder: (context, box) => FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.topLeft,
                child: SizedBox(
                width: box.maxWidth,
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Container(
                    padding: const EdgeInsets.only(bottom: VibinSpace.xxs),
                    decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: VibinPalette.newsInk, width: 2))),
                    child: Text('ВЕСТИ РАЙОНА', maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.stamp(10, color: VibinPalette.newsInk)),
                  ),
                  const SizedBox(height: VibinSpace.xxs),
                  Text('Ты здесь не один.',
                      maxLines: 2, overflow: TextOverflow.ellipsis, style: VibinType.news(17, color: VibinPalette.newsInk)),
                  Text(
                      state.active
                          ? '${state.matchingUsersCount} ${_plural(state.matchingUsersCount, 'человек', 'человека', 'человек')} с твоим вайбом в радиусе ${state.radiusMeters >= 1000 ? '1 км' : '${state.radiusMeters} м'}'
                          : 'Включи радар — и узнаешь, кто рядом',
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: VibinType.news(11, italic: true, weight: FontWeight.w400, color: const Color(0xFF3A3A3A))),
                ]),
                ),
                )),
              ),
            ),
          ]),
        ),
      ]),
    );
  }
}

class _BestTile extends StatelessWidget {
  final DiscoveryCard? card;
  const _BestTile({required this.card});

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    final c = card;
    return TiltCard(
      maxTilt: 5,
      onTap: c == null ? null : () => context.push(c.isLegendary ? '/legendary/${c.userId}' : '/person/${c.userId}'),
      child: Container(
        color: VibinPalette.mint,
        padding: const EdgeInsets.all(VibinSpace.s),
        child: c == null
            ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('СОВПАДЕНИЕ', maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.label(vc.onPastel)),
                const Spacer(),
                Text('Пока пусто', maxLines: 2, overflow: TextOverflow.ellipsis, style: VibinType.display(VibinScale.h5, color: vc.onPastel)),
              ])
            : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Flexible(
                      child: Text('СОВПАДЕНИЕ',
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.label(vc.onPastel))),
                  const SizedBox(width: VibinSpace.xs),
                  // «ЛЕГЕНДАРНЫЙ» шире половины плитки на 375 pt — ужимаем, а не выталкиваем.
                  Flexible(
                    child: StickerIn(
                    rotation: -6,
                    child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: VibinSpace.xs, vertical: VibinSpace.xxs),
                      decoration: BoxDecoration(color: rarityColor(c.rarity), borderRadius: BorderRadius.circular(VibinRadius.sticker)),
                      child: Text(rarityTitle(c.rarity).toUpperCase(),
                          style: VibinType.stamp(9,
                              color: c.rarity == Rarity.common ? VibinColors.dark.text : vc.onPastel)),
                    ),
                    ),
                  ),
                  ),
                ]),
                const Spacer(),
                DepthLayer(
                  depth: 1,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(c.matchScore != null ? '${c.matchScore}%' : '${c.commonInterestCount} общ.',
                        style: VibinType.display(VibinScale.h3, color: vc.onPastel)),
                  ),
                ),
                Text('${c.displayName} · ${proximityTitle(c.proximity)}',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.ui(13, color: vc.onPastel, weight: FontWeight.w800)),
              ]),
      ),
    );
  }
}

/// Подпись под заголовком героя. Обратный отсчёт тикает раз в секунду только здесь,
/// а не через setState всего экрана радара.
class _SessionSub extends StatefulWidget {
  final bool active;
  final DateTime? expiresAt;
  final TextStyle style;
  const _SessionSub({required this.active, required this.expiresAt, required this.style});

  @override
  State<_SessionSub> createState() => _SessionSubState();
}

class _SessionSubState extends State<_SessionSub> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant _SessionSub old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    final need = widget.active && widget.expiresAt != null;
    if (need && _tick == null) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else if (!need) {
      _tick?.cancel();
      _tick = null;
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final exp = widget.expiresAt;
    String sub;
    if (!widget.active) {
      sub = 'тебя сейчас никто не видит';
    } else if (exp != null) {
      final left = exp.difference(DateTime.now());
      final m = left.inMinutes.clamp(0, 99);
      final sec = (left.inSeconds % 60).clamp(0, 59);
      sub = 'радар включён · ещё ${m.toString().padLeft(2, '0')}:${sec.toString().padLeft(2, '0')}';
    } else {
      sub = 'подними глаза, они рядом';
    }
    return Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: widget.style);
  }
}

/// Сонар: плавная развёртка 4 с, отметки вспыхивают, когда луч проходит над ними.
/// Положения отметок ДЕКОРАТИВНЫЕ (API не отдаёт координаты/направление) — стабильны по userId.
///
/// Слои: кольца и «ты» рисуются один раз; на кадр перерисовывается только луч и отметки
/// (свой RepaintBoundary, Paint'ы переиспользуются). Тикер стоит, когда радар выключен,
/// включено «уменьшение движения» или экран не виден (TickerMode).
class Sonar extends StatefulWidget {
  final List<DiscoveryCard> people;
  final bool active;
  final double size;
  const Sonar({super.key, required this.people, required this.active, this.size = 150});

  @override
  State<Sonar> createState() => _SonarState();
}

class _SonarState extends State<Sonar> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: VibinMotion.sonarTurn);
  List<_Blip> _blips = const [];
  bool _reduce = false;

  static const _ink = Color(0xFF16171D);

  @override
  void initState() {
    super.initState();
    _blips = _makeBlips(widget.people);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduce = MediaQuery.of(context).disableAnimations;
    _sync();
  }

  @override
  void didUpdateWidget(covariant Sonar old) {
    super.didUpdateWidget(old);
    if (!identical(old.people, widget.people)) _blips = _makeBlips(widget.people);
    _sync();
  }

  void _sync() {
    if (widget.active && !_reduce) {
      if (!_c.isAnimating) _c.repeat();
    } else {
      _c.stop();
    }
  }

  static List<_Blip> _makeBlips(List<DiscoveryCard> people) => [
        for (final p in people.take(8))
          _Blip(_hashAngle(p.userId), 0.38 + (_hash(p.userId) % 45) / 100, avatarColor(p.userId)),
      ];

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = Size.square(widget.size);
    return Semantics(
      label: widget.active ? 'Радар: ${widget.people.length} рядом' : 'Радар выключен',
      child: RepaintBoundary(
        child: CustomPaint(
          size: size,
          painter: const _SonarRingsPainter(ink: _ink),
          foregroundPainter: const _SonarCenterPainter(ink: _ink),
          child: RepaintBoundary(
            child: CustomPaint(
              size: size,
              painter: _SonarSweepPainter(
                anim: _c,
                active: widget.active,
                reduce: _reduce,
                blips: _blips,
                ink: _ink,
              ),
            ),
          ),
        ),
      ),
    );
  }

  static int _hash(String s) => s.codeUnits.fold<int>(7, (a, b) => (a * 31 + b) & 0x7fffffff);
  static double _hashAngle(String s) => (_hash(s) % 360) * math.pi / 180;
}

class _Blip {
  final double angle; // от верха по часовой, рад
  final double r; // доля радиуса
  final Color color;
  const _Blip(this.angle, this.r, this.color);
}

/// Статичные кольца сонара.
class _SonarRingsPainter extends CustomPainter {
  final Color ink;
  const _SonarRingsPainter({required this.ink});

  @override
  void paint(Canvas canvas, Size s) {
    final c = s.center(Offset.zero);
    final R = s.width / 2;
    final ring = Paint()
      ..color = ink.withValues(alpha: 0.55)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;
    canvas.drawCircle(c, R - 2, ring);
    canvas.drawCircle(c, R * 0.62, ring..strokeWidth = 2);
    canvas.drawCircle(c, R * 0.3, ring..color = ink.withValues(alpha: 0.35));
  }

  @override
  bool shouldRepaint(_SonarRingsPainter old) => old.ink != ink;
}

/// Статичная метка «ты» поверх луча и отметок.
class _SonarCenterPainter extends CustomPainter {
  final Color ink;
  const _SonarCenterPainter({required this.ink});

  @override
  void paint(Canvas canvas, Size s) {
    final c = s.center(Offset.zero);
    canvas.drawCircle(c, 20, Paint()..color = ink);
    final tp = TextPainter(
      text: TextSpan(text: 'ты', style: VibinType.display(VibinScale.h6, color: VibinPalette.butter)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, c - Offset(tp.width / 2, tp.height / 2));
    tp.dispose();
  }

  @override
  bool shouldRepaint(_SonarCenterPainter old) => old.ink != ink;
}

/// Луч и отметки — единственный слой, который перерисовывается на кадр.
/// Paint'ы и шейдер луча создаются один раз; поворот луча — поворот холста.
class _SonarSweepPainter extends CustomPainter {
  final Animation<double> anim;
  final bool active;
  final bool reduce;
  final List<_Blip> blips;
  final Color ink;
  _SonarSweepPainter({required this.anim, required this.active, required this.reduce, required this.blips, required this.ink})
      : super(repaint: anim);

  final Paint _trail = Paint();
  final Paint _beam = Paint()
    ..strokeWidth = 2.5
    ..strokeCap = StrokeCap.round;
  final Paint _ping = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2;
  final Paint _fill = Paint();
  final Paint _stroke = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2.5;
  double? _shaderFor;

  @override
  void paint(Canvas canvas, Size s) {
    final c = s.center(Offset.zero);
    final R = s.width / 2;
    final sweep = reduce ? 0.0 : anim.value * 2 * math.pi;

    if (active && !reduce) {
      // Шлейф луча: развёртка с затуханием назад. Шейдер с центром в (0, 0) — крутим холст.
      if (_shaderFor != R) {
        _shaderFor = R;
        _trail.shader = SweepGradient(
          startAngle: 0,
          endAngle: 2 * math.pi,
          colors: [ink.withValues(alpha: 0), ink.withValues(alpha: 0), ink.withValues(alpha: 0.32), ink.withValues(alpha: 0)],
          stops: const [0, 0.72, 0.995, 1],
        ).createShader(Rect.fromCircle(center: Offset.zero, radius: R - 3));
        _beam.color = ink;
      }
      canvas.save();
      canvas.translate(c.dx, c.dy);
      canvas.rotate(sweep - math.pi / 2);
      canvas.drawCircle(Offset.zero, R - 3, _trail);
      canvas.drawLine(Offset.zero, Offset(R - 3, 0), _beam);
      canvas.restore();
    }

    for (final b in blips) {
      // Сколько радиан прошло с момента, когда луч проходил над отметкой.
      var diff = (sweep - b.angle) % (2 * math.pi);
      if (diff < 0) diff += 2 * math.pi;
      final glow = reduce ? 1.0 : (diff < 1.4 ? 1 - diff / 1.4 * 0.78 : 0.22);
      final p = c + Offset(math.cos(b.angle - math.pi / 2), math.sin(b.angle - math.pi / 2)) * (R * b.r);
      final scale = reduce ? 1.0 : (diff < 0.25 ? 1.25 - diff : 1.0);
      if (!reduce && diff < 0.9) {
        _ping.color = ink.withValues(alpha: (0.6 - diff * 0.66).clamp(0.0, 1.0));
        canvas.drawCircle(p, 9 + diff * 18, _ping);
      }
      final a = glow.clamp(0.22, 1.0);
      _fill.color = b.color.withValues(alpha: a);
      canvas.drawCircle(p, 10 * scale, _fill);
      _stroke.color = ink.withValues(alpha: a);
      canvas.drawCircle(p, 10 * scale, _stroke);
    }
  }

  @override
  bool shouldRepaint(_SonarSweepPainter old) =>
      old.anim != anim || old.active != active || old.reduce != reduce || !identical(old.blips, blips) || old.ink != ink;
}

class _PersonRow extends StatelessWidget {
  final DiscoveryCard card;
  const _PersonRow({required this.card});

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    final c = card;
    return Padding(
      padding: const EdgeInsets.only(bottom: VibinSpace.s),
      child: Semantics(
        button: true,
        label: '${c.displayName}, ${proximityTitle(c.proximity)}',
        child: GestureDetector(
          onTap: () => context.push(c.isLegendary ? '/legendary/${c.userId}' : '/person/${c.userId}'),
          child: Container(
            padding: const EdgeInsets.all(VibinSpace.s),
            decoration: BoxDecoration(
              color: vc.surface,
              borderRadius: BorderRadius.circular(VibinRadius.card),
              border: Border.all(color: c.isLegendary ? VibinPalette.butter : vc.line, width: 2),
            ),
            child: Row(children: [
              VibinAvatar(id: c.userId, name: c.displayName, url: c.avatarUrl, size: 50),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Flexible(
                      child: Text(c.displayName,
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.ui(15, color: vc.text, weight: FontWeight.w800)),
                    ),
                    const SizedBox(width: VibinSpace.xs),
                    Text('· ${proximityTitle(c.proximity)}', maxLines: 1, style: VibinType.ui(12, color: vc.muted, weight: FontWeight.w700)),
                  ]),
                  const SizedBox(height: VibinSpace.xs),
                  Wrap(spacing: VibinSpace.xs, runSpacing: VibinSpace.xs, children: [
                    for (final i in c.commonInterests.take(3))
                      InterestChip(label: i.name, fill: categoryColor(i.category)),
                  ]),
                ]),
              ),
              const SizedBox(width: VibinSpace.xs),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: VibinSpace.xs, vertical: VibinSpace.xxs),
                decoration: BoxDecoration(color: rarityColor(c.rarity), borderRadius: BorderRadius.circular(VibinRadius.pill)),
                child: Text(
                  c.matchScore != null ? '${c.matchScore}%' : '${c.commonInterestCount}',
                  style: VibinType.display(VibinScale.h6,
                      color: c.rarity == Rarity.common ? VibinColors.dark.text : const Color(0xFF16171D),
                      weight: FontWeight.w700),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Сообщение об ошибке API для использования в других экранах этапа.
String apiMessage(Object e) => e is ApiError ? e.userMessage : 'Что-то пошло не так.';
