import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../core/api/api_error.dart';
import '../../core/location/location_service.dart';
import '../../core/models/models.dart';
import '../../core/providers.dart';

/// Состояние радара: доступность, геопозиция, выдача поиска.
class RadarState {
  final bool loading;
  final Availability? availability;
  final List<DiscoveryCard> cards;
  final int matchingUsersCount;
  final int radiusMeters;
  final bool searched; // был ли успешный поиск (для «Никого рядом»)
  final LocationSyncState location;
  final bool approximate; // iOS: «Точная геопозиция» выключена
  final GeoPermission? permission;
  final ApiError? error;
  final bool busy; // идёт включение/пауза/смена радиуса
  final bool expired; // сессия на сервере истекла

  const RadarState({
    this.loading = true,
    this.availability,
    this.cards = const [],
    this.matchingUsersCount = 0,
    this.radiusMeters = 100,
    this.searched = false,
    this.location = LocationSyncState.idle,
    this.approximate = false,
    this.permission,
    this.error,
    this.busy = false,
    this.expired = false,
  });

  bool get active => availability?.isActive == true;

  /// Лучшее совпадение: выше редкость, затем больше общих интересов.
  DiscoveryCard? get best {
    if (cards.isEmpty) return null;
    final sorted = [...cards]
      ..sort((a, b) {
        final r = b.rarity.index.compareTo(a.rarity.index);
        if (r != 0) return r;
        final s = (b.matchScore ?? 0).compareTo(a.matchScore ?? 0);
        if (s != 0) return s;
        return b.commonInterestCount.compareTo(a.commonInterestCount);
      });
    return sorted.first;
  }

  RadarState copyWith({
    bool? loading,
    Availability? availability,
    List<DiscoveryCard>? cards,
    int? matchingUsersCount,
    int? radiusMeters,
    bool? searched,
    LocationSyncState? location,
    bool? approximate,
    GeoPermission? permission,
    ApiError? error,
    bool clearError = false,
    bool? busy,
    bool? expired,
  }) =>
      RadarState(
        loading: loading ?? this.loading,
        availability: availability ?? this.availability,
        cards: cards ?? this.cards,
        matchingUsersCount: matchingUsersCount ?? this.matchingUsersCount,
        radiusMeters: radiusMeters ?? this.radiusMeters,
        searched: searched ?? this.searched,
        location: location ?? this.location,
        approximate: approximate ?? this.approximate,
        permission: permission ?? this.permission,
        error: clearError ? null : (error ?? this.error),
        busy: busy ?? this.busy,
        expired: expired ?? this.expired,
      );
}

/// Действие, которое нужно выполнить экрану (навигация).
enum RadarNav { none, completeProfile }

class RadarController extends Notifier<RadarState> {
  LocationSync? _sync;
  Timer? _discoveryTimer;
  Timer? _expiryTimer;
  String? _startKey; // Idempotency-Key текущей попытки включения
  bool _loadingDiscovery = false;

  /// Сигнал экрану: куда перейти (например, заполнить профиль).
  final navSignal = StreamController<RadarNav>.broadcast();

  ApiClient get _api => ref.read(apiProvider);

  @override
  RadarState build() {
    ref.onDispose(() {
      _stopLoops();
      navSignal.close();
    });
    Future.microtask(load);
    return const RadarState();
  }

  /// Перечитать доступность (при открытии и возврате в приложение).
  Future<void> load() async {
    try {
      final perm = await LocationService.check();
      final a = await _api.availability();
      state = state.copyWith(
        loading: false,
        availability: a,
        radiusMeters: a.radiusMeters,
        permission: perm,
        expired: a.status == AvailabilityStatus.expired,
        clearError: true,
      );
      if (a.isActive && a.id != null) {
        await _startLoops(a);
      } else {
        _stopLoops();
        state = state.copyWith(cards: const [], matchingUsersCount: 0, searched: false);
      }
    } on ApiError catch (e) {
      state = state.copyWith(loading: false, error: e);
    }
  }

  Future<void> _startLoops(Availability a) async {
    _sync ??= LocationSync(_api, requiredAccuracy: () => math.min(100, state.radiusMeters / 2).toDouble(), onState: (s) {
      if (s == LocationSyncState.inaccurate) {
        LocationService.isApproximate().then((v) {
          if (v != state.approximate) state = state.copyWith(approximate: v);
        });
      }
      state = state.copyWith(location: s);
      if (s == LocationSyncState.ok || s == LocationSyncState.inaccurate) refreshDiscovery();
    });
    if (!_sync!.running) await _sync!.start(a.id!);
    _discoveryTimer?.cancel();
    _discoveryTimer = Timer.periodic(const Duration(seconds: 25), (_) => refreshDiscovery());
    _expiryTimer?.cancel();
    final exp = a.expiresAt;
    if (exp != null) {
      final left = exp.difference(DateTime.now());
      _expiryTimer = Timer(left.isNegative ? Duration.zero : left, _onExpired);
    }
    await refreshDiscovery();
  }

