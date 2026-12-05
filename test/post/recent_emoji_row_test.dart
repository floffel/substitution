import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:mocktail/mocktail.dart';
import 'package:substitution/post/widgets/recent_emoji_row.dart';

import '../helpers/test_helpers.dart';

/// The account data shape Element uses: a list of `[emoji, count]` pairs under
/// `io.element.recent_emoji`.
Map<String, BasicEvent> recentEmojiData(List<List<Object>> pairs) => {
  'io.element.recent_emoji': BasicEvent(
    type: 'io.element.recent_emoji',
    content: {'recent_emoji': pairs},
  ),
};

void main() {
  setUpTestInfrastructure();

  group('RecentEmojiRow.rank', () {
    test('orders by usage count, not by the order the server sent', () {
      const counts = {'🍔': 1, '🎉': 9, '👍': 4};

      expect(RecentEmojiRow.rank(counts), ['🎉', '👍', '🍔']);
    });

    test('is empty on an account that never reacted', () {
      expect(RecentEmojiRow.rank(const {}), isEmpty);
    });

    test('truncates to the row width', () {
      final counts = {
        for (var i = 0; i < RecentEmojiRow.maxItems + 5; i++) '$i': i,
      };

      final ranked = RecentEmojiRow.rank(counts);

      expect(ranked, hasLength(RecentEmojiRow.maxItems));
      expect(ranked.first, '${RecentEmojiRow.maxItems + 4}');
    });
  });

  group('RecentEmojiRow', () {
    late MockClient mockClient;

    setUp(() {
      mockClient = MockClient();
      when(() => mockClient.accountData).thenReturn(const {});
    });

    testWidgets('offers the stored emojis, most used first', (
      WidgetTester tester,
    ) async {
      when(() => mockClient.accountData).thenReturn(
        recentEmojiData([
          ['🍔', 1],
          ['🎉', 7],
        ]),
      );
      final picked = <String>[];

      await pumpApp(
        tester,
        RecentEmojiRow(client: mockClient, onPick: picked.add),
        mockClient: mockClient,
      );

      // The tooltips say which emoji is which and how often it was used. They
      // also keep the finds independent of the label, which has no translation
      // in the test asset bundle.
      expect(find.byTooltip('🎉 × 7'), findsOneWidget);
      expect(find.byTooltip('🍔 × 1'), findsOneWidget);

      await tester.tap(find.byTooltip('🎉 × 7'));
      await tester.pump();

      expect(picked, ['🎉']);
    });

    testWidgets('renders nothing on a fresh account', (
      WidgetTester tester,
    ) async {
      await pumpApp(
        tester,
        RecentEmojiRow(client: mockClient, onPick: (_) {}),
        mockClient: mockClient,
      );

      expect(find.byType(RecentEmojiRow), findsOneWidget);
      expect(find.byType(IconButton), findsNothing);
    });
  });
}
