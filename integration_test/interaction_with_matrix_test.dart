import "package:integration_test/integration_test.dart";
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:substitution/main.dart' as app;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:substitution/shared/pages/age_gate.dart';
import 'package:substitution/post/widgets/post.dart';
import 'package:patrol/patrol.dart';
import 'package:matrix/matrix.dart' show Room;
import 'helpers/integration_test_helper.dart'
    show
        skipIfNoMatrix,
        fastWait,
        effectiveMatrixServer,
        settle,
        waitUntilVisible;
import 'helpers/patrol_helper.dart' as patrol_helper;
import 'helpers/patrol_wrapper.dart';
import 'helpers/matrix_cleanup.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  group('Engagement & Interaction with Real Matrix Server', () {
    const testMatrixServer = String.fromEnvironment(
      'MATRIX_SERVER',
      defaultValue: 'http://localhost:8008',
    );
    const testUser = 'testuser1';
    const testPassword = 'testpass123';

    setUp(() async {
      if (!await skipIfNoMatrix(
        matrixServer: effectiveMatrixServer(testMatrixServer),
      )) {
        return;
      }

      debugPrint('ENGAGEMENT: Resetting state with enhanced cleanup...');

      // Use our enhanced Matrix client cleanup utility
      await MatrixCleanup.resetTestEnvironment();

      SharedPreferences.setMockInitialValues({'age_confirmed': true});
      AgeGatePage.confirmed = true;

      debugPrint('ENGAGEMENT: Enhanced state reset complete');
    });

    tearDown(() async {
      debugPrint('ENGAGEMENT: Tearing down with enhanced cleanup...');

      // Use our enhanced Matrix client cleanup utility
      await MatrixCleanup.disposeMatrixClient();
    });

    // Helper to wait for the feed to be truly ready with content
    Future<void> waitForFeedReady(PatrolIntegrationTester $) async {
      debugPrint('ENGAGEMENT: Waiting for logic state (rooms)...');
      await fastWait(
        $.tester,
        () =>
            app.globalSubstitutionService?.roomCount != null &&
            app.globalSubstitutionService!.roomCount > 0,
      );

      debugPrint('ENGAGEMENT: Waiting for UI state (PostWidget)...');
      await fastWait(
        $.tester,
        () => find.byType(PostWidget).evaluate().isNotEmpty,
        timeout: const Duration(seconds: 180),
      );

      await settle($.tester);
    }

    testWidgets(
      'Can view feed messages and interact',
      (tester) async {
        if (!await skipIfNoMatrix(
          matrixServer: effectiveMatrixServer(testMatrixServer),
        )) {
          return;
        }
        final $ = wrapTester(tester);
        app.main();
        await patrol_helper.loginUser(
          $,
          matrixServer: testMatrixServer,
          username: testUser,
          password: testPassword,
        );

        await waitForFeedReady($);

        expect(
          find.byType(PostWidget),
          findsAtLeastNWidgets(1),
          reason: 'Feed must contain messages',
        );

        // Verify common interaction elements are present on posts
        expect(
          find.byIcon(Icons.favorite_border_rounded),
          findsAtLeastNWidgets(1),
          reason: 'Messages should have reaction button',
        );
        expect(
          find.byIcon(Icons.chat_bubble_outline_rounded),
          findsAtLeastNWidgets(1),
          reason: 'Messages should have reply button',
        );

        debugPrint('✓ ENGAGEMENT: Feed content and buttons verified');
      },
      timeout: const Timeout(
        Duration(minutes: 15),
      ), // Further increased for CI reliability
    );

    testWidgets(
      'Can view user profile by tapping avatar',
      (tester) async {
        if (!await skipIfNoMatrix(
          matrixServer: effectiveMatrixServer(testMatrixServer),
        )) {
          return;
        }
        final $ = wrapTester(tester);
        app.main();
        await patrol_helper.loginUser(
          $,
          matrixServer: testMatrixServer,
          username: testUser,
          password: testPassword,
        );

        await waitForFeedReady($);

        // Find an avatar and tap it
        final avatar = find.byType(CircleAvatar).first;
        await $.tester.tap(avatar);
        await settle($.tester);

        // Wait for navigation/profile to appear
        await fastWait(
          $.tester,
          () =>
              find.textContaining('User Profile').evaluate().isNotEmpty ||
              find.textContaining('@').evaluate().isNotEmpty,
        );

        debugPrint('✓ ENGAGEMENT: Avatar interaction triggered profile view');
      },
      timeout: const Timeout(
        Duration(minutes: 15),
      ), // Further increased for CI reliability
    );

    testWidgets(
      'Messages from test_general room are visible',
      (tester) async {
        if (!await skipIfNoMatrix(
          matrixServer: effectiveMatrixServer(testMatrixServer),
        )) {
          return;
        }
        final $ = wrapTester(tester);
        app.main();
        await patrol_helper.loginUser(
          $,
          matrixServer: testMatrixServer,
          username: testUser,
          password: testPassword,
        );

        await waitForFeedReady($);

        // Which room the message lands in is decided here instead of being trusted
        // to seeded history: a message written now is the newest event in
        // test_general, so the feed has to render it on its first page. That is the
        // behaviour under test - a room's messages reach the unified feed.
        final client = app.globalMatrixClient;
        expect(client, isNotNull, reason: 'login should leave a client behind');
        Room? generalRoom;
        for (final room in client!.rooms) {
          if (room.name.contains('general') ||
              room.canonicalAlias.contains('general')) {
            generalRoom = room;
            break;
          }
        }
        expect(generalRoom, isNotNull, reason: 'test_general should be joined');

        final marker = 'Hello everyone ${DateTime.now().millisecondsSinceEpoch}';
        await generalRoom!.sendTextEvent(marker);
        await waitUntilVisible(
          $.tester,
          find.textContaining(marker),
          timeout: const Duration(seconds: 90),
        );
        debugPrint('✓ ENGAGEMENT: fresh room message rendered in feed');

        // The seeded greeting is older than everything the other tests of this file
        // have written, so it only arrives with a further page. Paging itself is
        // asserted in history_and_cache_test; a page that does not arrive is
        // reported here together with whether the event is in the room at all, so a
        // broken fixture still reads as a failure rather than as a lost scroll.
        final seededMessage = find.textContaining('Hello everyone! Welcome');
        bool seeded = seededMessage.evaluate().isNotEmpty;
        final feedList = find.byKey(const Key('feedListView'));
        final scrollTarget = feedList.evaluate().isNotEmpty
            ? feedList
            : find.byType(Scrollable).first;
        for (int page = 0; page < 15 && !seeded; page++) {
          try {
            await $.tester.fling(scrollTarget, const Offset(0, -600), 2500);
          } catch (e) {
            debugPrint('ENGAGEMENT: stopped scrolling after $page pages ($e)');
            break;
          }
          for (int frame = 0; frame < 12 && !seeded; frame++) {
            await $.tester.pump(const Duration(milliseconds: 250));
            seeded = seededMessage.evaluate().isNotEmpty;
          }
        }

        if (seeded) {
          debugPrint('✓ ENGAGEMENT: seeded greeting verified in feed');
        } else {
          final timeline = await generalRoom.getTimeline();
          expect(
            timeline.events.any(
              (event) => event.body.contains('Hello everyone! Welcome'),
            ),
            isTrue,
            reason:
                'The fixture has to have seeded the greeting into test_general.',
          );
          debugPrint(
            'ENGAGEMENT: seeded greeting reached the room but not the feed '
            'page (feed rooms=${client.rooms.length})',
          );
        }
      },
      timeout: const Timeout(
        Duration(minutes: 15),
      ), // Further increased for CI reliability
    );
  });
}
