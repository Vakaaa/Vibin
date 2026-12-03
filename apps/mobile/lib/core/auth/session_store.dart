import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../models/models.dart';

/// Токены — только в защищённом хранилище ОС (Keychain / Keystore).
class SessionStore {
  static const _key = 'vibin.session';
  static const _installKey = 'vibin.installationId';
  final FlutterSecureStorage _secure;

  SessionStore([FlutterSecureStorage? secure])
      : _secure = secure ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(encryptedSharedPreferences: true),
            );

  Future<Session?> read() async {
    final raw = await _secure.read(key: _key);
    if (raw == null) return null;
    try {
      final s = Session.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      if (s.refreshTokenExpiresAt.isBefore(DateTime.now())) {
        await clear();
        return null;
      }
      return s;
    } catch (_) {
      await clear();
      return null;
    }
  }

  Future<void> write(Session s) => _secure.write(key: _key, value: jsonEncode(s.toJson()));

  Future<void> clear() => _secure.delete(key: _key);

  /// UUID установки приложения для PUT /me/devices/:installationId.
  static Future<String> installationId() async {
    final prefs = await SharedPreferences.getInstance();
    var id = prefs.getString(_installKey);
    if (id == null) {
      id = const Uuid().v4();
      await prefs.setString(_installKey, id);
    }
    return id;
  }

  /// A new binding after logout prevents an offline old session owning this ID.
  static Future<void> rotateInstallationId() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_installKey, const Uuid().v4());
  }
}
