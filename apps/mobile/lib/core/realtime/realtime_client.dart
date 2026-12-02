import 'dart:async';

import 'package:socket_io_client/socket_io_client.dart' as io;

import '../config.dart';
import '../models/models.dart';

/// Событие Socket.IO в общей оболочке {eventId, version, occurredAt, data}.
class RealtimeEvent {
  final String name;
  final String eventId;
  final Map<String, dynamic> data;
  const RealtimeEvent(this.name, this.eventId, this.data);
}

/// Клиент /realtime. Только принимает события — команды идут через REST.
/// После каждого (пере)подключения UI обязан перечитать данные через REST
/// ([onConnected]), т.к. события могут теряться.
class RealtimeClient {
  io.Socket? _socket;
  final _events = StreamController<RealtimeEvent>.broadcast();
  final _connected = StreamController<bool>.broadcast();
  final _seen = <String>{};

  /// Вызывается при отказе авторизации — нужно обновить токен и вызвать [connect] снова.
  Future<String?> Function()? onUnauthorized;

  Stream<RealtimeEvent> get events => _events.stream;
  Stream<bool> get connection => _connected.stream;
  Stream<Message> get messages =>
      events.where((e) => e.name == 'message.created').map((e) => Message.fromJson(
            Map<String, dynamic>.from(e.data['message'] as Map),
          ));

  static const _names = [
    'message.created',
    'conversation.read',
    'conversation.updated',
    'invitation.created',
    'invitation.updated',
  ];

  void connect(String accessToken) {
    disconnect();
    final s = io.io(
      AppConfig.realtimeUrl,
      io.OptionBuilder()
          .setPath('/socket.io')
          .setTransports(['websocket'])
          .setAuth({'accessToken': accessToken})
          .disableAutoConnect()
          .enableReconnection()
          .build(),
    );
    // Обработчики регистрируем ДО подключения.
    for (final name in _names) {
      s.on(name, (payload) => _handle(name, payload));
    }
    s.onConnect((_) => _connected.add(true));
    s.onDisconnect((reason) {
      _connected.add(false);
      // Сервер сам разорвал (например, сессия отозвана/обновлена) — авто-переподключения нет.
      if (reason == 'io server disconnect') _reauth();
    });
    s.onConnectError((err) {
      _connected.add(false);
      final code = err is Map ? (err['data'] is Map ? err['data']['code'] : null) : null;
      if (code == 'UNAUTHORIZED') _reauth();
    });
    _socket = s;
    s.connect();
  }

  Future<void> _reauth() async {
    final cb = onUnauthorized;
    if (cb == null) return;
    final token = await cb();
    if (token != null) connect(token);
  }

  void _handle(String name, dynamic payload) {
    if (payload is! Map) return;
    final env = Map<String, dynamic>.from(payload);
    final id = env['eventId'] as String? ?? '';
    // Дедупликация по eventId (события могут повторяться).
    if (id.isNotEmpty) {
      if (_seen.contains(id)) return;
      _seen.add(id);
      if (_seen.length > 2000) _seen.remove(_seen.first);
    }
    _events.add(RealtimeEvent(name, id, Map<String, dynamic>.from((env['data'] as Map?) ?? const {})));
  }

  void disconnect() {
    _socket?.dispose();
    _socket = null;
  }

  void dispose() {
    disconnect();
    _events.close();
    _connected.close();
  }
}
