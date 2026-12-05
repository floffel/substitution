import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:mocktail/mocktail.dart';
import 'package:substitution/post/models/poll_view.dart';

import '../helpers/test_helpers.dart';

/// What `Room.startPoll` puts on the wire, spelled out so the parser is tested
/// against the real event rather than against a shape I invented.
Map<String, Object?> pollStartContent({
  String question = 'Lunch?',
  List<List<String>> answers = const [
    ['1', 'Pizza'],
    ['2', 'Salad'],
  ],

  /// MSC3381 spells the kind as a full identifier, not as a bare word, and
  /// the SDK writes and reads it that way.
  String? kind = 'org.matrix.msc3381.poll.undisclosed',
  int maxSelections = 1,
}) => {
  'org.matrix.msc1767.text': question,
  'org.matrix.msc3381.poll.start': {
    'kind': ?kind,
    'max_selections': maxSelections,
    'question': {'org.matrix.msc1767.text': question},
    'answers': [
      for (final answer in answers)
        {'id': answer[0], 'org.matrix.msc1767.text': answer[1]},
    ],
  },
};

/// What Element puts on the wire for the same poll, once Matrix 1.7 settled
/// the identifiers. Note the plain `m.id`-less answer ids and the `m.text`
/// key, which is where the two families differ most.
Map<String, Object?> stablePollStartContent({
  String question = 'Lunch?',
  List<List<String>> answers = const [
    ['1', 'Pizza'],
    ['2', 'Salad'],
  ],
  String? kind = 'm.poll.undisclosed',
  int maxSelections = 1,
}) => {
  'm.text': question,
  'm.poll.start': {
    'kind': ?kind,
    'max_selections': maxSelections,
    'question': {'m.text': question},
    'answers': [
      for (final answer in answers) {'id': answer[0], 'm.text': answer[1]},
    ],
  },
};

