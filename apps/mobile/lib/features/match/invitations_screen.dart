import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/api_error.dart';
import '../../core/models/models.dart';
import '../../core/providers.dart';
import '../../core/theme/vibin_theme.dart';
import '../../core/widgets/common.dart';

/// Входящие / исходящие приглашения. Живое обновление по событиям invitation.*.
class InvitationsScreen extends ConsumerStatefulWidget {
  const InvitationsScreen({super.key});

  @override
  ConsumerState<InvitationsScreen> createState() => _InvitationsScreenState();
}

class _InvitationsScreenState extends ConsumerState<InvitationsScreen> {
  bool _incoming = true;
  final Map<bool, List<Invitation>> _items = {true: [], false: []};
  final Map<bool, String?> _cursor = {true: null, false: null};
  final Map<bool, bool> _loaded = {true: false, false: false};
  bool _loading = false;
  ApiError? _error;
  final Set<String> _busy = {};
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _reload();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  /// Первая страница заново (списки живые), дедупликация по id.
  Future<void> _reload([bool? incoming]) async {
    final dir = incoming ?? _incoming;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final p = await ref.read(apiProvider).invitations(incoming: dir);
      if (!mounted) return;
      setState(() {
        _items[dir] = _dedupe(p.items);
        _cursor[dir] = p.nextCursor;
        _loaded[dir] = true;
      });
      if (dir) {
        ref.read(incomingInvitesProvider.notifier).state = p.items.where((i) => i.isPending).length;
      }
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _more() async {
    final dir = _incoming;
    final cur = _cursor[dir];
    if (cur == null || _loading) return;
    setState(() => _loading = true);
    try {
      final p = await ref.read(apiProvider).invitations(incoming: dir, cursor: cur);
      if (!mounted) return;
      setState(() {
        _items[dir] = _dedupe([..._items[dir]!, ...p.items]);
        _cursor[dir] = p.nextCursor;
      });
    } on ApiError catch (e) {
      if (e.code == 'INVALID_CURSOR') {
        await _reload(dir);
      } else if (mounted) {
        showError(context, e);
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<Invitation> _dedupe(List<Invitation> list) {
    final seen = <String>{};
    return [for (final i in list) if (seen.add(i.id)) i];
  }

  Future<void> _act(Invitation inv, Future<void> Function() fn) async {
    if (_busy.contains(inv.id)) return;
    setState(() => _busy.add(inv.id));
    try {
      await fn();
    } on ApiError catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy.remove(inv.id));
      await _reload(true);
      await _reload(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(realtimeEventsProvider, (_, next) {
      final e = next.valueOrNull;
      if (e != null && e.name.startsWith('invitation.')) {
        _reload(true);
        _reload(false);
      }
    });
    final vc = context.vc;
    final list = _items[_incoming]!;
    final api = ref.read(apiProvider);

    return Scaffold(
      body: SafeArea(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(children: [
              RoundIconButton(
                  icon: Icons.arrow_back_rounded,
                  label: 'Назад',
                  onTap: () => context.canPop() ? context.pop() : context.go('/radar')),
              const SizedBox(width: 12),
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text.rich(TextSpan(children: [
                    TextSpan(text: 'Приглашения', style: VibinType.display(VibinScale.h3, color: vc.text)),
                    TextSpan(text: '.', style: VibinType.display(VibinScale.h3, color: vc.signal)),
                  ])),
                ),
              ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(children: [
              for (final dir in [true, false])
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(right: dir ? 8 : 0),
                    child: Semantics(
                      button: true,
                      selected: _incoming == dir,
                      child: GestureDetector(
                        onTap: () {
                          setState(() => _incoming = dir);
                          if (!_loaded[dir]!) _reload(dir);
                        },
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 200),
                          height: 48,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: _incoming == dir ? vc.text : Colors.transparent,
                            borderRadius: BorderRadius.circular(VibinRadius.pill),
                            border: Border.all(color: _incoming == dir ? vc.text : vc.line2, width: 2),
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Text(dir ? 'Входящие' : 'Исходящие',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: VibinType.ui(14, color: _incoming == dir ? vc.bg : vc.text, weight: FontWeight.w800)),
                        ),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () => _reload(),
              child: _error != null && list.isEmpty
                  ? ListView(children: [const SizedBox(height: 80), ErrorState(error: _error!, onRetry: _reload)])
                  : !_loaded[_incoming]! && _loading
                      ? const Center(child: CircularProgressIndicator())
                      : list.isEmpty
                          ? ListView(children: [
                              const SizedBox(height: 100),
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 24),
                                child: Text(_incoming ? 'Пока никто не позвал' : 'Ты ещё никого не приглашал(а)',
                                    textAlign: TextAlign.center,
                                    style: VibinType.display(18, color: vc.text, weight: FontWeight.w700)),
                              ),
                              const SizedBox(height: 8),
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 24),
                                child: Text('Включи радар — свои найдутся',
                                    textAlign: TextAlign.center, style: VibinType.ui(14, color: vc.muted)),
                              ),
                            ])
                          : NotificationListener<ScrollNotification>(
                              onNotification: (n) {
                                if (n.metrics.pixels > n.metrics.maxScrollExtent - 200) _more();
                                return false;
                              },
                              child: ListView.builder(
                                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                                itemCount: list.length,
                                itemBuilder: (_, i) {
                                  final inv = list[i];
                                  final other = _incoming ? inv.sender : inv.recipient;
                                  final busy = _busy.contains(inv.id);
                                  return _InviteRow(
                                    inv: inv,
                                    other: other,
                                    incoming: _incoming,
                                    busy: busy,
                                    onAccept: () => _act(inv, () async {
                                      final r = await api.acceptInvitation(inv.id);
                                      if (mounted) context.push('/chat/${r.conversationId}');
                                    }),
                                    onDecline: () => _act(inv, () async => api.declineInvitation(inv.id)),
                                    onCancel: () => _act(inv, () async => api.cancelInvitation(inv.id)),
                                    onOpenChat: inv.conversationId == null
                                        ? null
                                        : () => context.push('/chat/${inv.conversationId}'),
                                  );
                                },
                              ),
                            ),
            ),
          ),
        ]),
      ),
    );
  }
}

