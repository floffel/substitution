import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:substitution/post/widgets/display/poll_display.dart';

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
}
