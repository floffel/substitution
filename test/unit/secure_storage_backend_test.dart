import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:substitution/shared/services/secure_storage_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SecureStorageBackend', () {
    test('offers the keystore hook to the database off the web', () {
      // IndexedDB already holds the session in the same trust domain as the
      // page, so mirroring it would be theatre; there is no keystore to mirror
      // into either.
      expect(SecureStorageBackend.forDatabase(), kIsWeb ? isNull : isNotNull);
    });

    test('degrades to the database instead of throwing', () async {
      // No plugin is registered in a unit test, so every call lands on the
      // missing-platform-channel path — the same shape as a device whose keystore
      // is unusable. The matrix SDK calls these hooks without catching errors
      // (`updateClientKeys` among them), so swallowing here is what keeps a
      // keystore problem from failing a login.
      final storage = SecureStorageBackend.forDatabase()!;

      expect(await storage.read('client_data_Substitution'), isNull);
      await storage.write('client_data_Substitution', '{"token":"x"}');
      await storage.delete('client_data_Substitution');
    }, skip: kIsWeb ? 'the web has no keystore to degrade' : false);
  });
}
