import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../../core/api/api_client.dart';
import '../../core/api/api_error.dart';
import '../../core/models/models.dart';
import '../../core/providers.dart';
import '../../core/realtime/realtime_client.dart';
import '../../core/theme/vibin_theme.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/street.dart';
import 'chat_store.dart';

const _uuid = Uuid();

/// Диалог. Отправка через REST с постоянным clientMessageId, сокет только ускоряет
/// получение; после переподключения пропуски восстанавливаются через afterSequence.
class ChatScreen extends ConsumerStatefulWidget {
  final String conversationId;
  const ChatScreen({super.key, required this.conversationId});

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen> {
  final _store = ChatStore();
  final _input = TextEditingController();
  final _scroll = ScrollController();
  Conversation? _conv;
  Object? _error;
  bool _loading = true;
  String? _olderCursor;
  bool _loadingOlder = false;
  bool _recovering = false;
  bool? _met;
  bool _metLoaded = false;
  bool _iBlocked = false;
  int _readSent = 0;
  Timer? _readTimer;
  StreamSubscription<RealtimeEvent>? _evSub;
  StreamSubscription<bool>? _connSub;

  ApiClient get _api => ref.read(apiProvider);
  String? get _myId => _api.session?.userId;

  @override
  void initState() {
    super.initState();
    final rt = ref.read(realtimeProvider);
    _evSub = rt.events.listen(_onEvent);
    _connSub = rt.connection.listen((c) {
      if (c && _conv != null) {
        _reloadConversation();
        _recover();
      }
    });
    _scroll.addListener(() {
      // Список перевёрнут: верх истории — это maxScrollExtent.
      if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 200) _loadOlder();
    });
    _load();
  }

