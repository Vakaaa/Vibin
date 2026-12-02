import 'dart:async';

import 'package:dio/dio.dart';
import 'package:uuid/uuid.dart';

import '../auth/session_store.dart';
import '../config.dart';
import '../models/models.dart';
import 'api_error.dart';

const _uuid = Uuid();

/// Единая точка доступа к REST API Vibin (/api/v1).
///
/// * Bearer-токен добавляется автоматически.
/// * На 401 выполняется ОДИН общий refresh (даже если упало несколько запросов),
///   затем запрос повторяется. Если refresh не удался — [onSessionLost].
/// * Ошибки приводятся к [ApiError].
class ApiClient {
  final SessionStore store;
  late final Dio _dio;
  late final Dio _refreshDio;

  Session? _session;
  Completer<Session?>? _refreshing;

  /// Вызывается при новой паре токенов (нужно переподключить Socket.IO).
  void Function(Session session)? onSessionRefreshed;

  /// Вызывается, когда сессию восстановить нельзя (вернуть пользователя на вход).
  void Function()? onSessionLost;

  ApiClient(this.store) {
    final opts = BaseOptions(
      baseUrl: AppConfig.restBase,
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 20),
      contentType: Headers.jsonContentType,
      responseType: ResponseType.json,
    );
    _dio = Dio(opts);
    _refreshDio = Dio(opts);
    _dio.interceptors.add(InterceptorsWrapper(
      onRequest: (o, h) {
        final token = _session?.accessToken;
        if (token != null && o.extra['noAuth'] != true) {
          o.headers['Authorization'] = 'Bearer $token';
        }
        h.next(o);
      },
      onError: (e, h) async {
        final req = e.requestOptions;
        final canRetry = e.response?.statusCode == 401 &&
            req.extra['noAuth'] != true &&
            req.extra['retried'] != true &&
            _session != null;
        if (!canRetry) return h.next(e);
        final fresh = await _refresh();
        if (fresh == null) return h.next(e);
        req.extra['retried'] = true;
        req.headers['Authorization'] = 'Bearer ${fresh.accessToken}';
        try {
          final r = await _dio.fetch(req);
          h.resolve(r);
        } on DioException catch (e2) {
          h.next(e2);
        }
      },
    ));
  }

  Session? get session => _session;

  Future<Session?> restore() async {
    _session = await store.read();
    return _session;
  }

  Future<void> setSession(Session? s) async {
    _session = s;
    if (s == null) {
      await store.clear();
    } else {
      await store.write(s);
    }
  }

  Future<Session?> _refresh() {
    final inflight = _refreshing;
    if (inflight != null) return inflight.future;
    final c = Completer<Session?>();
    _refreshing = c;
    () async {
      try {
        final rt = _session?.refreshToken;
        if (rt == null) throw StateError('no session');
        final r = await _refreshDio.post('/auth/refresh', data: {'refreshToken': rt});
        final s = Session.fromJson(r.data as Map<String, dynamic>);
        await setSession(s);
        onSessionRefreshed?.call(s);
        c.complete(s);
      } on DioException catch (e) {
        // Сервер отказал в refresh (токен отозван/истёк) — сессия потеряна.
        // Нет ответа (сеть) — токены сохраняем, пользователя не выкидываем.
        if (e.response != null) {
          await setSession(null);
          onSessionLost?.call();
        }
        c.complete(null);
      } catch (_) {
        await setSession(null);
        onSessionLost?.call();
        c.complete(null);
      } finally {
        _refreshing = null;
      }
    }();
    return c.future;
  }

  /// Принудительно получить новый access (например, для сокета после UNAUTHORIZED).
  Future<Session?> refreshNow() => _refresh();

  Future<T> _call<T>(Future<Response<dynamic>> Function() run, T Function(dynamic data) parse) async {
    try {
      final r = await run();
      return parse(r.data);
    } on DioException catch (e) {
      throw ApiError.fromDio(e);
    }
  }

  Map<String, dynamic> _m(dynamic d) => Map<String, dynamic>.from(d as Map);
  Options _noAuth() => Options(extra: {'noAuth': true});
  Options _idem(String key) => Options(headers: {'Idempotency-Key': key});

  /// Новый ключ идемпотентности. При повторе ОДНОГО действия передавайте тот же ключ.
  static String newKey() => _uuid.v4();

  // ───────────── Auth ─────────────
  Future<void> register(String email, String password) =>
      _call(() => _dio.post('/auth/register', data: {'email': email, 'password': password}, options: _noAuth()), (_) {});

  Future<void> verifyEmail(String email, String code, String password) => _call(
      () => _dio.post('/auth/email/verify', data: {'email': email, 'code': code, 'password': password}, options: _noAuth()),
      (_) {});

  Future<void> resendEmail(String email) =>
      _call(() => _dio.post('/auth/email/resend', data: {'email': email}, options: _noAuth()), (_) {});

  Future<Session> login(String email, String password) async {
    final s = await _call(
        () => _dio.post('/auth/login', data: {'email': email, 'password': password}, options: _noAuth()),
        (d) => Session.fromJson(_m(d)));
    await setSession(s);
    return s;
  }

  Future<void> forgotPassword(String email) =>
      _call(() => _dio.post('/auth/password/forgot', data: {'email': email}, options: _noAuth()), (_) {});

  Future<void> resetPassword(String email, String code, String newPassword) => _call(
      () => _dio.post('/auth/password/reset',
          data: {'email': email, 'code': code, 'newPassword': newPassword}, options: _noAuth()),
      (_) {});

  Future<void> logout() async {
    try {
      await _call(() => _dio.post('/auth/logout'), (_) {});
    } finally {
      await setSession(null);
    }
  }

  // ───────────── Профиль ─────────────
  Future<MyProfile> me() => _call(() => _dio.get('/me'), (d) => MyProfile.fromJson(_m(d)));

  Future<MyProfile> updateMe({String? displayName, String? bio}) => _call(
      () => _dio.patch('/me', data: {
            if (displayName != null) 'displayName': displayName,
            if (bio != null) 'bio': bio,
          }),
      (d) => MyProfile.fromJson(_m(d)));

  Future<String> uploadAvatar(String filePath) => _call(
      () async => _dio.post('/me/avatar',
          // Сервер проверяет MIME части (image/jpeg|png|webp); dio по умолчанию шлёт octet-stream.
          data: FormData.fromMap({
            'file': await MultipartFile.fromFile(filePath,
                contentType: DioMediaType('image', switch (filePath.split('.').last.toLowerCase()) {
                  'png' => 'png',
                  'webp' => 'webp',
                  _ => 'jpeg',
                })),
          }),
          options: Options(contentType: 'multipart/form-data')),
      (d) => _m(d)['avatarUrl'] as String);

  Future<void> deleteAvatar() => _call(() => _dio.delete('/me/avatar'), (_) {});

  Future<Paged<Interest>> interests({InterestCategory? category, String? q, String? cursor, int limit = 50}) => _call(
      () => _dio.get('/interests', queryParameters: {
            if (category != null) 'category': category.name,
            if (q != null && q.isNotEmpty) 'q': q,
            if (cursor != null) 'cursor': cursor,
            'limit': limit,
          }),
      (d) {
        final m = _m(d);
        return Paged(
          ((m['items'] as List?) ?? const []).map((e) => Interest.fromJson(_m(e))).toList(),
          m['nextCursor'] as String?,
        );
      });

  /// Весь каталог интересов (на старте 16 штук) — проходим все страницы.
  Future<List<Interest>> allInterests() async {
    final out = <Interest>[];
    String? cursor;
    do {
      final p = await interests(cursor: cursor);
      out.addAll(p.items);
      cursor = p.nextCursor;
    } while (cursor != null);
    return out;
  }

  Future<({List<Interest> interests, bool profileComplete})> setMyInterests(List<String> ids) => _call(
      () => _dio.put('/me/interests', data: {'interestIds': ids}),
      (d) {
        final m = _m(d);
        return (
          interests: ((m['interests'] as List?) ?? const []).map((e) => Interest.fromJson(_m(e))).toList(),
          profileComplete: m['profileComplete'] as bool? ?? false,
        );
      });

  Future<void> deleteAccount(String password) async {
    await _call(() => _dio.delete('/me', data: {'password': password}), (_) {});
    await setSession(null);
  }

  // ───────────── Доступность и геопозиция ─────────────
  Future<Availability> availability() =>
      _call(() => _dio.get('/me/availability'), (d) => Availability.fromJson(_m(d)));

  Future<Availability> startAvailability(int radiusMeters, {required String idempotencyKey}) => _call(
      () => _dio.post('/me/availability', data: {'radiusMeters': radiusMeters}, options: _idem(idempotencyKey)),
      (d) => Availability.fromJson(_m(d)));

  Future<Availability> changeRadius(int radiusMeters) => _call(
      () => _dio.patch('/me/availability', data: {'radiusMeters': radiusMeters}),
      (d) => Availability.fromJson(_m(d)));

  Future<void> pauseAvailability() => _call(() => _dio.delete('/me/availability'), (_) {});

  Future<Map<String, dynamic>> putLocation({
    required String availabilityId,
    required double latitude,
    required double longitude,
    required double accuracyMeters,
    required DateTime capturedAt,
  }) =>
      _call(
          () => _dio.put('/me/location', data: {
                'availabilityId': availabilityId,
                'latitude': latitude,
                'longitude': longitude,
                'accuracyMeters': accuracyMeters < 0.01 ? 0.01 : accuracyMeters,
                'capturedAt': capturedAt.toUtc().toIso8601String(),
              }),
          _m);

  // ───────────── Поиск ─────────────
  Future<DiscoveryPage> discovery({String? cursor, int limit = 20}) => _call(
      () => _dio.get('/discovery', queryParameters: {if (cursor != null) 'cursor': cursor, 'limit': limit}),
      (d) => DiscoveryPage.fromJson(_m(d)));

  Future<DiscoveryCard> discoveryUser(String userId) =>
      _call(() => _dio.get('/discovery/users/$userId'), (d) => DiscoveryCard.fromJson(_m(d)));

  // ───────────── Приглашения ─────────────
  Future<Paged<Invitation>> invitations({required bool incoming, InvitationStatus? status, String? cursor}) => _call(
      () => _dio.get('/invitations', queryParameters: {
            'direction': incoming ? 'incoming' : 'outgoing',
            if (status != null) 'status': status.name,
            if (cursor != null) 'cursor': cursor,
          }),
      (d) {
        final m = _m(d);
        return Paged(((m['items'] as List?) ?? const []).map((e) => Invitation.fromJson(_m(e))).toList(),
            m['nextCursor'] as String?);
      });

  Future<Invitation> invitation(String id) =>
      _call(() => _dio.get('/invitations/$id'), (d) => Invitation.fromJson(_m(d)));

  Future<Invitation> sendInvitation(String recipientUserId, {required String idempotencyKey}) => _call(
      () => _dio.post('/invitations', data: {'recipientUserId': recipientUserId}, options: _idem(idempotencyKey)),
      (d) => Invitation.fromJson(_m(d)));

  Future<({Invitation invitation, String conversationId})> acceptInvitation(String id) => _call(
      () => _dio.post('/invitations/$id/accept'),
      (d) {
        final m = _m(d);
        return (invitation: Invitation.fromJson(_m(m['invitation'])), conversationId: m['conversationId'] as String);
      });

  Future<Invitation> declineInvitation(String id) =>
      _call(() => _dio.post('/invitations/$id/decline'), (d) => Invitation.fromJson(_m(d)));

  Future<Invitation> cancelInvitation(String id) =>
      _call(() => _dio.post('/invitations/$id/cancel'), (d) => Invitation.fromJson(_m(d)));

  // ───────────── Диалоги ─────────────
  Future<({List<Conversation> items, String? nextCursor, int totalUnreadCount})> conversations({String? cursor}) =>
      _call(() => _dio.get('/conversations', queryParameters: {if (cursor != null) 'cursor': cursor}), (d) {
        final m = _m(d);
        return (
          items: ((m['items'] as List?) ?? const []).map((e) => Conversation.fromJson(_m(e))).toList(),
          nextCursor: m['nextCursor'] as String?,
          totalUnreadCount: (m['totalUnreadCount'] as num?)?.toInt() ?? 0,
        );
      });

  Future<Conversation> conversation(String id) =>
      _call(() => _dio.get('/conversations/$id'), (d) => Conversation.fromJson(_m(d)));

  /// Без параметров — последние сообщения; cursor — более старая история;
  /// afterSequence — восстановление пропусков после переподключения.
  Future<MessagePage> messages(String conversationId, {String? cursor, int? afterSequence, int limit = 50}) => _call(
      () => _dio.get('/conversations/$conversationId/messages', queryParameters: {
            'limit': limit,
            if (cursor != null) 'cursor': cursor,
            if (afterSequence != null) 'afterSequence': afterSequence,
          }),
      (d) => MessagePage.fromJson(_m(d)));

  /// [clientMessageId] создаётся один раз на сообщение и переиспользуется при повторе.
  Future<Message> sendMessage(String conversationId, {required String clientMessageId, required String text}) => _call(
      () => _dio.post('/conversations/$conversationId/messages',
          data: {'clientMessageId': clientMessageId, 'text': text}),
      (d) => Message.fromJson(_m(d)));

  Future<({int lastReadSequence, int unreadCount, int totalUnreadCount})> markRead(String conversationId, int seq) =>
      _call(() => _dio.put('/conversations/$conversationId/read', data: {'lastReadSequence': seq}), (d) {
        final m = _m(d);
        return (
          lastReadSequence: (m['lastReadSequence'] as num).toInt(),
          unreadCount: (m['unreadCount'] as num?)?.toInt() ?? 0,
          totalUnreadCount: (m['totalUnreadCount'] as num?)?.toInt() ?? 0,
        );
      });

  // ───────────── Безопасность и встреча ─────────────
  Future<void> block(String userId) => _call(() => _dio.put('/me/blocks/$userId'), (_) {});
  Future<void> unblock(String userId) => _call(() => _dio.delete('/me/blocks/$userId'), (_) {});

  Future<Paged<PublicUser>> blocks({String? cursor}) =>
      _call(() => _dio.get('/me/blocks', queryParameters: {if (cursor != null) 'cursor': cursor}), (d) {
        final m = _m(d);
        return Paged(((m['items'] as List?) ?? const []).map((e) => PublicUser.fromJson(_m(e))).toList(),
            m['nextCursor'] as String?);
      });

  Future<void> report({
    required String reportedUserId,
    required ReportReason reason,
    String? details,
    String? messageId,
    required String idempotencyKey,
  }) =>
      _call(
          () => _dio.post('/reports',
              data: {
                'reportedUserId': reportedUserId,
                'reason': reason.api,
                if (details != null && details.isNotEmpty) 'details': details,
                if (messageId != null) 'messageId': messageId,
              },
              options: _idem(idempotencyKey)),
          (_) {});

  Future<bool?> meetingFeedback(String conversationId) => _call(
      () => _dio.get('/conversations/$conversationId/meeting-feedback'), (d) => _m(d)['metInPerson'] as bool?);

  Future<bool?> setMeetingFeedback(String conversationId, bool met) => _call(
      () => _dio.put('/conversations/$conversationId/meeting-feedback', data: {'metInPerson': met}),
      (d) => _m(d)['metInPerson'] as bool?);

  // ───────────── Устройства (push) ─────────────
  Future<void> registerDevice({required String installationId, required String platform, required String pushToken}) =>
      _call(() => _dio.put('/me/devices/$installationId', data: {'platform': platform, 'pushToken': pushToken}), (_) {});

  Future<void> unregisterDevice(String installationId) =>
      _call(() => _dio.delete('/me/devices/$installationId'), (_) {});
}
