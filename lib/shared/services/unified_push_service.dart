import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:matrix/matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:unifiedpush/unifiedpush.dart';

/// Push notifications without Google.
///
/// UnifiedPush inverts the usual arrangement: the user installs a distributor
/// they trust — ntfy, Conversations, a self-hosted one — and this app talks to
/// that instead of to FCM. The homeserver still decides what is worth waking the
/// device for, because the app registers an ordinary Matrix pusher pointing at
/// the endpoint the distributor handed out. The push arrives as
/// `event_id_only`, which means it carries no content: it says "go look", and the
/// app then syncs, decrypts and notifies through the same pipeline a foreground
/// sync uses. Nothing readable is on the way here from anyone but the user's own
/// homeserver, which is also the only thing that can decrypt the message.
///
/// The price is that the homeserver has to run a gateway that speaks
/// UnifiedPush (Sygnal), so this is a self-hosting feature; with no distributor
/// installed it stays off and [BackgroundSyncService] keeps polling.
class UnifiedPushService {
  UnifiedPushService._();

  /// Reverse DNS, unique per application *and* transport. Changing this orphans
  /// the pusher the homeserver already holds, so it only ever changes together
  /// with a migration that deletes the old one.
  static const String appId = 'art.substitution.unifiedpush';

  /// One instance is enough — a Matrix session per install. Naming it keeps the
  /// endpoint stable if the app ever learns to hold a second account.
  static const String _instance = 'matrix';

  static const String _prefsKey = 'unifiedpush_pushkey';

  static bool _started = false;

  /// Android today. Linux needs a session DBus name and a storage backend from
  /// the caller, which the app does not have yet; iOS cannot host a third-party
  /// distributor at all, so it keeps polling.
  static bool get isSupported =>
      !kIsWeb && (Platform.isAndroid || Platform.isLinux);

  /// The distributor the user picked, or `null` when push is off.
  static Future<String?> currentDistributor() async =>
      isSupported ? await UnifiedPush.getDistributor() : null;

  /// Distributors installed on this device, for the picker in settings.
  static Future<List<String>> availableDistributors() async {
    if (!isSupported) return const [];
    try {
      return await UnifiedPush.getDistributors();
    } catch (error) {
      debugPrint('[Push] could not list distributors: $error');
      return const [];
    }
  }

  /// The endpoint last published to the homeserver, if any.
  static Future<String?> storedPushkey() async =>
      (await SharedPreferences.getInstance()).getString(_prefsKey);

  /// Installs the callbacks and refreshes the pusher when the user has already
  /// picked a distributor. Call on every start: the endpoint can change under
  /// the app — a reinstall, a new distributor, a distributor that rotates — and
  /// a pusher that is not refreshed is a device that never wakes up.
  static Future<void> start(Client client) async {
    if (!isSupported || _started) return;
    _started = true;

    final bool registered;
    try {
      registered = await UnifiedPush.initialize(
        onNewEndpoint: (endpoint, _) => unawaited(
          _publishPusher(client, endpoint),
        ),
        onRegistrationFailed: (reason, _) =>
            debugPrint('[Push] registration failed: $reason'),
        onUnregistered: (_) => debugPrint('[Push] unregistered by distributor'),
        // The push payload is deliberately empty of content, so there is
        // nothing to read here. The sync it triggers is what produces the
        // notification, via the SDK's push rules and NotificationService.
        onMessage: (_, _) => unawaited(_wake(client)),
        onTempUnavailable: (_) =>
            debugPrint('[Push] distributor temporarily unavailable'),
      );
    } catch (error) {
      debugPrint('[Push] UnifiedPush is unavailable on this device: $error');
      return;
    }

    if (registered) await register();
  }

  /// Picks a distributor and registers with it; the endpoint arrives through
  /// `onNewEndpoint` and the pusher follows.
  static Future<void> enable(String distributor) async {
    if (!isSupported) return;
    await UnifiedPush.saveDistributor(distributor);
    await register();
  }

  /// Asks the distributor for an endpoint again. Cheap, and the repair for a
  /// pusher that has been deleted on the server.
  static Future<void> register() async {
    if (!isSupported) return;
    try {
      await UnifiedPush.register(instance: _instance);
    } catch (error) {
      debugPrint('[Push] could not register with the distributor: $error');
    }
  }

  /// Stops pushing: withdraws the pusher, then lets the distributor forget us.
  /// Order matters — a distributor that drops the endpoint first leaves a
  /// gateway posting into the void, which the homeserver retries forever.
  static Future<void> stop(Client client) async {
    if (!isSupported) return;

    final prefs = await SharedPreferences.getInstance();
    final pushkey = prefs.getString(_prefsKey);
    if (pushkey != null) {
      try {
        await client.deletePusher(PusherId(appId: appId, pushkey: pushkey));
      } catch (error) {
        debugPrint('[Push] could not withdraw the pusher: $error');
      }
      await prefs.remove(_prefsKey);
    }

    try {
      await UnifiedPush.unregister(_instance);
    } catch (error) {
      debugPrint('[Push] could not unregister from the distributor: $error');
    }
  }

  static Future<void> _publishPusher(
    Client client,
    PushEndpoint endpoint,
  ) async {
    final url = endpoint.url;
    if (url.isEmpty || !client.isLogged()) return;

    try {
      await client.postPusher(
        Pusher(
          appId: appId,
          // The endpoint is a capability URL: whoever holds it can wake this
          // device, so it is both the secret and the identifier of the pusher.
          pushkey: url,
          appDisplayName: 'Substitution',
          deviceDisplayName: client.deviceName ?? Platform.localHostname,
          kind: 'http',
          lang: 'en',
          data: PusherData(url: Uri.parse(url), format: 'event_id_only'),
        ),
        append: false,
      );
      (await SharedPreferences.getInstance()).setString(_prefsKey, url);
      debugPrint(
        '[Push] pusher published for ${Uri.tryParse(url)?.host ?? 'gateway'}',
      );
    } catch (error) {
      // The usual cause is a homeserver with no UnifiedPush gateway configured.
      debugPrint('[Push] could not publish the pusher: $error');
    }
  }

  static Future<void> _wake(Client client) async {
    if (!client.isLogged()) return;
    try {
      await client.oneShotSync();
    } catch (error) {
      debugPrint('[Push] wake sync failed: $error');
    }
  }
}
