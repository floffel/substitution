import 'package:flutter/foundation.dart';
import 'package:flutter_vodozemac/flutter_vodozemac.dart' as flutter_vodozemac;
import 'package:vodozemac/vodozemac.dart' as vod;

/// Loads the vodozemac (Olm/Megolm) backend for the current isolate.
///
/// The matrix SDK only builds its `Encryption` object while vodozemac reports itself as
/// initialized (`Client.init()` gates on `vod.isInitialized()`), so a process that skips this
/// step still logs in and syncs normally but silently never reads or writes an encrypted room.
///
/// Native platforms load the Cargokit-built dynamic library; web loads the wasm bindings that
/// `scripts/fetch_vodozemac_web.sh` vendors into `web/pkg/`.
class CryptoBackend {
  CryptoBackend._();

  /// Upper bound for the backend load.
  ///
  /// Needed on web: the loader appends a `<script>` tag for the wasm glue and waits for its
  /// `load` event, which never fires when `web/pkg/` is missing. Without a timeout that hangs
  /// startup instead of reporting a usable crypto backend.
  static const Duration _loadTimeout = Duration(seconds: 15);

  static bool _reportedFailure = false;

  /// Whether the matrix SDK will set up encryption in this isolate.
  static bool get isReady => vod.isInitialized();

  /// Loads vodozemac and reports whether end-to-end encryption is usable.
  ///
  /// A failure is deliberately not fatal — the app keeps working for unencrypted rooms — but
  /// it is a degraded state worth surfacing, so it is logged once with the remedy.
  static Future<bool> ensureReady() async {
    if (isReady) return true;

    try {
      await flutter_vodozemac.init().timeout(_loadTimeout);
    } catch (error, stackTrace) {
      _reportFailure(error, stackTrace);
      return false;
    }

    if (!isReady) {
      _reportFailure('vodozemac reported itself as uninitialized', null);
      return false;
    }

    debugPrint('[E2EE] vodozemac loaded, encryption enabled');
    return true;
  }

  static void _reportFailure(Object? error, StackTrace? stackTrace) {
    if (_reportedFailure) return;
    _reportedFailure = true;

    debugPrint(
      '[E2EE] Could not load vodozemac — encrypted rooms stay undecryptable: $error',
    );
    if (kIsWeb) {
      debugPrint(
        '[E2EE] On web the wasm bindings have to be vendored first: '
        'scripts/fetch_vodozemac_web.sh',
      );
    }
    if (stackTrace != null) {
      debugPrint('[E2EE] $_loadTimeout exceeded or load failed:\n$stackTrace');
    }
  }
}
