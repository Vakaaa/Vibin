import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/api_client.dart';
import '../../core/api/api_error.dart';
import '../../core/models/models.dart';
import '../../core/providers.dart';
import '../../core/theme/vibin_theme.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/depth.dart';
import '../../core/widgets/street.dart';

/// Карточка человека из поиска: «Эй, рядом свой человек!» + приглашение.
class PersonScreen extends ConsumerStatefulWidget {
  final String userId;
  const PersonScreen({super.key, required this.userId});

  @override
  ConsumerState<PersonScreen> createState() => _PersonScreenState();
}

class _PersonScreenState extends ConsumerState<PersonScreen> {
  DiscoveryCard? _card;
  ApiError? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final c = await ref.read(apiProvider).discoveryUser(widget.userId);
      if (mounted) setState(() {
        _card = c;
        _error = null;
        _loading = false;
      });
    } on ApiError catch (e) {
      if (mounted) setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(realtimeEventsProvider, (_, next) {
      final e = next.valueOrNull;
      if (e != null && e.name.startsWith('invitation.')) _load();
    });
    final vc = context.vc;
    final c = _card;
    return Scaffold(
      body: Stack(children: [
        SafeArea(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : c == null
                  ? _Unavailable(error: _error, onRetry: _load)
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                      children: [
                        Row(children: [
                          RoundIconButton(
                              icon: Icons.close_rounded,
                              label: 'Закрыть',
                              onTap: () => context.canPop() ? context.pop() : context.go('/radar')),
                          const Spacer(),
                          Flexible(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: HandNote('только что!', size: 22, color: vc.signalText),
                            ),
                          ),
                          const SizedBox(width: 8),
                          SafetyMenu(userId: c.userId, name: c.displayName),
                        ]),
                        const SizedBox(height: 12),
                        const RansomHeadline(),
                        const SizedBox(height: 16),
                        _ProfileCard(card: c),
                        const SizedBox(height: 12),
                        if (c.commonInterests.isNotEmpty) _InterestGrid(interests: c.commonInterests.take(4).toList()),
                        const SizedBox(height: VibinSpace.l),
                        if (c.commonInterests.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: VibinSpace.xs),
                            child: Clipping(
                              seed: 5,
                              rotation: 1.5,
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Container(
                                  padding: const EdgeInsets.only(bottom: VibinSpace.xxs),
                                  decoration: const BoxDecoration(
                                      border: Border(bottom: BorderSide(color: VibinPalette.newsInk, width: 2))),
                                  child: Text('С ЧЕГО НАЧАТЬ', style: VibinType.stamp(11, color: VibinPalette.newsInk)),
                                ),
                                const SizedBox(height: 8),
                                Text(icebreaker(c.commonInterests.first),
                                    style: VibinType.news(18, italic: true, color: VibinPalette.newsInk)),
                              ]),
                            ),
                          ),
                        const SizedBox(height: VibinSpace.xl),
                        InviteActions(card: c, onChanged: _load),
                      ],
                    ),
        ),
      ]),
    );
  }
}

/// Айсбрейкер по первому общему интересу.
String icebreaker(Interest i) => switch (i.category) {
      InterestCategory.music => '«Что у тебя сейчас в наушниках? Я до сих пор на ${i.name}»',
      InterestCategory.movies => '«Спроси, что для тебя значит ${i.name} — и что посмотреть дальше»',
      InterestCategory.books => '«Какую книгу из ${i.name} ты бы посоветовал(а) первой?»',
      InterestCategory.hobbies => '«Давно увлекаешься — ${i.name}? Где этим занимаешься?»',
    };

