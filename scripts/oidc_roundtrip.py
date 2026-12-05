#!/usr/bin/env python3
"""Drives one whole native OIDC sign-in against a local provider and fails if
any step departs from what MSC2964/MSC2966 promise.

The app-side flow in lib/auth/oidc_login.dart cannot be covered by the test
suite: the SDK reaches the provider through MSC extension methods, and what
matters here is the provider's answer, not the bookkeeping around it. Unit
tests therefore prove the bookkeeping and this script proves the protocol,
against a real Matrix Authentication Service started by scripts/oidc_stack.sh.

Steps, in the order the app performs them:

  1. dynamic client registration with the body the app sends
  2. the account page of MSC4191, which the app deep links to end a session
  3. an authorize request with S256 PKCE and the MSC2967 scopes
  4. the provider's own login and consent screens
  5. the code, back on the app's custom scheme, with the state echoed
  6. the token exchange with the stored code verifier
  7. that access token at the homeserver, which has to name the device the
     scope asked for
  8. revocation

Step 1 is the one that earned this script. A provider that conforms to MSC2966
judges a native client's custom scheme against client_uri, and Matrix
Authentication Service's default policy refuses anything that is not the
reverse DNS of that host: substitution://login-callback comes back
invalid_redirect_uri, which for the app would mean an OIDC homeserver is
simply unreachable. Only a real provider says so.

Usage: run with the stack up. No third-party dependencies.

Environment:
  OIDC_ISSUER      provider base URL   (default http://localhost:8090)
  MATRIX_SERVER    homeserver base URL (default http://localhost:8009)
  OIDC_USER        account to sign in as (default testuser1)
  OIDC_PASSWORD    its password        (default testpass123)
"""

import base64
import hashlib
import http.cookiejar
import json
import os
import random
import re
import string
import sys
import urllib.error
import urllib.parse
import urllib.request

ISSUER = os.environ.get('OIDC_ISSUER', 'http://localhost:8090').rstrip('/')
HOMESERVER = os.environ.get('MATRIX_SERVER', 'http://localhost:8009').rstrip('/')
USER = os.environ.get('OIDC_USER', 'testuser1')
PASSWORD = os.environ.get('OIDC_PASSWORD', 'testpass123')

# The two values the app registers with. Kept as literals, because the point
# of comparing them against lib/auth/oidc_login.dart below is to notice when
# the app and a conformant provider drift apart.
CLIENT_URI = 'https://app.substitution.art'
APP_SOURCE = os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
    'lib',
    'auth',
    'oidc_login.dart',
)

cookies = http.cookiejar.CookieJar()


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    """Keeps every hop visible: the redirect back to a custom scheme is the
    result step 4 has to inspect, not something to follow."""

    def redirect_request(self, *args, **kwargs):
        return None


_opener = urllib.request.build_opener(
    urllib.request.HTTPCookieProcessor(cookies),
    _NoRedirect,
)


def request(url, data=None, headers=None):
    """One call, with redirects left unfollowed on purpose.

    urllib reports an unfollowed redirect as an HTTPError, which here is the
    answer worth having: the redirect onto the app's own scheme is the result
    step 4 reads.
    """
    if isinstance(data, dict):
        data = urllib.parse.urlencode(data).encode()
        headers = {'Content-Type': 'application/x-www-form-urlencoded', **(headers or {})}
    elif data is not None:
        data = data.encode()
        headers = {'Content-Type': 'application/json', **(headers or {})}
    try:
        response = _opener.open(
            urllib.request.Request(url, data=data, headers=headers or {})
        )
    except urllib.error.HTTPError as refused:
        status = refused.code
        headers = {key.lower(): value for key, value in refused.headers.items()}
        return status, headers, url, refused.read().decode('utf-8', 'replace')
    body = response.read().decode('utf-8', 'replace')
    headers = {key.lower(): value for key, value in response.getheaders()}
    return response.status, headers, response.geturl(), body


def post_form(url, fields):
    """Submits a provider page and returns where it wants to send the user."""
    status, headers, final_url, _ = request(url, data=fields)
    if status not in (301, 302, 303, 307):
        raise SystemExit('form at %s answered %s, expected a redirect' % (url, status))
    return urllib.parse.urljoin(final_url, headers['location'])


def hidden_fields(body):
    return dict(re.findall(r'<input[^>]*name="([^"]+)"[^>]*value="([^"]*)"', body))


def deep_link(account_uri, action, device_id=None):
    """Asks the account page for an action and reports where it sends the user.

    Unauthenticated is the honest state for this: the browser's session with
    the provider has nothing to do with the Matrix token, so the answer is
    always a redirect and the only question is whether the action survives it.
    """
    query = {'action': action}
    if device_id:
        query['device_id'] = device_id
    status, headers, _, _ = request(
        account_uri + '?' + urllib.parse.urlencode(query)
    )
    if status not in (301, 302, 303, 307):
        raise SystemExit(
            'the account page answered %s, expected a redirect' % status
        )
    return headers.get('location', '')


def b64url(raw):
    return base64.urlsafe_b64encode(raw).decode().rstrip('=')


def app_native_scheme():
    """The scheme lib/auth/oidc_login.dart sends the user to, read from source."""
    with open(APP_SOURCE, encoding='utf-8') as source:
        found = re.search(
            r"nativeRedirectScheme\s*=\s*'([^']+)'", source.read()
        )
    if not found:
        raise SystemExit(
            'no OidcLogin.nativeRedirectScheme in %s: this script has to be '
            'updated with the class it guards.' % APP_SOURCE
        )
    return found.group(1)


