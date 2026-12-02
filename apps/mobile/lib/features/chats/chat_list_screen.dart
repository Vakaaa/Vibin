import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../core/models/models.dart';
import '../../core/providers.dart';
import '../../core/theme/vibin_theme.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/street.dart';

/// Список диалогов: GET /conversations (+ пагинация), «Сейчас рядом» из /discovery,
/// стикер «ВСТРЕТИЛИСЬ» по meeting-feedback. Обновляется по событиям сокета.
class ChatListScreen extends ConsumerStatefulWidget {
  const ChatListScreen({super.key});

  @override
  ConsumerState<ChatListScreen> createState() => _ChatListScreenState();
}

class _ChatListScreenState extends ConsumerState<ChatListScreen> {
  final _items = <Conversation>[];
  String? _cursor;
  bool _loading = true;
  bool _loadingMore = false;
  Object? _error;
  List<DiscoveryCard> _nearby = const [];
  final Map<String, bool?> _met = {};
  final Set<String> _metRequested = {};
  // Ответы meeting-feedback копим и применяем одним setState, а не по одному на строку.
  final Map<String, bool?> _metPending = {};
  Timer? _metFlush;
  StreamSubscription? _evSub;
  StreamSubscription<bool>? _connSub;
  final _scroll = ScrollController();
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    final rt = ref.read(realtimeProvider);
    _evSub = rt.events.listen((e) {
      if (e.name == 'message.created' || e.name == 'conversation.updated' || e.name == 'conversation.read') {
        _scheduleReload();
      }
    });
    _connSub = rt.connection.listen((c) {
      if (c) _scheduleReload();
    });
    _scroll.addListener(() {
      if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 300) _loadMore();
    });
    _reload();
    _loadNearby();
  }

  @override
  void dispose() {
    _evSub?.cancel();
    _connSub?.cancel();
    _debounce?.cancel();
    _metFlush?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _scheduleReload() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), _reload);
  }

  Future<void> _reload() async {
    try {
      final r = await ref.read(apiProvider).conversations();
      if (!mounted) return;
      setState(() {
        // Первая страница заменяет начало списка; дубли убираем по id.
        final fresh = r.items;
        final ids = fresh.map((c) => c.id).toSet();
        final rest = _items.where((c) => !ids.contains(c.id)).toList();
        _items
          ..clear()
          ..addAll(fresh)
          ..addAll(_cursor == null ? const [] : rest);
        if (_items.length == fresh.length) _cursor = r.nextCursor;
        _loading = false;
        _error = null;
      });
      ref.read(totalUnreadProvider.notifier).state = r.totalUnreadCount;
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        if (_items.isEmpty) _error = e;
      });
    }
  }

  Future<void> _loadMore() async {
    final c = _cursor;
    if (c == null || _loadingMore) return;
    _loadingMore = true;
    try {
      final r = await ref.read(apiProvider).conversations(cursor: c);
      if (!mounted) return;
      setState(() {
        final ids = _items.map((e) => e.id).toSet();
        _items.addAll(r.items.where((e) => !ids.contains(e.id)));
        _cursor = r.nextCursor;
      });
    } catch (_) {
      // Тихо: повтор при следующей прокрутке.
    } finally {
      _loadingMore = false;
    }
  }

  Future<void> _loadNearby() async {
    try {
      final av = await ref.read(apiProvider).availability();
      if (!av.isActive) return;
      final page = await ref.read(apiProvider).discovery(limit: 20);
      if (!mounted) return;
      setState(() => _nearby = page.items.where((c) => c.invitationState == InvitationState.connected).toList());
    } catch (_) {
      // Поиск выключен или позиция устарела — просто не показываем ряд.
    }
  }

  void _ensureMet(String conversationId) {
    if (_metRequested.contains(conversationId)) return;
    _metRequested.add(conversationId);
    ref.read(apiProvider).meetingFeedback(conversationId).then((v) {
      if (!mounted) return;
      _metPending[conversationId] = v;
      _metFlush ??= Timer(const Duration(milliseconds: 120), _flushMet);
    }).catchError((_) {});
  }

  void _flushMet() {
    _metFlush = null;
    if (!mounted || _metPending.isEmpty) return;
    // UI зависит только от `== true`: перестраиваемся, лишь если стикер где-то появился/пропал.
    final changed = _metPending.entries.any((e) => (_met[e.key] == true) != (e.value == true));
    _met.addAll(_metPending);
    _metPending.clear();
    if (changed) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    return Scaffold(
      backgroundColor: vc.bg,
      body: SafeArea(
        bottom: false,
        child: RefreshIndicator(
          onRefresh: () async {
            _cursor = null;
            await Future.wait([_reload(), _loadNearby()]);
          },
          child: CustomScrollView(
            controller: _scroll,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
                sliver: SliverToBoxAdapter(
                  child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                    Text.rich(TextSpan(children: [
                      TextSpan(text: 'Чаты', style: VibinType.display(VibinScale.h2, color: vc.text)),
                      TextSpan(text: '.', style: VibinType.display(VibinScale.h2, color: vc.signal)),
                    ])),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(bottom: VibinSpace.xs),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerRight,
                          child: HandNote('пишите и встречайтесь', size: 20),
                        ),
                      ),
                    ),
                  ]),
                ),
              ),
              if (_nearby.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('СЕЙЧАС РЯДОМ', style: VibinType.label(vc.muted)),
                      const SizedBox(height: VibinSpace.s),
                      SizedBox(
                        height: 100,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: _nearby.length,
                          separatorBuilder: (_, __) => const SizedBox(width: VibinSpace.s),
                          itemBuilder: (_, i) {
                            final c = _nearby[i];
                            return _NearbyToken(
                              card: c,
                              phase: i * 0.37,
                              onTap: c.conversationId == null ? null : () => context.push('/chat/${c.conversationId}'),
                            );
                          },
                        ),
                      ),
                    ]),
                  ),
                ),
              if (_loading)
                const SliverFillRemaining(child: Center(child: CircularProgressIndicator()))
              else if (_error != null)
                SliverFillRemaining(child: ErrorState(error: _error!, onRetry: _reload))
              else if (_items.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 24, 24, 120),
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Clipping(
                        seed: 4,
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('ПОКА ТИХО', style: VibinType.stamp(10, color: VibinPalette.newsInk)),
                          const SizedBox(height: VibinSpace.xs),
                          Text('Диалог появится, когда кто-то примет твоё приглашение.',
                              style: VibinType.news(16, color: VibinPalette.newsInk)),
                        ]),
                      ),
                      const SizedBox(height: 20),
                      VibinButton('На радар', onPressed: () => context.go('/radar'), expand: false),
                    ]),
                  ),
                )
              else
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(16, 8, 16, math.max(112.0, MediaQuery.paddingOf(context).bottom + 20)),
                  sliver: SliverList.separated(
                    itemCount: _items.length,
                    separatorBuilder: (_, __) => const SizedBox(height: VibinSpace.xs),
                    itemBuilder: (_, i) {
                      final c = _items[i];
                      _ensureMet(c.id);
                      return _ConversationRow(
                        key: ValueKey(c.id),
                        conversation: c,
                        met: _met[c.id] == true,
                        myId: ref.read(apiProvider).session?.userId,
                        onTap: () async {
                          await context.push('/chat/${c.id}');
                          _scheduleReload();
                        },
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Объёмный жетон человека рядом, медленно плавает.
class _NearbyToken extends StatefulWidget {
  final DiscoveryCard card;
  final double phase;
  final VoidCallback? onTap;
  const _NearbyToken({required this.card, required this.phase, this.onTap});

  @override
  State<_NearbyToken> createState() => _NearbyTokenState();
}

class _NearbyTokenState extends State<_NearbyToken> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 6));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // С «уменьшить движение» тикер не крутим вовсе.
    if (MediaQuery.disableAnimationsOf(context)) {
      _c.stop();
    } else if (!_c.isAnimating) {
      _c.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    final reduce = MediaQuery.disableAnimationsOf(context);
    final c = widget.card;
    return Semantics(
      button: widget.onTap != null,
      label: c.displayName,
      child: GestureDetector(
        onTap: widget.onTap,
        child: RepaintBoundary(
          child: AnimatedBuilder(
          animation: _c,
          builder: (_, child) {
            final t = reduce ? 0.5 : Curves.easeInOut.transform((_c.value + widget.phase) % 1);
            return Transform.translate(offset: Offset(0, -4 * t), child: child);
          },
          // Содержимое жетона растеризуется один раз; в кадре меняется только сдвиг слоя.
          child: RepaintBoundary(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: vc.signal, width: 2.5),
                boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.35), blurRadius: 10, offset: const Offset(0, 6))],
              ),
              padding: const EdgeInsets.all(3),
              child: Stack(children: [
                VibinAvatar(id: c.userId, name: c.displayName, url: c.avatarUrl, size: 54),
                // Объёмное затенение жетона.
                Positioned.fill(
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: RadialGradient(
                          center: const Alignment(-0.4, -0.5),
                          colors: [Colors.white.withValues(alpha: 0.35), Colors.black.withValues(alpha: 0.2)],
                        ),
                      ),
                    ),
                  ),
                ),
              ]),
            ),
            const SizedBox(height: VibinSpace.xxs),
            SizedBox(
              width: 70,
              child: Text(c.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: VibinType.ui(12, color: vc.text, weight: FontWeight.w700)),
            ),
          ]),
          ),
        ),
        ),
      ),
    );
  }
}

