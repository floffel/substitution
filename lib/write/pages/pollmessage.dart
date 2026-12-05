import '/write/mixins/send_with_retry.dart';
import '/write/widgets/room_header.dart';
import '/shared/mixins/matrix_essentials.dart';

import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';
import 'package:easy_localization/easy_localization.dart';

/// One answer line, with the id that will go into the poll start event.
class _AnswerField {
  _AnswerField(this.id, this.controller);

  /// Stable across edits: deleting an answer must not renumber the ones below
  /// it, or a voter could point at the wrong option.
  final String id;
  final TextEditingController controller;

  void dispose() => controller.dispose();
}

@immutable
class PollMessageWrite extends StatefulWidget {
  const PollMessageWrite({super.key, required this.roomId});

  final String roomId;

  @override
  PollMessageWriteState createState() => PollMessageWriteState();
}

class PollMessageWriteState extends State<PollMessageWrite>
    with MatrixEssentials, SendWithRetry {
  /// MSC3381 caps a poll at twenty answers, and the SDK refuses to send more.
  static const int _maxAnswers = 20;
  static const int _minAnswers = 2;

  Room? get room => client.getRoomById(RoomId(widget.roomId));

  final TextEditingController _questionController = TextEditingController();
  final List<_AnswerField> _answers = [
    _AnswerField('1', TextEditingController()),
    _AnswerField('2', TextEditingController()),
  ];

  /// Anonymous by default, which is what makes a poll on a social network
  /// safe to answer: nobody, not even the person who asked, sees who chose
  /// what until it closes.
  bool _anonymous = true;

  int _nextAnswerId = 3;

  bool get _questionFilled => _questionController.text.trim().isNotEmpty;

  bool get _enoughAnswers => _filledAnswers.length >= _minAnswers;

  List<PollAnswer> get _filledAnswers => [
    for (final answer in _answers)
      if (answer.controller.text.trim().isNotEmpty)
        PollAnswer(id: answer.id, mText: answer.controller.text.trim()),
  ];

  bool get _canSend => _questionFilled && _enoughAnswers;

  @override
  void initState() {
    super.initState();
    _questionController.addListener(_reflectQuestion);
  }

  void _reflectQuestion() => setState(() {});

  @override
  void dispose() {
    _questionController.removeListener(_reflectQuestion);
    _questionController.dispose();
    for (final answer in _answers) {
      answer.dispose();
    }
    super.dispose();
  }

  void _addAnswer() {
    if (_answers.length >= _maxAnswers) return;
    setState(() {
      final field = _AnswerField('$_nextAnswerId', TextEditingController());
      _nextAnswerId++;
      _answers.add(field);
    });
  }

  void _removeAnswer(_AnswerField field) {
    if (_answers.length <= _minAnswers) return;
    setState(() {
      _answers.remove(field);
      field.dispose();
    });
  }

  Future<void> _send() async {
    final question = _questionController.text.trim();
    final answers = _filledAnswers;
    if (question.isEmpty || answers.length < _minAnswers) return;

    // The composer only ever posts top level polls, so the SDK's own
    // `startPoll` is enough: it builds the question, the fallback body and
    // the answer ids, and refuses to send a malformed poll.
    // ignore: use_build_context_synchronously
    await sendWithRetry(
      // ignore: use_build_context_synchronously
      context: context,
      room: room!,
      client: client,
      loadingMessageKey: 'write.poll.send_start',
      errorMessageKey: 'write.poll.send_failed',
      successMessageKey: 'write.poll.send_complete',
      send: () async {
        final eventId = await room!.startPoll(
          question: question,
          answers: answers,
          kind: _anonymous ? PollKind.undisclosed : PollKind.disclosed,
        );
        return eventId;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (room != null) RoomHeaderWidget(room: room!),

          const SizedBox(height: 12),

          TextField(
            key: const Key('pollQuestionInput'),
            controller: _questionController,
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(
              labelText: 'write.poll.question_label'.tr(),
              hintText: 'write.poll.question_hint'.tr(),
              prefixIcon: const Icon(Icons.poll_rounded),
              border: const OutlineInputBorder(),
            ),
          ),

          const SizedBox(height: 12),

          Text(
            'write.poll.answers_label'.tr(),
            style: theme.textTheme.titleSmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),

          for (final answer in _answers)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('pollAnswerInput'),
                      controller: answer.controller,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        hintText: 'write.poll.answer_hint'.tr(),
                        prefixIcon: const Icon(
                          Icons.format_list_numbered_rounded,
                        ),
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: _answers.length > _minAnswers
                        ? () => _removeAnswer(answer)
                        : null,
                    icon: const Icon(Icons.remove_circle_outline_rounded),
                    tooltip: 'write.poll.remove_answer'.tr(),
                  ),
                ],
              ),
            ),

          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _answers.length < _maxAnswers ? _addAnswer : null,
              icon: const Icon(Icons.add_rounded, size: 18),
              label: Text('write.poll.add_answer'.tr()),
            ),
          ),

          SwitchListTile(
            value: _anonymous,
            onChanged: (value) => setState(() => _anonymous = value),
            title: Text('write.poll.anonymous_label'.tr()),
            subtitle: Text('write.poll.anonymous_hint'.tr()),
            secondary: Icon(
              _anonymous
                  ? Icons.visibility_off_rounded
                  : Icons.visibility_rounded,
              color: colorScheme.onSurfaceVariant,
            ),
            contentPadding: EdgeInsets.zero,
          ),

          const SizedBox(height: 8),

          FilledButton.icon(
            key: const Key('pollSendButton'),
            onPressed: _canSend ? _send : null,
            icon: const Icon(Icons.send_rounded),
            label: Text('write.poll.send_button'.tr()),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
          ),

          if (!_canSend)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'write.poll.needs_input'.tr(),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
            ),
        ],
      ),
    );
  }
}
