// Модели ответов API Vibin 0.8.0. Поля и enum — по docs/api/openapi.json.
// Разбор вручную, без кодогенерации, чтобы проект собирался без build_runner.

DateTime? _date(dynamic v) => v == null ? null : DateTime.parse(v as String).toLocal();

enum InterestCategory { music, movies, books, hobbies }

InterestCategory _category(String s) => InterestCategory.values.firstWhere(
      (e) => e.name == s,
      orElse: () => InterestCategory.hobbies,
    );

class Interest {
  final String id;
  final String name;
  final InterestCategory category;
  const Interest({required this.id, required this.name, required this.category});

  factory Interest.fromJson(Map<String, dynamic> j) => Interest(
        id: j['id'] as String,
        name: j['name'] as String,
        category: _category(j['category'] as String),
      );
}

class Session {
  final String accessToken;
  final DateTime accessTokenExpiresAt;
  final String refreshToken;
  final DateTime refreshTokenExpiresAt;
  final String userId;
  final bool profileComplete;

  const Session({
    required this.accessToken,
    required this.accessTokenExpiresAt,
    required this.refreshToken,
    required this.refreshTokenExpiresAt,
    required this.userId,
    required this.profileComplete,
  });

  factory Session.fromJson(Map<String, dynamic> j) => Session(
        accessToken: j['accessToken'] as String,
        accessTokenExpiresAt: _date(j['accessTokenExpiresAt'])!,
        refreshToken: j['refreshToken'] as String,
        refreshTokenExpiresAt: _date(j['refreshTokenExpiresAt'])!,
        userId: j['userId'] as String,
        profileComplete: j['profileComplete'] as bool? ?? false,
      );

  Map<String, dynamic> toJson() => {
        'accessToken': accessToken,
        'accessTokenExpiresAt': accessTokenExpiresAt.toUtc().toIso8601String(),
        'refreshToken': refreshToken,
        'refreshTokenExpiresAt': refreshTokenExpiresAt.toUtc().toIso8601String(),
        'userId': userId,
        'profileComplete': profileComplete,
      };

  Session copyWith({bool? profileComplete}) => Session(
        accessToken: accessToken,
        accessTokenExpiresAt: accessTokenExpiresAt,
        refreshToken: refreshToken,
        refreshTokenExpiresAt: refreshTokenExpiresAt,
        userId: userId,
        profileComplete: profileComplete ?? this.profileComplete,
      );
}

class MyProfile {
  final String id;
  final String displayName;
  final String bio;
  final String? avatarUrl;
  final List<Interest> interests;
  final bool profileComplete;

  const MyProfile({
    required this.id,
    required this.displayName,
    required this.bio,
    required this.avatarUrl,
    required this.interests,
    required this.profileComplete,
  });

  factory MyProfile.fromJson(Map<String, dynamic> j) => MyProfile(
        id: j['id'] as String,
        displayName: (j['displayName'] as String?) ?? '',
        bio: (j['bio'] as String?) ?? '',
        avatarUrl: j['avatarUrl'] as String?,
        interests: ((j['interests'] as List?) ?? const [])
            .map((e) => Interest.fromJson(e as Map<String, dynamic>))
            .toList(),
        profileComplete: j['profileComplete'] as bool? ?? false,
      );
}

enum AvailabilityStatus { active, paused, expired }

enum LocationStatus { missing, fresh, stale, inaccurate }

class Availability {
  final String? id;
  final AvailabilityStatus status;
  final int radiusMeters;
  final DateTime? expiresAt;
  final LocationStatus locationStatus;
  final DateTime? locationValidUntil;

  const Availability({
    required this.id,
    required this.status,
    required this.radiusMeters,
    required this.expiresAt,
    required this.locationStatus,
    required this.locationValidUntil,
  });

  bool get isActive => status == AvailabilityStatus.active;

  factory Availability.fromJson(Map<String, dynamic> j) => Availability(
        id: j['id'] as String?,
        status: AvailabilityStatus.values.byName(j['status'] as String),
        radiusMeters: (j['radiusMeters'] as num?)?.toInt() ?? 100,
        expiresAt: _date(j['expiresAt']),
        locationStatus: LocationStatus.values.byName((j['locationStatus'] as String?) ?? 'missing'),
        locationValidUntil: _date(j['locationValidUntil']),
      );
}

/// Допустимые радиусы поиска на сервере.
const List<int> kRadiusOptions = [50, 100, 300, 1000];

enum Proximity { nearby, within1km }

Proximity _proximity(String s) => s == 'nearby' ? Proximity.nearby : Proximity.within1km;

enum InvitationState { none, incomingPending, outgoingPending, connected, cooldown }

InvitationState _invState(String s) => switch (s) {
      'incoming_pending' => InvitationState.incomingPending,
      'outgoing_pending' => InvitationState.outgoingPending,
      'connected' => InvitationState.connected,
      'cooldown' => InvitationState.cooldown,
      _ => InvitationState.none,
    };

