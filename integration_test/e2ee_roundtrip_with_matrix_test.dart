import 'dart:async';
import 'dart:io' as dart_io;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:matrix/matrix.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:substitution/shared/services/crypto_backend.dart';

import 'helpers/integration_test_helper.dart'
    show effectiveMatrixServer, skipIfNoMatrix;

/// Repeats [probe] until it returns something other than null.
///
/// Needed because the steps below are driven by homeserver traffic (invites, to-device
/// Olm messages, syncs) that arrives on its own schedule. `integration_test` runs against a
/// live binding, so real timers fire here.
Future<T?> pollAsync<T>(
  Future<T?> Function() probe, {
  Duration timeout = const Duration(seconds: 90),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    final value = await probe();
    if (value != null) return value;
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  return null;
}

Future<MatrixSdkDatabase> _openSdkDatabase(String name) async {
  if (kIsWeb) {
    // IndexedDB-backed. A device from an earlier run may linger, which is fine: a fresh
    // login still has to do the whole key bootstrap from scratch.
    return MatrixSdkDatabase.init(name);
  }

  if (defaultTargetPlatform == TargetPlatform.linux) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }

  final appDocDir = await getApplicationDocumentsDirectory();
  final file = dart_io.File('${appDocDir.path}/$name.db');
  if (await file.exists()) {
    await file.delete();
  }
  final database = await openDatabase(
    file.path,
    version: 1,
    onCreate: (db, v) => db.execute(
      'CREATE TABLE clients (id TEXT PRIMARY KEY, homeserver_url TEXT, token TEXT, user_id TEXT)',
    ),
  );
  return MatrixSdkDatabase.init(name, database: database);
}

Future<Client> _loginAs(
  String label,
  String user,
  String password,
  Uri homeserver,
) async {
  final client = Client(label, database: await _openSdkDatabase(label));
  await client.init();
  await client.checkHomeserver(homeserver);
  await client.login(
    LoginType.mLoginPassword,
    identifier: AuthenticationUserIdentifier(user: user),
    password: password,
  );
  // Both sides need a live sync: Olm session establishment rides on to-device events.
  unawaited(client.sync());
  return client;
}

Future<void> _dispose(Client? client) async {
  if (client == null) return;
  try {
    client.abortSync();
    await client.dispose(closeDatabase: true);
  } catch (e) {
    debugPrint('E2EE: cleanup warning: $e');
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const matrixServer = String.fromEnvironment(
    'MATRIX_SERVER',
    defaultValue: 'http://localhost:8008',
  );
  const senderUser = String.fromEnvironment(
    'MATRIX_TEST_USER',
    defaultValue: 'testuser1',
  );
  const receiverUser = 'testuser2';
  const testPassword = String.fromEnvironment(
    'MATRIX_TEST_PASSWORD',
    defaultValue: 'testpass123',
  );

  group('End-to-end encryption', () {
    Client? sender;
    Client? receiver;

    tearDown(() async {
      await _dispose(sender);
      sender = null;
      await _dispose(receiver);
      receiver = null;
    });

    testWidgets('vodozemac loads in the isolate that builds Encryption', (
      tester,
    ) async {
      if (!await skipIfNoMatrix(matrixServer: matrixServer)) return;

      expect(
        await CryptoBackend.ensureReady(),
        isTrue,
        reason:
            'Without vodozemac the matrix SDK leaves Client.encryption null and every '
            'encrypted room silently stays undecryptable. On web run '
            'scripts/fetch_vodozemac_web.sh to vendor web/pkg/.',
      );
    });

    testWidgets('a Megolm message survives the trip between two devices', (
      tester,
    ) async {
      if (!await skipIfNoMatrix(matrixServer: matrixServer)) return;

      final homeserver = Uri.parse(effectiveMatrixServer(matrixServer));
      sender = await _loginAs(
        'E2eeSender',
        senderUser,
        testPassword,
        homeserver,
      );
      receiver = await _loginAs(
        'E2eeReceiver',
        receiverUser,
        testPassword,
        homeserver,
      );

      // The regression guard: Encryption is only built while vodozemac is initialized.
      expect(
        sender!.encryptionEnabled,
        isTrue,
        reason: 'sender has no Encryption object',
      );
      expect(
        receiver!.encryptionEnabled,
        isTrue,
        reason: 'receiver has no Encryption object',
      );

      final stamp = DateTime.now().millisecondsSinceEpoch;
      final roomId = await sender!.createRoom(
        name: 'e2ee-roundtrip-$stamp',
        preset: CreateRoomPreset.trustedPrivateChat,
        invite: [receiver!.userID!],
        initialState: [
          StateEvent(
            content: {'algorithm': AlgorithmTypes.megolmV1AesSha2},
            type: EventTypes.Encryption,
          ),
        ],
      );
      final senderRoom = sender!.getRoomById(RoomId(roomId))!;

      final encrypted = await pollAsync(
        () async => senderRoom.encrypted ? true : null,
      );
      expect(
        encrypted,
        isTrue,
        reason: 'm.room.encryption never showed up in the room state',
      );

      final receiverRoom = await pollAsync(() async {
        final room = receiver!.getRoomById(RoomId(roomId));
        if (room == null) return null;
        if (room.membership != Membership.join) await room.join();
        return room.membership == Membership.join ? room : null;
      });
      expect(receiverRoom, isNotNull, reason: 'receiver never joined the room');
      expect(receiverRoom!.encrypted, isTrue);

      final marker = 'E2EE_ROUNDTRIP_${stamp}_body';
      await senderRoom.sendTextEvent(marker);

      // Decrypting needs the Olm handshake plus the forwarded Megolm session, so this is a
      // real E2EE round-trip, not a local echo.
      final decrypted = await pollAsync(() async {
        final timeline = await receiverRoom.getTimeline();
        for (final event in timeline.events) {
          if (event.body == marker) return event;
        }
        return null;
      }, timeout: const Duration(minutes: 3));

      expect(
        decrypted,
        isNotNull,
        reason:
            'the Megolm payload never decrypted on the receiver — check key sharing '
            'and that both devices uploaded keys',
      );
      debugPrint('✓ E2EE: encrypted message decrypted by the second device');
    }, timeout: const Timeout(Duration(minutes: 12)));
  });
}
