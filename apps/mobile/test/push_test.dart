import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibin/core/api/api_client.dart';
import 'package:vibin/core/api/api_error.dart';
import 'package:vibin/core/auth/session_store.dart';
import 'package:vibin/core/models/models.dart';
import 'package:vibin/core/push/push_controller.dart';
import 'package:vibin/core/push/push_gateway.dart';
import 'package:vibin/core/push/push_message.dart';
import 'package:vibin/core/push/push_listener.dart';
import 'package:vibin/core/providers.dart';

const userA = '11111111-1111-4111-8111-111111111111';
const userB = '22222222-2222-4222-8222-222222222222';
const objectId = '33333333-3333-4333-8333-333333333333';
const eventId = '44444444-4444-4444-8444-444444444444';

Session makeSession(String id) => Session(
  accessToken: 'access-$id',
  accessTokenExpiresAt: DateTime.now().add(const Duration(minutes: 15)),
  refreshToken: 'refresh-$id',
  refreshTokenExpiresAt: DateTime.now().add(const Duration(days: 30)),
  userId: id,
  profileComplete: true,
);

Map<String, dynamic> payload({
  String type = 'message_received',
  String id = eventId,
}) => {
  'notificationId': id,
  'type': type,
  'expiresAt': DateTime.now()
      .add(const Duration(hours: 1))
      .toUtc()
      .toIso8601String(),
  'conversationId': objectId,
  'invitationId': objectId,
};

class FakeApi extends ApiClient {
  Session? current = makeSession(userA);
  final registrations = <({String user, String id, String token})>[];
  final removals = <String>[];
  Completer<void>? registerGate;
  Completer<void>? registerStarted;
  bool offline = false;
  int lookups = 0;
  Object? lookupFailure;
  Completer<void>? lookupGate;
  FakeApi() : super(SessionStore());
  @override
  Session? get session => current;
  @override
  Future<void> registerDevice({
    required String installationId,
    required String platform,
    required String pushToken,
  }) async {
    final user = current!.userId;
    registerStarted?.complete();
    await registerGate?.future;
    if (offline) throw StateError('offline');
    registrations.add((user: user, id: installationId, token: pushToken));
  }

  @override
  Future<void> unregisterDevice(String installationId) async {
    if (offline) throw StateError('offline');
    removals.add(installationId);
  }

  @override
  Future<Conversation> conversation(String id) async {
    lookups++;
    await lookupGate?.future;
    if (lookupFailure != null) throw lookupFailure!;
    return Conversation(
      id: id,
      otherUser: const PublicUser(userId: userB, displayName: 'B'),
      lastMessage: null,
      unreadCount: 0,
      lastReadSequence: 0,
      sendingAllowed: true,
      createdAt: DateTime.now(),
    );
  }
}

class FakeAuth extends AuthController {
  final AuthStage initial;
  FakeAuth([this.initial = AuthStage.signedIn]);
  @override
  AuthState build() => AuthState(initial, makeSession(userA));
  void change(AuthStage stage) => state = AuthState(
    stage,
    stage == AuthStage.signedOut ? null : makeSession(userA),
  );
}

class FakeGateway implements PushGateway {
  bool configured = true;
  bool allowed = true;
  bool autoEnabled = false;
  bool deletionFails = false;
  int generation = 0;
  int tokenRequests = 0;
  int prompts = 0;
  int clearCalls = 0;
  Map<String, dynamic>? initial;
  final tokens = StreamController<String>.broadcast();
  final messages = StreamController<Map<String, dynamic>>.broadcast();
  final taps = StreamController<Map<String, dynamic>>.broadcast();
  @override
  Future<bool> initialize() async => configured;
  @override
  Future<bool> hasPermission() async => allowed;
  @override
  Future<bool> requestPermission() async {
    prompts++;
    return allowed;
  }

  @override
  Future<String?> token() async {
    tokenRequests++;
    return 'token-$generation';
  }

  @override
  Future<void> autoInit(bool enabled) async {
    autoEnabled = enabled;
  }

  @override
  Future<void> deleteToken() async {
    if (deletionFails) throw StateError('offline');
    generation++;
  }

