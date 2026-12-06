import '/auth/auth.dart';
import '/auth/auth_state.dart';
import '/auth/oidc_login.dart';
import '/auth/pages/introduction_page.dart';
import '/feed/feed.dart';
import '/post/post.dart';
import '/post/pages/edit_post_page.dart';
import '/profile/pages/room_members_page.dart';
import '/settings/pages/followfeeds.dart';
import '/settings/pages/ownfeeds.dart';
import '/settings/pages/security_page.dart';
import '/settings/pages/profile.dart';
import '/write/pages/textmessage.dart';
import '/write/pages/filemessage.dart';
import '/write/pages/roomselect.dart';
import '/write/pages/locationmessage.dart';
import '/write/pages/voicemessage.dart';
import '/write/pages/pollmessage.dart';
import '/write/pages/emotemessage.dart';
import '/write/pages/stickermessage.dart';
import '/settings/pages/room_form_page.dart';
import '/settings/pages/legal.dart';
import '/faq/pages/help_page.dart';
import '/shared/widgets/deep_link_confirmation_dialog.dart';
import '/shared/widgets/verification_dialog.dart';
import '/shared/pages/scaffold_with_navigation.dart';
import '/shared/pages/age_gate.dart';
import '/profile/pages/user_profile.dart';
import '/chat/pages/chat_page.dart';
import '/feed/services/feed_state_cache.dart';
import '/shared/services/matrix_server_capabilities.dart';
import '/shared/services/theme_service.dart';
import '/shared/services/connectivity_service.dart';
import '/shared/services/loading_service.dart';
import '/shared/services/crypto_backend.dart';
import '/shared/services/secure_storage_backend.dart';
import '/shared/services/substitution_service.dart';
import '/shared/theme/app_theme.dart';

import '/shared/constants.dart';
import '/shared/widgets/startroom_dialog.dart';
import '/shared/utils/share_helper.dart';
import '/shared/utils/routing_utils.dart';
import '/shared/services/notification_service.dart';
import '/shared/services/background_sync_service.dart';
import '/shared/services/unified_push_service.dart';
import '/shared/services/apns_push_service.dart';
import '/shared/widgets/startup_loading_screen.dart';
import '/shared/platform/web_helpers.dart';

import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';
import 'package:matrix/encryption.dart';
import 'package:path_provider/path_provider.dart'; // init matrix
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_vodozemac/flutter_vodozemac.dart' as flutter_vodozemac;
import 'package:provider/provider.dart'; // provide the client across widgets/pages/routes
import 'package:go_router/go_router.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter_quill/flutter_quill.dart'
    show FlutterQuillLocalizations;
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'dart:async';
import 'package:app_links/app_links.dart';
// import 'package:logging/logging.dart' as l; // see @logging

// Global client reference for test teardown use only
Client? globalMatrixClient;

// Global SubstitutionService reference for test access only
SubstitutionService? globalSubstitutionService;

// Global database reference for test teardown use only
Database? globalDatabase;

// Global navigator key for showing dialogs from non-widget contexts
// Not `late final` so integration tests can re-invoke main() without crashing.
GlobalKey<NavigatorState> rootNavigatorKey = GlobalKey<NavigatorState>(
  debugLabel: "rootNav",
);

/// Route guard used by all protected routes.
///
/// Redirects to `/age-gate` if the user hasn't confirmed their age, or to
/// `/intro` (with `?goto=<original-uri>`) if they are not logged in. The
/// `goto` parameter lets the introduction / login flow return the user to
/// the page they originally requested (e.g. a deep link to a room feed).
/// Returns `null` to allow navigation.
String? ageAndAuthRedirect(BuildContext context, GoRouterState state) {
  if (!AgeGatePage.confirmed) return '/age-gate';
  final client = globalMatrixClient;
  if (client == null || !client.isLogged()) {
    return preserveDestinationInIntroRedirect(state.uri) ?? '/intro';
  }
  return null;
}

