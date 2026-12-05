# Push: what a server has to do

Substitution wakes a sleeping device in two ways, and they need different things
from the person running a homeserver. Both are `event_id_only`: the wake-up
carries no message content, so the app syncs, decrypts and notifies through the
same pipeline a foreground sync uses. Nothing readable is ever on the wire to a
third party, and only the user's own homeserver can decrypt what arrives.

| Transport | Platforms | Needs a gateway? | Who can run it |
|---|---|---|---|
| [UnifiedPush](#unifiedpush-android--linux) | Android, Linux | No | Every user, from their own distributor |
| [APNs](#apns-ios) | iOS | Yes, a push gateway with an APNs key | The server operator, with an Apple developer account |

With neither, `BackgroundSyncService` keeps polling on a ~15 minute interval and
nothing is lost but latency.

## UnifiedPush (Android / Linux)

There is no gateway to install. The user installs a distributor they trust —
ntfy, Conversations, their own — the app gets an endpoint URL from it, and that
endpoint becomes an ordinary Matrix pusher: `app_id`
`art.substitution.unifiedpush`, `pushkey` the endpoint URL, `data.url` the same
URL, `format: event_id_only`. The homeserver then POSTs the push notification to
that URL like it would to any push gateway.

What the operator has to leave alone:

- `pushers.enabled` is on unless someone turned it off (`pushers:` block, default
  `enabled: true`).
- The homeserver has to be able to reach the endpoint: HTTPS, publicly
  resolvable, not rate-limited into oblivion. `rc_push` limits pusher operations,
  not deliveries, so an ordinary setup needs no tuning.
- Nothing else. There is no allow-list of pushers to extend, no app id to
  register, no restart.

What the user has to have: a distributor installed, and a device that can be
reached by it. If the pusher is refused, the app says so on the console
(`[Push] could not publish the pusher`) and keeps polling.

**Privacy note.** The endpoint is a capability URL: whoever holds it can wake the
device, and it sees the notification body. `event_id_only` is what keeps that
body to identifiers — event id and room id — so a distributor learns that
something happened, never what.

### Checking it

```bash
# What the homeserver holds for this session:
curl -s -H "Authorization: Bearer $TOKEN" \
     "$HS/_matrix/client/v3/pushers" | python3 -m json.tool
```

Expect one pusher with `app_id: art.substitution.unifiedpush`, `kind: http` and
`data.format: event_id_only`. Then send a message to a room the user is in and
watch the distributor; the app should sync within a second of the notification
appearing.

## APNs (iOS)

iOS cannot be handed to a third-party distributor, so the path back to the
device goes through Apple, and Apple only accepts a request signed by the app's
developer account. That means a real push gateway: Synapse posts to the gateway
URL the app registers, and the gateway talks to Apple.

The app registers: `app_id` `art.substitution.substitution` (the bundle
identifier, which is what a gateway uses to pick the APNs credentials),
`pushkey` the APNs device token in hex, `data.url` the gateway URL the user
entered, `format: event_id_only`.

### 1. Run Sygnal

Sygnal listens on `5000` by default and serves the Matrix push gateway endpoint
(`POST /_matrix/push/v1/notify`). Put it behind TLS with the same reverse proxy
as the homeserver — Synapse posts to an HTTPS URL — and give it the `apps:` entry
for this bundle id:

```yaml
# sygnal.yaml
apps:
  art.substitution.substitution:
    type: apns

    # Authentication to Apple, either a .p8 key from the developer account...
    keyfile: auth_key.p8
    key_id: KEYIDFROMAPPLE
    team_id: TEAMIDFROMAPPLE
    topic: art.substitution.substitution
    # ... or a certificate instead:
    # certfile: apns.pem

    # 'production' for TestFlight and App Store builds, 'sandbox' for builds
    # run from Xcode. A token and a gateway that disagree fail silently from
    # the app's point of view, so this is the first thing to suspect.
    platform: production

    # The app sends the token as hex. Sygnal assumes base64 and converts
    # unless told otherwise, which produces a token Apple refuses.
    convert_device_token_to_hex: false
```

The key, not the certificate, is the option that ages well: an APNs key is
renewable and scoped, a certificate expires silently once a year.

### 2. Let the user point the app at it

There is no spec for advertising a push gateway, so the URL is entered once in
Settings → Push and the pusher is registered against it. Give users the HTTPS
URL, not the `:5000` origin.

### 3. Give the build the capability

Xcode has to add the Push Notifications capability to the App ID, which writes
the `aps-environment` entitlement into the profile. The entitlement is deliberately
not checked in: an entitlement the provisioning profile does not include fails
the build for everyone, including CI, so this stays a per-build decision. Without
it, `registerForRemoteNotifications` fails, the app logs
`[Push] APNs unavailable` and keeps polling.

### Checking it

```bash
# The pusher the app registered:
curl -s -H "Authorization: Bearer $TOKEN" \
     "$HS/_matrix/client/v3/pushers" | python3 -m json.tool

# The gateway, from the homeserver's side. A working Sygnal answers 200 and
# reports the rejected recipients, if any, under `rejected`:
curl -s -X POST "$GATEWAY/_matrix/push/v1/notify" -H 'Content-Type: application/json' -d '{
  "notification": {
    "event_id": "$test:event", "room_id": "!test:example.org",
    "type": "event", "sender": "@a:example.org", "count": 1,
    "devices": [{"app_id": "art.substitution.substitution",
                 "pushkey": "DEVICE_TOKEN_IN_HEX"}]
  }
}'
```

`rejected` naming the pushkey with `M_BAD_DEVICE_TOKEN`-ish detail is a token or
sandbox mismatch; an empty `rejected` with no notification on the device is
usually the missing capability, and Sygnal's own log names that one.

## Where each piece lives in the app

- `lib/shared/services/unified_push_service.dart` — distributor discovery, the
  pusher, and the sync a wake-up triggers.
- `lib/shared/services/apns_push_service.dart` — the same for APNs: token from
  the iOS layer, pusher against the gateway the user named.
- `lib/shared/services/notification_service.dart` — turning the synced event into
  a local notification, shared by both transports.
- `lib/shared/services/background_sync_service.dart` — the polling fallback, and
  the safety net when a wake-up is dropped.
- `ios/Runner/AppDelegate.swift` — APNs registration and the device token channel.
