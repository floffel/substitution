import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:mocktail/mocktail.dart';
import 'package:substitution/post/widgets/display/poll_display.dart';

import '../helpers/test_helpers.dart';

const pollEventId = EventId(r'$poll');

Map<String, Object?> pollContent({required bool disclosed}) => {
  'org.matrix.msc1767.text': 'Lunch?',
  'org.matrix.msc3381.poll.start': {
    'kind': disclosed
        ? 'org.matrix.msc3381.poll.disclosed'
        : 'org.matrix.msc3381.poll.undisclosed',
    'max_selections': 1,
    'question': {'org.matrix.msc1767.text': 'Lunch?'},
    'answers': const [
      {'id': '1', 'org.matrix.msc1767.text': 'Pizza'},
      {'id': '2', 'org.matrix.msc1767.text': 'Salad'},
    ],
  },
};

void main() {
  setUpTestInfrastructure();

  late MockClient client;
  late MockRoom room;
  late MockEvent poll;
  late MockTimeline timeline;
  late Map<EventId, Map<String, Set<Event>>> aggregated;

  /// A `m.poll.response` as it arrives from sync.
  MockEvent response(String sender, List<String> answers) {
    final event = MockEvent();
    when(() => event.type).thenReturn(PollEventContent.responseType);
    when(() => event.senderId).thenReturn(UserId(sender));
    when(() => event.originServerTs).thenReturn(DateTime(2026, 12, 1));
    when(() => event.content).thenReturn({
      PollEventContent.responseType: {'answers': answers},
    });
    return event;
  }

  setUp(() {
    client = MockClient();
    when(() => client.userID).thenReturn(UserId('@me:example.org'));
    when(() => client.accountData).thenReturn(const {});

    room = MockRoom();
    when(() => room.client).thenReturn(client);
    when(() => room.canRedact).thenReturn(false);
    when(() => room.sendEvent(any(), type: PollEventContent.responseType))
        .thenAnswer((_) async => const EventId(r'$vote'));

    poll = MockEvent();
    when(() => poll.eventId).thenReturn(pollEventId);
    when(() => poll.type).thenReturn(PollEventContent.startType);
    when(() => poll.room).thenReturn(room);
    when(() => poll.senderId).thenReturn(UserId('@other:example.org'));
    when(() => poll.content).thenReturn(pollContent(disclosed: true));

    aggregated = {};
    timeline = MockTimeline();
    when(() => timeline.aggregatedEvents).thenReturn(aggregated);
    when(
      () => timeline.fetchAggregatedEvents(
        pollEventId,
        RelationshipTypes.reference,
      ),
    ).thenAnswer((_) async {});
  });

  /// Votes already in the timeline, as the SDK aggregates them.
  void seedResponses(List<Event> responses) {
    aggregated[pollEventId] = {RelationshipTypes.reference: responses.toSet()};
  }

  Future<void> pumpPoll(WidgetTester tester) async {
    await pumpApp(
      tester,
      PollDisplay(event: poll, timeline: timeline),
      mockClient: client,
    );
    await tester.pump();
  }

  testWidgets('shows the question and every answer', (tester) async {
    await pumpPoll(tester);

    expect(find.text('Lunch?'), findsOneWidget);
    expect(find.text('Pizza'), findsOneWidget);
    expect(find.text('Salad'), findsOneWidget);
  });

  testWidgets('a disclosed poll shows the live count per answer', (
    tester,
  ) async {
    seedResponses([
      response('@a:example.org', ['1']),
      response('@b:example.org', ['1']),
      response('@c:example.org', ['2']),
    ]);

    await pumpPoll(tester);

    expect(find.text('2'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
  });

  testWidgets('an anonymous poll keeps its numbers until it closes', (
    tester,
  ) async {
    when(() => poll.content).thenReturn(pollContent(disclosed: false));
    seedResponses([
      response('@a:example.org', ['1']),
    ]);

    await pumpPoll(tester);

    // The answers are there, the tally is not.
    expect(find.text('Pizza'), findsOneWidget);
    expect(find.text('1'), findsNothing);
  });

  testWidgets('tapping an answer votes for it', (tester) async {
    await pumpPoll(tester);

    await tester.tap(find.text('Salad'));
    await tester.pump();

    final sent =
        verify(
              () => room.sendEvent(
                captureAny(),
                type: PollEventContent.responseType,
              ),
            ).captured.single
            as Map;
    expect(sent[PollEventContent.responseType], {
      'answers': ['2'],
    });
    expect((sent['m.relates_to'] as Map)['event_id'], pollEventId);
  });

  testWidgets('the poll the voter already answered marks their choice', (
    tester,
  ) async {
    seedResponses([
      response('@me:example.org', ['1']),
    ]);

    await pumpPoll(tester);

    // The SDK reports the voter's own answers, which is what the filled radio
    // button is drawn from.
    expect(find.byIcon(Icons.radio_button_checked_rounded), findsOneWidget);
    expect(find.byIcon(Icons.radio_button_unchecked_rounded), findsOneWidget);
  });

  testWidgets('a closed poll cannot be voted on', (tester) async {
    final end = MockEvent();
    when(() => end.type).thenReturn(PollEventContent.endType);
    when(() => end.senderId).thenReturn(UserId('@other:example.org'));
    when(() => end.originServerTs).thenReturn(DateTime(2026, 12, 2));
    when(() => end.content).thenReturn({PollEventContent.endType: {}});
    seedResponses([end]);

    await pumpPoll(tester);

    await tester.tap(find.text('Salad'));
    await tester.pump();

    verifyNever(
      () => room.sendEvent(any(), type: PollEventContent.responseType),
    );
  });
}
