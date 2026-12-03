/// Only allow known server events and object IDs, never a route/URL from a push.
class PushMessage {
  final String id;
  final String type;
  final DateTime expiresAt;
  final String? invitationId;
  final String? conversationId;

  const PushMessage({
    required this.id,
    required this.type,
    required this.expiresAt,
    this.invitationId,
    this.conversationId,
  });

  bool isExpired(DateTime now) => !expiresAt.isAfter(now);

  String get label => switch (type) {
    'invitation_received' => 'Новое приглашение',
    'invitation_accepted' => 'Приглашение принято',
    _ => 'Новое сообщение',
  };

  static final _uuid = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
    caseSensitive: false,
  );

  static PushMessage? parse(Map<String, dynamic> data, {DateTime? now}) {
    final id = data['notificationId'];
    final type = data['type'];
    final rawExpiry = data['expiresAt'];
    if (id is! String || !_uuid.hasMatch(id) || rawExpiry is! String) {
      return null;
    }
    final expiry = DateTime.tryParse(rawExpiry);
    if (expiry == null || !expiry.isAfter(now ?? DateTime.now())) return null;
    final invitation = data['invitationId'];
    final conversation = data['conversationId'];
    if (type == 'invitation_received') {
      if (invitation is! String || !_uuid.hasMatch(invitation)) return null;
    } else if (type == 'invitation_accepted' || type == 'message_received') {
      if (conversation is! String || !_uuid.hasMatch(conversation)) return null;
    } else {
      return null;
    }
    return PushMessage(
      id: id,
      type: type as String,
      expiresAt: expiry,
      invitationId: invitation is String ? invitation : null,
      conversationId: conversation is String ? conversation : null,
    );
  }
}
