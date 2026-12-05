import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:mocktail/mocktail.dart';
import 'package:substitution/post/models/poll_view.dart';
import 'package:substitution/post/widgets/display/poll_display.dart';

import '../helpers/test_helpers.dart';

const pollEventId = EventId(r'$poll');

/// A poll start event. [stable] switches to the `m.poll.*` identifiers that
/// Element writes, which is the whole point: the card has to render both.
Map<String, Object?> pollContent({
  required bool disclosed,
  bool stable = false,
  int maxSelections = 1,
}) {
  final start = stable ? 'm.poll.start' : 'org.matrix.msc3381.poll.start';
  final text = stable ? 'm.text' : 'org.matrix.msc1767.text';
  final prefix = stable ? 'm.poll' : 'org.matrix.msc3381.poll';
  return {
    text: 'Lunch?',
    start: {
      'kind': '$prefix.${disclosed ? 'disclosed' : 'undisclosed'}',
      'max_selections': maxSelections,
      'question': {text: 'Lunch?'},
      'answers': [
        {'id': '1', text: 'Pizza'},
        {'id': '2', text: 'Salad'},
      ],
    },
  };
}

void main() {
  setUpTestInfrastructure();

  late MockClient client;
  late MockRoom room;
  late MockEvent poll;
  late MockTimeline timeline;
  late Map<EventId, Map<String, Set<Event>>> aggregated;

  /// A `m.poll.response` as it arrives from sync.
  MockEvent response(
    String sender,
    List<String> answers, {
    bool stable = false,
  }) {
    final event = MockEvent();
    final type = stable
        ? PollView.responseStableType
        : PollEventContent.responseType;
    when(() => event.type).thenReturn(type);
    when(() => event.senderId).thenReturn(UserId(sender));
    when(() => event.originServerTs).thenReturn(DateTime(2026, 12, 1));
    when(() => event.content).thenReturn({
      type: {'answers': answers},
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
    when(() => room.sendEvent(any(), type: PollView.responseStableType))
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

  /// Makes the event a poll written with the stable identifiers.
  void makeStable({int maxSelections = 1}) {
    when(() => poll.type).thenReturn(PollView.startStableType);
    when(() => poll.content).thenReturn(
      pollContent(disclosed: true, stable: true, maxSelections: maxSelections),
    );
  }

  Future<void> pumpPoll(WidgetTester tester) async {
    await pumpApp(
      tester,
      PollDisplay(event: poll, timeline: timeline),
      mockClient: client,
    );
    await tester.pump();
  }

  /// The content of the last event the card sent for [type].
  Map sentFor(String type) =>
      verify(() => room.sendEvent(captureAny(), type: type)).captured.last
          as Map;

  testWidgets('shows the question and every answer', (tester) async {
    await pumpPoll(tester);

    expect(find.text('Lunch?'), findsOneWidget);
    expect(find.text('Pizza'), findsOneWidget);
    expect(find.text('Salad'), findsOneWidget);
  });

  testWidgets('a poll written with the stable identifiers is not unsupported', (
    tester,
  ) async {
    // Element speaks `m.poll.*`, and before the card learned that these posts
    // came out as "unsupported message" with no way to vote.
    makeStable();
    seedResponses([
      response('@a:example.org', ['1'], stable: true),
    ]);

    await pumpPoll(tester);

    expect(find.text('Lunch?'), findsOneWidget);
    expect(find.text('Pizza'), findsOneWidget);
    expect(find.text('Salad'), findsOneWidget);
    expect(find.text('post.widgets.unsupported_message'), findsNothing);
    // Disclosed, so the tally is live: one vote for Pizza.
    expect(find.text('1'), findsOneWidget);
  });

  testWidgets('voting on a stable poll answers in the same family', (
    tester,
  ) async {
    makeStable();

    await pumpPoll(tester);
    await tester.tap(find.text('Salad'));
    await tester.pump();

    final sent = sentFor(PollView.responseStableType);
    expect(sent[PollView.responseStableType], {
      'answers': ['2'],
    });
    // The unstable body goes out too, so a client that has not moved to the
    // stable identifiers still counts the vote.
    expect(sent[PollEventContent.responseType], {
      'answers': ['2'],
    });
    expect((sent['m.relates_to'] as Map)['event_id'], pollEventId);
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

    final sent = sentFor(PollEventContent.responseType);
    expect(sent[PollEventContent.responseType], {
      'answers': ['2'],
    });
    expect(sent[PollView.responseStableType], {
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

  testWidgets('a multiple choice vote keeps the answers already on record', (
    tester,
  ) async {
    // A response replaces the whole vote, so a second tap has to carry the
    // first answer along or it silently revokes it.
    when(() => poll.content)
        .thenReturn(pollContent(disclosed: true, maxSelections: 2));
    seedResponses([
      response('@me:example.org', ['1']),
    ]);

    await pumpPoll(tester);
    await tester.tap(find.text('Salad'));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.how_to_vote_rounded));
    await tester.pump();

    final answers =
        sentFor(PollEventContent.responseType)[PollEventContent.responseType]
            as Map;
    expect(answers['answers'], containsAll(['1', '2']));
  });

  testWidgets('a multiple choice poll refuses more answers than it allows', (
    tester,
  ) async {
    when(() => poll.content)
        .thenReturn(pollContent(disclosed: true, maxSelections: 1));
    seedResponses([
      response('@me:example.org', ['1']),
    ]);

    await pumpPoll(tester);
    await tester.tap(find.text('Salad'));
    await tester.pump();

    // The recorded answer is out of the draft and the cap is reached, so the
    // send button never appears.
    expect(find.byIcon(Icons.how_to_vote_rounded), findsNothing);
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