/// Редкость совпадения. Пока backend не отдаёт matchScore/rarity,
/// считаем по числу общих интересов (временное правило, см. Rarity.fromCard).
enum Rarity { common, rare, epic, legendary }

class DiscoveryCard {
  final String userId;
  final String displayName;
  final String bio;
  final String? avatarUrl;
  final List<Interest> commonInterests;
  final int commonInterestCount;
  final Proximity proximity;
  final InvitationState invitationState;
  final String? invitationId;
  final String? conversationId;

  /// Появится, когда backend добавит поле matchScore (0–99). Иначе null.
  final int? matchScore;

  /// Появится, когда backend добавит поле rarity. Иначе вычисляется на клиенте.
  final Rarity rarity;

  const DiscoveryCard({
    required this.userId,
    required this.displayName,
    required this.bio,
    required this.avatarUrl,
    required this.commonInterests,
    required this.commonInterestCount,
    required this.proximity,
    required this.invitationState,
    required this.invitationId,
    required this.conversationId,
    required this.matchScore,
    required this.rarity,
  });

  bool get isLegendary => rarity == Rarity.legendary;

  factory DiscoveryCard.fromJson(Map<String, dynamic> j) {
    final count = (j['commonInterestCount'] as num?)?.toInt() ?? 0;
    final proximity = _proximity((j['proximity'] as String?) ?? 'within_1km');
    final score = (j['matchScore'] as num?)?.toInt();
    final rarityRaw = j['rarity'] as String?;
    final Rarity rarity;
    if (rarityRaw != null) {
      rarity = Rarity.values.byName(rarityRaw);
    } else if (score != null) {
      rarity = score >= 80 && proximity == Proximity.nearby
          ? Rarity.legendary
          : score >= 65
              ? Rarity.epic
              : score >= 50
                  ? Rarity.rare
                  : Rarity.common;
    } else {
      // Временное правило до появления score на backend.
      rarity = count >= 3 && proximity == Proximity.nearby
          ? Rarity.legendary
          : count >= 3
              ? Rarity.epic
              : count == 2
                  ? Rarity.rare
                  : Rarity.common;
    }
    return DiscoveryCard(
      userId: j['userId'] as String,
      displayName: (j['displayName'] as String?) ?? '',
      bio: (j['bio'] as String?) ?? '',
      avatarUrl: j['avatarUrl'] as String?,
      commonInterests: ((j['commonInterests'] as List?) ?? const [])
          .map((e) => Interest.fromJson(e as Map<String, dynamic>))
          .toList(),
      commonInterestCount: count,
      proximity: proximity,
      invitationState: _invState((j['invitationState'] as String?) ?? 'none'),
      invitationId: j['invitationId'] as String?,
      conversationId: j['conversationId'] as String?,
      matchScore: score,
      rarity: rarity,
    );
  }
}

class DiscoveryPage {
  final List<DiscoveryCard> items;
  final String? nextCursor;
  final int matchingUsersCount;
  final int radiusMeters;
  final DateTime generatedAt;

  const DiscoveryPage({
    required this.items,
    required this.nextCursor,
    required this.matchingUsersCount,
    required this.radiusMeters,
    required this.generatedAt,
  });

  factory DiscoveryPage.fromJson(Map<String, dynamic> j) {
    final summary = (j['summary'] as Map<String, dynamic>?) ?? const {};
    return DiscoveryPage(
      items: ((j['items'] as List?) ?? const [])
          .map((e) => DiscoveryCard.fromJson(e as Map<String, dynamic>))
          .toList(),
      nextCursor: j['nextCursor'] as String?,
      matchingUsersCount: (summary['matchingUsersCount'] as num?)?.toInt() ?? 0,
      radiusMeters: (summary['radiusMeters'] as num?)?.toInt() ?? 100,
      generatedAt: _date(j['generatedAt']) ?? DateTime.now(),
    );
  }
}

class PublicUser {
  final String userId;
  final String displayName;
  final String? avatarUrl;
  final bool isDeleted;
  const PublicUser({required this.userId, required this.displayName, this.avatarUrl, this.isDeleted = false});

  factory PublicUser.fromJson(Map<String, dynamic> j) => PublicUser(
        userId: j['userId'] as String,
        displayName: (j['displayName'] as String?) ?? '',
        avatarUrl: j['avatarUrl'] as String?,
        isDeleted: j['isDeleted'] as bool? ?? false,
      );
}

enum InvitationStatus { pending, accepted, declined, expired, cancelled }

class Invitation {
  final String id;
  final PublicUser sender;
  final PublicUser recipient;
  final List<Interest> commonInterests;
  final InvitationStatus status;
  final DateTime createdAt;
  final DateTime expiresAt;
  final DateTime? respondedAt;
  final String? conversationId;