class _Unavailable extends StatelessWidget {
  final ApiError? error;
  final VoidCallback onRetry;
  const _Unavailable({required this.error, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final notFound = error?.status == 404;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(notFound ? 'Человек уже недоступен' : (error?.userMessage ?? 'Что-то пошло не так'),
              textAlign: TextAlign.center, style: VibinType.display(VibinScale.h4, color: context.vc.text)),
          const SizedBox(height: 8),
          if (notFound)
            Text('Он поставил радар на паузу или ушёл из радиуса.',
                textAlign: TextAlign.center, style: VibinType.ui(14, color: context.vc.muted)),
          const SizedBox(height: VibinSpace.l),
          VibinButton(notFound ? 'К радару' : 'Повторить',
              expand: false,
              kind: VibinButtonKind.outline,
              onPressed: notFound ? () => context.go('/radar') : onRetry),
        ]),
      ),
    );
  }
}

/// Заголовок-коллаж «ЭЙ, рядом СВОЙ ЧЕЛОВЕК!» — слова на разных клочках, влетают по очереди.
class RansomHeadline extends StatelessWidget {
  const RansomHeadline({super.key});

  @override
  Widget build(BuildContext context) {
    const ink = Color(0xFF16171D);
    Widget scrap(String t, Color bg, TextStyle st, double rot, int seed, int i) => StickerIn(
          rotation: rot,
          delay: Duration(milliseconds: 60 + i * 110),
          // Слово-клочок не шире строки: при крупном шрифте/узком экране ужимается.
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width - 40),
            child: FittedBox(
            fit: BoxFit.scaleDown,
            child: ClipPath(
            clipper: TornClipper(seed: seed, jag: 5),
            child: bg == VibinPalette.newsprint
                ? Newsprint(padding: const EdgeInsets.fromLTRB(VibinSpace.s, VibinSpace.xxs, VibinSpace.s, VibinSpace.xs), child: Text(t, style: st))
                : Container(color: bg, padding: const EdgeInsets.fromLTRB(VibinSpace.s, VibinSpace.xxs, VibinSpace.s, VibinSpace.xs), child: Text(t, style: st)),
          ),
            ),
          ),
        );
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        scrap('ЭЙ,', VibinPalette.butter, VibinType.display(32, color: ink), -5, 11, 0),
        scrap('рядом', VibinPalette.newsprint, VibinType.news(32, italic: true, color: ink), 3, 12, 1),
        scrap('СВОЙ', const Color(0xFFF6F5F1), VibinType.stamp(26, color: ink), -2, 13, 2),
        scrap('ЧЕЛОВЕК!', VibinPalette.coral, VibinType.display(VibinScale.h3, color: ink), 2, 14, 3),
      ],
    );
  }
}