  @override
  void dispose() {
    _evSub?.cancel();
    _connSub?.cancel();
    _readTimer?.cancel();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([
        _api.conversation(widget.conversationId),
        _api.messages(widget.conversationId),
      ]);
      final conv = results[0] as Conversation;
      final page = results[1] as MessagePage;
      if (conv.otherUser.isDeleted) _store.purgeAuthor(conv.otherUser.userId);
      _store.resetWithLatest(page.items);
      if (!mounted) return;
      setState(() {
        _conv = conv;
        _olderCursor = page.nextCursor;
        _readSent = conv.lastReadSequence;
        _loading = false;
      });
      _scheduleRead();
      _loadMeta();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Future<void> _loadMeta() async {
    final other = _conv?.otherUser;
    try {
      final met = await _api.meetingFeedback(widget.conversationId);
      if (mounted) setState(() {
        _met = met;
        _metLoaded = true;
      });
    } catch (_) {
      if (mounted) setState(() => _metLoaded = true);
    }
    if (other == null || other.isDeleted) return;
    // Знаем ли мы, что это МЫ заблокировали собеседника (кто кого — сервер не раскрывает).
    try {
      String? cursor;
      var pages = 0;
      do {
        final p = await _api.blocks(cursor: cursor);
        if (p.items.any((u) => u.userId == other.userId)) {
          if (mounted) setState(() => _iBlocked = true);
          return;
        }
        cursor = p.nextCursor;
        pages++;
      } while (cursor != null && pages < 5);
    } catch (_) {}
  }

  Future<void> _reloadConversation() async {
    try {
      final conv = await _api.conversation(widget.conversationId);
      final wasDeleted = _conv?.otherUser.isDeleted ?? false;
      if (!mounted) return;
      setState(() => _conv = conv);
      if (conv.otherUser.isDeleted && !wasDeleted) {
        // afterSequence не обновит старый кэш — стираем тексты и перечитываем историю.
        _store.purgeAuthor(conv.otherUser.userId);
        final page = await _api.messages(widget.conversationId);
        _store.resetWithLatest(page.items);
        if (mounted) setState(() => _olderCursor = page.nextCursor);
      }
    } on ApiError catch (e) {
      if (e.code == 'RESOURCE_NOT_FOUND' && mounted) context.go('/chats');
    } catch (_) {}
  }

  /// Догрузить всё после последнего непрерывного sequence.
  Future<void> _recover() async {
    if (_recovering) return;
    _recovering = true;
    try {
      var after = _store.contiguous;
      var guard = 0;
      while (guard++ < 20) {
        final page = await _api.messages(widget.conversationId, afterSequence: after);
        _store.merge(page.items);
        after = page.nextAfterSequence ?? _store.contiguous;
        if (!page.hasMore) break;
      }
      if (mounted) setState(() {});
      _scheduleRead();
    } on ApiError catch (e) {
      // Неверный номер — перечитываем последнюю страницу целиком.
      if (e.code == 'INVALID_SEQUENCE') {
        final page = await _api.messages(widget.conversationId);
        _store.resetWithLatest(page.items);
        if (mounted) setState(() => _olderCursor = page.nextCursor);
      }
    } catch (_) {
    } finally {
      _recovering = false;
    }
  }

  void _onEvent(RealtimeEvent e) {
    final name = e.name;
    final data = e.data;
    if (name == 'message.created') {
      final m = Message.fromJson(Map<String, dynamic>.from(data['message'] as Map));
      if (m.conversationId != widget.conversationId) return;
      final gap = _store.merge([m]);
      setState(() {});
      if (gap) _recover();
      _scheduleRead();
    } else if (name == 'conversation.updated' && data['conversationId'] == widget.conversationId) {
      _reloadConversation();
      _recover();
    } else if (name == 'conversation.read' && data['conversationId'] == widget.conversationId) {
      final seq = (data['lastReadSequence'] as num?)?.toInt() ?? 0;
      if (seq > _readSent) _readSent = seq;
      final total = (data['totalUnreadCount'] as num?)?.toInt();
      if (total != null) ref.read(totalUnreadProvider.notifier).state = total;
    }
  }

  Future<void> _loadOlder() async {
    final c = _olderCursor;
    if (c == null || _loadingOlder) return;
    _loadingOlder = true;
    try {
      final page = await _api.messages(widget.conversationId, cursor: c);
      _store.mergeOlder(page.items);
      if (mounted) setState(() => _olderCursor = page.nextCursor);
    } catch (_) {
    } finally {
      _loadingOlder = false;
    }
  }

  /// Отметка прочтения: только вперёд, с задержкой, на реально загруженное сообщение.
  void _scheduleRead() {
    _readTimer?.cancel();
    _readTimer = Timer(const Duration(milliseconds: 600), () async {
      final target = _store.contiguous;
      if (target <= _readSent || target == 0) return;
      try {
        final r = await _api.markRead(widget.conversationId, target);
        _readSent = r.lastReadSequence > _readSent ? r.lastReadSequence : _readSent;
        ref.read(totalUnreadProvider.notifier).state = r.totalUnreadCount;
      } catch (_) {}
    });
  }

  bool get _canSend => (_conv?.sendingAllowed ?? false);

  Future<void> _send([String? retryClientId]) async {
    final conv = _conv;
    final me = _myId;
    if (conv == null || me == null || !_canSend) return;
    String cid;
    String text;
    if (retryClientId != null) {
      final p = _store.pending(retryClientId);
      if (p == null) return;
      cid = retryClientId;
      text = p.text ?? '';
      _store.markPending(cid, failed: false);
    } else {
      text = _input.text;
      if (text.trim().isEmpty) return;
      if (text.characters.length > 2000) {
        showError(context, const ApiError(status: 400, code: 'VALIDATION_ERROR', message: ''));
        return;
      }
      cid = _uuid.v4(); // один раз на сообщение; повтор использует тот же ключ
      _store.addPending(Message(
        id: 'local-$cid',
        conversationId: conv.id,
        senderUserId: me,
        clientMessageId: cid,
        sequence: 1 << 31,
        text: text,
        isDeleted: false,
        createdAt: DateTime.now(),
        pending: true,
      ));
      _input.clear();
    }
    setState(() {});
    try {
      final saved = await _api.sendMessage(conv.id, clientMessageId: cid, text: text);
      final gap = _store.merge([saved]);
      if (mounted) setState(() {});
      if (gap) _recover();
      _scheduleRead();
    } on ApiError catch (e) {
      if (e.status == 403) {
        _store.markPending(cid, failed: true);
        await _reloadConversation();
      } else if (e.code == 'IDEMPOTENCY_CONFLICT') {
        _store.markPending(cid, failed: true);
      } else {
        // Сеть/сервер: оставляем тот же clientMessageId и текст для «Повторить».
        _store.markPending(cid, failed: true);
      }
      if (mounted) {
        setState(() {});
        if (!e.isNetwork) showError(context, e);
      }
    }
  }

  Future<void> _setMet(bool v) async {
    try {
      final r = await _api.setMeetingFeedback(widget.conversationId, v);
      if (mounted) setState(() => _met = r);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _toggleBlock() async {
    final other = _conv?.otherUser;
    if (other == null) return;
    final block = !_iBlocked;
    if (block) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('Заблокировать ${other.displayName}?'),
          content: const Text('Вы больше не сможете писать друг другу. История останется.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Отмена')),
            TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Заблокировать')),
          ],
        ),
      );
      if (ok != true) return;
    }
    try {
      if (block) {
        await _api.block(other.userId);
      } else {
        await _api.unblock(other.userId);
      }
      if (!mounted) return;
      setState(() => _iBlocked = block);
      await _reloadConversation();
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(block ? 'Пользователь заблокирован' : 'Блокировка снята')));
      }
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _report({String? messageId}) async {
    final other = _conv?.otherUser;
    if (other == null) return;
    final res = await showModalBottomSheet<(ReportReason, String, bool)>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.vc.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(VibinRadius.card))),
      builder: (_) => const _ReportSheet(),
    );
    if (res == null) return;
    final (reason, details, alsoBlock) = res;
    final key = ApiClient.newKey();
    try {
      await _api.report(
          reportedUserId: other.userId, reason: reason, details: details, messageId: messageId, idempotencyKey: key);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Жалоба сохранена')));
    } catch (e) {
      if (mounted) showError(context, e);
    }
    // Жалоба сама не блокирует: при выборе «и заблокировать» — отдельный вызов, частичный успех возможен.
    if (alsoBlock && !_iBlocked) {
      try {
        await _api.block(other.userId);
        if (mounted) setState(() => _iBlocked = true);
        await _reloadConversation();
      } catch (e) {
        if (mounted) showError(context, e);
      }
    }
  }

  void _messageActions(Message m) {
    final mine = m.senderUserId == _myId;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: context.vc.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(VibinRadius.card))),
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (m.text != null)
            ListTile(
              leading: const Icon(Icons.copy_rounded),
              title: const Text('Скопировать'),
              onTap: () {
                Clipboard.setData(ClipboardData(text: m.text!));
                Navigator.pop(c);
              },
            ),
          if (!mine && !m.pending && !m.id.startsWith('local-'))
            ListTile(
              leading: const Icon(Icons.flag_outlined),
              title: const Text('Пожаловаться на сообщение'),
              onTap: () {
                Navigator.pop(c);
                _report(messageId: m.id);
              },
            ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    final conv = _conv;
    return Scaffold(
      backgroundColor: vc.bg,
      body: Stack(fit: StackFit.expand, children: [
        SafeArea(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? ErrorState(error: _error!, onRetry: _load)
                  : Column(children: [
                      _header(conv!),
                      Expanded(child: _messages(conv)),
                      _composer(conv),
                    ]),
        ),
        const Positioned.fill(child: GrainOverlay()),
      ]),
    );
  }

  Widget _header(Conversation conv) {
    final vc = context.vc;
    final other = conv.otherUser;
    final name = other.isDeleted ? 'Удалённый аккаунт' : other.displayName;
    return Padding(
      padding: const EdgeInsets.fromLTRB(VibinSpace.m, VibinSpace.s, VibinSpace.xs, VibinSpace.s),
      child: Row(children: [
        RoundIconButton(
          icon: Icons.arrow_back_rounded,
          label: 'Назад',
          onTap: () => context.canPop() ? context.pop() : context.go('/chats'),
        ),
        const SizedBox(width: 12),
        VibinAvatar(id: other.userId, name: name, url: other.isDeleted ? null : other.avatarUrl, size: 46, ring: vc.text),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.display(VibinScale.h5, color: vc.text, weight: FontWeight.w700)),
            if (_iBlocked)
              Text('заблокирован', style: VibinType.ui(13, color: vc.muted, weight: FontWeight.w700))
            else if (!conv.sendingAllowed)
              Text('переписка недоступна', style: VibinType.ui(13, color: vc.muted, weight: FontWeight.w700)),
          ]),
        ),
        if (!other.isDeleted)
          PopupMenuButton<String>(
            tooltip: 'Действия',
            icon: Icon(Icons.more_vert_rounded, color: vc.text),
            color: vc.surface,
            onSelected: (v) {
              if (v == 'report') _report();
              if (v == 'block') _toggleBlock();
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'report', child: Text('Пожаловаться')),
              PopupMenuItem(value: 'block', child: Text(_iBlocked ? 'Разблокировать' : 'Заблокировать')),
            ],
          ),
      ]),
    );
  }

  Widget _messages(Conversation conv) {
    final vc = context.vc;
    final msgs = _store.ordered;
    // Перевёрнутый список: index 0 — самое новое внизу.
    final reversed = msgs.reversed.toList();
    // Стабильные ключи: clientMessageId не меняется при подтверждении сервером,
    // поэтому пузырь не пересоздаётся, а при вставке нового сообщения строки не «переезжают».
    final indexByKey = <String, int>{
      for (var j = 0; j < reversed.length; j++) reversed[j].clientMessageId: j + 1,
    };
    final header = <Widget>[
      Center(
        child: Padding(
          padding: const EdgeInsets.only(top: VibinSpace.xs, bottom: VibinSpace.s),
          child: Clipping(
            seed: 7,
            rotation: -2,
            padding: const EdgeInsets.fromLTRB(VibinSpace.m, VibinSpace.s, VibinSpace.m, VibinSpace.s),
            child: Column(children: [
              Text('ВЫ ПОЗНАКОМИЛИСЬ · ${DateFormat('d MMMM', 'ru').format(conv.createdAt)}',
                  textAlign: TextAlign.center,
                  style: VibinType.stamp(10, color: VibinPalette.newsInk)),
              const SizedBox(height: 4),
              Text('Начни с общего интереса', style: VibinType.news(14, color: VibinPalette.newsInk, italic: true)),
            ]),
          ),
        ),
      ),
    ];
    return ListView.builder(
      controller: _scroll,
      reverse: true,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      itemCount: reversed.length + 2,
      findChildIndexCallback: (key) => key is ValueKey<String> ? indexByKey[key.value] : null,
      itemBuilder: (_, i) {
        if (i == 0) return _meetingCard();
        if (i == reversed.length + 1) {
          return _olderCursor != null
              ? const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
              : Column(children: header);
        }
        final m = reversed[i - 1];
        final mine = m.senderUserId == _myId;
        return _Bubble(
          key: ValueKey<String>(m.clientMessageId),
          message: m,
          mine: mine,
          onLongPress: () => _messageActions(m),
          onRetry: m.failed ? () => _send(m.clientMessageId) : null,
          surface: vc.surface,
          line: vc.line,
          text: vc.text,
          muted: vc.muted,
        );
      },
    );
  }

  Widget _meetingCard() {
    if (!_metLoaded || _store.isEmpty) return const SizedBox(height: 4);
    final vc = context.vc;
    return Padding(
      padding: const EdgeInsets.only(top: VibinSpace.s, bottom: VibinSpace.xxs),
      child: PastelCard(
        color: VibinPalette.peach,
        child: _met == null
            ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Встретились вживую?', maxLines: 2, overflow: TextOverflow.ellipsis, style: VibinType.display(VibinScale.h5, color: vc.onPastel)),
                const SizedBox(height: 4),
                Text('Отметку видишь только ты.', style: VibinType.ui(13, color: vc.onPastel)),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(child: VibinButton('Да', kind: VibinButtonKind.dark, onPressed: () => _setMet(true))),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _OutlineDark(label: 'Пока нет', onTap: () => _setMet(false)),
                  ),
                ]),
              ])
            : Row(children: [
                Expanded(
                  child: Text(_met! ? 'Вы встретились вживую' : 'Пока не встречались',
                      style: VibinType.display(VibinScale.h5, color: vc.onPastel, weight: FontWeight.w700)),
                ),
                TextButton(
                  onPressed: () => _setMet(!_met!),
                  child: Text('Изменить', style: VibinType.ui(14, color: vc.onPastel, weight: FontWeight.w800)),
                ),
              ]),
      ),
    );
  }

  Widget _composer(Conversation conv) {
    final vc = context.vc;
    if (!conv.sendingAllowed) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: Container(
          height: 52,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(VibinRadius.pill),
            border: Border.all(color: vc.line2, width: 2),
          ),
          child: Text('Переписка недоступна', style: VibinType.ui(14, color: vc.muted, weight: FontWeight.w700)),
        ),
      );
    }
    const ice = ['Привет! Что слушаешь сейчас?', 'Что посоветуешь посмотреть?', 'Где тут лучший кофе?'];
    // Набор текста перестраивает только подсказки и кнопку отправки, а не весь экран со списком.
    return Column(mainAxisSize: MainAxisSize.min, children: [
      ValueListenableBuilder<TextEditingValue>(
        valueListenable: _input,
        builder: (context, value, child) => value.text.isEmpty ? child! : const SizedBox.shrink(),
        child: SizedBox(
          height: 48,
          child: ListView.separated(
            padding: const EdgeInsets.symmetric(horizontal: VibinSpace.m),
            scrollDirection: Axis.horizontal,
            itemCount: ice.length,
            separatorBuilder: (_, __) => const SizedBox(width: VibinSpace.xs),
            itemBuilder: (_, i) => ActionChip(
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              label: Text(ice[i], maxLines: 1, style: VibinType.ui(13, color: vc.text, weight: FontWeight.w700)),
              backgroundColor: Colors.transparent,
              side: BorderSide(color: vc.line2, width: 2),
              shape: const StadiumBorder(),
              onPressed: () {
                _input.text = ice[i];
                _input.selection = TextSelection.collapsed(offset: _input.text.length);
              },
            ),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(VibinSpace.m, VibinSpace.xs, VibinSpace.m, VibinSpace.m),
        child: Row(children: [
          Expanded(
            child: TextField(
              controller: _input,
              minLines: 1,
              maxLines: 5,
              maxLength: 2000,
              textCapitalization: TextCapitalization.sentences,
              style: VibinType.ui(15, color: vc.text),
              decoration: const InputDecoration(hintText: 'Напиши что-нибудь…', counterText: ''),
              onSubmitted: (_) => _send(),
            ),
          ),
          const SizedBox(width: VibinSpace.xs),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: _input,
            child: Container(
              width: 52,
              height: 52,
              decoration: const BoxDecoration(color: VibinPalette.butter, shape: BoxShape.circle),
              child: const Icon(Icons.arrow_forward_rounded, color: Color(0xFF16171D)),
            ),
            builder: (context, value, child) {
              final canSend = value.text.trim().isNotEmpty;
              return Semantics(
                button: true,
                label: 'Отправить',
                child: GestureDetector(
                  onTap: canSend ? () => _send() : null,
                  child: AnimatedOpacity(
                    opacity: canSend ? 1 : 0.5,
                    duration: const Duration(milliseconds: 150),
                    child: child,
                  ),
                ),
              );
            },
          ),
        ]),
      ),
    ]);
  }
}