Future<void> performSsoLoginFromUri(Client client, Uri uri) async {
  final token = uri.queryParameters['loginToken'];
  final homeserverStr = uri.queryParameters['homeserver'];

  debugPrint(
    "[SSO] callback token=${token != null ? 'YES' : 'NO'}, hs=$homeserverStr",
  );

  if (token == null) {
    throw Exception('No login token received');
  }

  if (homeserverStr != null) {
    client.homeserver = Uri.parse(homeserverStr);
    debugPrint('[SSO] Configured homeserver to: $homeserverStr');
  } else if (client.homeserver == null) {
    debugPrint('[SSO] Warning: No homeserver configured for token login');
  }

  debugPrint('[SSO] Attempting token login...');
  await client
      .login(LoginType.mLoginToken, token: token)
      .timeout(
        const Duration(seconds: 15),
        onTimeout:
            () => throw TimeoutException('Login timed out after 15 seconds'),
      );
  debugPrint('[SSO] Login successful');
}

/// The sign-in a callback URI asks for.
///
/// Two round trips land on the same route: an SSO redirect comes back with a
/// `loginToken`, an OIDC one with a `code` and the `state` it has to be
/// checked against. They share the route because the OS and the browser both
/// hand the URL to whatever owns `/login-callback`.
Future<void> performLoginFromUri(Client client, Uri uri) {
  // Which of the two the URI is decides everything about what happens next,
  // and on web the console is the only place any of it can be read. The
  // values stay out of the log, as they do in the SSO marker: a code is a
  // credential while it is still fresh.
  if (!OidcLogin.handles(uri)) return performSsoLoginFromUri(client, uri);
  final query = uri.queryParameters;
  debugPrint(
    '[OIDC] callback code=${query['code'] != null ? 'YES' : 'NO'}, '
    'error=${query['error'] ?? 'none'}',
  );
  return OidcLogin(client).finish(uri);
}

