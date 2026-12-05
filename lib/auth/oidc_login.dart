import '/shared/constants.dart';
import '/shared/platform/web_helpers.dart';

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:matrix/matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Why an OIDC round trip could not be finished, in terms worth showing.
class OidcLoginException implements Exception {
  const OidcLoginException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Matrix native OIDC (MSC2964, with the client registration of MSC2966): the
/// login a homeserver has once it hands authentication to an identity
/// provider, and the only way into a server that has, because such a server
/// offers no password flow for this app to fall back on.
///
/// `package:matrix` speaks the protocol — discovery through
/// `/_matrix/client/v1/auth_metadata`, registration, PKCE, the token
/// exchange, refresh and revocation. What lives here is the part no SDK can
/// do: remembering, across a trip through a browser in which this app may be
/// unloaded or killed, which client we registered and which `state` and code
/// verifier the redirect has to be checked against.
///
/// Every entry point is inert while [offered] reports false, which is the
/// answer from any server that has not delegated its auth.
class OidcLogin {
  OidcLogin(this._client);

  /// The round trip in flight, saved before the browser opens.
  static const String pendingKey = 'pending_oidc_login';

  /// The client id this app registered with the current provider, kept so a
  /// second attempt does not register a second client.
  static const String clientKey = 'oidc_client_registration';

  final Client _client;

  /// Whether a homeserver delegates its login to an OIDC provider.
  ///
  /// PKCE with `S256` is not optional — the SDK's session always sends it —
  /// so a provider that does not list it cannot be used even if it answered.
  static bool offered(GetAuthMetadataResponse? metadata) =>
      metadata != null &&
      metadata.codeChallengeMethodsSupported.contains('S256');

  /// Where the provider returns the user.
  ///
  /// On web this has to be the deployed page, base path included, exactly as
  /// the SSO callback does: a project page that sends the user to the origin
  /// root leaves the app, and the code is lost with it. It is also the only
  /// scheme MSC2966 allows a web client. Native gets the custom scheme the OS
  /// already routes back into the app.
  /// Native gets [nativeRedirectScheme], and not the shorter
  /// `substitution://` the app links use, because a conformant provider
  /// refuses that one: Matrix Authentication Service's default
  /// client-registration policy accepts a custom scheme only when it is the
  /// reverse DNS of `client_uri`'s host and carries no authority, so
  /// `substitution://login-callback` comes back `invalid_redirect_uri` and no
  /// OIDC login can ever start. Both forms still land on the same route, so
  /// this changes only what the provider is told.
  static String redirectUri() => kIsWeb
      ? resolveAppUrl('login-callback')
      : '$nativeRedirectScheme:/login-callback';

  /// The scheme a sign-in returns to on native: reverse DNS of
  /// [clientUri]'s host, which is the shape RFC 8252 recommends and the shape
  /// MSC2966 providers insist on. Declared as a deep link in
  /// `android/app/src/main/AndroidManifest.xml` and `ios/Runner/Info.plist`.
  static const String nativeRedirectScheme = 'art.substitution.app';

  /// The page this app is installed at, which MSC2966 wants as `client_uri`
  /// and as the common base of every URI it registers. On web that is the
  /// deployment the user is actually looking at, not a constant: a project
  /// page lives on a different host than the project's own domain, and MSC2966
  /// rejects a redirect URI whose host does not match.
  static Uri clientUri() => kIsWeb
      ? Uri.parse(resolveAppUrl(''))
      : Uri.parse(AppConstants.webBaseUrl);

  /// Whether a callback URI belongs to an OIDC round trip: either the code and
  /// state we asked for, or the error the provider sends instead of them.
  static bool handles(Uri uri) =>
      uri.queryParameters.containsKey('state') &&
      (uri.queryParameters.containsKey('code') ||
          uri.queryParameters.containsKey('error'));

  /// Registers this app if it has not already, opens a PKCE session and
  /// returns the URL to send the user to.
  Future<Uri> start() async {
    final redirect = Uri.parse(redirectUri());
    final clientData = await _registeredClient(redirect);
    final session = await openSession(clientData, redirect);
    await _save(session, clientData);
    return session.authenticationUri;
  }

  /// Exchanges the code a callback carries for the access token.
  ///
  /// The saved `state` is compared before a single byte goes out: a code this
  /// app never asked for is somebody else's code, and MSC2964 treats it as the
  /// man in the middle it would be.
  Future<void> finish(Uri uri) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(pendingKey);
    if (raw == null) {
      throw const OidcLoginException(
        'This sign-in did not start on this device, so there is nothing to '
        'finish.',
      );
    }

