import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Mirrors the session and the crypto identity into the platform keystore.
///
/// The matrix SDK keeps the access token, the SSSS cache and the Olm account in
/// its database and takes an optional second place to keep them in
/// (`MatrixSdkDatabase.init(secureStorage:)`). Losing that database then stops
/// meaning losing the login, and stops meaning a fresh device identity that
/// cannot read the history it already has the keys for.
///
/// Everything here is deliberately best effort. The SDK calls some of these
/// hooks without a try/catch of its own — `updateClientKeys` among them — so an
/// unusable keystore (no libsecret on a Linux box, a locked keychain) has to
/// degrade to "database only" rather than fail the login it was meant to protect.
class SecureStorageBackend {
  SecureStorageBackend._();

  /// Defaults on purpose: no biometric prompt in front of a token read at
  /// startup, and the platform's own encrypted storage underneath.
  static const FlutterSecureStorage _storage = FlutterSecureStorage();

  static bool _warned = false;

  /// The `secureStorage` argument for `MatrixSdkDatabase.init`, or `null` where
  /// there is no keystore to write to. Web keeps its session in IndexedDB, which
  /// is the same trust domain as the page, so mirroring it would be theatre.
  ///
  /// Linux is held back rather than trusted. Its keystore is not a syscall but a
  /// D-Bus service — gnome-keyring, KWallet — that a headless session does not
  /// run, and the Linux CI shards die inside `Client.init()` with nothing on
  /// stdout while this mirroring is wired in. Until that is understood the
  /// desktop keeps exactly what it had before this backend existed: the session
  /// in its database, and no second place to lose.
  static ({
    Future<void> Function(String key) delete,
    Future<String?> Function(String key) read,
    Future<void> Function(String key, String value) write,
  })?
  forDatabase() {
    if (kIsWeb) return null;
    if (Platform.isLinux) {
      _warnOnce('use the keystore on Linux', 'no keystore on this platform');
      return null;
    }
    return (read: _read, write: _write, delete: _delete);
  }

  static Future<String?> _read(String key) async {
    try {
      return await _storage.read(key: key);
    } catch (error) {
      _warnOnce('read', error);
      return null;
    }
  }

  static Future<void> _write(String key, String value) async {
    try {
      await _storage.write(key: key, value: value);
    } catch (error) {
      _warnOnce('write', error);
    }
  }

  static Future<void> _delete(String key) async {
    try {
      await _storage.delete(key: key);
    } catch (error) {
      _warnOnce('delete', error);
    }
  }

  /// Once per process, because a device without a usable keystore would
  /// otherwise log this on every crypto write.
  static void _warnOnce(String operation, Object error) {
    if (_warned) return;
    _warned = true;
    debugPrint(
      '[SecureStorage] could not $operation the keystore ($error) — session '
      'and crypto data stay in the database only',
    );
  }
}