void main() {
  group('PollView.fromContent', () {
    test('reads the question, the answers and the kind', () {
      final poll = PollView.fromContent(pollStartContent())!;

      expect(poll.question, 'Lunch?');
      expect(poll.options.map((o) => o.id), ['1', '2']);
      expect(poll.options.map((o) => o.text), ['Pizza', 'Salad']);
      expect(poll.isDisclosed, isFalse);
      expect(poll.isMultipleChoice, isFalse);
    });

    test('treats a disclosed poll as live results', () {
      final poll = PollView.fromContent(
        pollStartContent(
          kind: 'org.matrix.msc3381.poll.disclosed',
          maxSelections: 3,
        ),
      )!;

      expect(poll.isDisclosed, isTrue);
      expect(poll.maxSelections, 3);
      expect(poll.isMultipleChoice, isTrue);
    });

    test('falls back to the plain text body when the question is missing', () {
      final content = pollStartContent();
      (content['org.matrix.msc3381.poll.start'] as Map).remove('question');

      expect(PollView.fromContent(content)!.question, 'Lunch?');
    });

    test('is null for anything that is not a poll', () {
      expect(PollView.fromContent(const {'msgtype': 'm.text'}), isNull);
    });

    test('is null without answers, which no poll can survive', () {
      final content = pollStartContent(answers: const []);

      expect(PollView.fromContent(content), isNull);
    });

    test('drops answers that are missing an id or a label', () {
      final content = pollStartContent();
      (content['org.matrix.msc3381.poll.start'] as Map)['answers'] = [
        {'id': '1', 'org.matrix.msc1767.text': 'Pizza'},
        {'org.matrix.msc1767.text': 'No id'},
        {'id': '3'},
        'not even a map',
      ];

      final poll = PollView.fromContent(content)!;

      expect(poll.options.map((o) => o.id), ['1']);
    });

    test('defaults to one answer per voter', () {
      final content = pollStartContent();
      (content['org.matrix.msc3381.poll.start'] as Map).remove(
        'max_selections',
      );

      expect(PollView.fromContent(content)!.maxSelections, 1);
    });

    test('round trips what the SDK builds', () {
      // Written by Room.startPoll, read by PollView: if these two ever stop
      // agreeing, every poll in the feed turns into "unsupported message".
      final sent = PollEventContent(
        mText: 'Lunch?',
        pollStartContent: const PollStartContent(
          kind: PollKind.disclosed,
          maxSelections: 2,
          question: PollQuestion(mText: 'Lunch?'),
          answers: [PollAnswer(id: '1', mText: 'Pizza')],
        ),
      ).toJson();

      final poll = PollView.fromContent(sent)!;

      expect(poll.question, 'Lunch?');
      expect(poll.isDisclosed, isTrue);
      expect(poll.maxSelections, 2);
      expect(poll.options.single.text, 'Pizza');
    });
  });

  group('PollView.tally', () {
    const options = [
      PollOption(id: '1', text: 'Pizza'),
      PollOption(id: '2', text: 'Salad'),
    ];

    test('counts one entry per voter', () {
      final counts = PollView.tally(options, {
        '@a:example.org': const {'1'},
        '@b:example.org': const {'1'},
        '@c:example.org': const {'2'},
      });

      expect(counts, {'1': 2, '2': 1});
    });

    test('counts a multiple choice voter in each answer they picked', () {
      final counts = PollView.tally(options, {
        '@a:example.org': const {'1', '2'},
      });

      expect(counts, {'1': 1, '2': 1});
    });

    test('starts at zero for answers nobody picked', () {
      expect(PollView.tally(options, const {}), {'1': 0, '2': 0});
    });

    test('ignores votes for answers the poll does not offer', () {
      final counts = PollView.tally(options, {
        '@a:example.org': const {'deleted-option'},
      });

      expect(counts.values, everyElement(0));
    });
  });

  group('start type', () {
    test('the app renders exactly what the SDK sends', () {
      // PollView keys off these constants; a silent change upstream would
      // leave every poll looking like an unsupported message.
      expect(PollView.fromContent(pollStartContent()), isNotNull);
      expect(PollEventContent.startType, 'org.matrix.msc3381.poll.start');
    });
  });

  group('the stable identifiers', () {
    test('reads a poll that Element wrote', () {
      final poll = PollView.fromContent(stablePollStartContent())!;

      expect(poll.question, 'Lunch?');
      expect(poll.options.map((o) => o.id), ['1', '2']);
      expect(poll.options.map((o) => o.text), ['Pizza', 'Salad']);
      expect(poll.stable, isTrue);
    });

    test('answers and closes in the family the poll arrived in', () {
      // A response naming the other family's identifiers is a vote that
      // Element and the SDK respectively would not count.
      final stable = PollView.fromContent(stablePollStartContent())!;
      final unstable = PollView.fromContent(pollStartContent())!;

      expect(stable.responseType, 'm.poll.response');
      expect(stable.endType, 'm.poll.end');
      expect(unstable.stable, isFalse);
      expect(unstable.responseType, 'org.matrix.msc3381.poll.response');
      expect(unstable.endType, 'org.matrix.msc3381.poll.end');
    });

    test('isStartType recognises both families', () {
      expect(PollView.isStartType(PollView.startStableType), isTrue);
      expect(PollView.isStartType(PollEventContent.startType), isTrue);
      expect(PollView.isStartType(EventTypes.Message), isFalse);
      expect(PollView.isStartType(PollView.responseStableType), isFalse);
    });

    test('a stable disclosed poll still shows live counts', () {
      final poll = PollView.fromContent(
        stablePollStartContent(kind: 'm.poll.disclosed', maxSelections: 2),
      )!;

      expect(poll.isDisclosed, isTrue);
      expect(poll.maxSelections, 2);
    });

    test('accepts the namespaced answer id the draft specified', () {
      // MSC3381 once called the key `m.id`; no client ever used it, so both
      // have to work and `id` is the one that actually shows up.
      final content = stablePollStartContent();
      (content['m.poll.start'] as Map)['answers'] = [
        {'m.id': '1', 'm.text': 'Pizza'},
      ];

      expect(PollView.fromContent(content)!.options.single.id, '1');
    });

    test('a poll carrying both key spellings counts as stable', () {
      // A client mid-transition mirrors the body, so both arrive. The stable
      // one decides, because that is the identifier the event itself uses.
      final content = stablePollStartContent();
      content['org.matrix.msc3381.poll.start'] = {
        'kind': 'org.matrix.msc3381.poll.undisclosed',
        'max_selections': 1,
        'question': {'org.matrix.msc1767.text': 'Old'},
        'answers': [
          {'id': 'x', 'org.matrix.msc1767.text': 'Ghost'},
        ],
      };

      final poll = PollView.fromContent(content)!;

      expect(poll.stable, isTrue);
      expect(poll.options.map((o) => o.id), ['1', '2']);
    });

    test('prefers the stable text key when a poll carries both', () {
      // Clients mirror the question into both keys during the transition, so
      // a real event can carry either or both.
      final content = stablePollStartContent();
      (content['m.poll.start'] as Map)['question'] = {
        'm.text': 'Stable',
        'org.matrix.msc1767.text': 'Unstable',
      };

      expect(PollView.fromContent(content)!.question, 'Stable');
    });
  });

  group('votes and closing', () {
    const startId = EventId(r'$poll');

    late MockRoom room;
    late MockEvent start;
    late MockTimeline timeline;
    late Map<EventId, Map<String, Set<Event>>> aggregated;

    /// A member of the room, for the permission check on a close event.
    MockUser member(int level) {
      final user = MockUser();
      when(() => user.powerLevel).thenReturn(PowerLevel(level));
      return user;
    }

    /// A vote as sync delivers it. [stable] picks the identifier family.
    MockEvent vote(
      List<String> answers, {
      String sender = '@a:example.org',
      DateTime? at,
      bool stable = true,
    }) {
      final event = MockEvent();
      when(() => event.type).thenReturn(
        stable ? PollView.responseStableType : PollEventContent.responseType,
      );
      when(() => event.senderId).thenReturn(UserId(sender));
      when(() => event.originServerTs).thenReturn(at ?? DateTime(2026, 12, 1));
      final key = stable
          ? PollView.responseStableType
          : PollEventContent.responseType;
      when(() => event.content).thenReturn({
        key: {'answers': answers},
      });
      return event;
    }

    /// A close event. `redact` defaults to 50 because the room has no power
    /// level state in these tests, which is the spec default.
    MockEvent close({
      String sender = '@creator:example.org',
      int level = 0,
      DateTime? at,
      bool stable = true,
    }) {
      final event = MockEvent();
      when(
        () => event.type,
      ).thenReturn(stable ? PollView.endStableType : PollEventContent.endType);
      when(() => event.senderId).thenReturn(UserId(sender));
      when(() => event.originServerTs).thenReturn(at ?? DateTime(2026, 12, 2));
      final key = stable ? PollView.endStableType : PollEventContent.endType;
      when(() => event.content).thenReturn({key: const <String, Object?>{}});
      // Built before the stub: mocktail rejects a nested `when` while one is
      // still being registered.
      final user = member(level);
      when(() => event.senderFromMemoryOrFallback).thenReturn(user);
      return event;
    }

    setUp(() {
      room = MockRoom();

      start = MockEvent();
      when(() => start.eventId).thenReturn(startId);
      when(() => start.type).thenReturn(PollView.startStableType);
      when(() => start.room).thenReturn(room);
      when(() => start.senderId).thenReturn(UserId('@creator:example.org'));

      aggregated = {};
      timeline = MockTimeline();
      when(() => timeline.aggregatedEvents).thenReturn(aggregated);
    });

    /// The poll's responses and close event, as the timeline aggregates them.
    void seed(List<Event> related) {
      aggregated[startId] = {RelationshipTypes.reference: related.toSet()};
    }

    test('an unanswered poll is open', () {
      expect(PollView.votesOf(start, timeline), isEmpty);
      expect(PollView.closedAt(start, timeline), isNull);
    });

    test('counts a vote written with the stable identifiers', () {
      seed([
        vote(['1']),
      ]);

      expect(PollView.votesOf(start, timeline), {
        '@a:example.org': {'1'},
      });
    });

    test('counts a vote written with the unstable identifiers', () {
      // The same poll can be answered by an older client, and a vote that is
      // not counted is a silently lost vote.
      seed([
        vote(['2'], stable: false),
      ]);

      expect(PollView.votesOf(start, timeline), {
        '@a:example.org': {'2'},
      });
    });

    test('keeps the newest vote when a voter changes their mind', () {
      seed([
        vote(['1'], at: DateTime(2026, 12, 1)),
        vote(['2'], at: DateTime(2026, 12, 3)),
      ]);

      expect(PollView.votesOf(start, timeline).values.single, {'2'});
    });

    test('counts one entry per voter, not per event', () {
      seed([
        vote(['1'], at: DateTime(2026, 12, 1)),
        vote(['2'], at: DateTime(2026, 12, 3)),
        vote(['1'], sender: '@b:example.org'),
      ]);

      expect(PollView.votesOf(start, timeline), {
        '@a:example.org': {'2'},
        '@b:example.org': {'1'},
      });
    });

    test('drops votes that came in after the poll closed', () {
      seed([
        vote(['1'], at: DateTime(2026, 12, 1)),
        close(at: DateTime(2026, 12, 2)),
        vote(['2'], at: DateTime(2026, 12, 3)),
      ]);

      expect(PollView.votesOf(start, timeline).values.single, {'1'});
    });

    test('the creator closes their own poll', () {
      seed([close()]);

      expect(PollView.closedAt(start, timeline), DateTime(2026, 12, 2));
    });

    test('a moderator may close somebody else\'s poll', () {
      seed([close(sender: '@mod:example.org', level: 50)]);

      expect(PollView.closedAt(start, timeline), isNotNull);
    });

    test('a stranger cannot close a poll', () {
      // MSC3381 calls such an event invalid, and honouring it would let anyone
      // freeze a poll and lock out every vote that comes after.
      seed([close(sender: '@random:example.org', level: 0)]);

      expect(PollView.closedAt(start, timeline), isNull);
      expect(PollView.votesOf(start, timeline), isEmpty);
    });

    test('a stable close also ends an unstable poll', () {
      when(() => start.type).thenReturn(PollEventContent.startType);
      seed([close(stable: false)]);

      expect(PollView.closedAt(start, timeline), isNotNull);
    });
  });
}