class _InviteRow extends StatelessWidget {
  final Invitation inv;
  final PublicUser other;
  final bool incoming;
  final bool busy;
  final VoidCallback onAccept;
  final VoidCallback onDecline;
  final VoidCallback onCancel;
  final VoidCallback? onOpenChat;
  const _InviteRow({
    required this.inv,
    required this.other,
    required this.incoming,
    required this.busy,
    required this.onAccept,
    required this.onDecline,
    required this.onCancel,
    required this.onOpenChat,
  });

  String _status() {
    if (inv.isPending) {
      final left = inv.expiresAt.difference(DateTime.now());
      return 'ещё ${left.inMinutes.toString().padLeft(2, '0')}:${(left.inSeconds % 60).toString().padLeft(2, '0')}';
    }
    return switch (inv.status) {
      InvitationStatus.accepted => 'принято',
      InvitationStatus.declined => 'отклонено',
      InvitationStatus.cancelled => 'отменено',
      _ => 'истекло',
    };
  }

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    final pending = inv.isPending;
    return Padding(
      padding: const EdgeInsets.only(bottom: VibinSpace.s),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: vc.surface,
          borderRadius: BorderRadius.circular(VibinRadius.card),
          border: Border.all(color: pending ? vc.signal : vc.line, width: 2),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            VibinAvatar(id: other.userId, name: other.displayName, url: other.avatarUrl, size: 48),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(other.displayName,
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.ui(15, color: vc.text, weight: FontWeight.w800)),
                Text(_status(),
                    style: VibinType.ui(12, color: pending ? vc.signalText : vc.muted, weight: FontWeight.w700)),
              ]),
            ),
          ]),
          if (inv.commonInterests.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final i in inv.commonInterests.take(4)) InterestChip(label: i.name, fill: categoryColor(i.category)),
            ]),
          ],
          if (pending && incoming) ...[
            const SizedBox(height: VibinSpace.s),
            Row(children: [
              Expanded(child: VibinButton('Отклонить', kind: VibinButtonKind.outline, onPressed: busy ? null : onDecline)),
              const SizedBox(width: VibinSpace.s),
              Expanded(child: VibinButton('Принять', loading: busy, onPressed: onAccept)),
            ]),
          ] else if (pending && !incoming) ...[
            const SizedBox(height: VibinSpace.s),
            VibinButton('Отменить', kind: VibinButtonKind.outline, loading: busy, onPressed: onCancel),
          ] else if (inv.status == InvitationStatus.accepted && onOpenChat != null) ...[
            const SizedBox(height: VibinSpace.s),
            VibinButton('Открыть чат', onPressed: onOpenChat),
          ],
        ]),
      ),
    );
  }
}
