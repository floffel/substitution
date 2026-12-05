import 'package:flutter/foundation.dart';
import 'package:matrix/matrix.dart';

/// Where a homeserver that delegates its authentication sends the user to
/// finish something this app cannot do (MSC4191).
///
/// A server that hands login to an account provider stops serving the
/// endpoints that ask for a password: ending a session and deactivating an
/// account are user-interactive-authenticated, and there is no password left
/// to type into either dialog. MSC4191 is how such a server says where those
/// things can be done instead — `account_management_uri` in its auth
/// metadata, deep linkable with an `action` parameter for the operations it
/// advertises in `account_management_actions_supported`.
///
/// Everything here is inert while [available] is false, which is the answer
/// from every server that still authenticates itself.
class OidcAccount {
  OidcAccount(this._metadata);

  /// The user's open sessions.
  static const String devicesList = 'org.matrix.devices_list';

  /// End one named session.
  static const String deviceDelete = 'org.matrix.device_delete';

  /// Deactivate the account itself.
  static const String accountDeactivate = 'org.matrix.account_deactivate';

  /// Wipe cross-signing so a new identity can be built without the old keys.
  static const String crossSigningReset = 'org.matrix.cross_signing_reset';

  /// The metadata as the SDK parsed it, or null on a self-authenticating
  /// server.
  ///
  /// The advertised actions are read back as strings rather than used as the
  /// SDK's enum, because that enum reports every action it does not recognise
  /// as `org.matrix.profile`: `AccountManagementActionsSupportedExtension
  /// .fromString` in matrix 19.0.0 hands back `orElse: orgMatrixProfile`. Two
  /// consequences, both honoured here. Asking whether one specific action is
  /// advertised stays sound, since only an exact match can produce it — but
  /// the presence of `profile` alone proves nothing, and a provider that only
  /// knows a pre-MSC4191 spelling (`org.matrix.sessions_list`, which Matrix
  /// Authentication Service still advertises alongside the stable name) is
  /// invisible from this side of the parse.
  final GetAuthMetadataResponse? _metadata;

  Uri? get _accountUri => _metadata?.accountManagementUri;

  /// Whether the server says at all where its users manage their account.
  bool get available => _accountUri != null;

  /// Whether the provider understands [action] as a deep link.
  bool supports(String action) => _advertised.contains(action);

  List<String> get _advertised =>
      _metadata?.accountManagementActionsSupported
          ?.map((action) => action.name)
          .toList() ??
      const <String>[];

  /// The account page, deep linked to [action] when the provider knows both
  /// that action and how to reach it.
  ///
  /// An action the provider did not advertise still returns the account page
  /// rather than nothing, minus the deep link: the user can do the thing from
  /// there, and sending them somewhere they can finish beats offering them
  /// nothing. `device_id` belongs to a deep link and goes nowhere without one.
  Uri? uriFor(String action, {String? deviceId}) {
    final base = _accountUri;
    if (base == null) return null;
    if (!supports(action)) return base;
    final query = Map<String, String>.of(base.queryParameters)
      ..['action'] = action;
    if (deviceId != null) query['device_id'] = deviceId;
    return base.replace(queryParameters: query);
  }

  /// The metadata of the server [client] is pointed at.
  ///
  /// `getAuthMetadata` caches for days and answers from that cache when the
  /// provider is briefly out of reach, so repeat visits cost nothing. What it
  /// cannot do is fail quietly: a server that authenticates itself answers
  /// `M_UNRECOGNIZED`, which is the normal case rather than a problem, and no
  /// settings page should stall on it.
  static Future<OidcAccount> load(Client client) async {
    if (client.homeserver == null) return OidcAccount(null);
    try {
      return OidcAccount(await client.getAuthMetadata());
    } catch (e) {
      debugPrint('[OIDC] no account management metadata: $e');
      return OidcAccount(null);
    }
  }
}
