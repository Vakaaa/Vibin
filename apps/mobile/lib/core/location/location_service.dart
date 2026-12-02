import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:geolocator/geolocator.dart';

import '../api/api_client.dart';
import '../api/api_error.dart';
import '../config.dart';

enum GeoPermission { granted, denied, deniedForever, serviceOff }

/// Состояние отправки позиции (для UI: «нужна свежая позиция», «плохая точность» и т.п.).
enum LocationSyncState { idle, sending, ok, inaccurate, stale, noPermission, error }

class LocationService {
  static Future<GeoPermission> check({bool request = false}) async {
    if (!await Geolocator.isLocationServiceEnabled()) return GeoPermission.serviceOff;
    var p = await Geolocator.checkPermission();
    if (p == LocationPermission.denied && request) p = await Geolocator.requestPermission();
    return switch (p) {
      LocationPermission.always || LocationPermission.whileInUse => GeoPermission.granted,
      LocationPermission.deniedForever => GeoPermission.deniedForever,
      _ => GeoPermission.denied,
    };
  }

  static Future<Position> current() => Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.best, timeLimit: Duration(seconds: 15)),
      );

  static Future<void> openSettings() => Geolocator.openAppSettings();

  /// iOS «Точная геопозиция» выключена → точность ~1–3 км, радар никогда не найдёт.
  static Future<bool> isApproximate() async {
    try {
      return await Geolocator.getLocationAccuracy() == LocationAccuracyStatus.reduced;
    } catch (_) {
      return false;
    }
  }
}

/// Пока доступность активна — держит GPS включённым (поток позиций) и отправляет на сервер
/// лучшую свежую точку каждые [AppConfig.locationInterval], а как только точность впервые
/// становится достаточной — сразу, не дожидаясь таймера.
///
/// Почему поток, а не разовый запрос раз в 25 с: сервер ищет только тех, у кого точность
/// не хуже min(100 м, радиус/2) — 25 м при радиусе 50, 50 м при 100. Разовый запрос будит
/// GPS «с нуля» и в помещении часто возвращает 60–200 м, и человек минутами невидим.
/// Постоянно включённый приёмник уточняется за десятки секунд.
class LocationSync {
  final ApiClient api;
  final void Function(LocationSyncState state)? onState;

  /// Нужная серверу точность в метрах (зависит от текущего радиуса).
  final double Function() requiredAccuracy;
  Timer? _timer;
  StreamSubscription<Position>? _stream;
  String? _availabilityId;
  Position? last; // последняя отправленная
  Position? _best; // лучшая из свежих, ещё не отправленных
  bool _sending = false;
  bool _wasAccurate = false;

  LocationSync(this.api, {this.onState, required this.requiredAccuracy});

  bool get running => _timer != null;

  /// Запустить для сессии доступности [availabilityId]. Первая отправка — сразу.
  Future<LocationSyncState> start(String availabilityId) async {
    stop();
    _availabilityId = availabilityId;
    _listen();
    final s = await sendOnce();
    _timer = Timer.periodic(AppConfig.locationInterval, (_) => sendOnce());
    return s;
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _stream?.cancel();
    _stream = null;
    _availabilityId = null;
    _best = null;
    _wasAccurate = false;
  }

  static LocationSettings get _settings => switch (defaultTargetPlatform) {
        TargetPlatform.iOS => AppleSettings(
            accuracy: LocationAccuracy.bestForNavigation,
            activityType: ActivityType.other,
            distanceFilter: 0,
            pauseLocationUpdatesAutomatically: false,
          ),
        TargetPlatform.android => AndroidSettings(
            accuracy: LocationAccuracy.best,
            distanceFilter: 0,
            intervalDuration: const Duration(seconds: 3),
          ),
        _ => const LocationSettings(accuracy: LocationAccuracy.best, distanceFilter: 0),
      };

  void _listen() {
    _stream?.cancel();
    _stream = Geolocator.getPositionStream(locationSettings: _settings).listen((p) {
      final b = _best;
      final fresh = b != null && DateTime.now().difference(b.timestamp).inSeconds < 20;
      // Берём точнее; устаревшую лучшую заменяем новой.
      if (b == null || !fresh || p.accuracy <= b.accuracy) _best = p;
      // Точность только что стала достаточной — отправляем сразу.
      if (!_wasAccurate && p.accuracy <= requiredAccuracy()) {
        _wasAccurate = true;
        sendOnce();
      }
    }, onError: (_) {});
  }

  Future<Position> _pick() async {
    final b = _best;
    final sentAt = last?.timestamp;
    if (b != null && DateTime.now().difference(b.timestamp).inSeconds < 20 && (sentAt == null || b.timestamp.isAfter(sentAt))) {
      return b;
    }
    // Поток молчит (стоим на месте, iOS не шлёт без движения) — разовый запрос.
    return LocationService.current();
  }

  Future<LocationSyncState> sendOnce() async {
    final id = _availabilityId;
    if (id == null || _sending) return LocationSyncState.idle;
    if (await LocationService.check() != GeoPermission.granted) return _emit(LocationSyncState.noPermission);
    _sending = true;
    _emit(LocationSyncState.sending);
    try {
      final pos = await _pick();
      last = pos;
      _best = null;
      _wasAccurate = pos.accuracy <= requiredAccuracy();
      final r = await api.putLocation(
        availabilityId: id,
        latitude: pos.latitude,
        longitude: pos.longitude,
        accuracyMeters: pos.accuracy,
        capturedAt: pos.timestamp,
      );
      return _emit(r['locationStatus'] == 'inaccurate' ? LocationSyncState.inaccurate : LocationSyncState.ok);
    } on ApiError catch (e) {
      // Старое измерение не перезаписывает новое — это не ошибка для пользователя.
      if (e.code == 'LOCATION_OUTDATED') return _emit(LocationSyncState.ok);
      if (e.code == 'LOCATION_STALE' || e.code == 'LOCATION_INVALID') return _emit(LocationSyncState.stale);
      if (e.code == 'AVAILABILITY_INACTIVE') stop();
      return _emit(LocationSyncState.error);
    } catch (_) {
      return _emit(LocationSyncState.error);
    } finally {
      _sending = false;
    }
  }

  LocationSyncState _emit(LocationSyncState s) {
    onState?.call(s);
    return s;
  }
}
