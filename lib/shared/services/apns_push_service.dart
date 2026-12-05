import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:matrix/matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Push notifications on iOS, where Apple owns the last mile.
///
/// [UnifiedPushService] cannot cover iOS: the system does not let a distributor
/// the user installed deliver to an app Apple did not sign. The way back to a
/// sleeping device runs through APNs instead — the homeserver posts an ordinary
/// Matrix push notification to a gateway, that gateway signs it with this app's
/// APNs key, and Apple wakes this process. Like every transport here the push is
/// `event_id_only`, so it carries nothing readable: the wake-up triggers a sync
/// and the SDK's push rules decide what the user is actually told about.
///
/// Nothing in the spec lets a homeserver advertise its gateway, so the URL is the
/// one thing the user has to type (Settings → Push). With no gateway the pusher
/// is never registered, push stays off, and [BackgroundSyncService] keeps
/// polling. `docs/push-gateway.md` is what the operator has to configure.
class ApnsPushService {
  ApnsPushService._();

  /// The bundle identifier, which is what a gateway uses to pick the APNs
  /// credentials for this app. Unlike the UnifiedPush app id this one is not
  /// free to choose, so changing it means every user re-entering nothing and
  /// every gateway re-keying.
  static const String appId = 'art.substitution.substitution';

  static const MethodChannel _channel = MethodChannel('art.substitution/apns');
  static const EventChannel _events = EventChannel(
    'art.substitution/apns/events',
  );

  static const String _pushkeyKey = 'apns_pushkey';
  static const String _gatewayKey = 'apns_gateway';

  static bool _started = false;
  static StreamSubscription<Object?>? _eventSub;

  static bool get isSupported => !kIsWeb && Platform.isIOS;

  /// The gateway this device posts through, or `null` when iOS push is off.
  static Future<String?> gateway() async =>
      (await SharedPreferences.getInstance()).getString(_gatewayKey);

  /// The device token last published to the homeserver, if any.
  static Future<String?> storedPushkey() async =>
      (await SharedPreferences.getInstance()).getString(_pushkeyKey);

  /// What iOS says about notifications for this app: `authorized`, `denied`,
  /// `provisional`, `not_determined`, or `unknown` when there was no iOS layer
  /// to ask. Query only — the prompt belongs to [enable].
  static Future<String> status() async {
    if (!isSupported) return 'unsupported';
    try {
      return await _channel.invokeMethod<String>('status') ?? 'unknown';
    } on MissingPluginException {
      return 'unknown';
    } on PlatformException {
      return 'unknown';
    }
  }

  /// Turns iOS push on with [input] as the gateway.
  ///
  /// Returns `false` when the address is not usable, leaving whatever was
  /// configured in place. Apple is asked for permission here and nowhere else,
  /// because this is the only point where the user has asked for it.
  static Future<bool> enable(Client client, String input) async {
    if (!isSupported) return false;
    final url = normalizeGateway(input);
    if (url == null) return false;

    (await SharedPreferences.getInstance()).setString(_gatewayKey, '$url');

    await _requestAuthorization();
    final token = await _readToken() ?? await storedPushkey();
    if (token == null) {
      debugPrint('[Push] no APNs device token yet; push starts on next launch');
      return true;
    }
    await publishPusher(client, token: token, gateway: url);
    return true;
  }

