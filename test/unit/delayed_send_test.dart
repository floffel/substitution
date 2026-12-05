import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:matrix/matrix.dart';
import 'package:mocktail/mocktail.dart';
import 'package:substitution/shared/services/delayed_send.dart';

import '../helpers/test_helpers.dart';

GetVersionsResponse versions({bool delayed = true}) => GetVersionsResponse(
  versions: const ['v1.11'],
  unstableFeatures: {DelayedSend.capability: delayed},
);

void main() {
  setUpTestInfrastructure();

  late MockClient matrix;
  late MockRoom room;
  late List<http.BaseRequest> sent;
  late List<http.Response> replies;

  setUp(() {
    sent = [];
    replies = [];

    matrix = MockClient();
    when(() => matrix.baseUri).thenReturn(Uri.parse('http://localhost:8008/'));
    when(() => matrix.bearerToken).thenReturn('tok');
    when(() => matrix.generateUniqueTransactionId()).thenReturn('txn-42');
    when(() => matrix.getVersions()).thenAnswer((_) async => versions());
    when(() => matrix.httpClient).thenReturn(
      http_testing.MockClient((request) async {
        sent.add(request);
        return replies.removeAt(0);
      }),
    );

    room = MockRoom();
    when(() => room.id).thenReturn(RoomId('!room:localhost'));
    when(() => room.encrypted).thenReturn(false);
  });

  group('DelayedSend.advertised', () {
    test('needs the server to say yes', () {
      expect(DelayedSend.advertised(versions(delayed: true)), isTrue);
    });

    test('is false when the server says no or says nothing', () {
      expect(DelayedSend.advertised(versions(delayed: false)), isFalse);
      expect(
        DelayedSend.advertised(GetVersionsResponse(versions: const ['v1.11'])),
        isFalse,
      );
    });
  });

  group('DelayedSend.schedule', () {
    test(
      'sends nothing and defers to the caller in an encrypted room',
      () async {
        // A delayed body sits on the server before it is sent, and an encrypted
        // payload cannot be produced that early.
        when(() => room.encrypted).thenReturn(true);

        final delayId = await DelayedSend(matrix).schedule(room, {
          'msgtype': 'm.text',
          'body': 'hi',
        }, delay: const Duration(seconds: 5));

        expect(delayId, isNull);
        expect(sent, isEmpty);
      },
    );

    test('sends nothing when the homeserver has no MSC4140', () async {
      when(() => matrix.getVersions())
          .thenAnswer((_) async => versions(delayed: false));

      final delayId = await DelayedSend(matrix).schedule(room, {
        'msgtype': 'm.text',
        'body': 'hi',
      }, delay: const Duration(seconds: 5));

      expect(delayId, isNull);
      expect(sent, isEmpty);
    });

    test(
      'puts the message on the send endpoint with the delay attached',
      () async {
        replies.add(http.Response('{"delay_id":"d-1"}', 200));

        final delayId = await DelayedSend(matrix).schedule(room, {
          'msgtype': 'm.text',
          'body': 'undo me',
        }, delay: const Duration(seconds: 5));

        expect(delayId, 'd-1');
        final request = sent.single as http.Request;
        expect(request.method, 'PUT');
        // The room id has to survive the trip into the path; the colon is
        // encoded, the leading bang is not.
        expect(
          request.url.toString(),
          contains('/rooms/!room%3Alocalhost/send/m.room.message/txn-42'),
        );
        expect(request.url.queryParameters['org.matrix.msc4140.delay'], '5000');
        expect(request.headers['authorization'], 'Bearer tok');
        expect(jsonDecode(request.body), {
          'msgtype': 'm.text',
          'body': 'undo me',
        });
      },
    );

    test('gives up quietly when the server refuses the delay', () async {
      replies.add(
        http.Response(
          '{"errcode":"M_FORBIDDEN","error":"Sending delayed events is disabled"}',
          403,
        ),
      );

      expect(
        await DelayedSend(matrix).schedule(room, {
          'msgtype': 'm.text',
          'body': 'hi',
        }, delay: const Duration(seconds: 5)),
        isNull,
      );
    });

    test('gives up when the answer has no delay id to cancel later', () async {
      replies.add(http.Response(r'{"event_id":"$event"}', 200));

      expect(
        await DelayedSend(matrix).schedule(room, {
          'msgtype': 'm.text',
          'body': 'hi',
        }, delay: const Duration(seconds: 5)),
        isNull,
      );
    });

    test('gives up when the probe itself fails', () async {
      when(() => matrix.getVersions())
          .thenThrow(Exception('server unreachable'));

      expect(
        await DelayedSend(matrix).schedule(room, {
          'msgtype': 'm.text',
          'body': 'hi',
        }, delay: const Duration(seconds: 5)),
        isNull,
      );
    });
  });

  group('DelayedSend.cancel', () {
    test('posts the cancel action for the scheduled event', () async {
      replies.add(http.Response('{}', 200));

      await DelayedSend(matrix).cancel('d-1');

      final request = sent.single as http.Request;
      expect(request.method, 'POST');
      expect(
        request.url.path,
        endsWith('/org.matrix.msc4140/delayed_events/d-1'),
      );
      expect(jsonDecode(request.body), {'action': 'cancel'});
    });
  });
}
