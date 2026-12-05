import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:mocktail/mocktail.dart';
import 'package:substitution/post/models/poll_view.dart';
import 'package:substitution/post/services/poll_actions.dart';

import '../helpers/test_helpers.dart';

const pollEventId = EventId(r'$poll');

const options = [
  PollOption(id: '1', text: 'Pizza'),
  PollOption(id: '2', text: 'Salad'),
];

PollView poll({required bool stable}) => PollView(
  question: 'Lunch?',
  options: options,
  maxSelections: 1,
  isDisclosed: false,
  stable: stable,
);

void main() {
  late MockRoom room;
  late MockEvent start;
  late Map sent;
  late String type;

  setUpAll(() {
    registerFallbackValue(<String, dynamic>{});
    registerFallbackValue('');
  });

  setUp(() {
    room = MockRoom();
    when(() => room.sendEvent(any(), type: any(named: 'type')))
        .thenAnswer((invocation) async {
          sent = invocation.positionalArguments.single as Map;
          type = invocation.namedArguments[#type] as String;
          return const EventId(r'$sent');
        });

    start = MockEvent();
    when(() => start.eventId).thenReturn(pollEventId);
    when(() => start.room).thenReturn(room);
  });

  test('a vote answers in the family the poll arrived in', () async {
    await PollActions(start, poll(stable: true)).vote(['1']);
    expect(type, PollView.responseStableType);

    await PollActions(start, poll(stable: false)).vote(['1']);
    expect(type, PollEventContent.responseType);
  });

  test('the body goes out under both spellings', () async {
    // Whichever family the event type names, a reader keyed on the other one
    // still has to find the answers.
    await PollActions(start, poll(stable: true)).vote(['1', '2']);

    expect(sent[PollView.responseStableType], {
      'answers': ['1', '2'],
    });
    expect(sent[PollEventContent.responseType], {
      'answers': ['1', '2'],
    });
  });

  test('a vote references the poll it answers', () async {
    await PollActions(start, poll(stable: true)).vote(['1']);

    final relatesTo = sent['m.relates_to'] as Map;
    expect(relatesTo['rel_type'], RelationshipTypes.reference);
    expect(relatesTo['event_id'], pollEventId);
  });

  test(
    'closing names the family of the poll and carries an empty body',
    () async {
      await PollActions(start, poll(stable: true)).close();

      expect(type, PollView.endStableType);
      expect(sent[PollView.endStableType], isEmpty);
      expect(sent[PollEventContent.endType], isEmpty);
      expect((sent['m.relates_to'] as Map)['event_id'], pollEventId);
    },
  );

  test('an unstable poll is closed with the unstable identifier', () async {
    await PollActions(start, poll(stable: false)).close();

    expect(type, PollEventContent.endType);
  });
}
