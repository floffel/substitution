import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';

/// One answer of a poll.
@immutable
class PollOption {
  const PollOption({required this.id, required this.text});

  /// The id that goes into an `m.poll.response`; never shown to the user.
  final String id;
  final String text;
}

/// A poll start event, read for display.
///
/// The SDK's MSC3381 helpers all assert that they are handed an
/// `org.matrix.msc3381.poll.start` event, so anything that reaches this model
/// has to be checked first. The content is also untrusted input from another
/// homeserver: a poll that fails to parse is dropped rather than partially
/// rendered, which is why [fromContent] is nullable instead of forgiving.
@immutable
class PollView {
  const PollView({
    required this.question,
    required this.options,
    required this.maxSelections,
    required this.isDisclosed,
  });

  static const String _startKey = PollEventContent.startType;
  static const String _textKey = PollEventContent.mTextJsonKey;

  final String question;
  final List<PollOption> options;

  /// How many answers a voter may pick.
  final int maxSelections;

  /// Disclosed polls show live counts; undisclosed ones only after they close.
  final bool isDisclosed;

  bool get isMultipleChoice => maxSelections > 1;

  /// Reads an event's content, or returns null if this is not a poll.
  static PollView? fromContent(Map<String, Object?> content) {
    final start = content[_startKey];
    if (start is! Map) return null;

    final rawAnswers = start['answers'];
    if (rawAnswers is! List) return null;

    final options = <PollOption>[];
    for (final answer in rawAnswers) {
      if (answer is! Map) continue;
      final id = answer['id'];
      final text = answer[_textKey];
      if (id is! String || id.isEmpty || text is! String) continue;
      options.add(PollOption(id: id, text: text));
    }
    if (options.isEmpty) return null;

    final question = start['question'];
    final questionText = question is Map ? question[_textKey] : null;

    return PollView(
      question: questionText is String && questionText.isNotEmpty
          ? questionText
          : (content[_textKey] as String? ?? ''),
      options: options,
      maxSelections: start['max_selections'] is int
          ? start['max_selections'] as int
          : 1,
      isDisclosed: start['kind'] == PollKind.disclosed.name,
    );
  }

  /// Voters per answer id. A voter who picked several answers counts once for
  /// each of them, which is what a multiple choice tally is supposed to add up
  /// to more than the number of voters.
  static Map<String, int> tally(
    List<PollOption> options,
    Map<String, Set<String>> responses,
  ) {
    final counts = {for (final option in options) option.id: 0};
    for (final answers in responses.values) {
      for (final option in options) {
        if (answers.contains(option.id)) {
          counts[option.id] = counts[option.id]! + 1;
        }
      }
    }
    return counts;
  }
}