class _OutlineDark extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  const _OutlineDark({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 56),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(VibinRadius.pill),
              border: Border.all(color: context.vc.onPastel, width: 2),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: VibinType.ui(16, color: context.vc.onPastel, weight: FontWeight.w800)),
          ),
        ),
      );
}

class _Bubble extends StatelessWidget {
  final Message message;
  final bool mine;
  final VoidCallback onLongPress;
  final VoidCallback? onRetry;
  final Color surface, line, text, muted;
  const _Bubble({
    super.key,
    required this.message,
    required this.mine,
    required this.onLongPress,
    required this.onRetry,
    required this.surface,
    required this.line,
    required this.text,
    required this.muted,
  });

  @override
  Widget build(BuildContext context) {
    final deleted = message.isDeleted || message.text == null;
    final body = deleted ? 'Сообщение удалено' : message.text!;
    const ink = Color(0xFF16171D);
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: GestureDetector(
          onLongPress: onLongPress,
          child: ConstrainedBox(
            // sizeOf: пузыри не перестраиваются на каждый кадр анимации клавиатуры (viewInsets).
            constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.78),
            child: Column(crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start, children: [
              AnimatedOpacity(
                opacity: message.pending ? 0.6 : 1,
                duration: const Duration(milliseconds: 200),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: VibinSpace.m, vertical: VibinSpace.s),
                  decoration: BoxDecoration(
                    color: mine ? VibinPalette.lavender : surface,
                    border: mine ? null : Border.all(color: line, width: 2),
                    // Единая система: карточный радиус, «хвост» — малый.
                    borderRadius: BorderRadius.only(
                      topLeft: const Radius.circular(VibinRadius.card),
                      topRight: const Radius.circular(VibinRadius.card),
                      bottomLeft: Radius.circular(mine ? VibinRadius.card : VibinRadius.small),
                      bottomRight: Radius.circular(mine ? VibinRadius.small : VibinRadius.card),
                    ),
                  ),
                  // Обычный текст, без интерпретации разметки.
                  child: Text(
                    body,
                    style: VibinType.ui(15,
                            color: deleted ? (mine ? ink.withValues(alpha: 0.6) : muted) : (mine ? ink : text),
                            weight: mine ? FontWeight.w600 : FontWeight.w500)
                        .copyWith(fontStyle: deleted ? FontStyle.italic : FontStyle.normal),
                  ),
                ),
              ),
              if (message.failed)
                TextButton.icon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh_rounded, size: 16, color: VibinPalette.coral),
                  label: Text('Не отправлено. Повторить', style: VibinType.ui(12, color: VibinPalette.coral, weight: FontWeight.w800)),
                )
              else if (message.pending)
                Padding(
                  padding: const EdgeInsets.only(top: 2, right: 4),
                  child: Text('отправка…', style: VibinType.ui(11, color: muted)),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _ReportSheet extends StatefulWidget {
  const _ReportSheet();

  @override
  State<_ReportSheet> createState() => _ReportSheetState();
}

class _ReportSheetState extends State<_ReportSheet> {
  ReportReason _reason = ReportReason.spam;
  bool _block = false;
  final _details = TextEditingController();

  @override
  void dispose() {
    _details.dispose();
    super.dispose();
  }

  String _title(ReportReason r) => switch (r) {
        ReportReason.spam => 'Спам',
        ReportReason.harassment => 'Оскорбления или домогательства',
        ReportReason.fakeProfile => 'Фейковый профиль',
        ReportReason.other => 'Другое',
      };

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      // Скролл: с клавиатурой лист выше экрана 375×667.
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Пожаловаться', style: VibinType.display(VibinScale.h4, color: vc.text)),
          const SizedBox(height: 12),
          RadioGroupFallback(
            values: ReportReason.values,
            selected: _reason,
            title: _title,
            onChanged: (r) => setState(() => _reason = r),
          ),
          TextField(
            controller: _details,
            maxLength: 1000,
            maxLines: 3,
            minLines: 1,
            style: VibinType.ui(14, color: vc.text),
            decoration: const InputDecoration(hintText: 'Подробности (необязательно)'),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _block,
            onChanged: (v) => setState(() => _block = v),
            title: Text('И заблокировать', style: VibinType.ui(15, color: vc.text, weight: FontWeight.w700)),
          ),
          const SizedBox(height: 8),
          VibinButton('Отправить жалобу',
              onPressed: () => Navigator.pop(context, (_reason, _details.text.trim(), _block))),
        ]),
        ),
      ),
    );
  }
}

/// Простой выбор одного варианта (без устаревших API Radio).
class RadioGroupFallback<T> extends StatelessWidget {
  final List<T> values;
  final T selected;
  final String Function(T) title;
  final ValueChanged<T> onChanged;
  const RadioGroupFallback(
      {super.key, required this.values, required this.selected, required this.title, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final vc = context.vc;
    return Column(
      children: values
          .map((v) => InkWell(
                onTap: () => onChanged(v),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: VibinSpace.s),
                  child: Row(children: [
                    Icon(v == selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                        color: v == selected ? VibinPalette.lavender : vc.muted),
                    const SizedBox(width: 12),
                    Expanded(child: Text(title(v), style: VibinType.ui(15, color: vc.text, weight: FontWeight.w600))),
                  ]),
                ),
              ))
          .toList(),
    );
  }
}
