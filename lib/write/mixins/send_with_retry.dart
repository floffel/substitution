import '/write/widgets/send_progress_dialog.dart';

import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:matrix/matrix.dart';
import 'package:easy_localization/easy_localization.dart';

/// Mixin that provides the shared send-with-retry loop used across all write
/// pages (text, emote, sticker, voice, file).
///
/// Usage:
/// ```dart
/// class _MyWriteState extends State<MyWrite> with SendWithRetry {
///   Future<void> _send() async {
///     await sendWithRetry(
///       context: context,
///       room: room!,
///       send: () => room!.sendEvent({...}),
///       loadingMessageKey: 'write.textmessage.send_start',
///       errorMessageKey: 'write.textmessage.send_failed',
///       successMessageKey: 'write.textmessage.send_complete',
///       threadRootEventId: eventThreadId,
///     );
///   }
/// }
/// ```
mixin SendWithRetry<T extends StatefulWidget> on State<T> {
  /// Runs [send] in a retry loop, showing loading / error dialogs until the
  /// operation succeeds or the user cancels.
  ///
  /// On success, navigates to the post page for [threadRootEventId] (if
  /// given) or to the room feed (if [roomId] is given), or to home.
  /// Pass [navigateOnSuccess] = false to skip navigation — useful for
  /// callers that batch multiple sends (e.g. uploading several files
  /// one at a time) and want to navigate only after the whole batch.
  ///
  /// Returns `true` if the send succeeded, `false` if the user cancelled.
  Future<bool> sendWithRetry({
    required BuildContext context,
    required Future<String?> Function() send,
    required String loadingMessageKey,
    required String errorMessageKey,
    required String successMessageKey,
    List<String> loadingArgs = const [],
    List<String> errorArgs = const [],
    String? threadRootEventId,
    String? roomId,
    Room? room,
    Client? client,
    bool navigateOnSuccess = true,
  }) async {
    // Capture context objects before entering the async retry loop.
    // ignore: use_build_context_synchronously
    final scavMsg = ScaffoldMessenger.of(context);
    // ignore: use_build_context_synchronously
    final goRouter = GoRouter.of(context);

    String? ret;
    bool userCancel = false;

    while (ret == null && !userCancel) {
      if (!mounted) return false;

      BuildContext? loadingDialogContext;
      showSendLoadingDialog(
        // ignore: use_build_context_synchronously
        context,
        messageKey: loadingMessageKey,
        args: loadingArgs,
        onBuilt: (dialogContext) => loadingDialogContext = dialogContext,
      );

      try {
        ret = await send();
      } catch (e) {
        debugPrint('SendWithRetry: error during send: $e');
        // ret stays null so the error dialog below is shown
      }

      if (loadingDialogContext?.mounted == true) {
        Navigator.of(loadingDialogContext!).pop();
      }

      if (ret == null) {
        if (!mounted) break;
        userCancel = await showSendErrorDialog(
          // ignore: use_build_context_synchronously
          context,
          errorMessageKey: errorMessageKey,
          errorArgs: errorArgs,
        );
      } else {
        if (mounted) {
          scavMsg.showSnackBar(SnackBar(content: Text(successMessageKey.tr())));
        }
      }
    }

    if (!userCancel && ret != null) {
      if (!mounted) return true;
      if (navigateOnSuccess) {
        if (threadRootEventId != null && client != null && room != null) {
          try {
            final answerEvent = Event.fromMatrixEvent(
              await client.getOneRoomEvent(room.id, threadRootEventId),
              room,
            );
            goRouter.go('/room/${answerEvent.room.id}/${answerEvent.eventId}');
          } catch (e) {
            debugPrint('SendWithRetry: failed to resolve thread root: $e');
            goRouter.go('/feed/${room.id}');
          }
        } else if (room != null) {
          goRouter.go('/feed/${room.id}');
        } else {
          goRouter.go('/');
        }
      }
      return true;
    }

    return false;
  }
}
