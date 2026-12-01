import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:substitution/shared/services/location_button.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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

    test('follows the Android platform version', () async {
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

    test('caches the answer for later rebuilds', () async {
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

    test('only ever asks for one-time precise location', () async {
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

    test('tracks the live session grant', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      mockNativeAnswer((call) async => true);
      expect(await LocationButton.isPreciseGranted(), isTrue);

      mockNativeAnswer((call) async => false);
      expect(await LocationButton.isPreciseGranted(), isFalse);
    });

    test('is asked again on every call instead of cached', () async {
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
