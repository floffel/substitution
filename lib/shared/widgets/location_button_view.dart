import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/foundation.dart' show Factory;
import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/services.dart';

/// Labels the system location button may show. Mirrors
/// `android.app.permissionui.LocationButtonSession.TEXT_TYPE_*`.
class LocationButtonTextType {
  LocationButtonTextType._();

  static const int none = 0;
  static const int preciseLocation = 1;
  static const int usePreciseLocation = 2;
  static const int sharePreciseLocation = 3;
  static const int nearMyPreciseLocation = 4;
  static const int nearYourPreciseLocation = 5;
}

/// Embeds the Android 17 system location button.
///
/// The button is drawn by a trusted system process and embedded through a surface-backed
/// platform view, so it needs hybrid composition (`initSurfaceAndroidView`). Styling is the
/// only influence the app has; the location icon and the font scale stay under system control
/// on purpose. [onPermissionResult] fires when the user taps the button and answers the
/// system's one-time grant prompt.
class LocationButtonView extends StatefulWidget {
  const LocationButtonView({
    super.key,
    required this.onPermissionResult,
    this.onError,
    this.textType = LocationButtonTextType.sharePreciseLocation,
    this.height = 48,
  });

  final ValueChanged<bool> onPermissionResult;
  final void Function(String code, String message)? onError;
  final int textType;
  final double height;

  @override
  State<LocationButtonView> createState() => _LocationButtonViewState();
}

class _LocationButtonViewState extends State<LocationButtonView> {
  static const String _viewType = 'art.substitution/location_button';

  AndroidViewController? _controller;
  MethodChannel? _events;

  @override
  void dispose() {
    _events?.setMethodCallHandler(null);
    _controller?.dispose();
    super.dispose();
  }

  void _onCreated(int id) {
    _events = MethodChannel('$_viewType/$id')..setMethodCallHandler(_handleEvent);
  }

  Future<void> _handleEvent(MethodCall call) async {
    switch (call.method) {
      case 'onPermissionResult':
        widget.onPermissionResult(call.arguments == true);
      case 'onError':
        final args = call.arguments;
        if (args is Map) {
          widget.onError?.call(
            '${args['code'] ?? 'unknown'}',
            '${args['message'] ?? ''}',
          );
        }
    }
  }

  Map<String, Object> _creationParams(ColorScheme colorScheme, double devicePixelRatio) {
    double px(double logicalPixels) => logicalPixels * devicePixelRatio;

    return <String, Object>{
      'textType': widget.textType,
      'backgroundColor': colorScheme.primary.toARGB32(),
      'textColor': colorScheme.onPrimary.toARGB32(),
      'iconTint': colorScheme.onPrimary.toARGB32(),
      'cornerRadiusPx': px(12),
      'pressedCornerRadiusPx': px(18),
      'paddingLeftPx': px(12).round(),
      'paddingTopPx': px(8).round(),
      'paddingRightPx': px(12).round(),
      'paddingBottomPx': px(8).round(),
    };
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);

    return SizedBox(
      height: widget.height,
      child: PlatformViewLink(
        viewType: _viewType,
        surfaceFactory:
            (context, controller) => AndroidViewSurface(
              controller: controller as AndroidViewController,
              gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
              hitTestBehavior: PlatformViewHitTestBehavior.opaque,
            ),
        onCreatePlatformView: (params) {
          final controller = PlatformViewsService.initSurfaceAndroidView(
            id: params.id,
            viewType: _viewType,
            layoutDirection: TextDirection.ltr,
            creationParams: _creationParams(colorScheme, devicePixelRatio),
            creationParamsCodec: const StandardMessageCodec(),
            onFocus: () => params.onFocusChanged(true),
          );
          controller.addOnPlatformViewCreatedListener(params.onPlatformViewCreated);
          controller.addOnPlatformViewCreatedListener(_onCreated);
          _controller = controller;
          controller.create();
          return controller;
        },
      ),
    );
  }
}
