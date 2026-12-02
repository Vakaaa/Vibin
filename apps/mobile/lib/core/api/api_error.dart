import 'package:dio/dio.dart';

/// Ошибка API в формате backend: {error: {code, message, requestId, details}}.
/// Клиент ветвится по [code], а не по тексту.
class ApiError implements Exception {
  final int? status;
  final String code;
  final String message;
  final String? requestId;
  final Map<String, dynamic> details;
  final Duration? retryAfter;

  const ApiError({
    required this.status,
    required this.code,
    required this.message,
    this.requestId,
    this.details = const {},
    this.retryAfter,
  });

  bool get isNetwork => code == 'NETWORK';
  bool get isUnauthorized => status == 401;

  factory ApiError.fromDio(DioException e) {
    final res = e.response;
    if (res == null) {
      return const ApiError(status: null, code: 'NETWORK', message: 'Нет соединения с сервером');
    }
    final data = res.data;
    Duration? retry;
    final ra = res.headers.value('retry-after');
    if (ra != null) {
      final s = int.tryParse(ra);
      if (s != null) retry = Duration(seconds: s);
    }
    if (data is Map && data['error'] is Map) {
      final err = Map<String, dynamic>.from(data['error'] as Map);
      return ApiError(
        status: res.statusCode,
        code: (err['code'] as String?) ?? 'UNKNOWN',
        message: (err['message'] as String?) ?? '',
        requestId: err['requestId'] as String?,
        details: Map<String, dynamic>.from((err['details'] as Map?) ?? const {}),
        retryAfter: retry,
      );
    }
    return ApiError(status: res.statusCode, code: 'UNKNOWN', message: 'Ошибка сервера', retryAfter: retry);
  }

  /// Понятный текст для пользователя по коду ошибки.
  String get userMessage => switch (code) {
        'NETWORK' => 'Нет связи с сервером. Проверь интернет.',
        'INVALID_CREDENTIALS' => 'Неверная почта или пароль.',
        'EMAIL_NOT_VERIFIED' => 'Сначала подтверди почту кодом из письма.',
        'INVALID_OR_EXPIRED_CODE' => 'Код неверный или устарел. Запроси новый.',
        'VALIDATION_ERROR' => 'Проверь введённые данные.',
        'RATE_LIMITED' || 'INVITATION_COOLDOWN' =>
          retryAfter != null ? 'Слишком часто. Попробуй через ${retryAfter!.inSeconds} с.' : 'Слишком часто. Попробуй позже.',
        'PROFILE_INCOMPLETE' => 'Заполни имя и выбери хотя бы один интерес.',
        'AVAILABILITY_INACTIVE' => 'Радар выключен.',
        'LOCATION_MISSING' || 'LOCATION_STALE' => 'Нужна свежая геопозиция.',
        'LOCATION_INACCURATE' => 'Геопозиция слишком неточная. Выйди на открытое место.',
        'MATCH_UNAVAILABLE' => 'Человек уже недоступен для приглашения.',
        'INVITATION_ALREADY_EXISTS' => 'Приглашение уже отправлено.',
        'INVITATION_EXPIRED' => 'Приглашение истекло.',
        'INVITATION_NOT_PENDING' => 'Приглашение уже обработано.',
        'CONVERSATION_ALREADY_EXISTS' => 'У вас уже есть диалог.',
        'ACTION_NOT_ALLOWED' || 'FORBIDDEN' => 'Это действие сейчас недоступно.',
        'RESOURCE_NOT_FOUND' => 'Не найдено или уже недоступно.',
        'PAYLOAD_TOO_LARGE' || 'FILE_TOO_LARGE' => 'Файл слишком большой (до 5 МБ).',
        'UNSUPPORTED_MEDIA_TYPE' => 'Нужен JPEG, PNG или WebP.',
        'SERVICE_UNAVAILABLE' || 'INTERNAL_ERROR' => 'Сервер временно недоступен. Попробуй ещё раз.',
        _ => message.isNotEmpty ? message : 'Что-то пошло не так.',
      };

  @override
  String toString() => 'ApiError($status $code: $message, requestId=$requestId)';
}
