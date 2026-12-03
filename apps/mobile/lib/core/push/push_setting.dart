import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';
import 'push_controller.dart';

class PushSetting extends ConsumerWidget {
  const PushSetting({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return const SizedBox.shrink();
    }
    final push = ref.watch(pushProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          secondary: const Icon(Icons.notifications_outlined),
          title: const Text('Уведомления'),
          subtitle: Text(push.description),
          value: push.enabled,
          onChanged: push.available && push.status != PushStatus.connecting
              ? push.setEnabled
              : null,
        ),
        if (push.status == PushStatus.denied)
          TextButton(
            onPressed: push.openSettings,
            child: const Text('Открыть настройки Android'),
          ),
        if (push.status == PushStatus.error)
          TextButton(
            onPressed: push.resume,
            child: const Text('Повторить подключение'),
          ),
      ],
    );
  }
}