void main() async {
  // Check if we are running in an integration test environment
  AppConstants.isIntegrationTest = const bool.fromEnvironment(
    'INTEGRATION_TEST',
    defaultValue: false,
  );

  // Disable runtime font fetching in integration tests to avoid network
  // failures (HandshakeException) in CI environments where Google Fonts
  // servers may be unreachable. Flutter falls back to the default platform font.
  if (AppConstants.isIntegrationTest) {
    GoogleFonts.config.allowRuntimeFetching = false;
  }

  // Dispose previous client and database if any (for test isolation)
  if (globalMatrixClient != null || globalDatabase != null) {
    try {
      debugPrint("Main: Disposing lingering resources...");
      final oldClient = globalMatrixClient;
      final oldDatabase = globalDatabase;
      globalMatrixClient = null;
      globalSubstitutionService = null;
      globalDatabase = null;

      // Dispose client resources with proper error handling
      if (oldClient != null) {
        try {
          oldClient.abortSync();
          await oldClient.dispose();
        } catch (e) {
          debugPrint("Error disposing Matrix client: $e");
        }
      }

      // Close database with proper error handling
      if (oldDatabase != null) {
        try {
          await oldDatabase.close();
        } catch (e) {
          debugPrint("Error closing database: $e");
        }
      }

      // Extended delay for iOS to fully release file locks and memory
      await Future.delayed(const Duration(milliseconds: 1000));
      debugPrint("Main: Lingering resources disposed.");
    } catch (e) {
      debugPrint("Error disposing previous resources at main start: $e");
    }
  }

  // Must be first — plugins like SharedPreferences and url_strategy need it.
  try {
    WidgetsFlutterBinding.ensureInitialized();
  } catch (e) {
    debugPrint("Binding already initialized: $e");
  }

  // Initialize FFI for Linux desktop support
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.linux) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }

  // usePathUrlStrategy() can only be called once per browser session.
  // Guard against the assertion error when multiple integration tests
  // each call app.main() (e.g., discovery_flow_test.dart on Web).
  try {
    usePathUrlStrategy();
  } catch (_) {
    // Already set — safe to ignore in tests.
  }

  // Show a branded loading screen immediately while heavy init runs.
  runApp(const StartupLoadingScreen());

  /*
  // @logging This is to debug GoRouter, wich will not output anything without it
  l.Logger.root.level = l.Level.ALL; // defaults to Level.INFO
  l.Logger.root.onRecord.listen((record) {
    debugPrint('${record.level.name}: ${record.time}: ${record.message}');
  }); // */

  rootNavigatorKey = GlobalKey<NavigatorState>(debugLabel: "rootNav");

  // Keep testRedirect as a convenience alias used by all protected routes.
  String? testRedirect(BuildContext context, GoRouterState state) =>
      ageAndAuthRedirect(context, state);

  // Load the persisted age-gate acceptance before building the router,
  // so the synchronous redirect function has the cached value available.
  await AgeGatePage.initConfirmed();

  GoRouter router = GoRouter(
    debugLogDiagnostics: kDebugMode,
    navigatorKey: rootNavigatorKey,
    // Web arrives here with the deep link already in the address bar — an SSO callback
    // returns to /login-callback?loginToken=… before the first frame is ever drawn. A
    // statically hosted build reports an empty default route name, so pinning '/' here used
    // to discard that URL and land on the feed instead. Native keeps '/'.
    initialLocation: getInitialLocation(),
    routes: [
      GoRoute(path: '/age-gate', builder: (_, _) => const AgeGatePage()),
      GoRoute(
        path: '/',
        redirect: testRedirect,
        builder: (_, _) => const Feed(),
        //parentNavigatorKey: rootNavigatorKey,
        pageBuilder: (_, _) {
          // needed b.c. /feed:roomId has the same widget
          return CustomTransitionPage<void>(
            key: const ValueKey('feedPage'),
            child: const Feed(),
            transitionsBuilder: (_, _, _, child) => child,
          );
        },
      ),
      GoRoute(
        redirect: testRedirect,
        path: '/write/select/room', // write/select/room
        builder:
            (_, _) => ScaffoldWithNavigation(child: const RoomSelectPage()),
      ),
      GoRoute(
        path: '/intro',
        builder: (context, state) {
          // The `?goto=` parameter carries the user's original deep-link
          // destination so we can return them there after they complete
          // the introduction / login flow. The page validates it via
          // [safeGotoDestination] before navigating.
          final rawGoto = state.uri.queryParameters['goto'];
          final goto = safeGotoDestination(rawGoto);
          return ScaffoldWithNavigation(
            showNavigation: false,
            child: IntroductionPage(goto: goto),
          );
        },
      ),
      GoRoute(
        redirect: testRedirect,
        path: '/feed/:roomId',
        builder:
            (context, state) => Feed(
              roomId:
                  state.pathParameters['roomId']!.startsWith("!")
                      ? state.pathParameters['roomId']!
                      : "#${state.pathParameters['roomId']!}",
            ),
      ),
      GoRoute(
        redirect: testRedirect,
        path: '/room/:roomId/:postId',
        builder: (context, state) {
          final eventId = state.pathParameters['postId']!;
          final roomId = state.pathParameters['roomId']!;
          return ScaffoldWithNavigation(
            disableBodyPadding: true,
            extraActions: [
              Builder(
                builder:
                    (ctx) => IconButton(
                      onPressed:
                          () => ShareHelper.sharePost(ctx, eventId, roomId),
                      icon: const Icon(Icons.share_outlined),
                    ),
              ),
            ],
            child: Post(eventId: eventId, roomId: roomId),
          );
        },
      ),

      GoRoute(
        redirect: testRedirect,
        path: '/profile/:userId',
        builder: (context, state) {
          final userId = state.pathParameters['userId']!;
          return ScaffoldWithNavigation(
            child: UserProfilePage(userId: Uri.decodeComponent(userId)),
          );
        },
      ),
      GoRoute(
        redirect: testRedirect,
        path: '/chat/:roomId',
        builder: (context, state) {
          final roomId = Uri.decodeComponent(state.pathParameters['roomId']!);
          return ChatPage(roomId: roomId);
        },
      ),
      GoRoute(
        redirect: testRedirect,
        path: '/room/:roomId/members',
        builder: (context, state) {
          final roomId = Uri.decodeComponent(state.pathParameters['roomId']!);
          return ScaffoldWithNavigation(child: RoomMembersPage(roomId: roomId));
        },
      ),
      GoRoute(
        redirect: testRedirect,
        path: '/write/:roomid',
        builder: (contxt, state) {
          final String? eventId = state.uri.queryParameters['event'];
          final String roomId = state.pathParameters['roomid']!;
          return ScaffoldWithNavigation(
            child: TextMessageWrite(eventId: eventId, roomId: roomId),
          );
        },
      ),
      GoRoute(
        // Deep-link ?goto= preservation is implemented in
        // `ageAndAuthRedirect` at the top of this file. When a
        // logged-out user hits a protected page (e.g. /feed/:id from
        // a share link) they're bounced to /intro?goto=<original>,
        // then routed to the original destination after they
        // complete the intro/login flow.
        redirect: testRedirect,
        path: '/file/:roomid',
        builder: (contxt, state) {
          final String? eventId = state.uri.queryParameters['event'];
          final String roomId = state.pathParameters['roomid']!;
          return ScaffoldWithNavigation(
            child: FileMessageWrite(eventId: eventId, roomId: roomId),
          );
        },
      ),
      GoRoute(
        redirect: testRedirect,
        path: '/document/:roomid',
        builder: (contxt, state) {
          final String? eventId = state.uri.queryParameters['event'];
          final String roomId = state.pathParameters['roomid']!;
          // Document posts reuse the file message page (same UI, different default type group selection)
          return ScaffoldWithNavigation(
            child: FileMessageWrite(eventId: eventId, roomId: roomId),
          );
        },
      ),
      GoRoute(
        redirect: testRedirect,
        path: '/location/:roomid',
        builder: (contxt, state) {
          final String? eventId = state.uri.queryParameters['event'];
          final String roomId = state.pathParameters['roomid']!;
          return ScaffoldWithNavigation(
            child: LocationMessageWrite(eventId: eventId, roomId: roomId),
          );
        },
      ),
      GoRoute(
        redirect: testRedirect,
        path: '/voice/:roomid',
        builder: (contxt, state) {
          final String? eventId = state.uri.queryParameters['event'];
          final String roomId = state.pathParameters['roomid']!;
          return ScaffoldWithNavigation(
            child: VoiceMessageWrite(eventId: eventId, roomId: roomId),
          );
        },
      ),
      GoRoute(
        redirect: testRedirect,
        path: '/poll/:roomid',
        builder: (contxt, state) {
          final String roomId = state.pathParameters['roomid']!;
          return ScaffoldWithNavigation(
            child: PollMessageWrite(roomId: roomId),
          );
        },
      ),
      GoRoute(
        redirect: testRedirect,
        path: '/emote/:roomid',
        builder: (contxt, state) {
          final String? eventId = state.uri.queryParameters['event'];
          final String roomId = state.pathParameters['roomid']!;
          return ScaffoldWithNavigation(
            child: EmoteMessageWrite(eventId: eventId, roomId: roomId),
          );
        },
      ),
      GoRoute(
        redirect: testRedirect,
        path: '/sticker/:roomid',
        builder: (contxt, state) {
          final String? eventId = state.uri.queryParameters['event'];
          final String roomId = state.pathParameters['roomid']!;
          return ScaffoldWithNavigation(
            child: StickerMessageWrite(eventId: eventId, roomId: roomId),
          );
        },
      ),
      GoRoute(
        redirect: testRedirect,
        path: '/edit/:roomId/:eventId',
        builder: (context, state) {
          final roomId = state.pathParameters['roomId']!;
          final eventId = state.pathParameters['eventId']!;
          return ScaffoldWithNavigation(
            child: EditPostPage(roomId: roomId, eventId: eventId),
          );
        },
      ),
      // Legacy permissions route — kept for backwards compatibility.
      // Redirects to the new unified room edit page.
      GoRoute(
        redirect: (context, state) {
          if (ageAndAuthRedirect(context, state) != null) {
            return ageAndAuthRedirect(context, state);
          }
          final roomId = state.pathParameters['roomId']!;
          return '/settings/room/$roomId/edit';
        },
        path: '/settings/room/:roomId/permissions',
        builder: (context, state) => const SizedBox.shrink(),
      ),
      GoRoute(
        redirect: testRedirect,
        path: '/settings/room/create',
        builder: (context, state) => const RoomFormPage(),
      ),
      GoRoute(
        redirect: testRedirect,
        path: '/settings/room/:roomId/edit',
        builder: (context, state) {
          final roomId = state.pathParameters['roomId']!;
          return RoomFormPage(roomId: roomId);
        },
      ),
      GoRoute(
        redirect: testRedirect,
        path: '/settings/feed',
        builder:
            (context, state) =>
                ScaffoldWithNavigation(child: const FollowFeedSettings()),
      ),
      GoRoute(
        redirect: testRedirect,
        path: '/settings/ownfeeds',
        builder:
            (context, state) =>
                ScaffoldWithNavigation(child: const OwnFeedSettings()),
      ),
      GoRoute(
        redirect: testRedirect,
        path: '/settings/security',
        builder:
            (context, state) =>
                ScaffoldWithNavigation(child: const SecurityPage()),
      ),
      GoRoute(
        path: '/settings/legal',
        builder:
            (context, state) =>
                const ScaffoldWithNavigation(child: LegalPage()),
      ),
      GoRoute(
        path: '/faq',
        builder:
            (context, state) => const ScaffoldWithNavigation(child: HelpPage()),
      ),
      GoRoute(
        redirect: testRedirect,
        path: '/settings/profile',
        builder:
            (context, state) =>
                ScaffoldWithNavigation(child: const ProfilePage()),
      ),
      GoRoute(
        path: '/auth/host',
        builder:
            (context, state) => const ScaffoldWithNavigation(
              showNavigation: false,
              child: AuthFlow(authPageRoute: 'host'),
            ),
      ),
      GoRoute(
        path: '/auth/login',
        builder:
            (context, state) => const ScaffoldWithNavigation(
              showNavigation: false,
              child: AuthFlow(authPageRoute: 'login'),
            ),
      ),
      GoRoute(
        path: '/login-callback',
        builder: (context, state) {
          final client = Provider.of<Client>(context, listen: false);
          return Scaffold(
            body: FutureBuilder<void>(
              future: performLoginFromUri(client, state.uri),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.done) {
                  final theme = Theme.of(context);
                  final colorScheme = theme.colorScheme;

                  if (snapshot.hasError) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(32),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(20),
                              decoration: BoxDecoration(
                                color: colorScheme.errorContainer.withValues(
                                  alpha: 0.3,
                                ),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                Icons.error_outline_rounded,
                                color: colorScheme.error,
                                size: 48,
                              ),
                            ),
                            const SizedBox(height: 24),
                            Text(
                              "Login Failed",
                              style: theme.textTheme.headlineSmall,
                            ),
                            const SizedBox(height: 8),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                              ),
                              child: Text(
                                snapshot.error.toString(),
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            const SizedBox(height: 32),
                            FilledButton.icon(
                              onPressed: () => context.go('/auth/login'),
                              icon: const Icon(Icons.arrow_back_rounded),
                              label: const Text("Back to Login"),
                            ),
                          ],
                        ),
                      ),
                    );
                  }
                  // Success
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(20),
                            decoration: BoxDecoration(
                              color: colorScheme.primaryContainer.withValues(
                                alpha: 0.4,
                              ),
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              Icons.check_circle_rounded,
                              color: colorScheme.primary,
                              size: 64,
                            ),
                          ),
                          const SizedBox(height: 24),
                          Text(
                            "Login Successful!",
                            style: theme.textTheme.headlineSmall,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            "You can now proceed to the app.",
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 32),
                          FilledButton.icon(
                            onPressed: () async {
                              debugPrint("User clicked Continue button.");
                              if (context.mounted) {
                                await showStartroomDialog(context, client);
                              }
                              if (context.mounted) {
                                context.go('/');
                              }
                            },
                            icon: const Icon(Icons.arrow_forward_rounded),
                            label: const Text("Continue to App"),
                          ),
                        ],
                      ),
                    ),
                  );
                }
                return Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const CircularProgressIndicator(),
                      const SizedBox(height: 20),
                      Text(
                        "Logging in...",
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          );
        },
      ),
    ],
  );

  // await Hive.initFlutter();

  // The matrix SDK only builds its Encryption object while vodozemac reports itself as
  // initialized, so the crypto backend has to be loaded before Client.init() below —
  // otherwise every room the user joins looks permanently undecryptable.
  await CryptoBackend.ensureReady();

  // Initialize the Matrix SDK database
  late final MatrixSdkDatabase matrixDatabase;

  if (!kIsWeb) {
    // Get the application documents directory
    final appDocDir = await getApplicationDocumentsDirectory();
    final dbPath = '${appDocDir.path}/matrix_database.db';

    // Open the SQLite database
    final database = await openDatabase(
      dbPath,
      version: 1,
      onCreate: (db, version) {
        // Create the database tables
        return db.execute('''
          CREATE TABLE clients (
            id TEXT PRIMARY KEY,
            homeserver_url TEXT,
            token TEXT,
            user_id TEXT
          )
        ''');
      },
    );
    globalDatabase = database;

    // Startup markers: a desktop Linux shard dies during startup now and then,
    // with nothing on stdout to say where. These phases are the candidates.
    debugPrint('[BOOT] opening the database');
    matrixDatabase = await MatrixSdkDatabase.init(
      "Substitution",
      database: database,
      // Access token, SSSS cache and Olm account also land in the keystore, so a
      // wiped or corrupt database does not cost the session or the device's
      // crypto identity. Best effort: see SecureStorageBackend.
      secureStorage: SecureStorageBackend.forDatabase(),
    );
  } else {
    // Web support: use default (IndexedDB)
    debugPrint('[BOOT] opening the database');
    matrixDatabase = await MatrixSdkDatabase.init("Substitution");
  }
  debugPrint('[BOOT] database ready');

  final client = Client(
    "Substitution",
    database: matrixDatabase,
    verificationMethods: {
      KeyVerificationMethod.emoji,
      KeyVerificationMethod.numbers,
    },
    // MSC3814: the homeserver keeps a device account for this session, so
    // to-device traffic — room keys above all — is waiting here when the app
    // next wakes up instead of being lost while it slept. The SDK runs the setup
    // at the end of crypto bootstrap, which is both place this app unlocks SSSS
    // (cross-signing setup and recovery-key restore), so there is nothing to
    // call from here. Needs cross-signing, and needs 18.0.1 or newer, which
    // stopped dropping the dehydrated device when the master key was still
    // unverified.
    enableDehydratedDevices: true,
    nativeImplementations:
        kIsWeb
            ? NativeImplementations.dummy
            : NativeImplementationsIsolate(
              compute,
              // Every isolate loads the native library for itself, so this stays even though
              // the main isolate is already initialized by CryptoBackend.ensureReady().
              vodozemacInit: flutter_vodozemac.init,
            ),
    supportedLoginTypes: {
      AuthenticationTypes.password,
      AuthenticationTypes.sso,
    },
  );
  globalMatrixClient = client;

  await EasyLocalization.ensureInitialized();
  debugPrint('[BOOT] initializing the client');
  await client.init();
  debugPrint('[BOOT] client initialized');

  // Initialize local push notifications (no Firebase required).
  // Skip in integration tests to avoid notification permission prompts.
  if (!AppConstants.isIntegrationTest && !kIsWeb) {
    unawaited(NotificationService.instance.init(client));
    // Register periodic background sync for notifications when the app is
    // not in the foreground (uses WorkManager on Android and BGTaskScheduler
    // on iOS with ~15 minute intervals).
    unawaited(BackgroundSyncService.register());
    // Push that does not go through Google, when the user has picked a
    // distributor. The periodic sync above stays either way: it is the fallback
    // for a device with no distributor, and the safety net when a gateway drops
    // a wake-up call.
    unawaited(UnifiedPushService.start(client));
    // The iOS equivalent, which cannot go through a distributor: Apple only
    // delivers to an app it signed. No gateway configured means it stays quiet
    // and the periodic sync above is what notifies.
    unawaited(ApnsPushService.start(client));
  }

  // Listen for deep links while the app is already running (e.g. SSO callback
  // returning from Safari). Placed here so both `client` and `router` are ready.
  if (!kIsWeb) {
    final appLinks = AppLinks();
    appLinks.uriLinkStream.listen((uri) async {
      debugPrint("[app_links] incoming URI: $uri");

      // A custom-scheme callback arrives in one of two shapes: SSO comes back
      // on substitution://login-callback, where Dart parses "login-callback"
      // as the HOST rather than the path, and OIDC on the reverse-DNS scheme
      // art.substitution.app:/login-callback, where it is the path. Both
      // resolve to the same route below.
      final host = uri.host;
      final path = uri.path;
      final routePath =
          host.isNotEmpty
              ? '/$host$path'
              : (path.startsWith('/') ? path : '/$path');

      debugPrint("[app_links] route path: $routePath");

      // Handle SSO callback directly here — we have the client instance and
      // avoid any BuildContext/Provider dependency inside the route builder.
      if (routePath == '/login-callback') {
        try {
          await performLoginFromUri(client, uri);
          final navContext = rootNavigatorKey.currentContext;
          if (navContext != null && navContext.mounted) {
            await showStartroomDialog(navContext, client);
          }
          router.go('/');
        } catch (e, stack) {
          debugPrint("[SSO] Login ERROR: $e\n$stack");
          router.go('/auth/login');
        }
        return;
      }

      // For any other deep links, show a confirmation dialog before navigating.
      final location = uri.hasQuery ? '$routePath?${uri.query}' : routePath;
      final navContext = rootNavigatorKey.currentContext;
      if (navContext == null || !navContext.mounted) {
        router.go(location);
        return;
      }

      // Determine the deep link type and identifier for the dialog.
      DeepLinkType linkType = DeepLinkType.generic;
      String? identifier = routePath;

      if (routePath.startsWith('/feed/')) {
        linkType = DeepLinkType.room;
        final roomPart = routePath.substring('/feed/'.length);
        identifier = roomPart.startsWith('!') ? roomPart : '#$roomPart';
      } else if (routePath.startsWith('/profile/')) {
        linkType = DeepLinkType.user;
        identifier = Uri.decodeComponent(
          routePath.substring('/profile/'.length),
        );
      } else if (routePath.startsWith('/room/')) {
        linkType = DeepLinkType.post;
        identifier = null;
      }

      // Check if user is logged in for protected routes.
      if (!client.isLogged() && linkType != DeepLinkType.generic) {
        final wantsLogin = await showDeepLinkLoginRequired(navContext);
        if (wantsLogin && navContext.mounted) {
          router.go('/auth/host');
        }
        return;
      }

      final confirmed = await showDeepLinkConfirmation(
        navContext,
        type: linkType,
        identifier: identifier,
      );

      if (confirmed) {
        router.go(location);
      }
    });
  }

  // Crash reporting must never gate startup.
  //
  // Two failure modes were paid for in the same place. Handing `runApp` to Sentry's
  // `appRunner:` ran the widget tree in Sentry's zone while the binding lives in the root one
  // (the "Zone mismatch" error). Worse, awaiting `SentryFlutter.init` blocked forever in the
  // release web build with an empty DSN, so nothing was ever mounted: the Pages deployment sat
  // on the startup screen with no route, no SSO callback and no console output.
  //
  // So: nothing to report to when no DSN is configured, and where one is, init runs beside the
  // UI rather than in front of it.
  const sentryDsn = String.fromEnvironment(
    'SENTRY_DSN', // or via --dart-define=SENTRY_DSN=...
    defaultValue: '',
  );
  if (!AppConstants.isIntegrationTest && sentryDsn.isNotEmpty) {
    unawaited(
      SentryFlutter.init((options) {
        options.dsn = sentryDsn;
        options.tracesSampleRate = 0.1;
        // options.profilesSampleRate = 0.1; // experimental, enable when stable
        options.sendDefaultPii = false; // do not send user identifiers
      }).catchError((Object error, StackTrace stackTrace) {
        debugPrint(
          '[boot] Sentry init failed; continuing without crash reporting: $error',
        );
      }),
    );
  }

  runApp(
    EasyLocalization(
      // Integration tests stay on English so assertions match the source strings.
      supportedLocales: AppConstants.isIntegrationTest
          ? const [Locale('en', 'US')]
          : const [
            Locale('en', 'US'),
            Locale('de', 'DE'),
            Locale('fr', 'FR'),
            Locale('af'),
            Locale('am'),
            Locale('ar'),
            Locale('az', 'AZ'),
            Locale('be'),
            Locale('bg'),
            Locale('bn', 'BD'),
            Locale('ca'),
            Locale('cs', 'CZ'),
            Locale('da', 'DK'),
            Locale('el', 'GR'),
            Locale('en', 'AU'),
            Locale('en', 'GB'),
            Locale('en', 'IN'),
            Locale('es', '419'),
            Locale('es', 'ES'),
            Locale('et'),
            Locale('eu', 'ES'),
            Locale('fa'),
            Locale('fi', 'FI'),
            Locale('fil'),
            Locale('fr', 'CA'),
            Locale('gl', 'ES'),
            Locale('gu'),
            Locale('he', 'IL'),
            Locale('hi', 'IN'),
            Locale('hr'),
            Locale('hu', 'HU'),
            Locale('hy', 'AM'),
            Locale('id'),
            Locale('is', 'IS'),
            Locale('it', 'IT'),
            Locale('ja', 'JP'),
            Locale('ka', 'GE'),
            Locale('kk'),
            Locale('km', 'KH'),
            Locale('kn', 'IN'),
            Locale('ko', 'KR'),
            Locale('ky', 'KG'),
            Locale('lo', 'LA'),
            Locale('lt'),
            Locale('lv'),
            Locale('ml', 'IN'),
            Locale('mn', 'MN'),
            Locale('mr', 'IN'),
            Locale('ms'),
            Locale('my', 'MM'),
            Locale('ne', 'NP'),
            Locale('nl', 'NL'),
            Locale('no', 'NO'),
            Locale('pa'),
            Locale('pl', 'PL'),
            Locale('pt', 'BR'),
            Locale('pt', 'PT'),
            Locale('rm'),
            Locale('ro'),
            Locale('ru', 'RU'),
            Locale('si', 'LK'),
            Locale('sk'),
            Locale('sl'),
            Locale('sr'),
            Locale('sv', 'SE'),
            Locale('sw'),
            Locale('ta', 'IN'),
            Locale('te', 'IN'),
            Locale('th'),
            Locale('tr', 'TR'),
            Locale('uk'),
            Locale('ur'),
            Locale('vi'),
            Locale('zh', 'CN'),
            Locale('zh', 'HK'),
            Locale('zh', 'TW'),
            Locale('zu'),
          ],
      path: 'assets/translations',
      fallbackLocale: const Locale('en', 'US'),
      // Render English instead of a raw dot-path for keys that the
      // 70+ community translations have not caught up with yet.
      useFallbackTranslations: true,
      child: SubstitutionApp(client: client, router: router),
    ),
  );
}