class _ProfileCard extends StatelessWidget {
  final DiscoveryCard card;
  const _ProfileCard({required this.card});

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    final c = card;
    return TiltCard(
      maxTilt: 7,
      child: Container(
        color: VibinPalette.lavender,
        padding: const EdgeInsets.all(16),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          DepthLayer(depth: 1, child: VibinAvatar(id: c.userId, name: c.displayName, url: c.avatarUrl, size: 68, ring: vc.onPastel)),
          const SizedBox(width: VibinSpace.m),
          Expanded(
            child: DepthLayer(
              depth: 0.5,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(c.displayName,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: VibinType.display(VibinScale.h4, color: vc.onPastel, weight: FontWeight.w700)),
                const SizedBox(height: 4),
                Row(children: [
                  Icon(Icons.place_outlined, size: 16, color: vc.onPastel),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(proximityTitle(c.proximity),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: VibinType.ui(13, color: vc.onPastel, weight: FontWeight.w700)),
                  ),
                ]),
                if (c.bio.isNotEmpty) ...[
                  const SizedBox(height: VibinSpace.xs),
                  Text(c.bio, maxLines: 3, overflow: TextOverflow.ellipsis, style: VibinType.ui(13, color: vc.onPastel)),
                ],
              ]),
            ),
          ),
          const SizedBox(width: 8),
          DepthLayer(
            depth: 1.2,
            child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.24),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(c.matchScore != null ? '${c.matchScore}%' : '${c.commonInterestCount}',
                      style: VibinType.display(VibinScale.h3, color: vc.onPastel)),
                ),
              ),
              Text(c.matchScore != null ? 'совпадение' : 'общих', style: VibinType.ui(11, color: vc.onPastel, weight: FontWeight.w800)),
              const SizedBox(height: VibinSpace.xs),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: VibinSpace.xs, vertical: VibinSpace.xxs),
                decoration: BoxDecoration(color: rarityColor(c.rarity), borderRadius: BorderRadius.circular(VibinRadius.sticker)),
                child: Text(rarityTitle(c.rarity).toUpperCase(),
                    style: VibinType.stamp(9, color: c.rarity == Rarity.common ? VibinColors.dark.text : vc.onPastel)),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _InterestGrid extends StatelessWidget {
  final List<Interest> interests;
  const _InterestGrid({required this.interests});

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    return GridView.count(
      crossAxisCount: 2,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 10,
      crossAxisSpacing: 10,
      childAspectRatio: 2.1,
      children: [
        for (final i in interests)
          TiltCard(
            maxTilt: 9,
            child: Container(
              color: categoryColor(i.category),
              padding: const EdgeInsets.symmetric(horizontal: VibinSpace.m, vertical: VibinSpace.s),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
                Text(categoryTitle(i.category).toUpperCase(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: VibinType.label(vc.onPastel).copyWith(fontSize: VibinScale.micro)),
                const SizedBox(height: 4),
                DepthLayer(
                  depth: 1,
                  child: Text(i.name,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.display(VibinScale.h6, color: vc.onPastel, weight: FontWeight.w700)),
                ),
              ]),
            ),
          ),
      ],
    );
  }
}

/// Кнопки приглашения по invitationState. Используется и на экране легендарки.
class InviteActions extends ConsumerStatefulWidget {
  final DiscoveryCard card;
  final VoidCallback onChanged;
  const InviteActions({super.key, required this.card, required this.onChanged});

  @override
  ConsumerState<InviteActions> createState() => _InviteActionsState();
}

class _InviteActionsState extends ConsumerState<InviteActions> {
  String? _key; // Idempotency-Key текущей попытки (повтор после сбоя сети — тем же ключом)
  bool _busy = false;
  Invitation? _outgoing;
  Timer? _tick;
  String? _note;

  @override
  void initState() {
    super.initState();
    _loadOutgoing();
  }