class _ConversationRow extends StatefulWidget {
  final Conversation conversation;
  final bool met;
  final String? myId;
  final VoidCallback onTap;
  const _ConversationRow({super.key, required this.conversation, required this.met, required this.myId, required this.onTap});

  @override
  State<_ConversationRow> createState() => _ConversationRowState();
}

class _ConversationRowState extends State<_ConversationRow> {
  bool _down = false;

  String _time(DateTime d) {
    final now = DateTime.now();
    if (d.year == now.year && d.month == now.month && d.day == now.day) return DateFormat.Hm('ru').format(d);
    final y = now.subtract(const Duration(days: 1));
    if (d.year == y.year && d.month == y.month && d.day == y.day) return 'вчера';
    return DateFormat('d MMM', 'ru').format(d);
  }

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    final c = widget.conversation;
    final other = c.otherUser;
    final last = c.lastMessage;
    final String preview;
    if (other.isDeleted && last != null && last.senderUserId == other.userId) {
      preview = 'Сообщение удалено';
    } else if (last == null) {
      preview = 'Напиши первым';
    } else if (last.isDeleted || last.text == null) {
      preview = 'Сообщение удалено';
    } else {
      preview = (last.senderUserId == widget.myId ? 'Ты: ' : '') + last.text!.replaceAll('\n', ' ');
    }
    final name = other.isDeleted ? 'Удалённый аккаунт' : other.displayName;
    return Semantics(
      button: true,
      label: '$name. $preview${c.unreadCount > 0 ? '. Непрочитанных: ${c.unreadCount}' : ''}',
      child: GestureDetector(
        onTapDown: (_) => setState(() => _down = true),
        onTapUp: (_) => setState(() => _down = false),
        onTapCancel: () => setState(() => _down = false),
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: VibinMotion.easeOut,
          transform: Matrix4.translationValues(0.0, _down ? 1.0 : 0.0, 0.0)..scale(_down ? 0.985 : 1.0),
          transformAlignment: Alignment.center,
          padding: const EdgeInsets.all(VibinSpace.s),
          decoration: BoxDecoration(
            color: vc.surface,
            borderRadius: BorderRadius.circular(VibinRadius.card),
            border: Border.all(color: vc.line, width: 2),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: _down ? 0.1 : 0.22),
                blurRadius: _down ? 6 : 16,
                offset: Offset(0, _down ? 2 : 8),
              ),
            ],
          ),
          child: Stack(clipBehavior: Clip.none, children: [
            Row(children: [
              VibinAvatar(id: other.userId, name: name, url: other.isDeleted ? null : other.avatarUrl, size: 50),
              const SizedBox(width: VibinSpace.s),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: VibinType.ui(15, color: vc.text, weight: FontWeight.w800)),
                  const SizedBox(height: 2),
                  Text(preview,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: VibinType.ui(13, color: c.unreadCount > 0 ? vc.text : vc.muted)),
                ]),
              ),
              const SizedBox(width: VibinSpace.xs),
              Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Text(_time(last?.createdAt ?? c.createdAt), maxLines: 1, style: VibinType.ui(12, color: vc.muted, weight: FontWeight.w700)),
                const SizedBox(height: VibinSpace.xs),
                if (c.unreadCount > 0)
                  Container(
                    constraints: const BoxConstraints(minWidth: 22, minHeight: 22),
                    padding: const EdgeInsets.symmetric(horizontal: VibinSpace.xs),
                    decoration: BoxDecoration(color: vc.signal, borderRadius: BorderRadius.circular(VibinRadius.pill)),
                    alignment: Alignment.center,
                    child: Text(c.unreadCount > 99 ? '99+' : '${c.unreadCount}',
                        style: VibinType.ui(11, color: vc.onPastel, weight: FontWeight.w800)),
                  ),
              ]),
            ]),
            if (widget.met)
              Positioned(
                right: 60,
                top: -16,
                child: StickerIn(
                  rotation: 8,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: VibinSpace.xs, vertical: VibinSpace.xxs),
                    decoration: BoxDecoration(color: VibinPalette.sage, borderRadius: BorderRadius.circular(VibinRadius.sticker)),
                    child: Text('ВСТРЕТИЛИСЬ', style: VibinType.stamp(9, color: const Color(0xFF16171D))),
                  ),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}
