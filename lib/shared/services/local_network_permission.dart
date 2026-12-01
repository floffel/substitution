import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android 17 (API 37) refuses local-area-network traffic for apps that target it, unless the
/// user granted the new `ACCESS_LOCAL_NETWORK` runtime permission.
///
/// Substitution talks to a homeserver the user chooses, and self-hosted servers on the local
/// network are a normal setup, so the permission has to be asked for before the first
/// connection to a private address. Everywhere else (web, desktop, iOS, public hosts, older
/// Android versions) this is a no-op.
class LocalNetworkPermission {
  LocalNetworkPermission._();

  static const MethodChannel _channel = MethodChannel(
    'art.substitution/local_network',
  );

  /// Whether [host] points at the user's own network instead of the internet.
  static bool isLocalAddress(String host) {
    final name = host.toLowerCase();
    if (name.isEmpty) return false;

    if (name == 'localhost' || name.endsWith('.local') || name.endsWith('.lan')) {
      return true;
    }
    if (name.endsWith('.home') || name.endsWith('.internal')) return true;

    final bare = name.replaceAll(RegExp(r'^\[|\]$'), '');
    // IPv6 literals contain no dots, so they have to be decided before the single-label
    // hostname rule below; only loopback counts as local here.
    if (bare.contains(':')) return bare == '::1';

    final octets = bare.split('.').map(int.tryParse).toList();
    final isIpv4 =
        octets.length == 4 && octets.every((o) => o != null && o >= 0 && o <= 255);
    if (isIpv4) {
      final a = octets[0]!;
      final b = octets[1]!;
      // 10/8, 172.16/12, 192.168/16, loopback and link-local ranges.
      if (a == 10 || a == 127 || a == 169 && b == 254) return true;
      if (a == 172 && b >= 16 && b <= 31) return true;
      if (a == 192 && b == 168) return true;
      return false;
    }

    // A single-label hostname (a plain mDNS/NetBIOS name such as `synBox`) can only be
    // resolved locally.
    return !name.contains('.');
  }

  /// Asks for the permission when [homeserver] is on the LAN.
  ///
  /// Returns `false` when the user refused; callers should still try to connect, because the
  /// resulting error message is more specific than anything this helper could say.
  static Future<bool> requestIfNeeded(Uri homeserver) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return true;
    if (!isLocalAddress(homeserver.host)) return true;

    try {
      final granted = await _channel.invokeMethod<bool>('request');
      return granted ?? false;
    } on MissingPluginException {
      // Older build without the platform hook-up: nothing to ask for.
      return true;
    } on PlatformException {
      return false;
    }
  }
}