  const Invitation({
    required this.id,
    required this.sender,
    required this.recipient,
    required this.commonInterests,
    required this.status,
    required this.createdAt,
    required this.expiresAt,
    required this.respondedAt,
    required this.conversationId,
  });

  bool get isPending => status == InvitationStatus.pending && expiresAt.isAfter(DateTime.now());

  factory Invitation.fromJson(Map<String, dynamic> j) => Invitation(
        id: j['id'] as String,
        sender: PublicUser.fromJson(j['sender'] as Map<String, dynamic>),
        recipient: PublicUser.fromJson(j['recipient'] as Map<String, dynamic>),
        commonInterests: ((j['commonInterests'] as List?) ?? const [])
            .map((e) => Interest.fromJson(e as Map<String, dynamic>))
            .toList(),
        status: InvitationStatus.values.byName(j['status'] as String),
        createdAt: _date(j['createdAt'])!,
        expiresAt: _date(j['expiresAt'])!,
        respondedAt: _date(j['respondedAt']),
        conversationId: j['conversationId'] as String?,
      );
}

class Message {
  final String id;
  final String conversationId;
  final String senderUserId;
  final String clientMessageId;
  final int sequence;
  final String? text;
  final bool isDeleted;
  final DateTime createdAt;

  /// Локальное сообщение, ещё не подтверждённое сервером.
  final bool pending;
  final bool failed;

  const Message({
    required this.id,
    required this.conversationId,
    required this.senderUserId,
    required this.clientMessageId,
    required this.sequence,
    required this.text,
    required this.isDeleted,
    required this.createdAt,
    this.pending = false,
    this.failed = false,
  });

  factory Message.fromJson(Map<String, dynamic> j) => Message(
        id: j['id'] as String,
        conversationId: j['conversationId'] as String,
        senderUserId: j['senderUserId'] as String,
        clientMessageId: j['clientMessageId'] as String,
        sequence: (j['sequence'] as num).toInt(),
        text: j['text'] as String?,
        isDeleted: j['isDeleted'] as bool? ?? false,
        createdAt: _date(j['createdAt'])!,
      );

  Message copyWith({bool? pending, bool? failed, String? text, bool? isDeleted}) => Message(
        id: id,
        conversationId: conversationId,
        senderUserId: senderUserId,
        clientMessageId: clientMessageId,
        sequence: sequence,
        text: text ?? this.text,
        isDeleted: isDeleted ?? this.isDeleted,
        createdAt: createdAt,
        pending: pending ?? this.pending,
        failed: failed ?? this.failed,
      );
}

class Conversation {
  final String id;
  final PublicUser otherUser;
  final Message? lastMessage;
  final int unreadCount;
  final int lastReadSequence;
  final bool sendingAllowed;
  final DateTime createdAt;

  const Conversation({
    required this.id,
    required this.otherUser,
    required this.lastMessage,
    required this.unreadCount,
    required this.lastReadSequence,
    required this.sendingAllowed,
    required this.createdAt,
  });

  factory Conversation.fromJson(Map<String, dynamic> j) => Conversation(
        id: j['id'] as String,
        otherUser: PublicUser.fromJson(j['otherUser'] as Map<String, dynamic>),
        lastMessage: j['lastMessage'] == null
            ? null
            : Message.fromJson(j['lastMessage'] as Map<String, dynamic>),
        unreadCount: (j['unreadCount'] as num?)?.toInt() ?? 0,
        lastReadSequence: (j['lastReadSequence'] as num?)?.toInt() ?? 0,
        sendingAllowed: j['sendingAllowed'] as bool? ?? false,
        createdAt: _date(j['createdAt'])!,
      );
}

class MessagePage {
  final List<Message> items;
  final String? nextCursor;
  final int? nextAfterSequence;
  final bool hasMore;

  const MessagePage({required this.items, this.nextCursor, this.nextAfterSequence, required this.hasMore});

  factory MessagePage.fromJson(Map<String, dynamic> j) => MessagePage(
        items: ((j['items'] as List?) ?? const [])
            .map((e) => Message.fromJson(e as Map<String, dynamic>))
            .toList(),
        nextCursor: j['nextCursor'] as String?,
        nextAfterSequence: (j['nextAfterSequence'] as num?)?.toInt(),
        hasMore: j['hasMore'] as bool? ?? false,
      );
}

class Paged<T> {
  final List<T> items;
  final String? nextCursor;
  const Paged(this.items, this.nextCursor);
}

enum ReportReason { spam, harassment, fakeProfile, other }

extension ReportReasonApi on ReportReason {
  String get api => switch (this) {
        ReportReason.spam => 'spam',
        ReportReason.harassment => 'harassment',
        ReportReason.fakeProfile => 'fake_profile',
        ReportReason.other => 'other',
      };
}
