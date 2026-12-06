import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:substitution/auth/oidc_login.dart';

import '../helpers/test_helpers.dart';

/// The registration response a provider hands back. `client_uri` is required,
/// so a client id on its own does not make a readable registration.
Map<String, Object?> clientJson({String clientId = 'client-1'}) => {
  'client_id': clientId,
  'client_uri': 'https://app.substitution.art',
};

/// Where a provider returns the user: a custom scheme on native, an ordinary URL
/// on the deployed page. The app derives it per platform, so the fixtures here
/// have to as well.
final String redirect = OidcLogin.redirectUri();

OidcClientData clientData({String clientId = 'client-1'}) =>
    OidcClientData.fromJson(clientJson(clientId: clientId));

OidcLoginSession session({
  String state = 'state-1',
  String verifier = 'verifier-1',
}) => OidcLoginSession(
  oidcClientData: clientData(),
  authenticationUri: Uri.parse('https://auth.example.org/authorize'),
  // The URI a provider really returns the user on, see redirectUri().
  redirectUri: Uri.parse(redirect),
  codeVerifier: verifier,
  state: state,
);

GetAuthMetadataResponse metadata({List<String> pkce = const ['S256']}) =>
    GetAuthMetadataResponse.fromJson({
      'issuer': 'https://auth.example.org/',
      'authorization_endpoint': 'https://auth.example.org/authorize',
      'token_endpoint': 'https://auth.example.org/token',
      'registration_endpoint': 'https://auth.example.org/register',
      'revocation_endpoint': 'https://auth.example.org/revoke',
      'response_types_supported': ['code'],
      'response_modes_supported': ['query'],
      'grant_types_supported': ['authorization_code', 'refresh_token'],
      'code_challenge_methods_supported': pkce,
    });

/// Stands in for the provider, which the SDK reaches through MSC extensions
/// that nothing outside [OidcLogin] can intercept.
class _RecordingOidcLogin extends OidcLogin {
  _RecordingOidcLogin(super.client);

  final List<OidcLoginSession> exchanges = [];
  final List<String> codes = [];
  final List<Uri> registeredFor = [];
  int registrations = 0;
  String nextClientId = 'fresh';
  Object? failExchange;

  @override
  Future<OidcClientData> registerClient(Uri redirect) async {
    registrations++;
    registeredFor.add(redirect);
    return clientData(clientId: nextClientId);
  }

  @override
  Future<OidcLoginSession> openSession(
    OidcClientData clientData,
    Uri redirect,
  ) async => session();

  @override
  Future<void> exchangeCode(
    OidcLoginSession session,
    String code,
    String state,
  ) async {
    final failure = failExchange;
    if (failure != null) throw failure;
    exchanges.add(session);
    codes.add(code);
  }
}

/// An in-flight round trip, as it was saved before the browser opened.
Future<void> seedPending({
  String state = 'state-1',
  String verifier = 'verifier-1',
  String clientId = 'client-1',
}) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(
    OidcLogin.pendingKey,
    jsonEncode({
      'client': clientData(clientId: clientId).toJson(),
      'code_verifier': verifier,
      'state': state,
      'redirect_uri': redirect,
      'authentication_uri': 'https://auth.example.org/authorize',
    }),
  );
}

