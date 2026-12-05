import '/post/widgets/recent_emoji_row.dart';
import '/shared/constants.dart';

import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';
import 'package:go_router/go_router.dart';

import 'package:emoji_picker_flutter/emoji_picker_flutter.dart';
import 'package:flutter/foundation.dart' as foundation;

import 'dart:async';

mixin IconPicker {
  Future<void> pickIcon(
    BuildContext context,
    Event event, {
    Event? postEvent,
  }) async {
    // fallack method. Not pritty
    await showDialog<void>(
      //isScrollControlled: false,
      context: context,
      builder: (BuildContext subcontext) {
        final client = event.room.client;

        void react(String emoji) {
          unawaited(event.room.sendReaction(event.eventId, emoji));
          // Account data, not device storage: this is what makes the same short
          // list appear on the user's other devices, and there is no reason to
          // make a reaction wait for it.
          unawaited(
            client.addRecentEmoji(emoji).catchError((Object error) {
              debugPrint('[Emoji] could not record the recent emoji: $error');
            }),
          );
          Navigator.of(subcontext).pop();
        }

        return Dialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 24),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                RecentEmojiRow(client: client, onPick: react),
                EmojiPicker(
                  config: Config(
                    height: 256,
                    emojiTextStyle: const TextStyle(
                      fontFamily: AppConstants.defaultEmojiFontFamily,
                      fontFamilyFallback: ["Noto Emoji"],
                    ),
                    checkPlatformCompatibility: true,
                    emojiViewConfig: EmojiViewConfig(
                      // Issue: https://github.com/flutter/flutter/issues/28894
                      emojiSizeMax:
                          28 *
                          (foundation.defaultTargetPlatform ==
                                  TargetPlatform.iOS
                              ? 1.20
                              : 1.0),
                    ),
                    viewOrderConfig: const ViewOrderConfig(
                      top: EmojiPickerItem.categoryBar,
                      middle: EmojiPickerItem.emojiView,
                      bottom: EmojiPickerItem.searchBar,
                    ),
                    skinToneConfig: const SkinToneConfig(),
                    categoryViewConfig: const CategoryViewConfig(),
                    bottomActionBarConfig: const BottomActionBarConfig(),
                    searchViewConfig: const SearchViewConfig(),
                  ),
                  onEmojiSelected: (category, emoji) => react(emoji.emoji),
                ),
              ],
            ),
          ),
        );
      },
    );

    if (!context.mounted) {
      return;
    }

    if (postEvent != null) {
      context.push('/room/${postEvent.roomId}/${postEvent.eventId}');
    } else {
      context.push('/room/${event.roomId}/${event.eventId}');
    }
  }
}
