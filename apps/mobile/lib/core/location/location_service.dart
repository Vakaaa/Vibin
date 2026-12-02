import 'dart:async';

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
}

/// Пока доступность активна — отправляет свою позицию каждые [AppConfig.locationInterval].
/// Позиция только своя, с реальным временем измерения; фиктивных координат нет.
class LocationSync {
  final ApiClient api;
  final void Function(LocationSyncState state)? onState;
  Timer? _timer;
  String? _availabilityId;
  Position? last;

  LocationSync(this.api, {this.onState});

  bool get running => _timer != null;

  /// Запустить для сессии доступности [availabilityId]. Первая отправка — сразу.
  Future<LocationSyncState> start(String availabilityId) async {
    stop();
    _availabilityId = availabilityId;
    final s = await sendOnce();
    _timer = Timer.periodic(AppConfig.locationInterval, (_) => sendOnce());
    return s;
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _availabilityId = null;
  }

  Future<LocationSyncState> sendOnce() async {
    final id = _availabilityId;
    if (id == null) return LocationSyncState.idle;
    if (await LocationService.check() != GeoPermission.granted) return _emit(LocationSyncState.noPermission);
    _emit(LocationSyncState.sending);
    try {
      final pos = await LocationService.current();
      last = pos;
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
    }
  }

  LocationSyncState _emit(LocationSyncState s) {
    onState?.call(s);
    return s;
  }
}
