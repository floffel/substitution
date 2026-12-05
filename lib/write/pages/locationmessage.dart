import '/shared/services/location_button.dart';
import '/shared/widgets/location_button_view.dart';
import '/write/widgets/room_header.dart';
import '/write/widgets/reply_preview.dart';
import '/write/widgets/send_progress_dialog.dart';
import '/shared/utils/matrix_identifiers.dart';

import 'package:provider/provider.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:geolocator/geolocator.dart';
import 'package:easy_localization/easy_localization.dart';

@immutable
class LocationMessageWrite extends StatefulWidget {
  const LocationMessageWrite({super.key, required this.roomId, this.eventId});

  final String roomId;
  final String? eventId;

  @override
  LocationMessageWriteState createState() => LocationMessageWriteState();
}

class LocationMessageWriteState extends State<LocationMessageWrite> {
  Client get client => Provider.of<Client>(context, listen: false);
  Room? get room => client.getRoomById(RoomId(widget.roomId));
  Future<Event?> get event async =>
      widget.eventId == null || room == null
          ? null
          : Event.fromMatrixEvent(
            await client.getOneRoomEvent(widget.roomId, widget.eventId!),
            room!,
          );

  Future<({Event event, Event displayEvent})?> get eventData async {
    final e = await event;
    if (e == null) return null;
    final timeline = await e.room.getTimeline(eventContextId: e.eventId);
    return (event: e, displayEvent: e.getDisplayEvent(timeline));
  }

  final MapController _mapController = MapController();
  final TextEditingController _descriptionController = TextEditingController();

  // Default to a central location; updated when the user moves the pin or uses GPS
  LatLng _pinLocation = const LatLng(51.5, -0.09);
  bool _locationLoading = false;
  // MSC3488 asset type: the sender's own position while the pin still is
  // the GPS fix, a place as soon as the user drops it on the map.
  bool _pinIsSelf = false;
  // When the position was known, sent as the MSC3488 timestamp.
  DateTime? _pinCapturedAt;
  // Null until the platform has answered; the system location button only exists on 17+.
  bool? _systemButtonSupported;
  bool _showSystemButton = false;

