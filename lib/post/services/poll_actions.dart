import '/post/models/poll_view.dart';

import 'package:matrix/matrix.dart';

/// The two events a poll is voted on and closed with.
///
/// The SDK has the same two calls, but they insist on the unstable
/// `org.matrix.msc3381.poll.start` identifier and throw on a poll that arrived
/// under the stable `m.poll.*` one, which is what Element writes. So the
/// writing lives here, and it answers in whichever family the poll itself
/// arrived in — see [PollView.stable] — because a response that names the
/// wrong identifiers is a vote nobody counts.
class PollActions {
  const PollActions(this._event, this._poll);

  final Event _event;
  final PollView _poll;

  /// A vote. Sending a second one replaces the first: MSC3381 counts only the
  /// newest event per voter, which is how changing your mind works.
  Future<EventId?> vote(List<String> answerIds) => _send(
    type: _poll.responseType,
    keys: PollView.responseTypes,
    payload: {'answers': answerIds},
  );

  /// Closing the poll. Only its creator or somebody who may redact other
  /// voters' messages may do that, which is the same rule
  /// [PollView.closedAt] applies when reading one back.
  Future<EventId?> close() => _send(
    type: _poll.endType,
    keys: PollView.endTypes,
    payload: const <String, Object?>{},
  );

  Future<EventId?> _send({
    required String type,
    required List<String> keys,
    required Map<String, Object?> payload,
  }) {
    return _event.room.sendEvent({
      'm.relates_to': {
        'rel_type': RelationshipTypes.reference,
        'event_id': _event.eventId,
      },
      // The body goes out under both spellings, so a client keyed on the
      // other family still counts it. Only the event type picks a side.
      for (final key in keys) key: payload,
    }, type: type);
  }
}
