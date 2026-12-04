import 'package:flutter_test/flutter_test.dart';
import 'package:substitution/shared/services/crypto_backend.dart';

void main() {
  group('CryptoBackend', () {
    // Whether the host running this test has the vodozemac library built is an environment
    // detail, so these tests pin the contract around it: report, degrade, never hang.
    test(
      'ensureReady() reports the state the matrix SDK gates encryption on',
      () async {
        final ready = await CryptoBackend.ensureReady();

        expect(ready, isA<bool>());
        expect(ready, CryptoBackend.isReady);
      },
    );

    test('ensureReady() is safe to call more than once', () async {
      final first = await CryptoBackend.ensureReady();
      final second = await CryptoBackend.ensureReady();

      expect(second, first);
      expect(CryptoBackend.isReady, first);
    });

    test(
      'a load attempt is bounded, so a missing library cannot hang startup',
      () async {
        final stopwatch = Stopwatch()..start();
        final ready = await CryptoBackend.ensureReady();
        stopwatch.stop();

        expect(ready, isA<bool>());
        // Well above the 15s load timeout, far below an indefinite wait.
        expect(stopwatch.elapsed.inSeconds, lessThan(30));
      },
    );
  });
}