def main():
    scheme = app_native_scheme()
    reversed_host = '.'.join(reversed(urllib.parse.urlparse(CLIENT_URI).netloc.split('.')))
    if scheme != reversed_host:
        raise SystemExit(
            'the app signs in on %s:, which is not the reverse DNS of %s (%s:). '
            'A conformant provider refuses it, so the redirect scheme and '
            'client_uri have to move together.'
            % (scheme, CLIENT_URI, reversed_host)
        )
    redirect = '%s:/login-callback' % scheme
    device = ''.join(random.choice(string.ascii_uppercase + string.digits) for _ in range(10))

    status, _, _, body = request(
        ISSUER + '/oauth2/registration',
        data=json.dumps(
            {
                'redirect_uris': [redirect],
                'application_type': 'native',
                'client_name': 'Substitution',
                'client_uri': CLIENT_URI,
                'token_endpoint_auth_method': 'none',
            }
        ),
        headers={'Accept': 'application/json'},
    )
    if status != 201:
        raise SystemExit('registration failed (%s): %s' % (status, body[:400]))
    client_id = json.loads(body)['client_id']
    print('[1] registered as a native client      %s' % client_id)

    # MSC4191: where the user ends a session on a server that cannot be asked
    # for a password. The app reads these fields off the homeserver rather
    # than the provider, and deep links the actions below by name, so both are
    # things a provider release can silently break.
    status, _, _, body = request(HOMESERVER + '/_matrix/client/v1/auth_metadata')
    if status != 200:
        raise SystemExit('auth metadata failed (%s): %s' % (status, body[:300]))
    metadata = json.loads(body)
    account_uri = metadata.get('account_management_uri')
    advertised = metadata.get('account_management_actions_supported') or []
    if not account_uri:
        raise SystemExit(
            'auth metadata names no account page, so there is nowhere to send '
            'a user who wants to end a session'
        )
    for action in ('org.matrix.devices_list', 'org.matrix.device_delete'):
        if action not in advertised:
            raise SystemExit(
                '%s stopped advertising %s, which lib/auth/oidc_account.dart '
                'deep links by name' % (HOMESERVER, action)
            )
    kept = deep_link(account_uri, 'org.matrix.device_delete', 'ABCDEFGH')
    if 'action=org.matrix.device_delete' not in kept or 'device_id=ABCDEFGH' not in kept:
        raise SystemExit('the provider dropped the deep link: %s' % kept)
    dropped = deep_link(account_uri, 'org.matrix.not_an_action')
    if 'action=' in dropped:
        raise SystemExit(
            'the provider acted on an action it never advertised: %s' % dropped
        )
    print('[2] account deep links work            %s' % account_uri)

    verifier = b64url(os.urandom(32))
    state = b64url(os.urandom(16))
    url = ISSUER + '/authorize?' + urllib.parse.urlencode(
        {
            'response_type': 'code',
            'client_id': client_id,
            'redirect_uri': redirect,
            'scope': ' '.join(
                [
                    'openid',
                    'urn:matrix:org.matrix.msc2967.client:api:*',
                    'urn:matrix:org.matrix.msc2967.client:device:' + device,
                ]
            ),
            'state': state,
            'code_challenge': b64url(hashlib.sha256(verifier.encode()).digest()),
            'code_challenge_method': 'S256',
        }
    )

    code = None
    for _ in range(12):
        if url.startswith(scheme + ':'):
            query = urllib.parse.urlsplit(url.replace(scheme + ':', 'https://placeholder/')).query
            returned = urllib.parse.parse_qs(query)
            if returned.get('state', [None])[0] != state:
                raise SystemExit('provider returned a state we did not send')
            code = returned.get('code', [None])[0]
            break
        status, headers, final_url, body = request(url)
        if status in (301, 302, 303, 307):
            url = urllib.parse.urljoin(final_url, headers['location'])
            continue
        if 'name="username"' in body:
            url = post_form(
                final_url,
                {
                    'csrf': hidden_fields(body).get('csrf', ''),
                    'username': USER,
                    'password': PASSWORD,
                },
            )
            continue
        url = post_form(final_url, hidden_fields(body))

    if not code:
        raise SystemExit('never got a code back on %s:' % scheme)
    print('[3] code came back on %s:, state matched' % scheme)

    status, _, _, body = request(
        ISSUER + '/oauth2/token',
        data={
            'grant_type': 'authorization_code',
            'code': code,
            'redirect_uri': redirect,
            'client_id': client_id,
            'code_verifier': verifier,
        },
    )
    if status != 200:
        raise SystemExit('token exchange failed (%s): %s' % (status, body[:400]))
    tokens = json.loads(body)
    print('[4] exchanged the code for a token     %s' % tokens['access_token'][:12])

    status, _, _, body = request(
        HOMESERVER + '/_matrix/client/v3/account/whoami',
        headers={'Authorization': 'Bearer ' + tokens['access_token']},
    )
    if status != 200:
        raise SystemExit('homeserver rejected the token (%s): %s' % (status, body[:400]))
    whoami = json.loads(body)
    if whoami.get('device_id') != device:
        raise SystemExit(
            'homeserver handed back device %r although the scope asked for %r'
            % (whoami.get('device_id'), device)
        )
    print('[5] homeserver accepted it             %s / %s' % (whoami['user_id'], whoami['device_id']))

    if not tokens.get('refresh_token'):
        raise SystemExit('no refresh token: this session would not survive its first hour')
    print('[6] session is refreshable')

    request(
        ISSUER + '/oauth2/revoke',
        data={'token': tokens['access_token'], 'client_id': client_id},
    )
    print('[7] revoked the token')


if __name__ == '__main__':
    try:
        main()
    except urllib.error.URLError as unreachable:
        raise SystemExit(
            'nothing answering at %s (%s). Start the harness first: '
            'scripts/oidc_stack.sh' % (ISSUER, unreachable.reason)
        )
