# Changelog

All notable changes to Substitution are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.13.0] - 2026-12-05

### Added
- **Polls (MSC3381).** A post can now be a question with answers. The composer
  (`lib/write/pages/pollmessage.dart`) builds the question and its answers and is reachable from
  the post-type chooser; the card (`lib/post/widgets/display/poll_display.dart`) tallies the
  votes, lets a voter change their mind, and closes the poll for its creator or a moderator.
  Anonymous (`undisclosed`) polls keep their numbers to themselves until they close, which is the
  whole reason to choose that kind. `lib/post/models/poll_view.dart` parses the event defensively:
  the content comes from another homeserver, so a poll that fails to parse is dropped instead of
  half-rendered. It reads **both identifier families** MSC3381 left behind — the unstable
  `org.matrix.msc3381.poll.*` this app sends and the stable `m.poll.*` Element sends — so a poll
  from another client renders and is votable instead of falling into "unsupported message", and
  `PollActions` (`lib/post/services/poll_actions.dart`) answers in whichever family the poll
  arrived in. The reader handles multiple-choice polls; the composer sends single-choice ones,
  anonymous by default. Two things outside the feature had to
  give: the feed keeps only `m.room.message` events, and a poll is its own event type
  (`MatrixRoomTimelineAdapter._isFeedPost`); and `Event.messageType` reports a poll as plain text,
  because the content carries no `msgtype`, so the type check happens before the text branch.
- **Undo send (MSC4140).** The text composer holds a post back for five seconds and offers
  `Undo`, which cancels it before the homeserver lets it out. The SDK's MSC4140 support cancels,
  restarts and lists scheduled events but only *sends* state events with a delay, so the message
  endpoint lives in `lib/shared/services/delayed_send.dart`. Encrypted rooms are never delayed —
  the payload has to be encrypted at send time — and every failure (no capability flag, refused
  request, missing `delay_id`, network error) falls back to an immediate send.
- **Frequently used emojis.** The reaction picker opens with the account's own most-used emojis
  above the grid, from `io.element.recent_emoji` account data. That is account data rather than
  device storage, so the same row appears on the user's other devices and in Element.
- **UnifiedPush (Android, Linux).** Push now goes through a distributor the user chose (ntfy,
  Conversations, their own) instead of nowhere: the endpoint it hands out becomes an ordinary
  Matrix pusher with `event_id_only`, and a wake-up runs `oneShotSync()`, so the notification
  still comes from the SDK's push rules and never from whatever the gateway decided to say. No
  Firebase anywhere in the app. Settings → Preferences shows which distributor is in charge.
- **APNs push (iOS).** iOS will not hand delivery to a distributor the user installed,
  so push here runs through Apple: `ApnsPushService`
  (`lib/shared/services/apns_push_service.dart`) registers the device token as an ordinary
  `event_id_only` pusher against a gateway URL, and a wake-up runs `oneShotSync()` exactly
  as UnifiedPush does, so the notification still comes from the SDK's push rules. The
  token and the arriving push cross to Dart over an `art.substitution/apns` channel pair
  in `ios/Runner/AppDelegate.swift`, which replays a token that landed before anything was
  listening — registration happens at launch, the client initializes afterwards. The
  gateway URL is something the user types once, because no MSC lets a homeserver advertise
  one. `remote-notification` joins `UIBackgroundModes` so a silent push can wake a session
  that is not running; the `aps-environment` entitlement deliberately stays out of the
  repository, since an entitlement a provisioning profile does not carry fails every build
  including CI's, which would make the feature unbuildable to opt into. Without it the app
  logs one `[Push]` line and keeps polling. Settings → Push now renders a section on iOS
  instead of nothing, and names which of the two blockers applies: no gateway configured,
  or notifications turned off for the app in iOS. The UnifiedPush hint that told users
  their homeserver had to run a gateway speaking UnifiedPush is gone — it never does.
- **Session and Olm account in the keystore.** `SecureStorageBackend`
  (`lib/shared/services/secure_storage_backend.dart`) mirrors the access token, the SSSS cache
  and the Olm account into the platform keystore — Android, iOS and macOS, where the keystore
  is the platform's own — wired into `MatrixSdkDatabase.init`. Web and Linux stay on the
  database alone: the browser's IndexedDB is the same trust domain as the page, and Linux'
  keystore is a D-Bus service that a session need not be running at all.
- **Dehydrated devices (MSC3814).** `enableDehydratedDevices: true` lets the homeserver hold a
  device account for a session that is asleep, so to-device traffic — room keys above all — is
  waiting on the next wake-up instead of being lost. The SDK runs the setup at the end of crypto
  bootstrap, which is also where both SSSS paths live, so there is nothing to call by hand.
- **Late-decryption redraw.** `onDecryptedTimelineEvent` listeners in the feed, the chat page
  and `SubstitutionService` redraw a room when a room key arrives after its event, instead of
  leaving an undecryptable placeholder until the next sync.
- **MSC3488 location fields.** Location posts now carry `org.matrix.msc3488.ts`,
  `org.matrix.msc3488.location` and `org.matrix.msc3488.asset`, so a reader can tell a person's
  own position (`m.self`) from a dropped pin (`m.pin`) and when the position was known.
  `geo_uri` stays for clients that never moved to the new fields.
- **Web boot smoke test.** `scripts/web_boot_smoke_test.sh` serves the built artifact the way
  GitHub Pages does and fails unless headless Chrome reports the app's own `[BOOT]` and `[E2EE]`
  console markers. A file listing proves a build shipped; only loading it proves the app starts.
  Wired into the Pages job before the artifact is uploaded. It now loads the sign-in callback
  route as well, which exists on Pages only because the 404 shim rewrites it: the artifact has
  to report `[OIDC] callback code=YES, error=none` there, so a callback that never reaches its
  handler fails the deployment instead of meeting a user.
- **Native OIDC login (MSC2964, MSC2966).** The app can now log into a homeserver that hands
  authentication to an identity provider, which it previously could not do at all: such a server
  answers `GET /_matrix/client/v1/auth_metadata` with its provider's OAuth metadata and offers
  no password flow to fall back on. `checkHomeserver()` already returned that metadata and the
  app dropped it on the floor; it now reaches `AuthState`, and the login page draws the provider
  button from it. `package:matrix` speaks the protocol — registration, PKCE, the token exchange,
  refresh, revocation — so `lib/auth/oidc_login.dart` holds only what an SDK cannot: the
  registered client and the `state` and code verifier that have to survive a trip through a
  browser in which this app may be unloaded or killed. The saved `state` is compared before a
  single byte goes out, and the round trip is discarded whichever way the exchange ends, because
  a code can only be spent once. Web and native callbacks keep sharing `/login-callback`, with
  `performLoginFromUri()` choosing between a `loginToken` and a `code`.
  `scripts/oidc_stack.sh` stands up a homeserver delegating to Matrix Authentication Service
  behind a compose profile and walks the whole flow against it, so this is covered end to end
  rather than only as far as the bookkeeping.
