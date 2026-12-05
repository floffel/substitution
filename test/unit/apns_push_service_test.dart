import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:substitution/shared/services/apns_push_service.dart';

import '../helpers/test_helpers.dart';

const String token = 'a1b2c3d4e5f60718293a4b5c6d7e8f90';

void main() {
  setUpTestInfrastructure();

  late Client matrix;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    registerFallbackValue(
      Pusher(
        appId: 'fallback',
        pushkey: 'fallback',
        appDisplayName: 'fallback',
        deviceDisplayName: 'fallback',
        kind: 'http',
        lang: 'en',
        data: PusherData(
          url: Uri.parse('https://fallback.example'),
          format: '',
        ),
      ),
    );

    matrix = MockClient();
    when(() => matrix.isLogged()).thenReturn(true);
    when(() => matrix.deviceName).thenReturn('iPhone');
    when(() => matrix.postPusher(any(), append: any(named: 'append')))
        .thenAnswer((_) async {});
    when(() => matrix.deletePusher(any())).thenAnswer((_) async {});
  });

  group('ApnsPushService.normalizeGateway', () {
    test('treats a bare host as https', () {
      expect(
        ApnsPushService.normalizeGateway('push.example.org'),
        Uri.parse('https://push.example.org'),
      );
    });

    test('keeps a scheme and port the user spelled out', () {
      expect(
        ApnsPushService.normalizeGateway('http://push.local:5000'),
        Uri.parse('http://push.local:5000'),
      );
    });

    test('keeps only the origin, because the path is fixed by the spec', () {
      expect(
        ApnsPushService.normalizeGateway(
          ' https://push.example.org/_matrix/push/v1/notify?x=1#f ',
        ),
        Uri.parse('https://push.example.org'),
      );
    });

    test('refuses everything that cannot be a gateway', () {
      expect(ApnsPushService.normalizeGateway(''), isNull);
      expect(ApnsPushService.normalizeGateway('   '), isNull);
      expect(
        ApnsPushService.normalizeGateway('ftp://push.example.org'),
        isNull,
      );
      expect(
        ApnsPushService.normalizeGateway('ssh://user@push.example.org'),
        isNull,
      );
      expect(ApnsPushService.normalizeGateway('not a url'), isNull);
    });
  });

  group('ApnsPushService.publishPusher', () {
    test('registers this device as an ordinary event_id_only pusher', () async {
      final published = await ApnsPushService.publishPusher(
        matrix,
        token: token,
        gateway: Uri.parse('https://push.example.org'),
      );
      expect(published, isTrue);

      final captured = verify(
        () => matrix.postPusher(
          captureAny(),
          append: captureAny(named: 'append'),
        ),
      ).captured;
      final pusher = captured.first as Pusher;
      final append = captured.last as bool;

      // A gateway picks its APNs credentials by bundle identifier, so the app id
      // is not free to choose here.
      expect(pusher.appId, 'art.substitution.substitution');
      expect(pusher.pushkey, token);
      expect(pusher.kind, 'http');
      expect(pusher.data.url, Uri.parse('https://push.example.org'));
      expect(pusher.data.format, 'event_id_only');
      // Replaces whatever this device had registered instead of stacking a second
      // pusher up behind it.
      expect(append, isFalse);
    });

    test('remembers the pushkey so it can be withdrawn later', () async {
      await ApnsPushService.publishPusher(
        matrix,
        token: token,
        gateway: Uri.parse('https://push.example.org'),
      );
      expect(await ApnsPushService.storedPushkey(), token);
    });

    test('does nothing without a session or without a token', () async {
      when(() => matrix.isLogged()).thenReturn(false);
      expect(
        await ApnsPushService.publishPusher(
          matrix,
          token: token,
          gateway: Uri.parse('https://push.example.org'),
        ),
        isFalse,
      );

      when(() => matrix.isLogged()).thenReturn(true);
      expect(
        await ApnsPushService.publishPusher(
          matrix,
          token: '',
          gateway: Uri.parse('https://push.example.org'),
        ),
        isFalse,
      );

      verifyNever(() => matrix.postPusher(any(), append: any(named: 'append')));
    });

    test('reports a refused pusher instead of throwing', () async {
      when(() => matrix.postPusher(any(), append: any(named: 'append')))
          .thenThrow(Exception('gateway unreachable'));

      expect(
        await ApnsPushService.publishPusher(
          matrix,
          token: token,
          gateway: Uri.parse('https://push.example.org'),
        ),
        isFalse,
      );
      // Nothing stored, so nothing is claimed to be registered.
      expect(await ApnsPushService.storedPushkey(), isNull);
    });
  });

  group('ApnsPushService.stop', () {
    test('withdraws the pusher before the session goes', () async {
      SharedPreferences.setMockInitialValues({
        'apns_pushkey': token,
        'apns_gateway': 'https://push.example.org',
      });

      await ApnsPushService.stop(matrix);

      final captured = verify(() => matrix.deletePusher(captureAny())).captured;
      final pusherId = captured.single as PusherId;
      expect(pusherId.appId, 'art.substitution.substitution');
      expect(pusherId.pushkey, token);
      expect(await ApnsPushService.storedPushkey(), isNull);
      // The next login on this device should not have to be told twice.
      expect(await ApnsPushService.gateway(), 'https://push.example.org');
    });

    test('is quiet when nothing was ever registered', () async {
      await ApnsPushService.stop(matrix);
      verifyNever(() => matrix.deletePusher(any()));
    });
  });

  group('ApnsPushService.disable', () {
    test('forgets the gateway, which is the switch on iOS', () async {
      SharedPreferences.setMockInitialValues({
        'apns_pushkey': token,
        'apns_gateway': 'https://push.example.org',
      });

      await ApnsPushService.disable(matrix);

      expect(await ApnsPushService.gateway(), isNull);
      expect(await ApnsPushService.storedPushkey(), isNull);
      verify(() => matrix.deletePusher(any())).called(1);
    });
  });

  group('ApnsPushService.enable', () {
    test('leaves nothing behind where there is no APNs', () async {
      // The test host has no Apple layer to register with.
      expect(await ApnsPushService.enable(matrix, 'push.example.org'), isFalse);
      expect(await ApnsPushService.gateway(), isNull);
      verifyNever(() => matrix.postPusher(any(), append: any(named: 'append')));
    });
  });
}