  @override
  void didUpdateWidget(covariant InviteActions old) {
    super.didUpdateWidget(old);
    if (old.card.invitationId != widget.card.invitationId || old.card.invitationState != widget.card.invitationState) {
      _loadOutgoing();
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _loadOutgoing() async {
    _tick?.cancel();
    final id = widget.card.invitationId;
    if (widget.card.invitationState != InvitationState.outgoingPending || id == null) {
      if (mounted) setState(() => _outgoing = null);
      return;
    }
    try {
      final inv = await ref.read(apiProvider).invitation(id);
      if (!mounted) return;
      setState(() => _outgoing = inv);
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        if (_outgoing != null && !_outgoing!.expiresAt.isAfter(DateTime.now())) {
          _tick?.cancel();
          widget.onChanged();
        }
        setState(() {});
      });
    } catch (_) {}
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _note = null;
    });
    try {
      await action();
    } on ApiError catch (e) {
      if (mounted) _handle(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _handle(ApiError e) {
    switch (e.code) {
      case 'CONVERSATION_ALREADY_EXISTS':
        final cid = e.details['conversationId'] as String?;
        if (cid != null) {
          context.push('/chat/$cid');
          return;
        }
      case 'INVITATION_ALREADY_EXISTS':
        widget.onChanged();
        return;
      case 'INVITATION_COOLDOWN':
        final secs = (e.details['retryAfterSeconds'] as num?)?.toInt() ?? e.retryAfter?.inSeconds;
        setState(() => _note = secs == null ? 'Пока нельзя пригласить снова.' : 'Снова пригласить можно через ${_fmt(Duration(seconds: secs))}.');
        return;
      case 'MATCH_UNAVAILABLE':
        setState(() => _note = e.userMessage);
        widget.onChanged();
        return;
    }
    showError(context, e);
  }

  String _fmt(Duration d) {
    if (d.inHours >= 1) return '${d.inHours} ч ${d.inMinutes % 60} мин';
    if (d.inMinutes >= 1) return '${d.inMinutes} мин';
    return '${d.inSeconds} с';
  }

  @override
  Widget build(BuildContext context) {
    final api = ref.read(apiProvider);
    final c = widget.card;
    final vc = context.vc;
    final children = <Widget>[];

    switch (c.invitationState) {
      case InvitationState.none:
        children.add(VibinButton('Пригласить',
            loading: _busy,
            icon: const Icon(Icons.waving_hand_outlined),
            onPressed: () => _run(() async {
                  _key ??= ApiClient.newKey();
                  try {
                    await api.sendInvitation(c.userId, idempotencyKey: _key!);
                    _key = null;
                  } on ApiError catch (e) {
                    if (!e.isNetwork) _key = null;
                    rethrow;
                  }
                  widget.onChanged();
                })));
        children.add(Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text('Приглашение живёт 10 минут. Чат откроется, когда его примут.',
              textAlign: TextAlign.center, style: VibinType.ui(12, color: vc.muted)),
        ));
      case InvitationState.outgoingPending:
        final left = _outgoing?.expiresAt.difference(DateTime.now());
        final t = left == null || left.isNegative
            ? ''
            : ' · ${left.inMinutes.toString().padLeft(2, '0')}:${(left.inSeconds % 60).toString().padLeft(2, '0')}';
        children.add(Container(
          constraints: const BoxConstraints(minHeight: 56),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(VibinRadius.pill),
            border: Border.all(color: vc.line2, width: 2, style: BorderStyle.solid),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text('Ждём ответа$t', maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.ui(16, color: vc.text, weight: FontWeight.w800)),
        ));
        children.add(const SizedBox(height: VibinSpace.s));
        children.add(VibinButton('Отменить приглашение',
            kind: VibinButtonKind.outline,
            loading: _busy,
            onPressed: c.invitationId == null
                ? null
                : () => _run(() async {
                      await api.cancelInvitation(c.invitationId!);
                      widget.onChanged();
                    })));
      case InvitationState.incomingPending:
        children.add(Text('${c.displayName} зовёт пообщаться',
            textAlign: TextAlign.center, style: VibinType.hand(24, color: vc.signalText)));
        children.add(const SizedBox(height: VibinSpace.s));
        children.add(Row(children: [
          Expanded(
            child: VibinButton('Отклонить',
                kind: VibinButtonKind.outline,
                onPressed: _busy || c.invitationId == null
                    ? null
                    : () => _run(() async {
                          await api.declineInvitation(c.invitationId!);
                          widget.onChanged();
                        })),
          ),
          const SizedBox(width: VibinSpace.s),
          Expanded(
            child: VibinButton('Принять',
                loading: _busy,
                onPressed: c.invitationId == null
                    ? null
                    : () => _run(() async {
                          final r = await api.acceptInvitation(c.invitationId!);
                          if (mounted) context.push('/chat/${r.conversationId}');
                        })),
          ),
        ]));
      case InvitationState.connected:
        children.add(VibinButton('Открыть чат',
            icon: const Icon(Icons.arrow_forward_rounded),
            onPressed: c.conversationId == null ? null : () => context.push('/chat/${c.conversationId}')));
      case InvitationState.cooldown:
        children.add(const VibinButton('Пригласить', onPressed: null));
        children.add(Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text('Повторное приглашение пока закрыто — дай человеку время.',
              textAlign: TextAlign.center, style: VibinType.ui(12, color: vc.muted)),
        ));
    }
    if (_note != null) {
      children.add(Padding(
        padding: const EdgeInsets.only(top: VibinSpace.s),
        child: Text(_note!, textAlign: TextAlign.center, style: VibinType.ui(13, color: vc.text, weight: FontWeight.w700)),
      ));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
  }
}

