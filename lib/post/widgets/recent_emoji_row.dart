import '/shared/constants.dart';

import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';
import 'package:easy_localization/easy_localization.dart';

/// A one-line quick picker for the emojis this account reacts with most.
///
/// The counts come from `io.element.recent_emoji` account data, which Element
/// writes as well, so the row follows the user across their devices instead of
/// starting over on each one. On an account that has never reacted there is
/// nothing to show, and the widget renders nothing rather than a heading over
/// an empty line.
class RecentEmojiRow extends StatelessWidget {
  const RecentEmojiRow({super.key, required this.client, required this.onPick});

  /// How many emojis the row offers before it stops being scannable at a
  /// glance and just becomes a second grid.
  static const int maxItems = 12;

  final Client client;

  /// Called with the emoji the user tapped.
  final ValueChanged<String> onPick;

  /// The stored emojis ordered by usage count, most used first.
  ///
  /// The account data is a list of `[emoji, count]` pairs in whatever order
  /// the client that wrote them last happened to use, so the ordering happens
  /// here instead of trusting the wire order.
  @visibleForTesting
  static List<String> rank(Map<String, int> counts, {int limit = maxItems}) {
    final ordered = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return [for (final entry in ordered.take(limit)) entry.key];
  }

  @override
  Widget build(BuildContext context) {
    final counts = client.recentEmojis;
    final emojis = rank(counts);
    if (emojis.isEmpty) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'post.reactions.recent_label'.tr().toUpperCase(),
          style: theme.textTheme.labelSmall?.copyWith(
            fontWeight: FontWeight.w600,
            letterSpacing: 1.2,
            color: colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
          ),
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 4,
          children: [
            for (final emoji in emojis)
              IconButton(
                onPressed: () => onPick(emoji),
                tooltip: '$emoji × ${counts[emoji]}',
                icon: Text(
                  emoji,
                  style: const TextStyle(
                    fontSize: 22,
                    fontFamily: AppConstants.defaultEmojiFontFamily,
                    fontFamilyFallback: ["Noto Emoji"],
                  ),
                ),
              ),
          ],
        ),
        const Divider(height: 16),
      ],
    );
  }
}
