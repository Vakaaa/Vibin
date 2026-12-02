import '../../core/models/models.dart';

/// Локальное состояние сообщений одного диалога.
///
/// * REST и сокет объединяются по message.id и sequence, вывод — по sequence.
/// * [contiguous] — последний НЕПРЕРЫВНЫЙ sequence (не просто максимум): от него
///   идёт восстановление пропусков через afterSequence.
/// * Неподтверждённые сообщения хранятся по clientMessageId до ответа сервера.
class ChatStore {
  final Map<String, Message> _byId = {};
  final Map<int, String> _bySeq = {};
  final Map<String, Message> _pending = {}; // clientMessageId -> локальное сообщение
  int contiguous = 0;
  int _floor = 0; // начало загруженного непрерывного окна (для старой истории)

  /// Автор, чьи тексты стёрты (удалил аккаунт). Поздние пакеты не восстанавливают текст.
  String? purgedAuthor;

  bool get isEmpty => _byId.isEmpty && _pending.isEmpty;

  int get maxSequence => _bySeq.keys.fold(0, (a, b) => b > a ? b : a);

  /// Первичная загрузка последней страницы: считаем её непрерывной до конца.
  void resetWithLatest(List<Message> items) {
    _byId.clear();
    _bySeq.clear();
    contiguous = 0;
    _floor = 0;
    if (items.isEmpty) return;
    final seqs = items.map((m) => m.sequence).toList()..sort();
    _floor = seqs.first - 1;
    contiguous = _floor;
    merge(items);
  }

  /// Возвращает true, если обнаружен разрыв (пришло сообщение дальше contiguous+1).
  bool merge(Iterable<Message> items) {
    for (var m in items) {
      if (purgedAuthor != null && m.senderUserId == purgedAuthor) {
        m = _tomb(m);
      }
      final prev = _byId[m.id];
      if (prev != null && prev.isDeleted && !m.isDeleted) {
        m = _tomb(m); // не восстанавливаем стёртый текст
      }
      _byId[m.id] = m;
      _bySeq[m.sequence] = m.id;
      _pending.remove(m.clientMessageId);
    }
    while (_bySeq.containsKey(contiguous + 1)) {
      contiguous++;
    }
    // Есть сообщения дальше непрерывного участка — значит, пропуск.
    return _bySeq.keys.any((s) => s > contiguous);
  }

  /// Копия сообщения без текста (copyWith не умеет обнулять поле).
  static Message _tomb(Message m) => Message(
        id: m.id,
        conversationId: m.conversationId,
        senderUserId: m.senderUserId,
        clientMessageId: m.clientMessageId,
        sequence: m.sequence,
        text: null,
        isDeleted: true,
        createdAt: m.createdAt,
      );

  /// Более старая страница истории (добавляется в начало).
  void mergeOlder(List<Message> items) {
    if (items.isEmpty) return;
    final minSeq = items.map((m) => m.sequence).reduce((a, b) => a < b ? a : b);
    if (minSeq - 1 < _floor) _floor = minSeq - 1;
    merge(items);
  }

  void addPending(Message m) => _pending[m.clientMessageId] = m;

  void markPending(String clientMessageId, {required bool failed}) {
    final m = _pending[clientMessageId];
    if (m != null) _pending[clientMessageId] = m.copyWith(pending: !failed, failed: failed);
  }

  Message? pending(String clientMessageId) => _pending[clientMessageId];

  void removePending(String clientMessageId) => _pending.remove(clientMessageId);

  /// Стереть тексты удалённого собеседника из кэша.
  void purgeAuthor(String userId) {
    purgedAuthor = userId;
    for (final e in _byId.entries.toList()) {
      if (e.value.senderUserId == userId) _byId[e.key] = _tomb(e.value);
    }
  }

  /// Сообщения для вывода: по sequence, затем неподтверждённые.
  List<Message> get ordered {
    final list = _byId.values.toList()..sort((a, b) => a.sequence.compareTo(b.sequence));
    final p = _pending.values.toList()..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return [...list, ...p];
  }
}