/// Меню «⋯»: пожаловаться / заблокировать.
class SafetyMenu extends ConsumerWidget {
  final String userId;
  final String name;
  const SafetyMenu({super.key, required this.userId, required this.name});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return PopupMenuButton<String>(
      tooltip: 'Ещё',
      icon: Icon(Icons.more_horiz_rounded, color: context.vc.text),
      onSelected: (v) async {
        if (v == 'report') {
          await showReportSheet(context, ref, userId: userId, name: name);
        } else if (v == 'block') {
          final ok = await showDialog<bool>(
            context: context,
            builder: (d) => AlertDialog(
              title: Text('Заблокировать $name?'),
              content: const Text('Вы перестанете видеть друг друга в поиске, приглашения отменятся.'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Отмена')),
                TextButton(onPressed: () => Navigator.pop(d, true), child: const Text('Заблокировать')),
              ],
            ),
          );
          if (ok != true || !context.mounted) return;
          try {
            await ref.read(apiProvider).block(userId);
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Заблокировано')));
              context.canPop() ? context.pop() : context.go('/radar');
            }
          } on ApiError catch (e) {
            if (context.mounted) showError(context, e);
          }
        }
      },
      itemBuilder: (_) => const [
        PopupMenuItem(value: 'report', child: Text('Пожаловаться')),
        PopupMenuItem(value: 'block', child: Text('Заблокировать')),
      ],
    );
  }
}

/// Лист жалобы: причина + детали, POST /reports с Idempotency-Key.
Future<void> showReportSheet(BuildContext context, WidgetRef ref,
    {required String userId, required String name, String? messageId}) async {
  final details = TextEditingController();
  var reason = ReportReason.spam;
  String? key;
  var busy = false;
  const labels = {
    ReportReason.spam: 'Спам',
    ReportReason.harassment: 'Оскорбления или преследование',
    ReportReason.fakeProfile: 'Фейковый профиль',
    ReportReason.other: 'Другое',
  };
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: context.vc.surface,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(VibinRadius.card))),
    builder: (sheet) => StatefulBuilder(
      builder: (sheet, setS) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(sheet).viewInsets.bottom),
        // Скролл: с открытой клавиатурой на 375×667 лист не помещается.
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Пожаловаться на $name', style: VibinType.display(18, color: sheet.vc.text, weight: FontWeight.w700)),
          const SizedBox(height: 12),
          for (final r in ReportReason.values)
            RadioListTile<ReportReason>(
              value: r,
              groupValue: reason,
              onChanged: (v) => setS(() => reason = v!),
              title: Text(labels[r]!, style: VibinType.ui(15, color: sheet.vc.text)),
              contentPadding: EdgeInsets.zero,
            ),
          TextField(
            controller: details,
            maxLength: 1000,
            maxLines: 3,
            decoration: const InputDecoration(hintText: 'Подробности (необязательно)'),
          ),
          const SizedBox(height: 8),
          VibinButton('Отправить жалобу',
              loading: busy,
              onPressed: () async {
                setS(() => busy = true);
                key ??= ApiClient.newKey();
                try {
                  await ref.read(apiProvider).report(
                        reportedUserId: userId,
                        reason: reason,
                        details: details.text.trim(),
                        messageId: messageId,
                        idempotencyKey: key!,
                      );
                  if (sheet.mounted) Navigator.pop(sheet);
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Жалоба сохранена')));
                  }
                } on ApiError catch (e) {
                  if (!e.isNetwork) key = null;
                  setS(() => busy = false);
                  if (sheet.mounted) showError(sheet, e);
                }
              }),
        ]),
        ),
      ),
    ),
  );
  // Лист ещё анимирует закрытие и может перестроиться (клавиатура уходит) —
  // dispose сразу ломает TextField («used after being disposed»).
  Future.delayed(const Duration(milliseconds: 500), details.dispose);
}
