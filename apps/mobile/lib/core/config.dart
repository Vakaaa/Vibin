/// Адрес backend задаётся при сборке:
/// flutter run --dart-define=API_ORIGIN=https://vibin-test.example.com
///
/// Android-эмулятор видит компьютер разработчика как 10.0.2.2,
/// iOS-симулятор — как 127.0.0.1. Реальному телефону нужен общий адрес
/// (ngrok / Cloudflare Tunnel / сервер с HTTPS).
class AppConfig {
  static const String apiOrigin = String.fromEnvironment(
    'API_ORIGIN',
    defaultValue: 'http://10.0.2.2:3000',
  );

  static String get restBase => '$apiOrigin/api/v1';

  /// Socket.IO: namespace /realtime, path /socket.io, без /api/v1.
  static String get realtimeUrl => '$apiOrigin/realtime';

  /// Интервал отправки позиции при активном поиске (рекомендация backend: 20–30 с).
  static const Duration locationInterval = Duration(seconds: 25);

  /// Длительность сессии доступности на сервере.
  static const Duration availabilityDuration = Duration(minutes: 30);
}