void main() {
  late Client client;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    client = MockClient();
  });

  group('offered', () {
    test('a server that answers no auth metadata authenticates itself', () {
      expect(OidcLogin.offered(null), isFalse);
    });

    test('a provider without S256 cannot be used', () {
      // The SDK always sends S256, so a provider that would not accept it
      // cannot finish the exchange this app is about to start.
      expect(OidcLogin.offered(metadata(pkce: const ['plain'])), isFalse);
      expect(OidcLogin.offered(metadata()), isTrue);
    });
  });

  group('handles', () {
    test('an SSO login token is not an OIDC callback', () {
      expect(
        OidcLogin.handles(Uri.parse('https://a.test/?loginToken=t')),
        isFalse,
      );
    });

    test('a code and a state is', () {
      expect(
        OidcLogin.handles(Uri.parse('https://a.test/?code=c&state=s')),
        isTrue,
      );
    });

    test('so is the error the provider sends instead of them', () {
      expect(
        OidcLogin.handles(Uri.parse('https://a.test/?error=sorry&state=s')),
        isTrue,
      );
    });

    test('a state on its own belongs to nobody', () {
      expect(OidcLogin.handles(Uri.parse('https://a.test/?state=s')), isFalse);
    });
  });

  group('the redirect URI', () {
    test('is the reverse DNS of the client_uri on native', () {
      if (kIsWeb) {
        // A browser has no custom scheme to register, so the callback is a URL
        // on the deployment the user is looking at. What still has to hold —
        // and what MSC2966 rejects a mismatch of — is that it shares its host
        // with client_uri. Both are derived from the same base href, which is
        // the whole reason a project page can sign in at all.
        expect(
          Uri.parse(OidcLogin.redirectUri()).host,
          OidcLogin.clientUri().host,
        );
        return;
      }

      // The relationship a Matrix Authentication Service enforces: its default
      // client-registration policy answers anything else with
      // invalid_redirect_uri, and then no OIDC login can start at all.
      final reversed = OidcLogin.clientUri().host.split('.').reversed.join('.');

      expect(OidcLogin.nativeRedirectScheme, reversed);
      expect(OidcLogin.redirectUri(), '$reversed:/login-callback');
    });

    test('carries no authority, which the same policy requires', () {
      // A doubled colon reads as a host and is refused for that reason. A
      // browser callback is an ordinary origin URL, so there it is the
      // authority that makes the URI usable.
      expect(
        Uri.parse(OidcLogin.redirectUri()).authority,
        kIsWeb ? isNotEmpty : isEmpty,
      );
    });

    test('still lands on the login callback route', () {
      // The deep-link handler builds the route from host plus path, so an
      // empty host and a leading slash is what a dotted scheme needs. On web
      // the router is seeded from the address bar instead, so the callback has
      // to be the last segment of a path.
      final callback = Uri.parse(OidcLogin.redirectUri());

      expect(callback.host, kIsWeb ? isNotEmpty : isEmpty);
      expect(
        callback.path,
        kIsWeb ? endsWith('/login-callback') : '/login-callback',
      );
    });
  });

  group('webApplicationType', () {
    test('an https deployment registers as a web client', () {
      expect(
        OidcLogin.webApplicationType(Uri.parse('https://pages.test/app/')),
        OidcApplicationType.web,
      );
    });

    test('a plain http dev server registers as a native one', () {
      // Providers insist on https for `web` and take plain http on localhost
      // only from a `native` client, so an insecure origin has to say native
      // or the registration fails before the user sees a login page.
      expect(
        OidcLogin.webApplicationType(Uri.parse('http://localhost:8080/')),
        OidcApplicationType.native,
      );
    });
  });

  group('finish', () {
    test('a callback with nothing in flight is refused', () async {
      final oidc = _RecordingOidcLogin(client);

      await expectLater(
        oidc.finish(Uri.parse('https://a.test/?code=c&state=s')),
        throwsA(isA<OidcLoginException>()),
      );
      expect(oidc.exchanges, isEmpty);
    });

    test('a state that is not the one we left is dropped', () async {
      // MSC2964 calls this a man in the middle, so nothing may reach the
      // token endpoint before the comparison — the code included.
      await seedPending(state: 'ours');
      final oidc = _RecordingOidcLogin(client);

      await expectLater(
        oidc.finish(Uri.parse('https://a.test/?code=c&state=theirs')),
        throwsA(isA<OidcLoginException>()),
      );
      expect(oidc.exchanges, isEmpty);
    });

    test('the exchange uses the saved verifier, redirect and client', () async {
      await seedPending(state: 'ours', verifier: 'v-42', clientId: 'c-9');
      final oidc = _RecordingOidcLogin(client);

      await oidc.finish(Uri.parse('https://a.test/?code=code-7&state=ours'));

      expect(oidc.codes, ['code-7']);
      final used = oidc.exchanges.single;
      expect(used.codeVerifier, 'v-42');
      expect(used.state, 'ours');
      expect(used.redirectUri.toString(), redirect);
      expect(used.oidcClientData.clientId, 'c-9');
    });

    test('a refusal names what the provider said', () async {
      await seedPending(state: 'ours');
      final oidc = _RecordingOidcLogin(client);

      await expectLater(
        oidc.finish(
          Uri.parse(
            'https://a.test/?error=access_denied'
            '&error_description=You+cancelled&state=ours',
          ),
        ),
        throwsA(
          isA<OidcLoginException>().having(
            (e) => e.message,
            'message',
            'You cancelled',
          ),
        ),
      );
      expect(oidc.exchanges, isEmpty);
    });

    test('the code is spent whichever way the exchange goes', () async {
      // A code can only be exchanged once, so keeping it around would offer a
      // retry that can only fail for a reason the user cannot act on.
      await seedPending();
      final oidc = _RecordingOidcLogin(client)..failExchange = Exception('no');

      await expectLater(
        oidc.finish(Uri.parse('https://a.test/?code=c&state=state-1')),
        throwsA(isA<Exception>()),
      );

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(OidcLogin.pendingKey), isNull);
    });

    test('a finished round trip leaves nothing behind', () async {
      await seedPending();

      await _RecordingOidcLogin(client)
          .finish(Uri.parse('https://a.test/?code=c&state=state-1'));

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(OidcLogin.pendingKey), isNull);
    });
  });

  group('start', () {
    test('registers a client and saves the round trip', () async {
      final oidc = _RecordingOidcLogin(client);

      final uri = await oidc.start();

      expect(uri.toString(), 'https://auth.example.org/authorize');
      // The URI the provider was told about is the URI the app will return to;
      // its shape per platform is the redirect-URI group's business.
      expect(oidc.registeredFor.single.toString(), OidcLogin.redirectUri());
      final prefs = await SharedPreferences.getInstance();
      expect(jsonDecode(prefs.getString(OidcLogin.pendingKey)!), {
        'client': clientJson(clientId: 'fresh'),
        'code_verifier': 'verifier-1',
        'state': 'state-1',
        'redirect_uri': OidcLogin.redirectUri(),
        'authentication_uri': 'https://auth.example.org/authorize',
      });
    });

    test('a second attempt reuses the registered client', () async {
      // MSC2966 clients register once. A fresh client id per tapped button
      // would leave the provider holding a pile of them.
      final oidc = _RecordingOidcLogin(client);

      await oidc.start();
      await oidc.start();

      expect(oidc.registrations, 1);
    });

    test('an unreadable registration is replaced, not fatal', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(OidcLogin.clientKey, 'not json');
      final oidc = _RecordingOidcLogin(client);

      expect(await oidc.start(), isA<Uri>());
      expect(oidc.registrations, 1);
      expect(
        jsonDecode(prefs.getString(OidcLogin.clientKey)!),
        clientJson(clientId: 'fresh'),
      );
    });
  });

  test('cancel forgets the round trip and keeps the client', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(OidcLogin.pendingKey, '{}');
    await prefs.setString(OidcLogin.clientKey, '{"client_id":"keep"}');

    await OidcLogin(client).cancel();

    expect(prefs.getString(OidcLogin.pendingKey), isNull);
    expect(prefs.getString(OidcLogin.clientKey), '{"client_id":"keep"}');
  });
}
