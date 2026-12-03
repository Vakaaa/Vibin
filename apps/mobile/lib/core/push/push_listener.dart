import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_error.dart';
import '../providers.dart';
import 'push_controller.dart';
import 'push_message.dart';

final pushMessengerKey = GlobalKey<ScaffoldMessengerState>();

/// Navigation waits for restored authentication and verifies the object's
/// current accessibility over REST. Push payloads are never authorization.
class PushListener extends ConsumerStatefulWidget {
  final Widget child;
  final void Function(String route) onNavigate;
  const PushListener({
    super.key,
    required this.child,
    required this.onNavigate,
  });

  @override
  ConsumerState<PushListener> createState() => _PushListenerState();
}

class _PushListenerState extends ConsumerState<PushListener>
    with WidgetsBindingObserver {
  late final PushController _push;
  StreamSubscription<PushMessage>? _foreground;
  bool _opening = false;
  bool _scheduled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _push = ref.read(pushProvider);
    _push.addListener(_scheduleOpen);
    _foreground = _push.foreground.listen(_showForeground);
    _scheduleOpen();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_push.resume());
      _scheduleOpen();
    }
  }

  void _showForeground(PushMessage message) {
    if (!mounted || ref.read(authProvider).stage != AuthStage.signedIn) return;
    final owner = ref.read(authProvider).session?.userId;
    pushMessengerKey.currentState?.showSnackBar(
      SnackBar(
        content: Text(message.label),
        action: SnackBarAction(
          label: 'Открыть',
          onPressed: () {
            if (mounted && ref.read(authProvider).session?.userId == owner) {
              _push.open(message);
            }
          },
        ),
      ),
    );
  }

  void _scheduleOpen() {
    if (!mounted || _scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted) unawaited(_openPending());
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _openPending() async {
    if (_opening || ref.read(authProvider).stage != AuthStage.signedIn) return;
    final message = _push.takePending();
    if (message == null) return;
    _opening = true;
    final user = ref.read(authProvider).session?.userId;
    bool stillSignedIn() =>
        mounted &&
        ref.read(authProvider).stage == AuthStage.signedIn &&
        ref.read(authProvider).session?.userId == user;
    try {
      final api = ref.read(apiProvider);
      String route;
      if (message.type == 'invitation_received') {
        await api.invitation(message.invitationId!);
        route = '/invitations';
      } else {
        await api.conversation(message.conversationId!);
        route = '/chat/${message.conversationId}';
      }
      if (stillSignedIn() && !message.isExpired(DateTime.now())) {
        widget.onNavigate(route);
      }
    } catch (error) {
      if (stillSignedIn()) {
        final transient =
            error is ApiError &&
            (error.isNetwork || (error.status ?? 0) >= 500);
        pushMessengerKey.currentState?.showSnackBar(
          SnackBar(
            content: Text(
              transient
                  ? 'Нет связи с сервером. Попробуй ещё раз.'
                  : 'Уведомление больше недоступно.',
            ),
            action: transient
                ? SnackBarAction(
                    label: 'Повторить',
                    onPressed: () {
                      if (stillSignedIn()) _push.open(message);
                    },
                  )
                : null,
          ),
        );
      }
    } finally {
      _opening = false;
      if (mounted) _scheduleOpen();
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(authProvider, (previous, next) {
      if (next.stage == AuthStage.signedOut ||
          previous?.session?.userId != next.session?.userId) {
        pushMessengerKey.currentState?.clearSnackBars();
      }
      _scheduleOpen();
    });
    return widget.child;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _push.removeListener(_scheduleOpen);
    unawaited(_foreground?.cancel());
    super.dispose();
  }
}