  @override
  void dispose() {
    _mapController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  Future<void> _useCurrentLocation() async {
    setState(() => _locationLoading = true);

    bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('write.locationmessage.location_disabled'.tr()),
          ),
        );
      }
      setState(() => _locationLoading = false);
      return;
    }

    final buttonSupported =
        _systemButtonSupported ??= await LocationButton.isSupported();
    if (buttonSupported) {
      // Android 17 only hands out precise location through the system button, so a permission
      // prompt could never succeed here. Reuse the session if the button already granted it,
      // otherwise show the button and read the position once the user has answered it.
      if (await LocationButton.isPreciseGranted()) {
        await _readCurrentLocation();
        return;
      }
      setState(() {
        _locationLoading = false;
        _showSystemButton = true;
      });
      return;
    }

    if (!await _requestPermission()) return;
    await _readCurrentLocation();
  }

  /// The ordinary permission dialog, used on web, iOS, desktop and Android 16 and older.
  Future<bool> _requestPermission() async {
    LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
      if (permission == LocationPermission.denied) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('write.locationmessage.permission_denied'.tr()),
            ),
          );
        }
        setState(() => _locationLoading = false);
        return false;
      }
    }

    if (permission == LocationPermission.deniedForever) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'write.locationmessage.permission_denied_forever'.tr(),
            ),
          ),
        );
      }
      setState(() => _locationLoading = false);
      return false;
    }

    return true;
  }

  Future<void> _readCurrentLocation() async {
    try {
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 15),
        ),
      );
      final newLocation = LatLng(position.latitude, position.longitude);
      setState(() {
        _pinLocation = newLocation;
        _pinIsSelf = true;
        _pinCapturedAt = position.timestamp;
        _locationLoading = false;
      });
      _mapController.move(newLocation, 15.0);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('write.locationmessage.location_error'.tr())),
        );
      }
      setState(() => _locationLoading = false);
    }
  }

  void _handleSystemButtonResult(bool granted) {
    setState(() => _showSystemButton = false);

    if (!granted) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('write.locationmessage.permission_denied'.tr()),
          ),
        );
      }
      return;
    }

    _readCurrentLocation();
  }

  void _handleSystemButtonError(String code, String message) {
    debugPrint("Location button failed: $code ($message)");
    // The system renderer refused to draw the button (missing component, vendor build without
    // it). From now on this screen uses the regular permission dialog again.
    setState(() {
      _showSystemButton = false;
      _systemButtonSupported = false;
    });
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('write.locationmessage.system_button_unavailable'.tr()),
        ),
      );
    }
  }

  Future<void> _send() async {
    final scavMsg = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final goRouter = GoRouter.of(context);

    final description =
        _descriptionController.text.trim().isNotEmpty
            ? _descriptionController.text.trim()
            : 'write.locationmessage.default_body'.tr();
    final geoUri = 'geo:${_pinLocation.latitude},${_pinLocation.longitude}';

    String? ret;
    var eventThreadId = widget.eventId;
    bool userCancel = false;

    while (ret == null && !userCancel) {
      if (!mounted) return;

      showSendLoadingDialog(
        context,
        messageKey: 'write.locationmessage.send_start',
      );

      try {
        final currentEvent = await event;
        if (currentEvent?.relationshipType == RelationshipTypes.thread) {
          eventThreadId = currentEvent?.relationshipEventId;
        }

        // Use sendEvent directly (sendLocation lacks reply/thread support)
        ret = await room!.sendEvent(
          {
            'msgtype': MessageTypes.Location,
            'body': description,
            'geo_uri': geoUri,
            // MSC3488: where the position comes from and when it was known.
            // `geo_uri` stays for clients that never moved to the new
            // fields, and the asset type tells a reader whether this is a
            // person or a place.
            'org.matrix.msc3488.ts':
                (_pinCapturedAt ?? DateTime.now()).millisecondsSinceEpoch,
            'org.matrix.msc3488.location': {'uri': geoUri},
            'org.matrix.msc3488.asset': {
              'type': _pinIsSelf ? 'm.self' : 'm.pin',
            },
          },
          threadRootEventId: eventIdOrNull(eventThreadId),
          inReplyTo: currentEvent,
        );
      } catch (e) {
        debugPrint('Location send error: $e');
        // ret stays null so the error dialog below is shown
      }

      navigator.pop();

      if (ret == null) {
        if (!mounted) break;
        userCancel = await showSendErrorDialog(
          context,
          errorMessageKey: 'write.locationmessage.send_failed',
        );
      } else {
        if (mounted) {
          scavMsg.showSnackBar(
            SnackBar(content: Text('write.locationmessage.send_complete'.tr())),
          );
        }
      }
    }

    if (eventThreadId != null) {
      final answerEvent = Event.fromMatrixEvent(
        await client.getOneRoomEvent(widget.roomId, eventThreadId),
        room!,
      );
      goRouter.go('/room/${answerEvent.room.id}/${answerEvent.eventId}');
    } else if (room != null) {
      goRouter.go('/feed/${room!.id}');
    } else {
      goRouter.go('/');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.eventId != null || room != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.eventId != null)
                  ReplyPreviewWidget(future: eventData),
                if (room != null) ...[
                  const SizedBox(height: 4),
                  RoomHeaderWidget(room: room!),
                ],
              ],
            ),
          ),

        // Map
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Stack(
              children: [
                FlutterMap(
                  mapController: _mapController,
                  options: MapOptions(
                    initialCenter: _pinLocation,
                    initialZoom: 13.0,
                    onTap: (tapPosition, point) {
                      setState(() {
                        _pinLocation = point;
                        _pinIsSelf = false;
                        _pinCapturedAt = DateTime.now();
                      });
                    },
                  ),
                  children: [
                    TileLayer(
                      urlTemplate:
                          'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                      userAgentPackageName: 'com.substitution.app',
                    ),
                    MarkerLayer(
                      markers: [
                        Marker(
                          point: _pinLocation,
                          width: 40,
                          height: 40,
                          child: Icon(
                            Icons.location_on_rounded,
                            color: colorScheme.primary,
                            size: 40,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                // GPS button overlay
                Positioned(
                  top: 8,
                  right: 8,
                  child: FloatingActionButton.small(
                    heroTag: 'locationGps',
                    onPressed: _locationLoading ? null : _useCurrentLocation,
                    tooltip: 'write.locationmessage.use_current_location'.tr(),
                    child:
                        _locationLoading
                            ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                            : const Icon(Icons.my_location_rounded),
                  ),
                ),

                // Android 17+ asks for one-time precise location through the system button.
                if (_showSystemButton)
                  Positioned(
                    top: 8,
                    left: 8,
                    right: 8,
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(12, 12, 4, 12),
                      decoration: BoxDecoration(
                        color: colorScheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'write.locationmessage.system_button_hint'.tr(),
                                  style: theme.textTheme.labelMedium,
                                ),
                                const SizedBox(height: 8),
                                LocationButtonView(
                                  onPermissionResult: _handleSystemButtonResult,
                                  onError: _handleSystemButtonError,
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            onPressed:
                                () => setState(() => _showSystemButton = false),
                            icon: const Icon(Icons.close_rounded),
                            tooltip: 'cancel'.tr(),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),

        const SizedBox(height: 8),

        // Coordinates display
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            'write.locationmessage.coordinates'.tr(
              args: [
                _pinLocation.latitude.toStringAsFixed(6),
                _pinLocation.longitude.toStringAsFixed(6),
              ],
            ),
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
              fontFamily: 'monospace',
            ),
          ),
        ),

        const SizedBox(height: 8),

        // Description field
        TextField(
          controller: _descriptionController,
          decoration: InputDecoration(
            labelText: 'write.locationmessage.description_label'.tr(),
            hintText: 'write.locationmessage.description_hint'.tr(),
            prefixIcon: const Icon(Icons.edit_location_rounded),
            border: const OutlineInputBorder(),
          ),
          maxLines: 2,
          minLines: 1,
        ),

        const SizedBox(height: 12),

        // Send button
        FilledButton.icon(
          onPressed: _send,
          icon: const Icon(Icons.send_rounded),
          label: Text('write.locationmessage.send_button'.tr()),
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 14),
          ),
        ),
        const SizedBox(height: 4),
      ],
    );
  }
}
