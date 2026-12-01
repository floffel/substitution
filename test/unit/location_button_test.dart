import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:substitution/shared/services/location_button.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // The system location button is an Android platform API, so the tests that need a
  // native side to answer cannot run in a browser build. The tests that only assert
  // "no button here" keep running on web, where that is the real contract.
  const Object skipOnWeb = kIsWeb ? 'Android-only: no native side on web' : false;

  void testAndroidOnly(String description, dynamic Function() testBody) {
    test(description, testBody, skip: skipOnWeb);
  }

  const channel = MethodChannel('art.substitution/location_button');
  final messenger = TestDefaultBinaryMessengerBinding.instance
      .defaultBinaryMessenger;

  void mockNativeAnswer(Future<Object?>? Function(MethodCall call) handler) {
    messenger.setMockMethodCallHandler(channel, handler);
  }

  tearDown(() {
    LocationButton.reset();
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
  });

  group('LocationButton.isSupported', () {
    test('stays off on other platforms without asking the native side', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      var calls = 0;
      mockNativeAnswer((call) async {
        calls++;
        return true;
      });

      expect(await LocationButton.isSupported(), isFalse);
      expect(calls, 0);
    });

    testAndroidOnly('follows the Android platform version', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      mockNativeAnswer((call) async => true);
      expect(await LocationButton.isSupported(), isTrue);

      LocationButton.reset();
      mockNativeAnswer((call) async => false);
      expect(await LocationButton.isSupported(), isFalse);
    });

    test('is false when the build has no Android hook-up', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;

      expect(await LocationButton.isSupported(), isFalse);
    });

    test('is false when the native side reports a failure', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      mockNativeAnswer((call) async {
        throw PlatformException(code: 'unsupported');
      });

      expect(await LocationButton.isSupported(), isFalse);
    });

    testAndroidOnly('caches the answer for later rebuilds', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      var calls = 0;
      mockNativeAnswer((call) async {
        calls++;
        return true;
      });

      expect(await LocationButton.isSupported(), isTrue);
      expect(await LocationButton.isSupported(), isTrue);
      expect(calls, 1);
    });

    testAndroidOnly('only ever asks for one-time precise location', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final methods = <String>[];
      mockNativeAnswer((call) async {
        methods.add(call.method);
        return true;
      });

      await LocationButton.isSupported();
      expect(methods, ['isSupported']);
    });
  });

  group('LocationButton.isPreciseGranted', () {
    test('stays off on other platforms', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      mockNativeAnswer((call) async => true);

      expect(await LocationButton.isPreciseGranted(), isFalse);
    });

    testAndroidOnly('tracks the live session grant', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      mockNativeAnswer((call) async => true);
      expect(await LocationButton.isPreciseGranted(), isTrue);

      mockNativeAnswer((call) async => false);
      expect(await LocationButton.isPreciseGranted(), isFalse);
    });

    testAndroidOnly('is asked again on every call instead of cached', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      var calls = 0;
      mockNativeAnswer((call) async {
        calls++;
        return false;
      });

      await LocationButton.isPreciseGranted();
      await LocationButton.isPreciseGranted();
      expect(calls, 2);
    });

    test('is false when the build has no Android hook-up', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;

      expect(await LocationButton.isPreciseGranted(), isFalse);
    });
  });
}
