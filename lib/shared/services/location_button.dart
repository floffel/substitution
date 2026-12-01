import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Decides whether the Android system location button can be used on this device.
///
/// Google Play requires apps that target Android 17 (API 37) and only need precise location for
/// one-time, user-initiated actions to ask for it through the system-rendered location button
/// instead of the plain `ACCESS_FINE_LOCATION` prompt. Everywhere else — web, desktop, iOS,
/// Android 16 and older — the ordinary permission dialog stays the right tool, so this reports
/// `false` and callers keep using `geolocator`.
class LocationButton {
  LocationButton._();

  static const MethodChannel _channel = MethodChannel(
    'art.substitution/location_button',
  );

  static bool? _supported;

  /// Whether the platform can draw the system location button.
  ///
  /// The answer cannot change during a process lifetime, so it is cached.
  static Future<bool> isSupported() async {
    final cached = _supported;
    if (cached != null) return cached;

    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return _supported = false;
    }

    try {
      final supported = await _channel.invokeMethod<bool>('isSupported') ?? false;
      return _supported = supported;
    } on MissingPluginException {
      // Built without the Android hook-up (or running on a stale build).
      return _supported = false;
    } on PlatformException {
      return _supported = false;
    }
  }

  /// Forgets the cached answer; only tests need this.
  @visibleForTesting
  static void reset() => _supported = null;

  /// Whether the system button already handed over precise location for this session.
  ///
  /// Never cached: the grant is session-scoped and expires without notice.
  static Future<bool> isPreciseGranted() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;

    try {
      return await _channel.invokeMethod<bool>('isPreciseGranted') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
