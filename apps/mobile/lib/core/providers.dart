import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api/api_client.dart';
import 'auth/session_store.dart';
import 'models/models.dart';
import 'realtime/realtime_client.dart';
import 'push/push_controller.dart';
import 'push/push_gateway.dart';

final sessionStoreProvider = Provider<SessionStore>((_) => SessionStore());

final apiProvider = Provider<ApiClient>((ref) => ApiClient(ref.watch(sessionStoreProvider)));

final pushProvider = ChangeNotifierProvider<PushController>((ref) =>
    PushController(ref.watch(apiProvider), FirebasePushGateway()));

final realtimeProvider = Provider<RealtimeClient>((ref) {
  final rt = RealtimeClient();
  ref.onDispose(rt.dispose);
  return rt;
});

/// Поток событий сокета для подписки из экранов.
final realtimeEventsProvider = StreamProvider<RealtimeEvent>((ref) => ref.watch(realtimeProvider).events);

/// Тема приложения (переключатель в профиле).
final themeModeProvider = StateProvider<ThemeMode>((_) => ThemeMode.dark);

enum AuthStage { loading, signedOut, needsProfile, signedIn }

class AuthState {
  final AuthStage stage;
  final Session? session;
  const AuthState(this.stage, [this.session]);
}

/// Состояние входа. Роутер перенаправляет по [AuthStage].
class AuthController extends Notifier<AuthState> {
  @override
  AuthState build() {
    final api = ref.read(apiProvider);
    api.onSessionRefreshed = (s) => ref.read(realtimeProvider).connect(s.accessToken);
    api.onSessionLost = () => _signedOut();
    ref.read(realtimeProvider).onUnauthorized = () async => (await api.refreshNow())?.accessToken;
    Future.microtask(_restore);
    return const AuthState(AuthStage.loading);
  }

  ApiClient get _api => ref.read(apiProvider);

  Future<void> _restore() async {
    final s = await _api.restore();
    if (s == null) return _signedOut();
    try {
      final me = await _api.me(); // заодно проверяет/обновляет токен
      _signedIn(_api.session ?? s, me.profileComplete);
    } catch (_) {
      if (_api.session == null) {
        _signedOut();
      } else {
        // Нет сети: пускаем в приложение с сохранённой сессией.
        _signedIn(_api.session!, s.profileComplete);
      }
    }
  }

  void _signedIn(Session s, bool profileComplete) {
    ref.read(realtimeProvider).connect(s.accessToken);
    unawaited(ref.read(pushProvider).attach(s.userId));
    state = AuthState(profileComplete ? AuthStage.signedIn : AuthStage.needsProfile, s);
  }

  void _signedOut() {
    ref.read(realtimeProvider).disconnect();
    unawaited(ref.read(pushProvider).beforeLogout());
    state = const AuthState(AuthStage.signedOut);
  }

  Future<void> login(String email, String password) async {
    final s = await _api.login(email, password);
    _signedIn(s, s.profileComplete);
  }

  /// Вызывается после заполнения имени и интересов.
  void markProfileComplete() {
    final s = _api.session;
    if (s == null) return;
    final upd = s.copyWith(profileComplete: true);
    _api.setSession(upd);
    state = AuthState(AuthStage.signedIn, upd);
  }

  Future<void> logout() async {
    await ref.read(pushProvider).beforeLogout();
    try {
      await _api.logout();
    } catch (_) {}
    _signedOut();
  }

  Future<void> deleteAccount(String password) async {
    await _api.deleteAccount(password);
    await ref.read(pushProvider).beforeLogout();
    _signedOut();
  }
}

final authProvider = NotifierProvider<AuthController, AuthState>(AuthController.new);

/// Мой профиль (обновлять через ref.invalidate(myProfileProvider)).
final myProfileProvider = FutureProvider<MyProfile>((ref) => ref.watch(apiProvider).me());

/// Каталог интересов.
final interestsCatalogProvider = FutureProvider<List<Interest>>((ref) => ref.watch(apiProvider).allInterests());

/// Суммарно непрочитанных сообщений (для бейджа в таббаре). Обновляет модуль чатов.
final totalUnreadProvider = StateProvider<int>((_) => 0);

/// Количество входящих pending-приглашений (бейдж на колокольчике). Обновляет модуль приглашений.
final incomingInvitesProvider = StateProvider<int>((_) => 0);
