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
/// MSC3381 exists in two identifier families: the unstable
/// `org.matrix.msc3381.poll.*` one the matrix SDK speaks, and the stable
/// `m.poll.*` one Element writes. Both are on Matrix servers today, so this
/// model reads both and remembers which one a poll arrived in — see [stable] —
/// so that voting and closing answer in the same family.
///
/// The content is untrusted input from another homeserver: a poll that fails to
/// parse is dropped rather than partially rendered, which is why [fromContent]
/// is nullable instead of forgiving.
@immutable
class PollView {
  const PollView({
    required this.question,
    required this.options,
    required this.maxSelections,
    required this.isDisclosed,
    required this.stable,
  });

  /// Stable identifiers, as of Matrix 1.7.
  static const String startStableType = 'm.poll.start';
  static const String responseStableType = 'm.poll.response';
  static const String endStableType = 'm.poll.end';

  /// Unstable identifiers, which is what `package:matrix` sends and reads.
  static const String startUnstableType = PollEventContent.startType;
  static const String responseUnstableType = PollEventContent.responseType;
  static const String endUnstableType = PollEventContent.endType;

  /// Every identifier a reader has to recognise for each of the three events.
  ///
  /// Order matters for [fromContent]: a client in the middle of the transition
  /// mirrors the body under both keys, and the stable one is the poll's real
  /// family. [isStartType] and the writers below only ever look at the whole
  /// list.
  static const List<String> startTypes = [startStableType, startUnstableType];
  static const List<String> responseTypes = [
    responseStableType,
    responseUnstableType,
  ];
  static const List<String> endTypes = [endStableType, endUnstableType];

  /// Text used to live in its own namespaced key per extensible-event draft.
  static const List<String> _textKeys = [
    'm.text',
    PollEventContent.mTextJsonKey,
  ];

  /// The kind is spelled out in full, in both families.
  static const List<String> _disclosedKinds = [
    'm.poll.disclosed',
    'org.matrix.msc3381.poll.disclosed',
  ];

  final String question;
  final List<PollOption> options;

  /// How many answers a voter may pick.
  final int maxSelections;

  /// Disclosed polls show live counts; undisclosed ones only after they close.
  final bool isDisclosed;

  /// Whether this poll arrived under the stable `m.poll.*` identifiers.
  final bool stable;

  bool get isMultipleChoice => maxSelections > 1;

  /// The response and end event types this poll's readers expect.
  String get responseType => stable ? responseStableType : responseUnstableType;
  String get endType => stable ? endStableType : endUnstableType;

  /// Whether an event type is a poll at all, in either family.
  static bool isStartType(String type) => startTypes.contains(type);

  /// Reads an event's content, or returns null if this is not a poll.
  static PollView? fromContent(Map<String, Object?> content) {
    for (final key in startTypes) {
      final start = content[key];
      if (start is Map) {
        return _parse(start, content, key == startStableType);
      }
    }
    return null;
  }

  static PollView? _parse(
    Map start,
    Map<String, Object?> content,
    bool stable,
  ) {
    final rawAnswers = start['answers'];
    if (rawAnswers is! List) return null;

    final options = <PollOption>[];
    for (final answer in rawAnswers) {
      if (answer is! Map) continue;
      // The stable draft namespaced the answer id; Element never did.
      final id = answer['id'] ?? answer['m.id'];
      final text = _textOf(answer);
      if (id is! String || id.isEmpty || text == null) continue;
      options.add(PollOption(id: id, text: text));
    }
    if (options.isEmpty) return null;

    final question = _textOf(start['question']) ?? _textOf(content);

    return PollView(
      question: question ?? '',
      options: options,
      maxSelections: start['max_selections'] is int
          ? start['max_selections'] as int
          : 1,
      isDisclosed: _disclosedKinds.contains(start['kind']),
      stable: stable,
    );
  }

  static String? _textOf(Object? node) {
    if (node is! Map) return null;
    for (final key in _textKeys) {
      final value = node[key];
      if (value is String && value.isNotEmpty) return value;
    }
    return null;
  }

  /// The votes this timeline holds for a poll, keyed by voter.
  ///
  /// The SDK's own aggregation only recognises the unstable identifiers, so the
  /// rules live here: one vote per voter, the newest winning because changing
  /// your mind is a new event, and nothing sent after the poll closed counts.
  static Map<String, Set<String>> votesOf(Event start, Timeline timeline) {
    final related = _related(start, timeline);
    if (related == null || related.isEmpty) return const {};

    final closed = closedAt(start, timeline);
    final newest = <String, Event>{};
    for (final event in related) {
      if (!responseTypes.contains(event.type)) continue;
      if (closed != null && event.originServerTs.isAfter(closed)) continue;
      final previous = newest[event.senderId];
      if (previous != null &&
          event.originServerTs.isBefore(previous.originServerTs)) {
        continue;
      }
      newest[event.senderId] = event;
    }

    return {
      for (final entry in newest.entries) entry.key: _answersOf(entry.value),
    };
  }

  static Set<String> _answersOf(Event response) {
    for (final key in responseTypes) {
      final body = response.content[key];
      if (body is! Map) continue;
      final answers = body['answers'];
      if (answers is List) {
        return {
          for (final answer in answers)
            if (answer is String) answer,
        };
      }
    }
    return const {};
  }

  /// When the poll was closed, or null while it is still open.
  static DateTime? closedAt(Event start, Timeline timeline) {
    final related = _related(start, timeline);
    if (related == null || related.isEmpty) return null;

    final redactLevel =
        start.room
            .getState(EventTypes.RoomPowerLevels)
            ?.content
            .tryGet<int>('redact') ??
        50;

    DateTime? closed;
    for (final event in related) {
      if (!_isEndEvent(event)) continue;
      // MSC3381 lets only the creator, or someone who may redact other
      // voters' messages, close a poll. Anything else is noise.
      if (event.senderId != start.senderId &&
          event.senderFromMemoryOrFallback.powerLevel.level < redactLevel) {
        Logs().w(
          '[Poll] Ignoring poll end from ${event.senderId}: no permission',
        );
        continue;
      }
      if (closed == null || event.originServerTs.isBefore(closed)) {
        closed = event.originServerTs;
      }
    }
    return closed;
  }

  static bool _isEndEvent(Event event) {
    for (final key in endTypes) {
      if (event.content[key] is Map) return true;
    }
    return false;
  }

  static Set<Event>? _related(Event start, Timeline timeline) =>
      timeline.aggregatedEvents[start.eventId]?[RelationshipTypes.reference];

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
