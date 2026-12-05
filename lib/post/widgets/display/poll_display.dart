import '/post/models/poll_view.dart';
import '/post/services/poll_actions.dart';

import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';
import 'package:easy_localization/easy_localization.dart';

import 'dart:async';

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
  /// Answers the voter has tapped but not sent yet, or null while they have
  /// not touched a multiple choice answer. Single choice polls vote on tap and
  /// never use this.
  Set<String>? _draft;
  bool _sending = false;

  Room get _room => widget.event.room;

  Client get _client => _room.client;

  bool get _isPollStart => PollView.isStartType(widget.event.type);

  Timeline? get _timeline => widget.timeline;

  /// The draft vote of a multiple choice poll. It starts out as the answers
  /// already on record, because a response event replaces the whole set rather
  /// than adding to it.
  Set<String> _openDraft(Map<String, Set<String>> responses) =>
      _draft ??= Set.of(responses[_client.userID] ?? const <String>{});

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
  ///
  /// This asks the timeline directly instead of calling the SDK's
  /// `fetchPollResponses`, which asserts on the unstable event type and would
  /// trip on a poll that Element wrote with the stable one.
  Future<void> _fetchResponses() async {
    try {
      await _timeline!.fetchAggregatedEvents(
        widget.event.eventId,
        RelationshipTypes.reference,
      );
    } catch (e) {
      debugPrint('[Poll] could not load responses: $e');
      return;
    }
    if (mounted) setState(() {});
  }

  Future<void> _sendVote(List<String> answers) async {
    final poll = PollView.fromContent(widget.event.content);
    if (poll == null || _sending || answers.isEmpty) return;
    setState(() => _sending = true);
    try {
      await PollActions(widget.event, poll).vote(answers);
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
        // Drop the draft so the card picks up the vote that just went out.
        _draft = null;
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
      final poll = PollView.fromContent(widget.event.content);
      if (poll == null) return;
      await PollActions(widget.event, poll).close();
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
        : PollView.votesOf(widget.event, timeline);
    final ended =
        timeline != null && PollView.closedAt(widget.event, timeline) != null;
    final myAnswers = responses[_client.userID] ?? const <String>{};
    final chosen = _draft ?? myAnswers;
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
              isSelected: chosen.contains(option.id),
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
                if (!poll.isMultipleChoice) {
                  _sendVote([option.id]);
                  return;
                }
                final draft = _openDraft(responses);
                setState(() {
                  if (draft.contains(option.id)) {
                    draft.remove(option.id);
                  } else if (draft.length < poll.maxSelections) {
                    // MSC3381 rejects a response with more answers than the
                    // poll allows, so the extra tap just does nothing.
                    draft.add(option.id);
                  }
                });
              },
            ),

          if (poll.isMultipleChoice &&
              !ended &&
              _draft != null &&
              _draft!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8.0),
              child: FilledButton.icon(
                onPressed: _sending ? null : () => _sendVote(_draft!.toList()),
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
