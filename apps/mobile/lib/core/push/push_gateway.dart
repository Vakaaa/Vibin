import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

abstract class PushGateway {
  Future<bool> initialize();
  Future<bool> hasPermission();
  Future<bool> requestPermission();
  Future<String?> token();
  Future<void> autoInit(bool enabled);
  Future<void> deleteToken();
  Future<void> clearNotifications();
  Future<void> openSettings();
  Stream<String> get tokenChanges;
  Stream<Map<String, dynamic>> get foreground;
  Stream<Map<String, dynamic>> get opened;
  Future<Map<String, dynamic>?> initialMessage();
}

// Android displays the notification payload itself in the background. Do not
// show it again or mutate the authenticated app state from a background isolate.
@pragma('vm:entry-point')
Future<void> vibinBackgroundMessage(RemoteMessage message) async {}

class FirebasePushGateway implements PushGateway {
  static const _channel = MethodChannel('vibin/notifications');
  FirebaseMessaging get _messaging => FirebaseMessaging.instance;

  @override
  Future<bool> initialize() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      await Firebase.initializeApp();
      FirebaseMessaging.onBackgroundMessage(vibinBackgroundMessage);
      return true;
    } catch (_) {
      // A build without google-services.json must still support REST/Socket.IO.
      return false;
    }
  }

  @override
  Future<bool> hasPermission() async =>
      (await _messaging.getNotificationSettings()).authorizationStatus ==
      AuthorizationStatus.authorized;
  @override
  Future<bool> requestPermission() async =>
      (await _messaging.requestPermission()).authorizationStatus ==
      AuthorizationStatus.authorized;
  @override
  // Backend API 0.8.0 uses FCM registration tokens. FID migration must update
  // both the device contract and HTTP v1 sender, not only this client.
  // ignore: deprecated_member_use
  Future<String?> token() => _messaging.getToken();
  @override
  Future<void> autoInit(bool enabled) => _messaging.setAutoInitEnabled(enabled);
  @override
  // ignore: deprecated_member_use
  Future<void> deleteToken() => _messaging.deleteToken();
  @override
  Future<void> clearNotifications() => _channel.invokeMethod<void>('clear');
  @override
  Future<void> openSettings() => _channel.invokeMethod<void>('settings');
  @override
  // ignore: deprecated_member_use
  Stream<String> get tokenChanges => _messaging.onTokenRefresh;
  @override
  Stream<Map<String, dynamic>> get foreground =>
      FirebaseMessaging.onMessage.map((m) => m.data);
  @override
  Stream<Map<String, dynamic>> get opened =>
      FirebaseMessaging.onMessageOpenedApp.map((m) => m.data);
  @override
  Future<Map<String, dynamic>?> initialMessage() async =>
      (await _messaging.getInitialMessage())?.data;
}