    final Map<String, Object?> pending;
    try {
      pending = jsonDecode(raw) as Map<String, Object?>;
    } on FormatException {
      throw const OidcLoginException('The saved sign-in could not be read.');
    }

    final expectedState = pending['state'];
    final returnedState = uri.queryParameters['state'];
    if (expectedState is! String || returnedState != expectedState) {
      throw const OidcLoginException(
        'The provider returned an unexpected state, so the sign-in was '
        'dropped.',
      );
    }

    final error = uri.queryParameters['error'];
    if (error != null) {
      await prefs.remove(pendingKey);
      throw OidcLoginException(
        uri.queryParameters['error_description'] ?? error,
      );
    }

    final code = uri.queryParameters['code'];
    final codeVerifier = pending['code_verifier'];
    final redirect = pending['redirect_uri'];
    final authenticationUri = pending['authentication_uri'];
    final client = pending['client'];
    if (code == null ||
        codeVerifier is! String ||
        redirect is! String ||
        authenticationUri is! String ||
        client is! Map<String, Object?>) {
      throw const OidcLoginException('The saved sign-in is incomplete.');
    }

    try {
      await exchangeCode(
        OidcLoginSession(
          oidcClientData: OidcClientData.fromJson(client),
          authenticationUri: Uri.parse(authenticationUri),
          redirectUri: Uri.parse(redirect),
          codeVerifier: codeVerifier,
          state: expectedState,
        ),
        code,
        returnedState!,
      );
    } finally {
      // The code is single use either way: keeping it around invites a retry
      // of an exchange the provider has already burned.
      await prefs.remove(pendingKey);
    }
  }

  /// The three calls into the SDK, as methods rather than inline.
  ///
  /// They are MSC extensions, which do not live in `Client`'s own method
  /// table, so nothing can intercept them from the outside: a test that wants
  /// to see what a round trip asks of the provider has to override them here.
  /// Together they are the whole surface this class depends on, which is the
  /// actual login flow; everything else here is bookkeeping.

  /// How a web build classifies itself, judged from the origin it is served
  /// on.
  ///
  /// A `web` client has to redirect over https, which a Pages deployment does
  /// and a local dev server does not; the same providers accept plain http on
  /// localhost under `native`, so an insecure origin registers as native
  /// instead of being refused before the user ever sees a login page.
  @visibleForTesting
  static OidcApplicationType webApplicationType(Uri origin) =>
      origin.scheme == 'https'
      ? OidcApplicationType.web
      : OidcApplicationType.native;

  /// Registers this app with the provider (MSC2966).
  @visibleForTesting
  Future<OidcClientData> registerClient(Uri redirect) =>
      _client.registerOidcClient(
        redirectUris: [redirect],
        applicationType: kIsWeb
            ? webApplicationType(clientUri())
            : OidcApplicationType.native,
        clientInformation: OidcClientInformation(
          clientName: 'Substitution',
          clientUri: clientUri(),
          logoUri: null,
          tosUri: null,
          policyUri: null,
        ),
      );

  /// Opens a PKCE session against the provider (MSC2964).
  @visibleForTesting
  Future<OidcLoginSession> openSession(
    OidcClientData clientData,
    Uri redirect,
  ) => _client.initOidcLoginSession(
    oidcClientData: clientData,
    redirectUri: redirect,
  );

  /// Trades the code the provider returned for an access token (MSC2964).
  @visibleForTesting
  Future<void> exchangeCode(
    OidcLoginSession session,
    String code,
    String state,
  ) => _client.oidcLogin(session: session, code: code, state: state);

  /// Forgets a round trip the user walked away from.
  Future<void> cancel() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(pendingKey);
  }

  Future<OidcClientData> _registeredClient(Uri redirect) async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString(clientKey);
    if (stored != null) {
      try {
        return OidcClientData.fromJson(
          jsonDecode(stored) as Map<String, Object?>,
        );
      } catch (e) {
        debugPrint('[OIDC] Discarding unreadable client registration: $e');
      }
    }

    final registered = await registerClient(redirect);
    // The registration response is kept whole, because that is what
    // `OidcClientData.fromJson` expects back.
    await prefs.setString(clientKey, jsonEncode(registered.toJson()));
    return registered;
  }

  Future<void> _save(
    OidcLoginSession session,
    OidcClientData clientData,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      pendingKey,
      jsonEncode({
        'client': clientData.toJson(),
        'code_verifier': session.codeVerifier,
        'state': session.state,
        'redirect_uri': session.redirectUri.toString(),
        'authentication_uri': session.authenticationUri.toString(),
      }),
    );
  }
}
