import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/api_client.dart';
import '../api/api_error.dart';
import '../auth/session_store.dart';
import 'push_gateway.dart';
import 'push_message.dart';

enum PushStatus { unavailable, off, denied, connecting, enabled, error }

/// Serializes device registration and cleanup. A logout invalidates in-flight
/// work immediately, then removes the server binding and the Firebase token.
class PushController extends ChangeNotifier {
  static const _enabledKey = 'vibin.push.enabled';
  static const _ownerKey = 'vibin.push.owner';
  static const _resetKey = 'vibin.push.resetRequired';
  final ApiClient api;
  final PushGateway gateway;
  late final Future<void> ready = _initialize();
  late SharedPreferences _prefs;
  final _subscriptions = <StreamSubscription<dynamic>>[];
  final _foreground = StreamController<PushMessage>.broadcast();
  final _seenForeground = <String>{};
  final _seenOpened = <String>{};
  Future<void> _tail = Future.value();
  Timer? _retry;
  int _failures = 0;
  int _epoch = 0;
  String? _userId;
  String? _registeredToken;
  bool _disposed = false;
  bool _disconnecting = false;
  bool _available = false;
  bool _enabled = false;
  PushStatus _status = PushStatus.off;
  PushMessage? _pending;

  PushController(this.api, this.gateway) {
    unawaited(ready);
  }

  bool get available => _available;
  bool get enabled => _enabled;
  PushStatus get status => _status;
  Stream<PushMessage> get foreground => _foreground.stream;
  Future<void> get idle => _tail;

  String get description => switch (_status) {
    PushStatus.unavailable => 'Пока недоступны',
    PushStatus.off => 'Сообщения и приглашения',
    PushStatus.denied => 'Разреши уведомления в настройках Android',
    PushStatus.connecting => 'Подключаем уведомления…',
    PushStatus.enabled => 'Сообщения и приглашения включены',
    PushStatus.error => 'Не удалось подключить. Попробуем ещё раз',
  };

  Future<void> _initialize() async {
    try {
      _prefs = await SharedPreferences.getInstance();
      _enabled = _prefs.getBool(_enabledKey) ?? false;
      _available = await gateway.initialize();
      if (_disposed) return;
      if (!_available) {
        _setStatus(PushStatus.unavailable);
        return;
      }
      _subscriptions.add(
        gateway.tokenChanges.listen((_) {
          _registeredToken = null;
          unawaited(_enqueue(_sync));
        }, onError: (_) => _failed()),
      );
      _subscriptions.add(
        gateway.foreground.listen((data) {
          if (_userId == null || !_enabled || _disposed) return;
          final message = PushMessage.parse(data);
          if (message != null && _remember(_seenForeground, message.id)) {
            _foreground.add(message);
          }
        }),
      );
      _subscriptions.add(gateway.opened.listen(_receiveOpen));
      final initial = await gateway.initialMessage();
      if (initial != null) _receiveOpen(initial);
      _setStatus(PushStatus.off);
    } catch (_) {
      _available = false;
      _setStatus(PushStatus.unavailable);
    }
  }

  bool _remember(Set<String> seen, String id) {
    if (!seen.add(id)) return false;
    if (seen.length > 100) seen.remove(seen.first);
    return true;
  }

  void _receiveOpen(Map<String, dynamic> data) {
    final message = PushMessage.parse(data);
    if (!_disposed && message != null && _remember(_seenOpened, message.id)) {
      open(message);
    }
  }

  void open(PushMessage message) {
    if (_disposed || message.isExpired(DateTime.now())) return;
    _pending = message;
    notifyListeners();
  }

  PushMessage? takePending() {
    final message = _pending;
    _pending = null;
    return message != null && !message.isExpired(DateTime.now())
        ? message
        : null;
  }

  Future<void> attach(String userId) {
    if (_userId != userId) {
      if (_userId != null) _pending = null;
      _epoch++;
      _registeredToken = null;
      _seenForeground.clear();
    }
    _userId = userId;
    _disconnecting = false;
    return _enqueue(_sync);
  }

  Future<void> setEnabled(bool value) async {
    await ready;
    if (!_available || _disposed || _userId == null) return;
    final epoch = _epoch;
    if (value) {
      try {
        final allowed = await gateway.requestPermission();
        if (_disposed || epoch != _epoch) return;
        if (!allowed) {
          _enabled = false;
          await _prefs.setBool(_enabledKey, false);
          await _enqueue(_clearRegistration);
          _setStatus(PushStatus.denied);
          return;
        }
      } catch (_) {
        _setStatus(PushStatus.error);
        return;
      }
    }
    if (epoch != _epoch || _disposed) return;
    _enabled = value;
    _epoch++;
    _retry?.cancel();
    await _prefs.setBool(_enabledKey, value);
    await _enqueue(value ? _sync : _clearRegistration);
    if (!value && _status != PushStatus.error) _setStatus(PushStatus.off);
  }