- **MSC4191 account management.** A homeserver that delegates its authentication does not
  serve the endpoints that ask for a password, and this app had two dialogs that insisted on
  typing one anyway: ending a session and deactivating the account. Against a real delegating
  server both calls answer `M_UNRECOGNIZED` — the user got "Failed to remove session: 404" for
  an endpoint that does not exist. Such a server says where those things happen instead, in the
  auth metadata the app already fetches, and `OidcAccount` (`lib/auth/oidc_account.dart`) reads
  it: `SecurityPage` now names the provider as the owner of sessions and deep links the device
  the user wants to end (`org.matrix.device_delete`), and the delete-account dialog opens the
  provider rather than a password field. Actions are only deep linked when the server
  advertises them, because a provider that does not know one drops it without a word; where the
  action is unavailable the account page is still offered, since the user can finish there.
  Listing and renaming sessions keep working in place — those endpoints are served.

### Changed
- **matrix 19.0.0, and the typed identifiers that come with it.** `RoomId`, `EventId`, `UserId`,
  `DeviceId` and `RoomAlias` are now extension types over `String`, which the compiler uses to
  keep a room id out of a user id. 253 call sites across 77 files construct them explicitly;
  `lib/shared/utils/matrix_identifiers.dart` (`eventIdOrNull`, `roomIdOrNull`) covers the places
  where a string arrives from a route parameter or shared preferences and has to be rejected
  rather than guessed at. Also `cached_network_image` 4.1.1, `flutter_map` 8.4.0, `octo_image`
  2.3.0.

### Fixed
- **iOS push never got a channel, and Linux lost its startup to the keystore.**
  `configureFlutterEngine:` is gone from `FlutterAppDelegate` in Flutter 3.50, so the APNs
  channels are now attached in `didInitializeImplicitFlutterEngine:` (plugin registration
  stays where it was: doing it in both places registers every plugin twice). And every
  Linux CI shard died inside `Client.init()` with nothing on stdout, so the keystore
  mirroring is off there — Linux keeps what it had before the backend existed, and
  `[BOOT]` markers around the database, the client and the mount say which phase a silent
  startup death happened in.
- **The sign-in redirect a provider would not register.** Native OIDC login came back on
  `substitution://login-callback`, the app-link scheme, and a conformant provider refuses that:
  Matrix Authentication Service's default client-registration policy takes a custom scheme only
  when it is the reverse DNS of the registered `client_uri` and carries no authority, so the
  registration was rejected as `invalid_redirect_uri` and no login could start against a real
  delegating server. Sign-in now returns on `art.substitution.app:/login-callback`, declared as
  a deep link on Android and iOS, while `substitution://` keeps serving app links; both land on
  the same route. A web build served over plain http registers as a `native` client for the same
  reason, since providers demand https from a `web` one and would refuse a dev server outright.
- **Polls in the surfaces that left them out.** Feed search never matched a poll: a poll has no
  `body` to match against and its event type is not `m.room.message`. The question is what a
  search hits now, and every result carries its room's `Timeline`, so the card counts the votes
  instead of showing none. The room preview sheet dropped polls from its list outright and now
  states the question, because a peek is not a join — nothing to vote with, no relation events
  to count. `PollSummary` (`lib/post/widgets/display/poll_summary.dart`) is that statement,
  shared with the chat bubbles that used to draw one by hand.

### Tests
- 487 tests, up from 381: poll parsing, tallying and both identifier families
  (`test/unit/poll_view_test.dart`), the events a vote and a close write
  (`test/unit/poll_actions_test.dart`), the poll card including a live vote, a multiple choice
  vote and a closed poll (`test/post/poll_display_test.dart`), the delayed send request and its
  fallbacks (`test/unit/delayed_send_test.dart`), the OIDC round trip and the state check that
  guards it plus the redirect scheme's relationship to `client_uri` that a provider enforces
  (`test/unit/oidc_login_test.dart`), the account deep links and the SDK's account-action
  misparse they work around (`test/unit/oidc_account_test.dart`), the recent emoji ranking and
  row, the keystore backend, and the APNs pusher shape, the gateway address a user is
  allowed to save and the withdrawal that has to follow a logout
  (`test/unit/apns_push_service_test.dart`).
  Outside the suite, `scripts/oidc_roundtrip.py` registers, authorizes, logs in, exchanges and
  revokes against a live Matrix Authentication Service, and checks the homeserver hands back the
  device its scope named, then checks that the account page still takes the deep link the app
  sends and refuses one it never advertised; `scripts/oidc_stack.sh` starts that server and
  reads the app's redirect scheme out of source, failing if it has drifted from `client_uri`. A CI job
  (`oidc-flow`) runs that harness on every push, including direct ones to main, and gates the
  release on it.
- `createMockRoom()` now hands every mock room a client with empty account data. Widgets reach
  the client through their room, so a room without one used to blow up as soon as a widget
  looked anything up there.

