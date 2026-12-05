import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
// Not exported from package:matrix/matrix.dart. The service subscribes to the
// controller itself, so the test uses the real one instead of pretending the
// type is something else.
import 'package:matrix/src/utils/cached_stream_controller.dart';
import 'package:mocktail/mocktail.dart';
import 'package:substitution/shared/services/substitution_service.dart';

class MockClient extends Mock implements Client {}

class MockRoom extends Mock implements Room {}

class MockEvent extends Mock implements Event {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a late decryption wakes the feed, and only for its own room', () async {
    final client = MockClient();
    final trackedRoom = MockRoom();
    final decrypted = CachedStreamController<Event>();

    when(() => client.onSyncStatus).thenThrow(Exception('no sync in this test'));
    when(() => client.onDecryptedTimelineEvent).thenReturn(decrypted);
    when(() => trackedRoom.id).thenReturn(RoomId('!joined-sub:example.org'));
    when(() => trackedRoom.membership).thenReturn(Membership.join);
    when(() => trackedRoom.roomAccountData).thenReturn({
      'substitution': BasicEvent(
        type: 'substitution',
        content: {'joined': true},
      ),
    });
    when(() => client.rooms).thenReturn([trackedRoom]);

    final service = SubstitutionService(client);
    await service.debugRefreshFromLocalRooms();

    var notifications = 0;
    service.addListener(() => notifications++);

    // A room key landing for a room the feed does not follow must not redraw it.
    final elsewhere = MockEvent();
    when(() => elsewhere.roomId).thenReturn(RoomId('!elsewhere:example.org'));
    decrypted.add(elsewhere);
    await pumpEventQueue();
    expect(notifications, 0);

    // The same event in a followed feed room is exactly what the placeholder
    // post was waiting for.
    final tracked = MockEvent();
    when(() => tracked.roomId).thenReturn(RoomId('!joined-sub:example.org'));
    decrypted.add(tracked);
    await pumpEventQueue();
    expect(notifications, 1);
  });
}