  /// Call while the old API session still exists. Expired sessions can still
  /// delete the FCM token; failed deletion is persisted and retried before reuse.
  Future<void> beforeLogout() {
    if (_disconnecting) return Future.value();
    _disconnecting = true;
    _userId = null;
    _epoch++;
    _pending = null;
    _seenForeground.clear();
    _seenOpened.clear();
    _retry?.cancel();
    return _enqueue(() async {
      await _clearRegistration();
      _setStatus(PushStatus.off);
    });
  }

  Future<void> resume() {
    // Reconcile OS permission and a registration removed on the server.
    _registeredToken = null;
    return _enqueue(_sync);
  }

  Future<void> openSettings() async {
    try {
      await gateway.openSettings();
    } catch (_) {
      _setStatus(PushStatus.error);
    }
  }

  Future<void> _enqueue(Future<void> Function() action) {
    _tail = _tail
        .then((_) async {
          await ready;
          if (!_disposed && _available) await action();
        })
        .catchError((Object error) => _failed(error));
    return _tail;
  }

  bool _current(int epoch, String user) =>
      !_disposed &&
      _epoch == epoch &&
      _userId == user &&
      _enabled &&
      api.session?.userId == user;

  Future<void> _sync() async {
    final user = _userId;
    if (!_enabled || user == null || api.session?.userId != user) {
      if (_prefs.getBool(_resetKey) == true) await _clearRegistration();
      return;
    }
    final epoch = _epoch;
    if (!await gateway.hasPermission()) {
      await _clearRegistration();
      if (_current(epoch, user)) _setStatus(PushStatus.denied);
      return;
    }
    if (!_current(epoch, user)) return;
    _setStatus(PushStatus.connecting);
    final owner = _prefs.getString(_ownerKey);
    if (_prefs.getBool(_resetKey) == true || (owner != null && owner != user)) {
      await _clearRegistration();
    }
    if (!_current(epoch, user)) return;
    // Persist ownership before requesting a token so an interrupted login can
    // never reuse another account's Firebase registration on the next launch.
    await _prefs.setString(_ownerKey, user);
    await gateway.autoInit(true);
    final token = await gateway.token();
    if (!_current(epoch, user)) return;
    if (token == null || token.isEmpty) {
      throw StateError('Push token unavailable');
    }
    if (token != _registeredToken) {
      final id = await SessionStore.installationId();
      if (!_current(epoch, user)) return;
      await api.registerDevice(
        installationId: id,
        platform: 'android',
        pushToken: token,
      );
      if (!_current(epoch, user)) return;
      _registeredToken = token;
    }
    _failures = 0;
    _retry?.cancel();
    _setStatus(PushStatus.enabled);
  }

  Future<void> _clearRegistration() async {
    _registeredToken = null;
    await _prefs.setBool(_resetKey, true);
    await gateway.autoInit(false);
    final owner = _prefs.getString(_ownerKey);
    if (owner != null && api.session?.userId == owner) {
      try {
        await api.unregisterDevice(await SessionStore.installationId());
      } catch (_) {
        // Logout/revocation also removes registrations server-side. Never reuse
        // this token or installation ID if the server could not be reached.
      }
    }
    try {
      await gateway.clearNotifications();
    } catch (_) {
      // Clearing the tray is best effort; token deletion remains mandatory.
    }
    await gateway.deleteToken();
    await SessionStore.rotateInstallationId();
    await _prefs.remove(_ownerKey);
    await _prefs.setBool(_resetKey, false);
  }

  void _failed([Object? error]) {
    if (_disposed || !_available) return;
    _setStatus(PushStatus.error);
    _retry?.cancel();
    final backoff = Duration(
      seconds: (30 * (1 << _failures.clamp(0, 4).toInt()))
          .clamp(30, 300)
          .toInt(),
    );
    final retryAfter = error is ApiError ? error.retryAfter : null;
    final delay = retryAfter != null && retryAfter > backoff
        ? retryAfter
        : backoff;
    _failures++;
    _retry = Timer(delay, () => unawaited(_enqueue(_sync)));
  }

  void _setStatus(PushStatus status) {
    if (_disposed) return;
    _status = status;
    notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _epoch++;
    _retry?.cancel();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    unawaited(_foreground.close());
    super.dispose();
  }
}