class SubstitutionApp extends StatefulWidget {
  final Client client;
  final GoRouter router;

  const SubstitutionApp({
    super.key,
    required this.client,
    required this.router,
  });

  @override
  State<SubstitutionApp> createState() => _SubstitutionAppState();
}

class _SubstitutionAppState extends State<SubstitutionApp> {
  Client get client => widget.client;
  GoRouter get router => widget.router;

  StreamSubscription<KeyVerification>? _verificationSubscription;

  @override
  void initState() {
    super.initState();
    _setupVerificationListener();
    _setupNotificationNavigation();

    // The one line that proves this widget tree drew a frame.
    // scripts/web_boot_smoke_test.sh loads the built Pages artifact in headless
    // Chrome and fails when it is missing: the release build once sat on the
    // startup screen forever with the UI never mounted, and nothing said so.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      debugPrint('[BOOT] widget tree mounted');
    });
  }

  @override
  void dispose() {
    _verificationSubscription?.cancel();
    NotificationService.instance.onNavigate = null;
    super.dispose();
  }

  /// Wire up notification-tap navigation so tapping a notification opens the
  /// corresponding chat room.
  void _setupNotificationNavigation() {
    // Live callback: invoked immediately when the user taps a notification
    // while the app is running.
    NotificationService.instance.onNavigate = (roomId, eventId) {
      router.push('/chat/${Uri.encodeComponent(roomId)}');
    };

    // Cold-start: the user tapped a notification that launched the app.
    // The intent was stored before the widget tree was ready, so consume it
    // now on the next frame.
    final pending = NotificationService.consumePendingNavigation();
    if (pending != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        router.push('/chat/${Uri.encodeComponent(pending.roomId)}');
      });
    }
  }

  void _setupVerificationListener() {
    _verificationSubscription = client.onKeyVerificationRequest.stream.listen((
      KeyVerification request,
    ) {
      // Show verification dialog on incoming requests
      final ctx = rootNavigatorKey.currentContext;
      if (ctx != null && ctx.mounted) {
        VerificationDialog.show(ctx, request: request);
      }
    });
  }

  // This widget is the root of your application.
  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<Client>(create: (_) => client),
        ChangeNotifierProvider<SubstitutionService>(
          create: (_) {
            final svc = SubstitutionService(client);
            globalSubstitutionService = svc;
            return svc;
          },
        ),
        Provider<ConnectivityService>(create: (_) => ConnectivityService()),
        ChangeNotifierProvider<AuthState>(create: (_) => AuthState()),
        Provider<FeedStateCache>(create: (_) => FeedStateCache()),
        ChangeNotifierProvider<LoadingService>(create: (_) => LoadingService()),
        ChangeNotifierProvider<MatrixServerCapabilities>(
          create: (_) => MatrixServerCapabilities(client)..load(),
        ),
        ChangeNotifierProvider<ThemeService>(create: (_) => ThemeService()),
      ],
      child: Builder(
        builder: (context) {
          final themeService = context.watch<ThemeService>();
          return MaterialApp.router(
            routerDelegate: router.routerDelegate,
            routeInformationParser: router.routeInformationParser,
            routeInformationProvider: router.routeInformationProvider,
            localizationsDelegates: [
              ...context.localizationDelegates,
              FlutterQuillLocalizations.delegate,
            ],
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            theme: AppTheme.light(),
            darkTheme: AppTheme.dark(),
            themeMode: themeService.themeMode,
          );
        },
      ),
    );
  }
}