  void _stopLoops() {
    _sync?.stop();
    _discoveryTimer?.cancel();
    _discoveryTimer = null;
    _expiryTimer?.cancel();
    _expiryTimer = null;
  }

  void _onExpired() {
    _stopLoops();
    final a = state.availability;
    state = state.copyWith(
      expired: true,
      cards: const [],
      matchingUsersCount: 0,
      searched: false,
      availability: a == null
          ? null
          : Availability(
              id: a.id,
              status: AvailabilityStatus.expired,
              radiusMeters: a.radiusMeters,
              expiresAt: a.expiresAt,
              locationStatus: a.locationStatus,
              locationValidUntil: a.locationValidUntil,
            ),
    );
  }

  /// Поиск: всегда с первой страницы, дедупликация по userId.
  Future<void> refreshDiscovery() async {
    if (!state.active || _loadingDiscovery) return;
    _loadingDiscovery = true;
    try {
      final byId = <String, DiscoveryCard>{};
      var page = await _api.discovery();
      for (final c in page.items) {
        byId[c.userId] = c;
      }
      final count = page.matchingUsersCount;
      final radius = page.radiusMeters;
      // Подгружаем ещё максимум 2 страницы (до 60 человек).
      var guard = 0;
      while (page.nextCursor != null && guard < 2) {
        page = await _api.discovery(cursor: page.nextCursor);
        for (final c in page.items) {
          byId[c.userId] = c;
        }
        guard++;
      }
      state = state.copyWith(
        cards: byId.values.toList(),
        matchingUsersCount: count,
        radiusMeters: radius,
        searched: true,
        clearError: true,
      );
    } on ApiError catch (e) {
      switch (e.code) {
        case 'AVAILABILITY_INACTIVE':
          await load();
        case 'LOCATION_MISSING' || 'LOCATION_STALE':
          state = state.copyWith(location: LocationSyncState.stale);
        case 'LOCATION_INACCURATE':
          state = state.copyWith(location: LocationSyncState.inaccurate);
        case 'INVALID_CURSOR':
          break; // следующий цикл начнёт заново
        default:
          state = state.copyWith(error: e);
      }
    } finally {
      _loadingDiscovery = false;
    }
  }

  /// Включить радар.
  Future<void> turnOn() async {
    if (state.busy) return;
    final perm = await LocationService.check(request: true);
    state = state.copyWith(permission: perm);
    if (perm != GeoPermission.granted) return;
    state = state.copyWith(busy: true, clearError: true);
    _startKey ??= ApiClient.newKey();
    try {
      final a = await _api.startAvailability(state.radiusMeters, idempotencyKey: _startKey!);
      _startKey = null;
      state = state.copyWith(availability: a, expired: false, busy: false);
      await _startLoops(a);
    } on ApiError catch (e) {
      state = state.copyWith(busy: false);
      switch (e.code) {
        case 'AVAILABILITY_ALREADY_ACTIVE':
          _startKey = null;
          await load();
        case 'PROFILE_INCOMPLETE':
          _startKey = null;
          navSignal.add(RadarNav.completeProfile);
        case 'IDEMPOTENCY_CONFLICT':
          _startKey = null;
          state = state.copyWith(error: e);
        default:
          if (!e.isNetwork) _startKey = null; // сетевой сбой — повтор тем же ключом
          state = state.copyWith(error: e);
      }
    }
  }

  /// Пауза: сервер сразу удаляет точку.
  Future<void> pause() async {
    if (state.busy) return;
    state = state.copyWith(busy: true);
    _stopLoops();
    try {
      await _api.pauseAvailability();
    } on ApiError catch (e) {
      state = state.copyWith(error: e);
    }
    state = state.copyWith(busy: false, cards: const [], matchingUsersCount: 0, searched: false);
    await load();
  }

  Future<void> setRadius(int r) async {
    if (state.radiusMeters == r) return;
    if (!state.active) {
      state = state.copyWith(radiusMeters: r);
      return;
    }
    state = state.copyWith(busy: true, radiusMeters: r);
    try {
      final a = await _api.changeRadius(r);
      state = state.copyWith(availability: a, radiusMeters: a.radiusMeters, busy: false);
      // Порог точности зависит от радиуса — отправим позицию заново.
      await _sync?.sendOnce();
      await refreshDiscovery();
    } on ApiError catch (e) {
      state = state.copyWith(busy: false, error: e);
      if (e.code == 'AVAILABILITY_INACTIVE') await load();
    }
  }

  Future<void> retryLocation() async {
    final perm = await LocationService.check(request: true);
    state = state.copyWith(permission: perm);
    if (perm == GeoPermission.granted && state.active) {
      await _sync?.sendOnce();
    }
  }
}

final radarProvider = NotifierProvider<RadarController, RadarState>(RadarController.new);