  /// Turns iOS push off: the pusher goes away, and so does the gateway, which is
  /// what the switch is on this platform.
  static Future<void> disable(Client client) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_gatewayKey);
    await _deletePusher(prefs, client);
  }

  /// Withdraws the pusher for a session that is ending. The gateway stays
  /// configured — the next login on this device wants it — and the listener is
  /// dropped so a login in the same process can attach itself to a new client.
  static Future<void> stop(Client client) async {
    await _eventSub?.cancel();
    _eventSub = null;
    _started = false;

    await _deletePusher(await SharedPreferences.getInstance(), client);
  }

  /// Starts the listener and republishes what is already known. Cheap enough for
  /// every start, and necessary: a pusher that is not refreshed is a device that
  /// never wakes up.
  static Future<void> start(Client client) async {
    if (!isSupported || _started) return;
    _started = true;

    // MissingPluginException arrives through the stream, not the call: the
    // handler is looked up when the subscription opens.
    _eventSub = _events.receiveBroadcastStream().listen(
      (event) => unawaited(_onEvent(client, event)),
      onError: (Object error) =>
          debugPrint('[Push] APNs events unavailable: $error'),
    );

    // Apple usually hands out the token before the client finishes initializing.
    final token = await _readToken();
    if (token != null) await _publishIfConfigured(client, token);
  }

  static Future<void> _onEvent(Client client, Object? event) async {
    if (event is! Map) return;

    switch (event['type']) {
      case 'token':
        final token = event['token'];
        if (token is String) await _publishIfConfigured(client, token);
      case 'push':
        await _wake(client);
      case 'error':
        // Almost always a build whose provisioning profile lacks the Push
        // capability. Nothing to retry, and polling covers it.
        debugPrint('[Push] APNs unavailable: ${event['message']}');
    }
  }

  static Future<void> _publishIfConfigured(Client client, String token) async {
    final configured = await gateway();
    if (configured == null) return;

    final url = normalizeGateway(configured);
    if (url == null) return;

    await publishPusher(client, token: token, gateway: url);
  }

  /// Registers this device with the homeserver. [token] is Apple's device token,
  /// which doubles as the pushkey; [gateway] is where the homeserver posts.
  @visibleForTesting
  static Future<bool> publishPusher(
    Client client, {
    required String token,
    required Uri gateway,
  }) async {
    if (!client.isLogged() || token.isEmpty) return false;

    try {
      await client.postPusher(
        Pusher(
          appId: appId,
          // Apple's token identifies the device and is all a gateway needs to
          // reach it, so it is both the pusher's identifier and its secret.
          pushkey: token,
          appDisplayName: 'Substitution',
          deviceDisplayName: client.deviceName ?? Platform.localHostname,
          kind: 'http',
          lang: 'en',
          data: PusherData(url: gateway, format: 'event_id_only'),
        ),
        append: false,
      );
      (await SharedPreferences.getInstance()).setString(_pushkeyKey, token);
      debugPrint('[Push] APNs pusher published for ${gateway.host}');
      return true;
    } catch (error) {
      // Usually a gateway the homeserver cannot reach or one that does not know
      // this app id. The user cannot read that off a notification, so it is said
      // here, and polling keeps covering the device.
      debugPrint('[Push] could not publish the APNs pusher: $error');
      return false;
    }
  }

  /// Parses what the user typed into a gateway URL, or `null` if it is not one.
  ///
  /// A bare `push.example.org` means `https://push.example.org`, since that is
  /// the only form worth publishing to other users. Only the origin survives:
  /// the gateway's endpoint path is fixed by the spec, so a path pasted out of
  /// documentation would be doubled and refused by the gateway.
  static Uri? normalizeGateway(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) return null;
    // A space in the middle is a typo, not a hostname, whatever Uri makes of it:
    // percent-encoded it resolves to nothing, and the pusher still looks healthy.
    if (trimmed.contains(RegExp(r'\s'))) return null;

    final uri = Uri.tryParse(
      trimmed.contains('://') ? trimmed : 'https://$trimmed',
    );
    if (uri == null || !uri.hasAuthority || uri.host.isEmpty) return null;
    // http stays legal for a gateway on one's own network; nothing else is.
    if (uri.scheme != 'https' && uri.scheme != 'http') return null;
    if (uri.userInfo.isNotEmpty) return null;

    return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
    );
  }

  static Future<String?> _readToken() async {
    try {
      return await _channel.invokeMethod<String>('token');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<void> _requestAuthorization() async {
    try {
      await _channel.invokeMethod<String>('request');
    } on MissingPluginException {
      debugPrint('[Push] this build has no APNs layer');
    } on PlatformException catch (error) {
      debugPrint('[Push] could not ask for notification permission: $error');
    }
  }

  static Future<void> _deletePusher(
    SharedPreferences prefs,
    Client client,
  ) async {
    final pushkey = prefs.getString(_pushkeyKey);
    if (pushkey == null) return;

    try {
      await client.deletePusher(PusherId(appId: appId, pushkey: pushkey));
    } catch (error) {
      debugPrint('[Push] could not withdraw the APNs pusher: $error');
    }
    await prefs.remove(_pushkeyKey);
  }

  static Future<void> _wake(Client client) async {
    if (!client.isLogged()) return;
    try {
      await client.oneShotSync();
    } catch (error) {
      debugPrint('[Push] APNs wake sync failed: $error');
    }
  }
}