  @override
  Future<void> clearNotifications() async {
    clearCalls++;
  }

  @override
  Future<void> openSettings() async {}
  @override
  Stream<String> get tokenChanges => tokens.stream;
  @override
  Stream<Map<String, dynamic>> get foreground => messages.stream;
  @override
  Stream<Map<String, dynamic>> get opened => taps.stream;
  @override
  Future<Map<String, dynamic>?> initialMessage() async => initial;
  Future<void> close() async {
    await tokens.close();
    await messages.close();
    await taps.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeApi api;
  late FakeGateway gateway;
  late PushController push;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    api = FakeApi();
    gateway = FakeGateway();
  });
  tearDown(() async {
    push.dispose();
    await gateway.close();
  });

  test(
    'payload validation rejects expired, unknown and arbitrary-route payloads',
    () async {
      push = PushController(api, gateway);
      expect(PushMessage.parse(payload())?.conversationId, objectId);
      expect(
        PushMessage.parse(payload(type: 'invitation_received'))?.invitationId,
        objectId,
      );
      expect(
        PushMessage.parse({...payload(), 'conversationId': '/profile/delete'}),
        isNull,
      );
      expect(PushMessage.parse(payload(type: 'open_url')), isNull);
      expect(PushMessage.parse({...payload(), 'expiresAt': 'invalid'}), isNull);
      expect(
        PushMessage.parse({...payload(), 'expiresAt': '2000-01-01T00:00:00Z'}),
        isNull,
      );
      await push.ready;
    },
  );

  test('no token or permission prompt before explicit opt-in', () async {
    push = PushController(api, gateway);
    await push.attach(userA);
    expect(gateway.prompts, 0);
    expect(gateway.tokenRequests, 0);
    expect(api.registrations, isEmpty);
    await push.setEnabled(true);
    expect(push.status, PushStatus.enabled);
    expect(api.registrations.single.user, userA);
    expect(gateway.autoEnabled, isTrue);
  });

  test('denied OS permission never registers a device', () async {
    gateway.allowed = false;
    push = PushController(api, gateway);
    await push.attach(userA);
    await push.setEnabled(true);
    expect(push.status, PushStatus.denied);
    expect(push.enabled, isFalse);
    expect(gateway.tokenRequests, 0);
    expect(api.registrations, isEmpty);
  });

  test(
    'missing Firebase configuration leaves the app usable without push',
    () async {
      gateway.configured = false;
      push = PushController(api, gateway);
      await push.attach(userA);
      await push.setEnabled(true);
      expect(push.status, PushStatus.unavailable);
      expect(api.registrations, isEmpty);
    },
  );

  test(
    'token refresh updates the same installation and disabling removes it',
    () async {
      push = PushController(api, gateway);
      await push.attach(userA);
      await push.setEnabled(true);
      gateway.generation++;
      gateway.tokens.add('token-1');
      await Future<void>.delayed(Duration.zero);
      await push.idle;
      expect(api.registrations.length, 2);
      expect(api.registrations.last.id, api.registrations.first.id);
      expect(api.registrations.last.token, 'token-1');
      await push.setEnabled(false);
      expect(api.removals, contains(api.registrations.last.id));
      expect(gateway.autoEnabled, isFalse);
      expect(push.status, PushStatus.off);
    },
  );

  test('logout waits for an in-flight registration, then removes it', () async {
    api.registerGate = Completer<void>();
    api.registerStarted = Completer<void>();
    push = PushController(api, gateway);
    await push.attach(userA);
    final enabling = push.setEnabled(true);
    await api.registerStarted!.future;
    final logout = push.beforeLogout();
    api.registerGate!.complete();
    await enabling;
    await logout;
    expect(api.removals, contains(api.registrations.single.id));
    expect(gateway.autoEnabled, isFalse);
    expect(push.status, PushStatus.off);
    expect(gateway.clearCalls, greaterThan(0));
  });

  test(
    'offline logout cannot reuse the old token for a different account',
    () async {
      push = PushController(api, gateway);
      await push.attach(userA);
      await push.setEnabled(true);
      final old = api.registrations.single;
      api.offline = true;
      gateway.deletionFails = true;
      await push.beforeLogout();
      api.current = makeSession(userB);
      api.offline = false;
      await push.attach(userB);
      expect(api.registrations.length, 1);
      expect(push.status, PushStatus.error);
      gateway.deletionFails = false;
      await push.resume();
      expect(api.registrations.last.user, userB);
      expect(api.registrations.last.token, isNot(old.token));
      expect(api.registrations.last.id, isNot(old.id));
    },
  );

  test(
    'persisted ownership is reconciled after an interrupted account switch',
    () async {
      SharedPreferences.setMockInitialValues({
        'vibin.push.enabled': true,
        'vibin.push.owner': userA,
      });
      api.current = makeSession(userB);
      push = PushController(api, gateway);
      await push.attach(userB);
      expect(gateway.generation, 1);
      expect(api.registrations.single.user, userB);
      expect(api.registrations.single.token, 'token-1');
    },
  );

  test(
    'notification taps survive startup, deduplicate and clear on logout',
    () async {
      gateway.initial = payload();
      push = PushController(api, gateway);
      await push.ready;
      expect(push.takePending()?.conversationId, objectId);
      gateway.taps.add(payload());
      await Future<void>.delayed(Duration.zero);
      expect(push.takePending(), isNull);
      gateway.taps.add(payload(id: objectId));
      await Future<void>.delayed(Duration.zero);
      await push.beforeLogout();
      expect(push.takePending(), isNull);
    },
  );

  test(
    'foreground messages deduplicate and are suppressed after logout',
    () async {
      push = PushController(api, gateway);
      await push.attach(userA);
      await push.setEnabled(true);
      final received = <PushMessage>[];
      final sub = push.foreground.listen(received.add);
      gateway.messages.add(payload());
      gateway.messages.add(payload());
      await Future<void>.delayed(Duration.zero);
      expect(received.length, 1);
      await push.beforeLogout();
      gateway.messages.add(payload(id: objectId));
      await Future<void>.delayed(Duration.zero);
      expect(received.length, 1);
      await sub.cancel();
    },
  );

  Widget harness(FakeAuth auth, List<String> routes) => ProviderScope(
    overrides: [
      apiProvider.overrideWithValue(api),
      pushProvider.overrideWith((ref) => push),
      authProvider.overrideWith(() => auth),
    ],
    child: MaterialApp(
      scaffoldMessengerKey: pushMessengerKey,
      home: PushListener(
        onNavigate: routes.add,
        child: const Scaffold(body: Text('App')),
      ),
    ),
  );

  testWidgets(
    'cold-start tap waits for authentication and checks REST before navigation',
    (tester) async {
      gateway.initial = payload();
      push = PushController(api, gateway);
      await push.ready;
      final auth = FakeAuth(AuthStage.loading);
      final routes = <String>[];
      await tester.pumpWidget(harness(auth, routes));
      await tester.pumpAndSettle();
      expect(api.lookups, 0);
      expect(routes, isEmpty);
      auth.change(AuthStage.signedIn);
      await tester.pumpAndSettle();
      expect(api.lookups, 1);
      expect(routes, ['/chat/$objectId']);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('inaccessible push target never navigates', (tester) async {
    api.lookupFailure = const ApiError(
      status: 404,
      code: 'RESOURCE_NOT_FOUND',
      message: 'hidden',
    );
    push = PushController(api, gateway);
    await push.ready;
    final routes = <String>[];
    await tester.pumpWidget(harness(FakeAuth(), routes));
    push.open(PushMessage.parse(payload())!);
    await tester.pumpAndSettle();
    expect(api.lookups, 1);
    expect(routes, isEmpty);
    expect(find.text('Уведомление больше недоступно.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('logout while checking a notification cancels navigation', (
    tester,
  ) async {
    api.lookupGate = Completer<void>();
    push = PushController(api, gateway);
    await push.ready;
    final auth = FakeAuth();
    final routes = <String>[];
    await tester.pumpWidget(harness(auth, routes));
    push.open(PushMessage.parse(payload())!);
    await tester.pump();
    expect(api.lookups, 1);
    auth.change(AuthStage.signedOut);
    api.lookupGate!.complete();
    await tester.pumpAndSettle();
    expect(routes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
