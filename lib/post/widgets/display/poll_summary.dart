import '/post/models/poll_view.dart';

import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';
import 'package:easy_localization/easy_localization.dart';

/// A poll somewhere it cannot be voted on: the icon and the question.
///
/// Neither the chat bubbles nor the room preview sheet holds the poll's
/// aggregated responses — the chat page does not keep relation events, and the
/// preview sheet only peeks into a room it is not joined to — where the
/// interactive card would promise a tally it cannot count and a vote that has
/// nowhere to go. Both state the question instead.
class PollSummary extends StatelessWidget {
  const PollSummary({
    super.key,
    required this.event,
    this.iconColor,
    this.textColor,
  });

  final Event event;

  /// Bubbles on an accent background pass their own foreground colors.
  final Color? iconColor;
  final Color? textColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final question = PollView.fromContent(event.content)?.question;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          Icons.poll_rounded,
          size: 18,
          color: iconColor ?? theme.colorScheme.onSurfaceVariant,
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            question?.isNotEmpty == true ? question! : 'chat.poll_message'.tr(),
            style: theme.textTheme.bodyMedium?.copyWith(color: textColor),
          ),
        ),
      ],
    );
  }
}
