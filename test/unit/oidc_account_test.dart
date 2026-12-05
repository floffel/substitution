import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:mocktail/mocktail.dart';
import 'package:substitution/auth/oidc_account.dart';
import 'package:substitution/auth/oidc_login.dart';

import '../helpers/test_helpers.dart';

/// Auth metadata as a delegating server answers it, with the account page of
/// [accountUri] and the actions in [actions] — or no account page at all,
/// which is what every self-authenticating server looks like.
GetAuthMetadataResponse metadata({
  String? accountUri = 'https://account.test/account/',
  List<String> actions = const [
    'org.matrix.profile',
    'org.matrix.devices_list',
    'org.matrix.device_view',
    'org.matrix.device_delete',
    'org.matrix.cross_signing_reset',
  ],
}) => GetAuthMetadataResponse.fromJson({
  'issuer': 'https://account.test/',
  'authorization_endpoint': 'https://account.test/authorize',
  'token_endpoint': 'https://account.test/token',
  'registration_endpoint': 'https://account.test/register',
  'revocation_endpoint': 'https://account.test/revoke',
  'response_types_supported': ['code'],
  'response_modes_supported': ['query'],
  'grant_types_supported': ['authorization_code', 'refresh_token'],
  'code_challenge_methods_supported': ['S256'],
  'account_management_uri': ?accountUri,
  'account_management_actions_supported': actions,
});

void main() {
  setUpAll(() => registerFallbackValue(Uri.parse('https://account.test/')));

  group('available', () {
    test('a server that authenticates itself has nowhere to send anyone', () {
      expect(OidcAccount(null).available, isFalse);
      expect(OidcAccount(metadata(accountUri: null)).available, isFalse);
    });

    test('a server with an account page does', () {
      expect(OidcAccount(metadata()).available, isTrue);
    });
  });

  group('uriFor', () {
    test('deep links an action the provider advertised', () {
      final account = OidcAccount(metadata());

      expect(
        account.uriFor(OidcAccount.devicesList).toString(),
        'https://account.test/account/?action=org.matrix.devices_list',
      );
    });

    test('an action nobody advertised still reaches the account page', () {
      // The user can deactivate their account from that page; sending them
      // there beats offering nothing because the deep link is unavailable.
      final account = OidcAccount(metadata());

      expect(
        account.uriFor(OidcAccount.accountDeactivate).toString(),
        'https://account.test/account/',
      );
    });

    test('the device rides along with the action that needs it', () {
      final account = OidcAccount(metadata());

      expect(
        account
            .uriFor(OidcAccount.deviceDelete, deviceId: 'ABCDEFGH')
            .toString(),
        'https://account.test/account/'
        '?action=org.matrix.device_delete&device_id=ABCDEFGH',
      );
    });

    test('a device id without a supported action stays home', () {
      // MSC4191 defines device_id as part of a deep link. Dropping the action
      // has to drop it too, or the provider gets a parameter it was never
      // told to act on.
      final account = OidcAccount(metadata(actions: const []));

      expect(
        account
            .uriFor(OidcAccount.deviceDelete, deviceId: 'ABCDEFGH')
            .toString(),
        'https://account.test/account/',
      );
    });

    test('a query the provider already put on the page survives', () {
      final account = OidcAccount(
        metadata(accountUri: 'https://account.test/account/?tab=security'),
      );

      final uri = account.uriFor(OidcAccount.crossSigningReset)!;

      expect(uri.queryParameters['tab'], 'security');
      expect(uri.queryParameters['action'], 'org.matrix.cross_signing_reset');
    });

    test('nothing is offered without a page to open', () {
      expect(
        OidcAccount(metadata(accountUri: null)).uriFor(OidcAccount.devicesList),
        isNull,
      );
    });
  });

  group('advertised actions', () {
    test('only an exact match counts as support', () {
      final account = OidcAccount(
        metadata(actions: const ['org.matrix.devices_list']),
      );

      expect(account.supports(OidcAccount.devicesList), isTrue);
      expect(account.supports(OidcAccount.deviceDelete), isFalse);
      expect(account.supports(OidcAccount.accountDeactivate), isFalse);
    });

    test('the SDK reads an unknown action as profile', () {
      // Matrix Authentication Service still advertises the pre-MSC4191
      // spellings next to the stable ones, and matrix 19.0.0 has no enum value
      // for them, so they arrive as org.matrix.profile. Deep links therefore
      // go out under the stable names this app asks for by string, never under
      // whatever the parse handed back.
      final parsed = metadata(
        actions: const [
          'org.matrix.profile',
          'org.matrix.devices_list',
          'org.matrix.device_view',
          'org.matrix.device_delete',
          'org.matrix.cross_signing_reset',
          'org.matrix.sessions_list',
          'org.matrix.session_view',
          'org.matrix.session_end',
        ],
      );
      final account = OidcAccount(parsed);

      expect(
        parsed.accountManagementActionsSupported!
            .where(
              (a) => a == AccountManagementActionsSupported.orgMatrixProfile,
            )
            .length,
        4,
      );
      expect(account.supports(OidcAccount.devicesList), isTrue);
      expect(account.supports(OidcAccount.deviceDelete), isTrue);
    });
  });

  group('load', () {
    test('a refused metadata endpoint is the normal answer', () async {
      final client = MockClient();
      when(() => client.homeserver).thenReturn(Uri.parse('http://a.test'));
      when(() => client.getAuthMetadata())
          .thenThrow(MatrixException.fromJson(const {'errcode': 'nope'}));

      final account = await OidcAccount.load(client);

      expect(account.available, isFalse);
    });

    test('a server without one to ask is not asked', () async {
      final client = MockClient();
      when(() => client.homeserver).thenReturn(null);

      final account = await OidcAccount.load(client);

      expect(account.available, isFalse);
      verifyNever(() => client.getAuthMetadata());
    });

    test('a provider that answers is kept', () async {
      final client = MockClient();
      when(() => client.homeserver).thenReturn(Uri.parse('http://a.test'));
      when(() => client.getAuthMetadata()).thenAnswer((_) async => metadata());

      final account = await OidcAccount.load(client);

      expect(account.available, isTrue);
      expect(account.supports(OidcAccount.devicesList), isTrue);
    });
  });

  test('account management is not the same question as login', () {
    // Both come from the same metadata document, but a server can offer one
    // without the other, so neither may be inferred from the other's answer.
    final delegatingWithoutAccountPage = GetAuthMetadataResponse.fromJson({
      'issuer': 'https://account.test/',
      'authorization_endpoint': 'https://account.test/authorize',
      'token_endpoint': 'https://account.test/token',
      'registration_endpoint': 'https://account.test/register',
      'revocation_endpoint': 'https://account.test/revoke',
      'response_types_supported': ['code'],
      'response_modes_supported': ['query'],
      'grant_types_supported': ['authorization_code'],
      'code_challenge_methods_supported': ['S256'],
    });

    expect(OidcLogin.offered(delegatingWithoutAccountPage), isTrue);
    expect(OidcAccount(delegatingWithoutAccountPage).available, isFalse);
  });
}