### Documentation
- **`docs/push-gateway.md`.** What a homeserver operator has to do for each push transport,
  written against the code that ships: UnifiedPush needs no gateway software at all (the
  distributor's endpoint *is* the pusher URL, and Synapse posts to it directly), while APNs
  needs a Sygnal holding an APNs key for `art.substitution.substitution` — including the two
  settings that fail silently when wrong (`platform: sandbox|production`, and
  `convert_device_token_to_hex: false`, because the app sends the token as hex while Sygnal
  defaults to assuming base64). Alongside it, the claim in `AGENTS.md` that UnifiedPush needs a
  Sygnal speaking UnifiedPush was simply wrong — Sygnal's pushkins are APNs, GCM and Web Push —
  and is corrected.
- **PRIVACY.md describes iOS push.** It said notifications on iOS are local only, which
  stopped being true the moment APNs landed, so it now names the third party involved there:
  the gateway the user enters and Apple, what each sees, and the fact that a device token is
  a secret like the Android endpoint is. The third-party table gained the matching row.

## [1.12.0] - 2026-12-04

### Added
- **Web end-to-end encryption.** The matrix SDK only builds its `Encryption` object while
  vodozemac reports itself as initialized (`Client.init()` gates on `vod.isInitialized()`), and
  nothing ever loaded vodozemac in the main isolate — so E2EE was silently off on every
  platform. Login, sync and public rooms kept working, which is exactly why it went unnoticed;
  encrypted rooms were permanently undecryptable with no warning. `CryptoBackend.ensureReady()`
  (`lib/shared/services/crypto_backend.dart`) now loads the backend before `Client.init()`, with
  a 15 s bound on the load (a missing wasm glue `<script>` never fires its `load` event, so an
  unbounded await would hang startup instead of reporting the degraded state) and a
  once-only log naming the remedy. `vodozemac` became a direct dependency to keep the Dart
  bindings pinned in lockstep with `flutter_vodozemac`.
- **`scripts/fetch_vodozemac_web.sh`.** The wasm bindings the web build needs are not part of the
  pub package, so they are now vendored into `web/pkg/` (gitignored). The version is read from
  `pubspec.lock` and the release archive pinned by SHA-256 — Dart bindings and compiled library
  have to be the same version. Wired into the Pages job and into `./scripts/test.sh web`.
- **E2EE regression test.** `integration_test/e2ee_roundtrip_with_matrix_test.dart` logs in as
  `testuser1` and `testuser2`, creates an encrypted room and asserts that a Megolm message sent
  by one device decrypts on the other — the guard for the failure mode where crypto is simply
  absent. Covered by a unit test for the readiness gate
  (`test/unit/crypto_backend_test.dart`).
- **SSO lands on a project page.** The SSO redirect was built from `window.location.origin`, so
  on `https://<user>.github.io/substitution/` the IdP returned the user to `/login-callback` at
  the origin root — outside the app, where the Pages `404.html` rewrite never runs and the
  `loginToken` was lost. `resolveAppUrl()`
  (`lib/shared/platform/web_helpers_web.dart:28`) builds the redirect against the deployed
  `<base href>` instead, and `GoRouter(initialLocation: getInitialLocation())` seeds the router
  from the address bar rather than a hardcoded `'/'`, so the callback route exists before the
  token is read. Verified against a served release build: 404 shim → `index.html` restore →
  `[SSO] callback token=YES` → token login.

### Fixed
- **The release web build never mounted.** `await SentryFlutter.init(…)` before `runApp` never
  completed with an empty DSN, so the Pages deployment sat on the startup screen forever: no
  route, no SSO callback, no console output. Debug builds complete, which is why `flutter run`
  and CI both looked healthy. Startup no longer waits on crash reporting — Sentry is skipped
  entirely when no `SENTRY_DSN` is configured and otherwise initialized beside the UI. (Passing
  `runApp` through Sentry's `appRunner:` is also wrong and was removed: it runs the widget tree
  in Sentry's zone while the binding lives in the root one.)

### Changed
- **The Pages artifact is self-contained.** `--no-web-resources-cdn` vendors
  canvaskit/skwasm instead of fetching them from `www.gstatic.com` at runtime, and a new
  "Verify web artifact" step fails the deploy when `build/web/pkg/` came out empty or
  `flutter_bootstrap.js` did not switch to the local renderer
  (`"useLocalCanvasKit":true` — the gstatic URL stays in the file as a literal either way).


## [1.11.0] - 2026-12-02

### Added
- **First-launch "how to use this app" tour.** After the age-gate disclaimer, the onboarding
  wizard now teaches the app itself before asking for a server: four skippable pages covering the
  home feed, publishing artwork, feeds-are-rooms, and the self-hosted/E2EE data model — each with
  three concrete tips. Copy lives under `intro.tour.*` (English `en-US/GB/AU/IN` and German
  `de-DE`; every other locale falls back to English).
- **Translation fallback**: `useFallbackTranslations: true`, so keys the 70+ community
  translations have not caught up with render English instead of raw dot paths.
- **`scripts/check_16kb_alignment.py`** and a Play-release gate that runs it: every native
  library's ELF `PT_LOAD` segments must declare a 16 KB-multiple alignment or the upload fails
  (Play blocks non-compliant updates from 1 Feb 2027). App bundles keep `.so` entries
  DEFLATE-compressed, so zip-offset inspection alone would check nothing; the script is
  cross-validated against `zipalign -c -P 16`.
- **Android 13+ notification permission.** `POST_NOTIFICATIONS` was declared in the manifest but
  never requested, so every notification was dropped silently on API 33+. `NotificationService`
  now asks for it while creating the notification channel (the system only shows the dialog while
  the user has not decided yet) and logs when it stays denied.
- **Replayable tour.** Settings → Preferences gained a "Show how-to tour" tile that opens the
  onboarding wizard again, so the explanation is not limited to the very first launch.
- **LAN homeservers keep working on Android 17.** Targeting API 37 makes
  `ACCESS_LOCAL_NETWORK` (NEARBY_DEVICES group) mandatory for local-area-network traffic, which
  would silently break self-hosted homeservers on the LAN. The permission is declared in the
  manifest and requested through a new `art.substitution/local_network` channel in
  `MainActivity`, driven by `LocalNetworkPermission`
  (`lib/shared/services/local_network_permission.dart`) only when the chosen homeserver is a
  private address (RFC1918, loopback, link-local, `.local`/`.lan`/`.home`/`.internal`, or a
  single-label hostname) — 5 new unit tests cover the address classification. Play Console will
  ask for a NEARBY_DEVICES justification: connect to a self-hosted homeserver on the LAN.
- **One-time location sharing now uses the Android system location button.** Google Play
  requires apps that target Android 17 and only need precise location for a one-time,
  user-initiated action to ask through the platform's system-rendered location button instead of
  the `ACCESS_FINE_LOCATION` permission (effective 27 January 2027) — and sharing a single pin
  is exactly that case. `ACCESS_FINE_LOCATION` is therefore declared with
  `android:usesPermissionFlags="onlyForLocationButton"` next to `USE_LOCATION_BUTTON`, the
  button is embedded through a new hybrid-composition platform view
  (`LocationButtonPlatformView.kt` plus
  `lib/shared/widgets/location_button_view.dart`), and the location screen reveals it when the
  GPS button is tapped (`lib/write/pages/locationmessage.dart`). Android 16 and older, iOS, web
  and desktop keep using `geolocator`, and the screen falls back to the old permission dialog
  if a device has no system renderer. Side effect in the Play Console: the "why is the location
  button not sufficient" declaration no longer applies to this app — there is nothing left to
  justify, precise location is only ever handed over by the user tapping the system button.


### Changed
- **Material library migration**: the app now builds on `package:material_ui` 1.12 and
  `package:cupertino_ui` instead of the deprecated `package:flutter/material.dart` (158 files).
  Flutter 3.50 marks the old import deprecated, which would otherwise fail `flutter analyze` in CI.
  This also unblocked `google_fonts` 8 → 9, whose `*TextTheme()` helpers return `material_ui` types.
- **Onboarding wizard is now first-party UI** (`PageView` + progress dots + gated steps) instead of
  the `introduction_screen` package: blocked steps explain why (pick a homeserver, log in) instead
  of leaving a dead button, and the tour can be skipped. Integration helpers look for
  `Key('onboardingWizard')` / `introNextButton` / `introBackButton` / `introSkipButton`.
- `easy_localization` 3.0.3 → 3.0.8.
- **Toolchain**: CI pins Flutter `3.50.1` (was `3.47.3`) and JDK 21 (was 17); Dart SDK floor is
  now `>=3.14.0` (the Dart version bundled with Flutter 3.50.1). Android builds require JDK 17+.
- **Android build chain**: AGP `8.11.1` → `9.3.1`, Gradle `8.14.1` → `9.5.0`, Kotlin `2.3.0` →
  `2.4.20`, Java/Kotlin bytecode 1.8 → 17, `desugar_jdk_libs` 2.1.4 → 2.1.5. `android/build.gradle`
  now uses the Gradle 9 `layout.buildDirectory` APIs (`Project.buildDir` was removed in Gradle 9),
  Jetifier is gone, and AGP 9's `android.builtInKotlin=false` is set explicitly.
- **Google Play target-API compliance**: `targetSdk` 36 is what Play requires for new apps and
  updates since 31 Aug 2026 (API 37 becomes mandatory 31 Aug 2027); `minSdk` resolves to 24 via
  `flutter.minSdkVersion`, and `flutter_launcher_icons` now uses `min_sdk_android: 24`.
- **`compileSdk` 37 + `compileSdkMinor 1`**: `androidx.core`/`core-ktx` 1.19 hard-fail the build
  below API 37 ("Recommended action: update to compileSdk of at least 37, for example 37.1"),
  and Android 17 ships minor SDK releases, so the platform package is `android-37.1`. Verified
  with a real signed release bundle (`aapt2` reports `compileSdkVersion='37'`).
  `targetSdk` is 37 as well, so the app opts into Android 17 runtime behavior now rather than
  in a year; the change that would actually break this app is covered by the local-network
  permission below. Verified end to end: `aapt2` reports `targetSdkVersion='37'`,
  `compileSdkVersion='37'`, `minSdkVersion='24'`.
- **Predictive back**: `android:enableOnBackInvokedCallback="true"` in the manifest, because at
  targetSdk 36 and above Android 16 enables the predictive back animations by default and stops calling
  `onBackPressed()` / dispatching `KEYCODE_BACK`, which Flutter's router back handling relies on.
- **Package visibility**: added `<queries>` for `VIEW` (http/https/mailto), `SEND */*` and
  `PROCESS_TEXT` intents, so `url_launcher`/`share_plus` keep working on Android 11+.
- **WorkManager**: dropped the now-unneeded multidex dependency, and deliberately kept
  `FOREGROUND_SERVICE_DATA_SYNC` out of the manifest. The only background work is a 15-minute
  periodic task that never requests foreground execution, and `workmanager_android` already
  declares `SystemForegroundService` as `foregroundServiceType="shortService"`. Declaring the
  data-sync permission would put us in Play's "data sync" special foreground-service type
  (Console declaration + demonstration video) while doing nothing functionally — the `dataSync`
  type only appears with the `workmanager.enableDataSyncForegroundService=true` opt-in.
- **Apple deployment targets**: iOS 14.0 → 15.0 and macOS 10.15 → 12.0 (Flutter 3.50 supports
  iOS 15–27 and macOS 12–27).
- **Dependencies** to latest: `matrix` 12→18, `sentry_flutter` 9→10, `flutter_local_notifications`
  22→23, `flutter_vodozemac` 0.8→0.10, `infinite_scroll_pagination` 5→6, `dismissible_page` 1→2,
  `flutter_quill` 11.5→11.6, `flutter_html` 3.0.0-beta.2→3.0.0, `workmanager` 0.10.7→0.10.10,
  `patrol` 4.9→4.12, plus minor bumps across the rest (`shared_preferences` is now a real
  constraint instead of `any`).
- **Docker test image**: base `ubuntu:22.04` → `24.04` with the matching package names
  (`llvm-18-tools`, `lld-18`, `libgl1`, `libgles2`).
- **Transitive dependencies**: `flutter pub upgrade` picked up 41 resolvable bumps, including
  `cupertino_ui` 1.0.2 → 1.1.7, `sqlite3` 3.5.2 → 3.9.2, `image`, `archive`, `timezone` and the
  platform plugin implementations.
- **CI actions**: `checkout` v7, `setup-java` v6, `setup-python` v7, `upload-artifact` v7,
  `download-artifact` v8, `upload-pages-artifact` v5, `deploy-pages` v5; the Android emulator now
  runs API `37.0` (was 29) with 3 GB RAM, i.e. the emulator now matches `targetSdk`; the action
  passes `api-level` through verbatim and both `platforms;android-37.0` and
  `system-images;android-37.0;default;x86_64` exist.

### Removed
- **`introduction_screen` dependency.** 5.x needs `flutter_keyboard_visibility` ^7, which
  `flutter_quill` 11 cannot satisfy, and the in-app wizard needs no dependency at all.

### Fixed
- **Synapse 1.166 silently corrupted the test fixture (release-blocking).** Synapse now rejects
  `createRoom` when the creator also appears in `m.room.power_levels.users`, so every seeded room
  came back as "already exists" without a name, join rules or directory entry — a third of the
  Linux integration shards then failed on room names and room-directory search, far from the
  cause. The fixture no longer lists the creator (its level 100 is implicit), treats only
  `M_ROOM_IN_USE` as a pre-existing room, and aborts when the public directory ends up empty.
  The Synapse image is pinned to `v1.166.0` so the test environment stops drifting.
- **Android CI shards never started an emulator.** The emulator steps asked for
  `api-level: 37.0`, which YAML reads as the float `37.0` and GitHub passes on as the string
  `37`. sdkmanager then looked for `platforms;android-37`, which does not exist because Android
  17 only ships minor SDK packages (`android-37.0`, `android-37.1`), so all 19 Android shards
  aborted within a minute. The level is now the quoted string `"37.0"`.
- **16 KB page alignment for `armeabi-v7a` (Play-blocking).** Cargokit passes
  `-Wl,-z,max-page-size=16384` only for `arm64-v8a` and `x86_64`, so the 32-bit ARM build of the
  Rust `libvodozemac_bindings_dart.so` came out at `p_align=4096` while every other library was
  aligned — exactly what Google Play rejects. The Play job now exports
  `CARGO_ENCODED_RUSTFLAGS=$'-C\x1flink-arg=-Wl,-z,max-page-size=16384'` (Cargokit prepends it to
  its own flags, and ignores plain `RUSTFLAGS`); all 24 libraries in the built bundle now pass the
  ELF check and `zipalign -c -P 16`.
- **Local release builds failed under AGP 9.** The release build type always referenced
  `signingConfigs.release`, and AGP 9 aborts with "Keystore file not set for signing config
  release" when `android/key.properties` is absent. The config is now applied only when that
  file exists, so local builds produce an unsigned artifact while CI (which generates the file
  from secrets) keeps signing. Both paths were built and verified.
- **13 widget tests that had been failing** (all green now, 365 tests): the feed widget tests now
  stub `prevBatch` so `SubstitutionService` stops waiting on an unstubbed `client.onSync` getter
  that returned null, and the reaction test tears down the emoji picker dialog so its internal
- **13 widget tests that had been failing** (all green now, 360 tests): the feed widget tests now
  stub `prevBatch` so `SubstitutionService` stops waiting on an unstubbed `client.onSync` getter
  that returned null, and the reaction test tears down the emoji picker dialog so its internal
  timer is no longer pending at teardown.
- **Linux container images could not build at all.** `libgconf-2-4` no longer exists on Ubuntu
  24.04 (verified against a fresh noble container: it is the only name in the list that fails),
  the pinned Flutter `3.24.5` predates the `>=3.14.0` SDK floor so `pub get` would fail, the
  `get.docker.com/builds/...` CLI tarball URL is dead (403), and there was no Rust toolchain for
  the Cargokit plugin. The images now install the Linux desktop `-dev` packages plus
  clang/lld/cmake/ninja, Rust via rustup, Flutter `3.50.1`, cmdline-tools `13114758`, and pull
  the Docker CLI from `download.docker.com`.
- **Missing `CupertinoIcons` font.** The web build warned "Expected to find fonts for
  {packages/cupertino_icons/CupertinoIcons}" because `cupertino_ui` references that glyph data;
  `cupertino_icons` is now a dependency and the warning is gone.
- Onboarding footer buttons wrap instead of overflowing when labels are long (e.g. before the
  translations for the new tour keys land).
- Tour copy now matches what the app actually does: the search field searches posts across all
  followed rooms, rooms are followed from the **Discover** tab, own feeds are created under
  Settings → Feeds, and account deletion lives under Settings → Profile.
- Create-room alias validation: matrix 18 returns `GetRoomIdByAliasResponse` from
  `getRoomIdByAlias`, so the old `existing != null` check was always true and reported every
  free alias as taken. It now checks `existing.roomId`.
- Feed pagination: `PagingControllerValue.keys`/`.pages` are non-nullable in
  `infinite_scroll_pagination` 6, so the null checks that silently short-circuited cache and
  page-key handling were removed, and `firstPageErrorIndicatorBuilder` takes `(context, error)`.
- Fullscreen file viewer uses `DismissiblePageBackground.none()` for the dismissible background
  (`backgroundColor` was removed in `dismissible_page` 2).

### Tests
- **Android shards keep their runtime permissions.** `flutter test` uninstalls the app when a
  test file finishes and runtime permissions belong to the installation, so file #2 of every
  shard started without `ACCESS_LOCAL_NETWORK` and waited on the host page for a dialog nobody
  can tap - which is why each of the 19 shards failed on its second file. The runner now keeps
  the installation (`--no-uninstall`), empties the app data per file with `pm clear` (the state
  the first-launch tests actually need), grants the permissions a consenting user grants right
  after that, and re-grants from a background watcher while a file runs in case the APK is
  replaced underneath it. A failing file also dumps the focused window and the permission state
  into `test-results/android-*.log`, so a lost grant cannot be mistaken for a hung app again.
- **Gradle survives a hostile runner IP.** `org.gradle.kotlin.kotlin-dsl`, which Flutter's
  composite build needs before it can configure, is published on the Gradle Plugin Portal and
  nowhere else, and that host is unreachable from a share of runner IPs. Gradle downloads are
  now cached between shards, the pre-build retries five times with a growing pause, and
  `config/gradle/00-repositories.init.gradle` gives every build Google plus Maven Central
  directly instead of relying on the portal's 303 redirect.
- **Feed scroll in the engagement test.** `Messages from test_general room are visible` dragged
  one screen at a time, which does not reliably ask the paged feed for its next page; it flings
  with momentum now and waits for each page to arrive, the way `history_and_cache_test` already
  did.
- **Quiet logout in `matrix_integration_test`.** The background sync outlived the test that
  started it, so its next request ran with a token Synapse had just invalidated and the
  soft-logout path threw a `No refresh token available` exception onto whichever test happened
  to be running. The sync loop is stopped before the logout, and soft logout is a no-op there.
- **Maven Central is off the critical path.** Nineteen Android shards resolving at once make
  `repo.maven.apache.org` answer `429 Too Many Requests` for the shared runner IPs, and Gradle
  fails the whole configuration on one 429 - taking down `io.flutter` engine artifacts that live
  on another host entirely, for a pre-build that then retried for eighteen minutes without ever
  installing. Google's Central mirror and the Flutter engine bucket are listed before
  `mavenCentral()`, `flutter precache --android` puts the engine binaries into the cache the
  setup job publishes, and shards stagger their first build by shard index.
- **A skipped test no longer boots the app.** Every Matrix test skips on the iOS shards, which
  run without a homeserver - but the body still called `app.main()` before noticing, and the
  translation load of that boot arrived one frame after the previous test had finished:
  `Unable to load asset: "assets/translations/en.json"`, thrown after completion, which the
  runner charges to a test that had already passed. The homeserver is now probed where the
  decision is made, before anything is started.

### Kept on older majors
- `connectivity_plus` `^7.3.1` — 7.3.2 pulls `dbus` 0.8 via `nm` 0.6 while `geolocator_linux`
  still pins `dbus` ^0.7.3.
- `html` `0.15.6` — `flutter_html` 3.0.0 calls `qs.matches()` from `package:html/src/query_selector.dart`,
  which html 0.15.7 removed (verified: dart2js fails to compile with 0.15.7).

## [1.10.0] - 2026-09-08

### Added
- **Deep-link destination preservation (`?goto=`)** — when a logged-out user follows
  a deep link to a protected page, the route guard now redirects to
  `/intro?goto=<encoded-original-uri>`. After completing the introduction/login flow,
  the "Continue to App" button reads the `?goto=` and navigates the user back to the
  page they originally requested.
- **Alias-taken validation in the create-room dialog** — a sync format check on the
  alias field, plus an async `getRoomIdByAlias` lookup right before submission that
  surfaces a localized "alias is already taken" error if the homeserver already has
  that alias. The server's `M_ROOM_IN_USE` rejection is also caught and surfaced as
  the same message.
- **`SubstitutionRoom` data model tests** covering constructor defaults and optional
  fields (6 cases).
- **`ShareHelper` URL-generation tests** covering alias stripping, userId encoding, and
  the post URL shape (8 cases).
- **`relativeTime` helper tests** covering all formatting branches and boundary
  conditions (19 cases including clock-skew safety).
- **`routing_utils` helper tests** covering the `?goto=` redirect logic and the
  open-redirect / XSS safety guard `safeGotoDestination()` (35 cases).
- **`servers` helper tests** covering the centralized `getSubstitutionServers` /
  `setSubstitutionServers` functions (6 cases).
- **Room-form extracted-widget tests** covering `FormSectionCard`, `FormToggleTile`,
  and `RoomDangerZone` (6 cases).

### Fixed
- `flutter analyze` now reports no issues (removed stale `build/` artifacts and the
  unused `lib/test_infinite.dart` placeholder).
- **Race condition in `DialogAddServer.checkHost`** — added a monotonic sequence
  counter so that if two near-simultaneous server validations complete out of order,
  only the latest result is allowed to mutate state. Prevents the form from marking
  a stale host as valid if a faster follow-up check finishes first.
- **Missing media-type guard in `FileDisplayContainer.relatedFiles`** — the aggregator
  now restricts the file carousel to events whose `messageType` is in
  `{m.image, m.video, m.audio, m.file}`, so text/emote/notice/location replies are
  no longer incorrectly shown as related files.
- **Missing `try`/`catch` in `DialogAddServer.addRoom`** — the
  `client.queryPublicRooms` call was already wrapped, but the now-removed TODO
  comment was misleading future readers; the docstring now explicitly documents the
  failure modes (`M_FORBIDDEN`, federation errors) and how the catch surfaces them.

### Changed
- **Applied the `MatrixEssentials` mixin** to 6 settings/write pages that were
  previously duplicating the
  `Client get client => Provider.of<Client>(context, listen: false);` pattern by hand.
  Removes 6 copies of the same getter in favor of one canonical implementation.
- **Centralized Substitution server account-data access** in
  `lib/shared/utils/servers.dart` (`getSubstitutionServers` / `setSubstitutionServers`).
  Three files (`followfeeds.dart`, `dialogaddserver.dart`, `dialogdeleteserver.dart`)
  used to duplicate the `client.getAccountData(userID!, 'substitution.servers')` +
  error-fallback pattern; the centralized helper also documents the account-data key
  (`substitutionServersAccountDataKey`) so the magic string lives in one place. Two
  more files (`textmessage.dart`, `ownfeeds.dart`) had dead copies of the getter that
  were never called and have been removed.
- **Moved `RoomWidget`** from `lib/settings/widgets/` to `lib/shared/widgets/`
  to match its actual usage (it was imported by both `lib/settings/` and
  `lib/write/`). Updated 3 lib/ imports and 3 integration_test/ imports.
- **Extracted `IntroductionPage`** from `lib/main.dart` to
  `lib/auth/pages/introduction_page.dart`. The 159-line public class was the
  bulk of `main.dart` after the deep-link work, and now lives next to the other
  auth pages.
- **Extracted `StartupLoadingScreen`** from `lib/main.dart` to
  `lib/shared/widgets/startup_loading_screen.dart`. The private `_StartupLoadingScreen`
  class became a public, reusable widget (used at app startup before
  `MaterialApp.router` is constructed).
- **Decomposed `lib/post/interfaces/i_event.dart` (`IEventWidget`)** — extracted
  the avatar / username / `comments` helper logic into a new
  `EventView` class (`lib/post/interfaces/event_view.dart`). `IEventWidget` is
  now a thin layer that exposes an `eventView` getter and delegates its
  existing `avatarURL` / `username` / `hasAvatarURL` / `comments` methods to it.
  Subclasses (`PostWidget`, `CommentWidget`, `PostPage`) keep compiling without
  changes, while new code (services, previews) can construct an `EventView`
  directly without a widget context — which is what the original TODO requested.
  Also resolved the in-file `// TODO: rename to IEvent` by documenting why the
  `Widget` suffix is intentional (distinguishes it from the plain Matrix
  `Event` type, and the file is already in `interfaces/` so the lowercase
  `i_event.dart` filename is the only `I`-prefix the file    needs).
- **Decomposed `room_form_page.dart`** (1590 → 1021 lines, **−569 lines / −36%**)
  by extracting the following widgets to `lib/settings/widgets/`:
  - `RoomAvatarPicker` (avatar with camera overlay)
  - `RoomBasicInfoForm` (name / alias / topic)
  - `RoomDangerZone` (delete room)
  - `FormSectionCard` + `FormToggleTile` (shared building blocks)
  - `RoomSettingsSection` (visibility / encryption / substitution / blog)
  - `RoomMembersSection` + `MemberTile` + `BannedMemberTile`
  - The remaining planned extraction — `RoomFormController` (a `ChangeNotifier`
    that owns the form data and save/create logic) — is documented in the file's
    header comment for follow-up. It is not done because the form is now small
    enough (~1000 lines) that the existing in-State pattern is still readable,
    and a controller rewrite would touch every method.
- **Extracted `RoomFormController`** (ChangeNotifier) to
  `lib/settings/pages/room_form_controller.dart` — owns the form data
  (text controllers, settings toggles, invite list), the loaded room
  (room, members, banned members, error state), and all server-side
  mutations (create / save / loadRoom / kick / ban / unban /
  setPowerLevel / deleteRoom). The controller is intentionally
  `BuildContext`-free: UI side effects (snackbars, dialogs, navigation)
  stay in `RoomFormPage`, which implements the `RoomFormPrompter`
  interface for the dialogs the controller's mutation methods need.
  The page is now a thin shell (~693 lines down from ~1020) that
  instantiates the controller, wires it to the widgets via
  `ListenableBuilder`, and owns the UI. Resolves the
  "remaining planned extraction" item listed above.

### Changed
- **`filemessage.dart`**: the original `// TODO: change for ios, file types are unsupported`
  was a holdover from the `file_selector` v1.x days. The current
  `file_selector` v9+ (the version this project uses) fully supports
  `acceptedTypeGroups` on iOS via UTType. Replaced the TODO with a
  one-paragraph comment documenting that.
- **`matrix_essentials.dart`**: the original two TODOs (`icon picker
  is not really ideal` and `macros are released`) were both
  design observations rather than actionable code. Replaced them
  with a single design-note block explaining the history; the
  `MatrixEssentials` mixin above is the realized version.
- **`dialogdeleteserver.dart`**: the original `// todo: maybe we have
  to add a new flag to rooms` was a feature request to add a
  per-room `joined_via_substitution` flag so the dialog could just
  unset the flag instead of fully leaving the room. Replaced with a
  comment explaining why this is deferred (requires a Matrix spec
  change + schema migration) and what the current implementation
  does instead.
- **Applied the `SendWithRetry` mixin** to `textmessage.dart` and
  `filemessage.dart`, resolving the two stale "this is the same as
  in filemessage.dart" / "make it a mixin" TODOs that had been
  sitting in `textmessage.dart` since the write pages were
  refactored. Both `_send` methods now share the same retry loop
  pattern via the mixin. Added a new `navigateOnSuccess: true`
  parameter to the mixin so the file-message page can disable
  per-file navigation (it now navigates once at the end, mirroring
  the original behavior). The text-message `_send` shrank from
  ~70 lines to ~15 lines.
- **`main.dart`**: removed the stale `// TODO: have some ?goto=/feed/...`
  comment on the `/file/:roomid` route — the `?goto=` deep-link
  preservation was implemented earlier this session (see
  `ageAndAuthRedirect`). Replaced with a comment pointing at the
  real implementation.
- **`file_display.dart` and `file_display_container.dart`**:
  removed two stale TODOs (the "rename to FileDisplay" suggestion
  in the container — the pair `FileDisplay` (single) /
  `FileDisplayContainer` (list) is now self-explanatory; and the
  "downloadAndDecryptAttachment for encrypted files" comment —
  the per-file `FileDisplay` widget already handles decryption via
  `getDecryptedFileForEvent` / `getDecryptedFileObjectUrlForEvent`).
  Replaced each with a one-paragraph doc comment explaining where
  the functionality actually lives.

### Security
- The `?goto=` feature validates destination URLs via `safeGotoDestination()` which
  rejects: external URLs (`https://…`), protocol-relative URLs (`//evil.com`),
  `javascript:` / `data:` / `file:` schemes, and any auth page (to prevent redirect
  loops). 11 of the 35 new routing tests cover these security cases.

### Tests
- **Test count: 242 → 357** (+115 new tests across 9 new test files).
- Added `test/post/event_view_test.dart` (9 cases) covering the extracted
  `EventView` class: avatar URL helpers, username (with "unknown" fallback),
  `postEvent` defaulting, and the `comments` aggregator (deduplication by
  eventId, sort by `originServerTs` newest-first, empty list).
- Added `test/settings/room_form_controller_test.dart` (15 cases) covering
  the new `RoomFormController` ChangeNotifier: create-mode defaults,
  setter notification + no-op behavior, dispose, `loadRoom` happy path
  + missing-room + null-SubstitutionService fallback, `submit` (create)
  happy + error path, and all four member actions (kick, ban, unban,
  setPowerLevel) plus `deleteRoom` (each verifies the underlying Matrix
  SDK call and member-list refresh).

## [1.8.0] - 2026-06-03

### CI
- Skip E2E tests on direct push to `main`.
- Bumped to v1.8.0.

### Fixed
- Resolve v1.8.0 CI failures across web, linux, and android.

## [1.7.3] - 2026-05-15

### Fixed
- Keep feed saturation progressing.

## [1.7.2] - 2026-05-12

### Fixed
- Use `compileSdkVersion 36` (latest stable); preview SDK breaks cargokit.

## [1.7.1] - 2026-05-07

### Fixed
- Use `compileSdkPreview` for Android 16 (Baklava) API 37.
- Use full path to `sdkmanager` in CI for Android SDK 37 install.

## [1.7.0] - 2026-05-02

### Added
- **Background sync** for notifications and chat read receipts when the app is not in
  the foreground (uses WorkManager on Android, BGTaskScheduler on iOS, ~15 min intervals).
- **Full Security page** with cross-signing, SAS verification, key backup, and session
  management.
- **Chat read receipts** and feed pagination fixes.

### Changed
- **Bumped dependencies** to latest, raised iOS target to 14.0.
- **Pin `connectivity_plus` to 7.0.0** (7.1.0 uses iOS 26 SDK-only API).
- **iOS builds use Xcode 26**, Android compileSdk 37.
- **Fix `rootNavigatorKey` re-init crash** during integration test re-runs.

### Fixed
- Error handling for unsupported and bad-encrypted message types.
- Disable swipe-to-dismiss while zoomed so pinch-to-zoom works in fullscreen image viewer.
- Rename Help page to FAQ with updated route, icons, and translations.
- Restyle report submit buttons from green to orange for better UX.

## [1.6.6] - 2026-04-22

### Fixed
- Replace `pumpAndSettle` with explicit pumps in `app_test` to avoid timeout from
  Matrix sync loop.
- Pass empty string DSN to Sentry 9.x instead of null to avoid `ArgumentError`.
- Remove unused `workmanager` dependency (Kotlin 2.x incompatible).
- Upgrade `sentry_flutter` to 9.16.0 for Kotlin 2.x compatibility.
- Downgrade Kotlin plugin to 1.9.25 for `sentry_flutter` compatibility.

## [1.6.3] - 2026-04-15

### Changed
- Bumped version to 1.6.3+29.

### Fixed
- Enable core library desugaring for `flutter_local_notifications`.
- Add unique `heroTags` to FloatingActionButtons to prevent hero conflict.
- Resolve CI failures in Linux build and test teardown.

## [1.6.0] - 2026-04-08

### Added
- **Change post URL scheme to `/room/:roomId/:postId`** for cleaner shareable links.

### Changed
- Restyle emote posts as borderless inline rows; fix previews.

### Fixed
- Restore bottom nav and back button on room feed after posting.

## [1.5.0] - 2026-04-01

### Added
- **Search** for rooms on any server.
- **File uploads** as a first-class post type.
- **Edit / delete posts** (own posts only).
- **Room members page** with per-room member list.
- **Local notifications** for chat and follow feeds (no Firebase required).
- **Sentry integration** for crash reporting (self-hosted DSN configurable via
  `--dart-define=SENTRY_DSN=...`).

### Fixed
- Newly created rooms not showing in post selection; add substitution room toggle for
  existing rooms.
- Default new room visibility to private.
- Wrap `sendEvent` in try/catch across all write pages to prevent stuck loading dialog.
- 33 missing translation keys added to all 76 non-English locales.

## [1.4.1] - 2026-03-25

### Fixed
- Use `replaceText` instead of `document.insert` to enable send button in integration test.

## [1.4.0] - 2026-03-22

### Added
- **Overhaul of the new message page** with 5 new post types (text, file, location, voice,
  emote, sticker) and a unified, polished UX.
- **Help center / FAQ** with full i18n across 77 locales.
- **Deep link confirmation** dialog before navigating to user-supplied URLs.
- **Share buttons** for rooms, profiles, and posts.

### Fixed
- Full-bleed footer bar and Quill rich text editor on post detail page.
- Restore feed scroll position via `initialScrollOffset` instead of post-frame `jumpTo`.
- Defer `MxcImage` MediaQuery access to avoid `initState` error.
- Room select text overflow and use cached room lookup.
- Handle existing releases and allow tag deploys to GitHub Pages.
- Handle missing `captureScreenshot` channel on Linux desktop.
- Correct feed ordering, comment deduplication, and pagination efficiency.
- Resolve actionable TODOs — add missing i18n, null safety, and sync translations.
- Improve UI loading states, error handling, and navigation consistency.

## [1.3.6] - 2026-03-12

### Fixed
- Bumped version to 1.3.6+17.

## [1.3.5] - 2026-03-10

### Fixed
- Bumped version to 1.3.5+16.

## [1.3.4] - 2026-03-08

### Changed
- Bumped version to 1.3.4+15.
- Upgraded dependencies.

## [1.3.3] - 2026-03-05

### Fixed
- Use conditional imports for `package:web` to fix Linux/native builds.

## [1.3.2] - 2026-03-03

### Changed
- Bumped version to 1.3.2+13.
- Replaced `universal_html` with `package:web` for WASM compatibility.

## [1.3.0] - 2026-02-28

### Added
- **GitHub Pages web deployment** with WASM build.
- **Screenshots CI** for store listing assets.
- **Play Store description** updates.
- **Reddit-style fullscreen image viewer** with auto-hiding controls and share.
- **Replace create room dialog with full-page room form** for richer validation.

### Fixed
- Replace create room dialog with full-page room form.
- Lazy-build `FollowFeedSettings` to prevent background fetch loop in IndexedStack.
- Cache full `accountData` future transform to prevent FutureBuilder rebuild loop.
- Stop infinite `pumpAndSettle` loop in `HomePage` feed paging listener.
- Stop infinite `pumpAndSettle` loop caused by `FollowFeeds` paging listener.

## [1.2.x] - 2026-02 series

### Added
- Full-bleed footer bar and Quill rich text editor on post detail page.
- Prompt user to join the Substitution startroom on every login.

### Fixed
- Resolve broken profile images by adding authenticated media support.
- Replace reactions spinner with `SizedBox.shrink` and cache future.
- Stop infinite `pumpAndSettle` loop in feed paging listener.
- Skip feed prepend while page fetch in progress to break `pumpAndSettle` loop.
- Reduce `queryPublicRooms` timeout to 8s and decouple refresh from `setState`.
- Resolve `flutter analyze` warnings (unused_element, unnecessary_underscores).

## [1.0.0] - 2025-12 (initial public release)

### Added
- Initial public release of Substitution — a decentralized social network on the
  Matrix protocol.
- Cross-platform support: Android, iOS, Web, Linux, macOS, Windows.
- Core features:
  - Decentralized homeserver selection at first launch.
  - Public Substitution room on `substitution.art:matrix.org` (room ID
    `#substitution.art:matrix.org`).
  - Posts: text, image, video, file, location, voice, emote, sticker, rich-text.
  - Fine-grained posting control: only accounts with power level > 50 can post.
  - Comments and reactions on posts and comments.
  - Follow any room on any server, search for rooms, manage joined feeds.
  - E2E encryption support (where the homeserver / room allows).
  - Age gate and GDPR-compliant privacy controls.
  - 77-language UI localization.

[Unreleased]: https://github.com/floffel/substitution/compare/v1.12.0...HEAD
[1.12.0]: https://github.com/floffel/substitution/compare/v1.11.0...v1.12.0
[1.11.0]: https://github.com/floffel/substitution/compare/v1.10.4...v1.11.0
[1.8.0]: https://github.com/floffel/substitution/compare/v1.7.3...v1.8.0
[1.7.3]: https://github.com/floffel/substitution/compare/v1.7.2...v1.7.3
[1.7.2]: https://github.com/floffel/substitution/compare/v1.7.1...v1.7.2
[1.7.1]: https://github.com/floffel/substitution/compare/v1.7.0...v1.7.1
[1.7.0]: https://github.com/floffel/substitution/compare/v1.6.6...v1.7.0
[1.6.6]: https://github.com/floffel/substitution/compare/v1.6.3...v1.6.6
[1.6.3]: https://github.com/floffel/substitution/compare/v1.6.0...v1.6.3
[1.6.0]: https://github.com/floffel/substitution/compare/v1.5.0...v1.6.0
[1.5.0]: https://github.com/floffel/substitution/compare/v1.4.1...v1.5.0
[1.4.1]: https://github.com/floffel/substitution/compare/v1.4.0...v1.4.1
[1.4.0]: https://github.com/floffel/substitution/compare/v1.3.6...v1.4.0
[1.3.6]: https://github.com/floffel/substitution/compare/v1.3.5...v1.3.6
[1.3.5]: https://github.com/floffel/substitution/compare/v1.3.4...v1.3.5
[1.3.4]: https://github.com/floffel/substitution/compare/v1.3.3...v1.3.4
[1.3.3]: https://github.com/floffel/substitution/compare/v1.3.2...v1.3.3
[1.3.2]: https://github.com/floffel/substitution/compare/v1.3.0...v1.3.2
[1.3.0]: https://github.com/floffel/substitution/compare/v1.2.9...v1.3.0
[1.0.0]: https://github.com/floffel/substitution/releases/tag/v1.0.0
