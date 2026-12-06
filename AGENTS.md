# AGENTS.md — Substitution

## Project Overview

Substitution is a decentralized social network built with **Flutter/Dart** on the **Matrix protocol**. It supports all six Flutter platforms (Android, iOS, Web, Linux, macOS, Windows). Key dependencies: `matrix` SDK, `go_router`, `provider`, `easy_localization`, `flutter_quill`, `sqflite`, `flutter_vodozemac`.

**Dart SDK**: `>=3.14.0 <4.0.0`

### Toolchain & platform targets

| Element | Version |
|---|---|
| Flutter (CI pin) | `3.50.1` (Dart 3.14) |
| Android Gradle Plugin | `9.3.1` |
| Gradle wrapper | `9.5.0` |
| Kotlin | `2.4.20` |
| JDK | 17 minimum, CI builds on 21 |
| Android `compileSdk` | `37` + `compileSdkMinor 1` — `androidx.core` 1.19 refuses to compile below 37, and Android 17 ships minor SDKs, so the platform package is `android-37.1` |
| Android `targetSdk` | 37 (Android 17) — Play only requires 36 until 31 Aug 2027, but the Android 17 behavior changes that matter here are handled (see below) |
| Android `minSdk` | 24 (`flutter.minSdkVersion`) |
| Android SDK packages | `platform-tools`, `platforms;android-37.1`, `build-tools;37.0.0`, `ndk;27.3.13750724` |
| Rust | stable toolchain + the four Android targets, plus `cargo-ndk` (needed by `flutter_vodozemac`'s Cargokit hook) |
| iOS deployment target | 15.0 (Flutter 3.50 drops iOS 14 and earlier) |
| macOS deployment target | 12.0 (Flutter 3.50 drops macOS 11 and earlier) |

Android builds need JDK 17+ (CI uses 21) and Gradle 9.

### 16 KB page alignment (Play requirement)

Google Play rejects artifacts whose native libraries are not aligned for 16 KB memory pages.
`flutter_vodozemac`'s Cargokit hook only passes `-Wl,-z,max-page-size=16384` for `arm64-v8a` and
`x86_64`, so the `armeabi-v7a` build of `libvodozemac_bindings_dart.so` links at 4 KB unless the
flag is injected for every ABI. Cargokit reads `CARGO_ENCODED_RUSTFLAGS` and appends its own
flags to it, so that variable is the hook (`\x1f` is cargo's argument separator; plain
`RUSTFLAGS` is ignored):

```bash
export CARGO_ENCODED_RUSTFLAGS=$'-C\x1flink-arg=-Wl,-z,max-page-size=16384'
flutter build appbundle --release
python3 scripts/check_16kb_alignment.py build/app/outputs/bundle/release/app-release.aab
```

The CI Play job exports the variable and gates the upload on
`scripts/check_16kb_alignment.py`, which parses ELF `PT_LOAD` alignments (app bundles keep `.so`
entries DEFLATE-compressed, so a zip-offset-only check would inspect nothing).

### Android 17 (targetSdk 37) notes

- **Local network access.** Android 17 blocks LAN traffic unless `ACCESS_LOCAL_NETWORK`
  (NEARBY_DEVICES group) is granted at runtime. Homeservers on the LAN are a normal setup, so
  the permission is declared in `android/app/src/main/AndroidManifest.xml` and requested by
  `LocalNetworkPermission` (`lib/shared/services/local_network_permission.dart`) through the
  `art.substitution/local_network` channel in `MainActivity` — only when the chosen homeserver
  is a private address. Google Play Console asks for a justification for NEARBY_DEVICES
  permissions; the honest one is "connect to a self-hosted homeserver on the local network".
- **One-time location sharing goes through the system location button.** Play requires apps that
  target API 37 and only need precise location for a one-time, user-initiated action to use the
  Android location button instead of the plain permission (effective 27 Jan 2027), so
  `ACCESS_FINE_LOCATION` is declared with `android:usesPermissionFlags="onlyForLocationButton"`
  plus `USE_LOCATION_BUTTON`. The button is drawn by a trusted system process and embedded
  through the `art.substitution/location_button` view type
  (`android/app/src/main/kotlin/art/substitution/substitution/LocationButtonPlatformView.kt`,
  surfaced by `lib/shared/widgets/location_button_view.dart` with
  `initSurfaceAndroidView`, because a `SurfaceView` needs hybrid composition).
  `LocationButton.isSupported()` (`lib/shared/services/location_button.dart`) gates it; Android
  16 and older keep the `geolocator` permission dialog. Because of the flag, precise location is
  *not* reachable through the ordinary dialog on 17+ — do not simplify this back to
  `Geolocator.requestPermission()`.
  Reusing a live session checks `ACCESS_FINE_LOCATION` directly through `isPreciseGranted`,
  because `Geolocator.checkPermission()` reports a coarse-only grant as "while in use" and would
  silently downgrade the shared pin to city level.
- **Still worth a device pass:** ECH + Certificate Transparency default-on (self-hosted servers
  with private CAs), hardened background audio (voice messages), unmodifiable `static final`
  fields, stricter native library loading (vodozemac/sqlite FFI).
- **Local release builds** are unsigned unless `android/key.properties` exists (gitignored);
  AGP 9 aborts with "Keystore file not set" if the file exists but points at a missing keystore.
  CI creates `key.properties` from secrets, so Play always gets a signed bundle.

### Push (UnifiedPush + APNs, no Firebase)

Push goes through the platform: UnifiedPush on Android and Linux
(`lib/shared/services/unified_push_service.dart`), APNs on iOS
(`lib/shared/services/apns_push_service.dart`). Either way the app registers an ordinary
Matrix pusher — the endpoint a distributor hands out, or Apple's device token against a
gateway the user named — and a wake-up runs `oneShotSync()`, so the notification comes from
the SDK's own push rules and `NotificationService`, never from whatever the gateway decided
to say. `docs/push-gateway.md` is the operator-facing version of all of this.

- `appId` is part of the pusher's identity on the homeserver. Changing it orphans the pusher
  that is already registered; it is `art.substitution.unifiedpush` and changes only together
  with a migration that deletes the old one.
- No message content in the push, on purpose: `event_id_only`. Anything richer is both a
  privacy leak and undecryptable in the rooms that matter.
- UnifiedPush needs no gateway software: the endpoint the distributor hands out *is* the
  pusher URL, and Synapse posts the notification straight to it. Sygnal ships APNs, GCM and
  Web Push pushkins and no UnifiedPush one, so the usual "run Sygnal" advice is not what makes
  this work. It is what APNs needs. See `docs/push-gateway.md`.
- `BackgroundSyncService` stays registered either way — it is the fallback where no
  distributor is installed and the safety net when a wake-up is lost.
- Logout withdraws the pusher *before* the token dies, because a gateway posting at a dead
  session gets retried forever.
- iOS cannot use a distributor, so the gateway URL is typed by the user once (no MSC lets a
  homeserver advertise one) and the pushkey is Apple's device token in hex.
- **Do not check `aps-environment` into `ios/Runner/`.** An entitlement the provisioning
  profile does not carry fails every build, CI included, so the Push capability stays a
  per-build Xcode decision; without it `registerForRemoteNotifications` fails, one `[Push]`
  line says so, and polling covers the device. `remote-notification` *is* in
  `UIBackgroundModes`, because without it a silent push cannot wake a session that is not
  running — which is the whole point of the transport.
- The iOS device token is announced once, by Apple, usually before the Matrix client has
  initialized. `art.substitution/apns/events` replays the cached token to the first listener
  for exactly that reason; dropping the replay silently loses push until the next restart.
- `Sygnal`'s `apps:` entry for `art.substitution.substitution` needs
  `convert_device_token_to_hex: false` (the app sends hex, Sygnal defaults to assuming
  base64) and the right `platform: sandbox|production`. Both fail silently from the app's
  side. `docs/push-gateway.md` is the operator-facing version of this.
- `android/app/build.gradle` pins Google Tink to one artifact because
  flutter_secure_storage brings `tink-android` while UnifiedPush's connector brings `tink`;
  two coordinates, the same classes, and AGP's duplicate-class check fails the build.

### Platform traps that cost a release

- **`configureFlutterEngine:` no longer exists on `FlutterAppDelegate`.** Flutter
  3.50 removed it as part of deferred plugin registration, so iOS method channels
  have to be attached inside
  `didInitializeImplicitFlutterEngine(FlutterImplicitEngineBridge)`
  (`ios/Runner/AppDelegate.swift`), taking the messenger from
  `applicationRegistrar.messenger()`. Overriding the old name compiles nowhere:
  every iOS shard fails with "Method does not override any method from its
  superclass". There is no Xcode and no CocoaPods on the dev machine, so **CI is
  the only compile check `ios/Runner/` gets** — treat Swift edits as unverified
  until a tag run says otherwise.
- **The web job runs the unit suite in Chrome.** Anything under `test/` that
  asserts native behavior (`Platform.isIOS`, a custom redirect scheme, a keystore
  that is a no-op on the web) has to branch on `kIsWeb` or skip, or the release
  pipeline dies in that phase. Reproduce locally with
  `flutter test --platform=chrome test/unit/foo_test.dart`.
- **Linux has no keystore in CI.** Its "keystore" is a D-Bus Secret Service
  (gnome-keyring, KWallet) that a headless session does not run, and with the
  mirroring wired in, every Linux shard died inside `Client.init()` with nothing
  on stdout. `SecureStorageBackend.forDatabase()` therefore returns `null` on
  Linux; Android, iOS and macOS keep it.
- **Integration tests do not run on a push to `main`.** The matrix jobs are gated
  on `!(push && refs/heads/main)`, so a green main push says nothing about E2E —
  only a tag run (or a PR) builds the app for Android, iOS, Linux and Chrome.
  That is why a broken release can sit unnoticed: `v1.12.0`'s tag run failed, its
  `All Tests Passed` gate failed with it, and every deploy job was skipped.

### Polls (MSC3381)

The composer (`lib/write/pages/pollmessage.dart`) rides the matrix SDK's MSC3381 extension
(`Room.startPoll`). Reading and answering polls does not, because MSC3381 shipped twice and the
SDK only knows one of the two spellings.

- **Both identifier families are on real servers.** `org.matrix.msc3381.poll.*` with
  `org.matrix.msc1767.text` is what `package:matrix` writes; the stable `m.poll.*` with a plain
  `m.text` (Matrix 1.7) is what Element writes. `PollView.isStartType()` is therefore the only
  correct poll check in the app — a bare `PollEventContent.startType` comparison renders
  somebody else's poll as "unsupported message", with no way to vote. Answering has to pick a
  side too: `PollView.stable` remembers which family a poll arrived in, and when a client
  mirrors the body under both keys — which the transition clients do — `PollView.startTypes` is
  ordered so the stable one decides.
- **The composer keeps writing the unstable family, deliberately.** `Room.startPoll` is the
  SDK's and spells only `org.matrix.msc3381.poll.*`, which is the family other clients built on
  this SDK read natively while Element also accepts it through its alt-name list. Writing
  stable-only would trade a family every reader takes for one those clients would skip, and one
  event cannot serve both: readers filter on the event type, not on the content keys. A
  response and a close are different — there the poll itself decides, because a vote in the
  wrong family is a vote nobody counts.
- **The SDK's poll helpers are unusable on a stable poll.** `answerPoll`, `endPoll`,
  `getPollResponses` and `getPollHasBeenEnded` `assert` on the unstable start type, so
  `PollView.votesOf`/`PollView.closedAt` do the aggregation here and
  `PollActions` (`lib/post/services/poll_actions.dart`) writes the response and the end event,
  in the poll's own family and with the body mirrored under both key spellings.
  `fetchPollResponses` is spelling-agnostic but asserts as well, so `PollDisplay` asks
  `Timeline.fetchAggregatedEvents` directly.
- **A response replaces the whole vote.** A multiple choice tap sheet therefore starts from the
  answers already on record and caps at `max_selections`; sending only the newly tapped answer
  silently revokes the ones before it.
- A poll start is **not** an `m.room.message`, so it has to be whitelisted in
  `MatrixRoomTimelineAdapter._isFeedPost()` or it never reaches the feed. Its responses and its
  end event are `m.reference` relations, which that same filter already drops.
  Every other surface opts in separately, and not all of them can vote: feed search matches on
  the parsed question (a poll carries no `body`) and has to hand the result card a `Timeline`,
  because no timeline means no votes to count; the chat list, the chat bubbles and the room
  preview sheet state the question through `PollSummary`
  (`lib/post/widgets/display/poll_summary.dart`), and the preview sheet cannot do more because
  a peek is not a join.
- `Event.messageType` reports `m.text` for a poll (the content carries no `msgtype`), so the
  event-type check has to happen before the text branch in `PostWidget.build`.
- Responses are separate events that a paged timeline does not necessarily hold, which is why
  `PollDisplay` asks the timeline for them once per card. The SDK coalesces and caches it.
- Only the creator or somebody at the room's redact power level may close a poll
  (`PollView.closedAt` enforces that on read, `PollActions.close` on write).
- An anonymous (`undisclosed`) poll hides its numbers until it closes; that is the point of the
  kind, so do not "fix" it by always showing the tally.

### Undo send (MSC4140)

The text composer holds a post back for five seconds and offers `Undo`
(`lib/shared/services/delayed_send.dart`), which is the composer's own
`schedule()` call plus the SDK's `manageDelayedEvent(cancel)`.

- The SDK's MSC4140 half only delays **state** events (`setRoomStateWithKeyWithDelay`), so the
  message endpoint — the ordinary `/send/{type}/{txn}` with an `org.matrix.msc4140.delay`
  parameter — lives in the app. Cancelling and listing are the SDK's.
- **Never delay an encrypted room.** The payload has to be encrypted at send time; a body handed
  to the server early is either plaintext or a Megolm message whose keys cannot catch up.
  `schedule()` refuses, and the composer sends normally.
- Everything degrades to an immediate send: no `org.matrix.msc4140` in `/versions`, a refused
  request, an answer without a `delay_id`, a network error. That is deliberate — a missing
  undo window is a worse product, a lost post is a worse bug.
- Replies into a thread are not delayed either: a delayed message lands after whatever is sent
  while it waits.
- Synapse derives the feature from `max_event_delay_duration` (see
  `config/synapse/homeserver.yaml`); `experimental_features.msc4140_enabled` is not the switch in
  current versions — it is computed from that ceiling and
  `msc4140_max_delayed_events_per_user`.

### Native OIDC login (MSC2964, MSC2966)

A homeserver that delegates authentication answers `GET /_matrix/client/v1/auth_metadata` with
its provider's OAuth metadata and offers **no password flow**, so the app cannot log into it at
all without this: `checkHomeserver()` returns the metadata as its fourth field, `AuthState`
holds it, and `LoginPage` draws the provider button from it.
`lib/auth/oidc_login.dart` (`OidcLogin`) is the app's half.

- **The SDK has the protocol; the app has the round trip.** Discovery, registration, PKCE, the
  token exchange, refresh and revocation are all `package:matrix` (`getAuthMetadata`,
  `registerOidcClient`, `initOidcLoginSession`, `oidcLogin`, and `logout()` + the soft-logout
  refresh, which revoke and rotate on their own). What the SDK cannot do is remember a login
  across a browser it may be killed inside, so the registered client and the `state` + code
  verifier live in shared preferences (`OidcLogin.pendingKey`, `clientKey`) until the callback
  lands.
- **`state` is compared before anything is sent.** A code the app did not ask for is somebody
  else's code. The saved round trip is deleted whichever way the exchange goes: a code is
  single use, so keeping it only invites a retry that cannot succeed.
- **The three SDK calls are methods on `OidcLogin`** (`registerClient`, `openSession`,
  `exchangeCode`) because they are MSC *extensions*, which sit outside `Client`'s method table
  and cannot be stubbed from a test. Do not inline them back.
- **Redirect URIs are the fiddly part, and a provider enforces them.** MSC2966 wants every
  registered URI to share `client_uri`'s host, so `clientUri()` is the deployment on web and the
  project URL on native, never one constant. Web must stay on the deployed page (base path
  included, exactly like the SSO callback) and a `web` client has to be https: a build served
  over plain http registers as `native` instead, which is what providers accept on localhost.
- **A native redirect URI cannot be an arbitrary scheme.** Matrix Authentication Service's
  default client-registration policy accepts a custom scheme only when it is the **reverse DNS
  of `client_uri`'s host** and carries no authority, so `substitution://login-callback` is
  refused as `invalid_redirect_uri` and OIDC never starts. That is why sign-in returns on
  `art.substitution.app:/login-callback` (`OidcLogin.nativeRedirectScheme`, declared in
  `android/app/src/main/AndroidManifest.xml` and `ios/Runner/Info.plist`) while
  `substitution://` stays the app-link scheme users see in the FAQ. The two schemes move
  together with `webBaseUrl` or a real provider breaks login;
  `scripts/oidc_roundtrip.py` reads the constant from source and fails if the relationship
  stops holding.
- **Both callbacks share `/login-callback`.** `performLoginFromUri()` in `main.dart` picks:
  `state` + `code` (or `state` + `error`) is OIDC, `loginToken` is SSO.
  `substitution://` carries it for app links and SSO, the reverse-DNS scheme for OIDC, and
  `app_links` replays the cold-start launch intent on Android and iOS, so a callback that
  arrives while the app is dead is not lost and no `getInitialLink()` handling is needed.
- **MSC4191 account management is the other half of that metadata.** A server that delegates
  authentication does not serve the endpoints that want a password: against Synapse 1.166 +
  MAS 1.30, `DELETE /devices/{id}` and `POST /account/deactivate` answer `M_UNRECOGNIZED`
  outright (renaming a session and listing them still work, so only those two move).
  `OidcAccount` (`lib/auth/oidc_account.dart`) reads `account_management_uri` off the
  homeserver's auth metadata and deep links it with `?action=` — `SecurityPage` sends session
  deletion to `org.matrix.device_delete` with the `device_id`, and `DialogDeleteAccount` offers
  the provider instead of a password box that cannot be satisfied. Actions are only sent when
  advertised: MAS drops an unadvertised `action` silently, and `scripts/oidc_roundtrip.py`
  asserts both halves plus that the names the app hard-codes are still advertised.
- **The SDK misparses that action list.** matrix 19.0.0 maps every account action it does not
  know to `org.matrix.profile` (`AccountManagementActionsSupportedExtension.fromString`'s
  `orElse`), so the enum lies in one direction: the presence of any other action can be
  trusted, the presence of `profile` cannot, and pre-MSC4191 spellings — `org.matrix.sessions_list`,
  which MAS still advertises alongside the stable name — are invisible after the parse.
  `OidcAccount` compares the strings it asks for and never infers from `profile`; a test pins
  the behaviour so an SDK fix is noticed rather than silently relied on.
- Nothing here runs while `OidcLogin.offered()` is false, which is the answer from every
  server that has not delegated its auth — including the CI Synapse and matrix.org.
- **The flow is covered end to end by `scripts/oidc_stack.sh`.** It starts a second Synapse
  (`oidc.matrix.local`, port `8009`) that delegates to Matrix Authentication Service
  (`1.30.0`, port `8090`) behind the `oidc` compose profile, seeds `testuser1`, and runs
  `scripts/oidc_roundtrip.py`: registration → PKCE authorize → the provider's own login and
  consent pages → code back on the app scheme with the `state` checked → token exchange →
  `whoami` at Synapse, which has to name the device the MSC2967 scope asked for → revocation.
  Plain `docker compose up` does not start any of it. Note `msc3861` is stale: Synapse 1.166
  replaced that experimental flag with the stable `matrix_authentication_service` section, and
  its `endpoint` is only reachability, which is what lets Synapse use container DNS while MAS
  advertises the browser-visible issuer. The image is distroless (no shell, no curl, so no
  healthcheck either), which is why the script polls discovery from the host and names
  `/usr/local/bin/mas-cli -c /data/conf/config.yaml` in full.

### Web (GitHub Pages) notes

- **E2EE needs vodozemac loaded in every isolate.** `Client.init()` only builds its
  `Encryption` object while `vodozemac.isInitialized()` holds; skip that and the app still logs
  in, syncs and reads public rooms, but encrypted rooms stay permanently undecryptable and
  nothing warns you. `CryptoBackend.ensureReady()`
  (`lib/shared/services/crypto_backend.dart`) loads it for the main isolate before
  `Client.init()`; `vodozemacInit:` in `main.dart` still covers the compute isolates, because
  each isolate loads the library for itself.
- **Web crypto is wasm, and wasm is not in the pub package.** Run `scripts/fetch_vodozemac_web.sh`
  to vendor `web/pkg/` (gitignored, pinned to the `vodozemac` lockfile version by SHA-256)
  before `flutter build web`; `./scripts/test.sh web` fetches it on its own. The Pages job
  fetches it too, and its "Verify web artifact" step fails if `build/web/pkg/` came out empty.
  A missing `web/pkg/` leaves the wasm glue `<script>` never firing its `load` event, so
  `ensureReady()` bounds the load with a timeout instead of hanging startup forever.
- **Cross-origin is not the blocker.** Homeservers answer the client API and
  `/.well-known/matrix/client` with `Access-Control-Allow-Origin: *` (CI's Synapse sets
  `allowed_origins: ["*"]`), so a Pages origin may call them directly. What does bite: Pages is
  HTTPS-only, so `http://` homeservers are blocked as mixed content, and Chrome private-network
  access blocks LAN homeservers unless the reverse proxy answers
  `Access-Control-Allow-Private-Network`.
- **Web crypto runs on the main thread, and that is the SDK's doing.** matrix 18's
  `NativeImplementationsWebWorker` only offloads `shrinkImage` and `calcImageMetadata`; Olm and
  Megolm calls go straight to vodozemac from the isolate that owns the `Client`. Moving them to
  a worker means changing the SDK, not adding a worker entrypoint. flutter_rust_bridge's
  "missing cross-origin headers" warning is cosmetic — Pages cannot send COOP/COEP, and the
  wasm still loads and signs fine.
- **The Pages artifact is self-contained.** `--no-web-resources-cdn` vendors canvaskit/skwasm
  instead of pulling them from `www.gstatic.com`. `flutter_bootstrap.js` keeps the gstatic URL
  as a literal either way, so gate on `"useLocalCanvasKit":true`, never on the URL being absent.
- **Loading the artifact is a test, for two routes.** `scripts/web_boot_smoke_test.sh` serves
  `build/web` Pages-style and loads it in headless Chrome, failing unless the console shows
  `[BOOT] widget tree mounted` and `[E2EE] vodozemac loaded, encryption enabled` on the startup
  screen and `[OIDC] callback code=YES, error=none` on `/substitution/login-callback?code=…`;
  the Pages job runs it before uploading. Release-build-only failures are invisible to
  `flutter run` (debug completes) and to artifact checks (files are files), and the second route
  exists at all only because `web/404.html` rewrites it — so it is worth loading in the artifact
  that ships rather than trusting the shim.
- **Never let Sentry gate startup.** `await SentryFlutter.init(…)` before `runApp` never
  completed in the release web build with an empty DSN, so nothing was ever mounted: the Pages
  deployment sat on the startup screen with no route, no SSO callback and no console output —
  and `flutter run` hides this because debug builds complete. Passing `runApp` through Sentry's
  `appRunner:` is also wrong: it runs the widget tree in Sentry's zone while the binding lives
  in the root one (the "Zone mismatch" error). `main()` now skips Sentry entirely when no
  `SENTRY_DSN` is configured and otherwise initializes it beside the UI (`unawaited` +
  `catchError`).
- **SSO on Pages works end to end.** `resolveAppUrl()`
  (`lib/shared/platform/web_helpers_web.dart`) builds the redirect against `<base href>`, so the
  IdP returns the user under `/substitution/` where `web/404.html` can rewrite it, and
  `GoRouter(initialLocation: getInitialLocation())` seeds the router from the address bar
  instead of a hardcoded `'/'`. Verified against a served release build: 404 shim →
  `index.html` restore → `[SSO] callback token=YES, hs=http://localhost:8008` → token login.
  The rewrite keeps the query (`~and~` escaping and all), which is also why OIDC callbacks
  survive it; the smoke test above now asserts that half.
- **`assets/translations/<lang>.json` 404s are expected noise.** With
  `useFallbackTranslations` on, easy_localization also loads the bare language file (it asks
  for `de.json` even though only `de-DE.json` ships) and swallows the miss on purpose. Do not
  add alias assets to quiet the log; they would just duplicate JSON that can drift.

**UI library**: this app imports `package:material_ui/material_ui.dart` (and
`package:cupertino_ui/cupertino_ui.dart`), the upstream replacement for
`package:flutter/material.dart`, which Flutter 3.50 marks deprecated. New files must follow the
same convention — importing the old library makes `flutter analyze` fail.

## Build & Run Commands

| Command | Purpose |
|---|---|
| `flutter pub get` | Install dependencies |
| `flutter run` | Run the app (debug mode) |
| `flutter build <platform>` | Build for platform (`apk`, `ios`, `web`, `linux`, `windows`, `macos`) |
| `scripts/fetch_vodozemac_web.sh` | Vendor the vodozemac wasm bindings into `web/pkg/` (needed for web E2EE) |
| `scripts/oidc_stack.sh` | Start the delegating homeserver + MAS (`oidc` profile) and verify native OIDC login end to end |
| `flutter build web --wasm --base-href /substitution/ --no-web-resources-cdn` | Production web build with WASM, self-contained |
| `dart format .` | Format all Dart code |
| `flutter analyze` | Run static analysis / linting |

## Test Commands

### Quick reference

| Command | Purpose |
|---|---|
| `flutter test` | Run all unit + widget tests |
| `flutter test test/unit/` | Run only unit tests (fast, no Docker) |
| `flutter test test/unit/feed_paginator_test.dart` | **Run a single test file** |
| `flutter test --name "test name"` | Run tests matching a name pattern |
| `flutter test test/unit/ --reporter=expanded` | Verbose unit test output |

### Test runner script (`./scripts/test.sh`)

| Command | Purpose |
|---|---|
| `./scripts/test.sh unit` | Unit tests (`test/unit/`) — no Docker |
| `./scripts/test.sh widget` | Widget tests (`test/` excluding `unit/`) — no Docker |
| `./scripts/test.sh web` | Web integration tests (Chrome + Docker) |
| `./scripts/test.sh linux` | Linux desktop integration tests (Docker) |
| `./scripts/test.sh ios` | iOS simulator integration tests (Docker) |
| `./scripts/test.sh android` | Android emulator integration tests (Docker) |
| `./scripts/test.sh all` | Run everything available |
| `./scripts/test.sh <target> --no-docker` | Skip Docker service management |
| `./scripts/test.sh <target> --filter "pattern*"` | Filter integration tests by glob |

Integration tests require Docker infrastructure (Matrix Synapse + PostgreSQL + Redis + Dex OIDC), started via `docker-compose up`. Unit and widget tests need no external services.
A Matrix Authentication Service, used only to verify native OIDC login, sits behind the `oidc`
compose profile: `scripts/oidc_stack.sh` starts and checks it, `scripts/oidc_stack.sh down` stops it.

### Test environment variables

- `MATRIX_SERVER` — default `http://localhost:8008`
- `MATRIX_TEST_USER` — default `testuser1`
- `MATRIX_TEST_PASSWORD` — default `testpass123`

## Test Patterns

- **Framework**: `flutter_test` (built-in) for unit/widget tests; `integration_test` + `patrol` for integration tests
- **Mocking**: `mocktail` (no code generation needed). Mock classes extend `Mock` and implement the target:
  ```dart
  class MockClient extends Mock implements Client {}
  ```
- **Test helpers** live in `test/helpers/test_helpers.dart`:
  - `setUpTestInfrastructure()` — call in `setUpAll` for shared mock setup
  - `pumpApp(tester, widget)` — wraps widget in EasyLocalization + Provider + MaterialApp + GoRouter
  - `createMockRoom()`, `createMockEvent()`, `createMockUser()` — factory helpers
- **Widget test setup** pattern:
  ```dart
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await EasyLocalization.ensureInitialized();
    registerFallbackValue(MockEvent());
  });
  ```
- **Integration tests** call `app.main()` directly and navigate using widget `Key`s (e.g., `Key('loginUsernameInput')`)

## Project Architecture

Feature-based directory structure under `lib/`:

```
lib/
  main.dart                  # Entry point, GoRouter config, Matrix client init
  auth/                      # Authentication (login, host selection, SSO)
  #   pages/introduction_page.dart — first-launch wizard: welcome, how-to tour,
  #   homeserver, login. Keys: onboardingWizard, introNextButton, introBackButton,
  #   introSkipButton, introGoButton. The tour can be replayed from
  #   Settings → Preferences → "Show how-to tour" (pushes /intro).
  chat/                      # Chat/DM functionality
  faq/                       # FAQ/help pages
  feed/                      # Main feed display
  post/                      # Individual post views
  profile/                   # User profile
  settings/                  # App settings
  write/                     # Content creation
  shared/                    # Cross-cutting concerns
    constants.dart
    extensions/
    mixins/
    models/
    pages/
    platform/
    services/
    theme/
    utils/
    widgets/
```

Each feature may have subdirectories: `pages/`, `widgets/`, `services/`, `mixins/`, `interfaces/`.

## Code Style Guidelines

### Formatting & Linting

- **Formatter**: `dart format .` (standard Dart formatter, default settings)
  - **Heads up**: the checked-in sources predate the current formatter style, so a full
    `dart format .` rewrites ~160 files. Format only the files you touched; otherwise match
    the surrounding style. `flutter analyze` (what CI enforces) does not check formatting.
- **Linter**: `flutter_lints` (standard Flutter lint rules, no custom overrides)
- **Analysis**: Run `flutter analyze` before committing

### Import Ordering

Local (project) imports first, then a blank line, then package/dart imports:

```dart
import '/auth/auth.dart';
import '/feed/feed.dart';
import '/shared/constants.dart';

import 'package:flutter/material.dart';
import 'package:matrix/matrix.dart';
import 'dart:async';
```

**Important**: Local imports use absolute-path syntax (`import '/auth/auth.dart';`), NOT the `package:substitution/...` form. Follow this convention.

### Naming Conventions

| Element | Convention | Example |
|---|---|---|
| Classes | `PascalCase` | `SubstitutionService`, `FeedState` |
| Variables/fields | `camelCase` | `currentIndex`, `globalMatrixClient` |
| Constants | `camelCase` | `defaultEmojiFontFamily`, `radiusM` |
| Private members | `_` prefix | `_seedColor`, `_substitutionRoomIds` |
| Files | `snake_case` | `substitution_service.dart` |
| Test files | `snake_case_test.dart` | `feed_paginator_test.dart` |
| Widget keys | `camelCase` strings | `Key('fabNewPost')`, `Key('navHome')` |

### Type & Language Patterns

- Use `final` extensively for local variables and constructor parameters
- Use `const` constructors where possible: `const Feed({super.key, this.roomId})`
- Use `super.key` syntax (modern Dart shorthand)
- Use `late final` for lazily initialized fields
- Use `required` keyword for mandatory named parameters
- Null safety throughout — use `String?`, `Widget?`, `?.` operator
- Dart 3.7+ features: records, enhanced enums, pattern matching, switch expressions
- The project is migrating from Tuple classes to Dart Records `(Event event, Timeline timeline)`

### Error Handling

- Wrap non-critical operations in try-catch with `debugPrint("Error: $e")`
- Use separate try-catch blocks for independent cleanup operations
- Check `if (context.mounted)` before navigation after async operations
- Use `rethrow` for critical errors that must propagate
- Use `?.` null-safe operator extensively to handle nullable values

### State Management & Routing

- Access Matrix client: `Provider.of<Client>(context, listen: false)`
- Navigation: `go_router` with `GoRouter` configured in `lib/main.dart`
- Localization: `'feed.nav.home'.tr()` — keys defined in `assets/translations/{lang}.json`
- Theme: `Theme.of(context)` and `Theme.of(context).colorScheme`
- Global references for test access: `globalMatrixClient`, `globalSubstitutionService`, `globalDatabase`

### Localization

77+ languages supported. Translation files in `assets/translations/` (4-space indented JSON;
`en-US.json` is the source of truth and `de-DE.json` is maintained alongside it). Add new keys there
and use `'key.path'.tr()` in code. `useFallbackTranslations` is enabled, so a key missing from a
locale renders the English text instead of the raw key. `easy_localization` cannot translate arrays
— use separate keys (see `intro.tour.*.tip1..tip3`).

Plurals: `.plural()` throws `LateInitializationError` in widget tests, because it reads the
locale before `EasyLocalization` has loaded its assets (`.tr()` degrades to the raw key and is
fine). Where a widget has to render a count in a test, pick the CLDR-suffixed key by hand —
see `PollDisplay._votesLabel()` and `post.poll.open_one`/`open_other`.

## CI/CD

GitHub Actions workflow at `.github/workflows/integration-tests.yml`:
- Runs `flutter analyze` on every push/PR
- Pins Flutter `3.50.1`, JDK 21, and an API `37.0` emulator image (matching `targetSdk`) for the
  Android shards. **Write that level as `"37.0"`, quoted.** Unquoted it is a YAML float, GitHub
  hands the emulator action the string `37`, sdkmanager looks for the nonexistent
  `platforms;android-37`, and every Android shard dies in under a minute.
  Android job — Android 17 uses minor SDK packages, so there is no plain `android-37`
- Unit + widget tests (no Docker)
- `oidc-flow`: the native OIDC sign-in against a Matrix Authentication Service (`scripts/oidc_stack.sh`),
  Docker only, ~2 minutes. It runs on direct pushes to main as well and gates the release, because a
  provider refusing the app's redirect URI changes nothing the user sees until they sign in.
- Multi-platform integration tests: Web (Chrome), Linux, iOS, Android — all sharded
- Automatic retries on flaky platforms (iOS: up to 2 retries)
- Deployment on version tags (`v*`): Google Play, GitHub Releases, GitHub Pages

## Makefile

The `Makefile` contains hardcoded author-specific paths. **Do not use it.** Use the standard Flutter commands or `./scripts/test.sh` instead.
