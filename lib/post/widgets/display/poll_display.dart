import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';
import 'package:easy_localization/easy_localization.dart';

import 'dart:async';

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

/// An `m.poll.start` post: the question, the answers, and the live tally.
class PollDisplay extends StatefulWidget {
  const PollDisplay({super.key, required this.event, this.timeline});

  final Event event;

  /// Needed for the aggregated responses; without it the poll renders as
  /// unanswered.
  final Timeline? timeline;

  @override
  State<PollDisplay> createState() => _PollDisplayState();
}

class _PollDisplayState extends State<PollDisplay> {
  /// Answers the voter has tapped but not sent yet. Only used by multiple
  /// choice polls; single choice ones vote on tap.
  Set<String> _selected = {};
  bool _sending = false;

  Room get _room => widget.event.room;

  Client get _client => _room.client;

  bool get _isPollStart => widget.event.type == PollEventContent.startType;

  Timeline? get _timeline => widget.timeline;

  @override
  void initState() {
    super.initState();
    if (_isPollStart && _timeline != null) {
      unawaited(_fetchResponses());
    }
  }

  /// Responses live as separate events, which a paged timeline does not always
  /// hold. The SDK coalesces and caches the request, so this is cheap even when
  /// every poll on the feed asks for it.
  Future<void> _fetchResponses() async {
    try {
      await widget.event.fetchPollResponses(_timeline!);
    } catch (e) {
      debugPrint('[Poll] could not load responses: $e');
      return;
    }
    if (mounted) setState(() {});
  }

  Future<void> _sendVote(List<String> answers) async {
    if (_sending) return;
    setState(() => _sending = true);
    try {
      await widget.event.answerPoll(answers);
    } catch (e) {
      debugPrint('[Poll] vote failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('post.poll.vote_failed'.tr())));
      }
    }
    if (mounted) {
      setState(() {
        _sending = false;
        _selected = {};
      });
    }
  }

  Future<void> _endPoll() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('post.poll.end_title'.tr()),
        content: Text('post.poll.end_body'.tr()),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text('cancel'.tr()),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text('post.poll.end_confirm'.tr()),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      await widget.event.endPoll();
    } catch (e) {
      debugPrint('[Poll] could not end the poll: $e');
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('post.poll.end_failed'.tr())));
      }
    }
  }

  /// "3 votes", or "Closed - 3 votes" once it is over.
  ///
  /// The `_one`/`_other` keys use the CLDR naming that easy_localization uses
  /// for plurals, but the choice between them happens here: its `plural()`
  /// helper reads the locale before one is loaded and throws in a widget test.
  String _votesLabel(int voters, {required bool ended}) {
    final state = ended ? 'closed' : 'open';
    final plural = voters == 1 ? 'one' : 'other';
    return 'post.poll.${state}_$plural'.tr(args: ['$voters']);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final poll = PollView.fromContent(widget.event.content);
    if (poll == null || !_isPollStart) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
        child: Text('post.widgets.unsupported_message'.tr()),
      );
    }

    final timeline = _timeline;
    final responses = timeline == null
        ? const <String, Set<String>>{}
        : widget.event.getPollResponses(timeline);
    final ended =
        timeline != null && widget.event.getPollHasBeenEnded(timeline);
    final myAnswers = responses[_client.userID] ?? const <String>{};
    final counts = PollView.tally(poll.options, responses);
    final voters = responses.length;
    final topCount = counts.isEmpty
        ? 0
        : counts.values.reduce((a, b) => a > b ? a : b);
    // An anonymous poll keeps its numbers to itself until it is closed, which
    // is the whole reason to choose that kind.
    final showCounts = ended || poll.isDisclosed;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16.0, 12.0, 16.0, 8.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.poll_rounded, size: 18, color: colorScheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  poll.question,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          if (poll.isMultipleChoice)
            Padding(
              padding: const EdgeInsets.only(top: 2.0),
              child: Text(
                'post.poll.multiple_hint'.tr(args: ['${poll.maxSelections}']),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          const SizedBox(height: 10),

          for (final option in poll.options)
            _PollOptionRow(
              option: option,
              poll: poll,
              isSelected:
                  myAnswers.contains(option.id) ||
                  _selected.contains(option.id),
              isOwnChoice: myAnswers.contains(option.id),
              isWinner:
                  showCounts && topCount > 0 && counts[option.id] == topCount,
              share: showCounts && voters > 0
                  ? (counts[option.id] ?? 0) / voters
                  : 0.0,
              count: counts[option.id] ?? 0,
              showCount: showCounts,
              enabled: !ended && !_sending,
              onTap: () {
                if (poll.isMultipleChoice) {
                  setState(() {
                    _selected.contains(option.id)
                        ? _selected.remove(option.id)
                        : _selected.add(option.id);
                  });
                  return;
                }
                _sendVote([option.id]);
              },
            ),

          if (poll.isMultipleChoice && !ended && _selected.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8.0),
              child: FilledButton.icon(
                onPressed: _sending
                    ? null
                    : () => _sendVote(_selected.toList()),
                icon: const Icon(Icons.how_to_vote_rounded, size: 18),
                label: Text('post.poll.vote_button'.tr()),
              ),
            ),

          const SizedBox(height: 6),
          Row(
            children: [
              Icon(
                ended ? Icons.lock_clock : Icons.how_to_vote_outlined,
                size: 14,
                color: colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  _votesLabel(voters, ended: ended),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              if (!showCounts)
                Flexible(
                  child: Text(
                    'post.poll.hidden_hint'.tr(),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),

          if (!ended &&
              (widget.event.senderId == _client.userID || _room.canRedact))
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: _endPoll,
                icon: const Icon(Icons.stop_circle_outlined, size: 18),
                label: Text('post.poll.end_button'.tr()),
              ),
            ),
        ],
      ),
    );
  }
}

/// One answer line: the label, the vote share behind it, and the count.
class _PollOptionRow extends StatelessWidget {
  const _PollOptionRow({
    required this.option,
    required this.poll,
    required this.isSelected,
    required this.isOwnChoice,
    required this.isWinner,
    required this.share,
    required this.count,
    required this.showCount,
    required this.enabled,
    required this.onTap,
  });

  final PollOption option;
  final PollView poll;
  final bool isSelected;
  final bool isOwnChoice;
  final bool isWinner;
  final double share;
  final int count;
  final bool showCount;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final fillColor = isWinner
        ? colorScheme.primary.withValues(alpha: 0.22)
        : colorScheme.surfaceContainerHighest;

    return Padding(
      padding: const EdgeInsets.only(bottom: 6.0),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: enabled ? onTap : null,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Stack(
            children: [
              if (showCount && share > 0)
                Positioned.fill(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FractionallySizedBox(
                      widthFactor: share.clamp(0.0, 1.0),
                      child: ColoredBox(color: fillColor),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12.0,
                  vertical: 10.0,
                ),
                child: Row(
                  children: [
                    Icon(
                      poll.isMultipleChoice
                          ? (isSelected
                                ? Icons.check_box_rounded
                                : Icons.check_box_outline_blank_rounded)
                          : (isSelected
                                ? Icons.radio_button_checked_rounded
                                : Icons.radio_button_unchecked_rounded),
                      size: 20,
                      color: isSelected
                          ? colorScheme.primary
                          : colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        option.text,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: isOwnChoice
                              ? FontWeight.w600
                              : FontWeight.normal,
                        ),
                      ),
                    ),
                    if (showCount)
                      Text(
                        '$count',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                          fontWeight: isWinner
                              ? FontWeight.w600
                              : FontWeight.normal,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
