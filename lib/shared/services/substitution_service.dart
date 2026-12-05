import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:matrix/matrix.dart';

import '../extensions/client_extensions.dart';

class SubstitutionService extends ChangeNotifier {
  final Client _client;
  final Set<String> _substitutionRoomIds = {};
  Future<void>? _initFuture;
  StreamSubscription? _syncSubscription;
  StreamSubscription? _decryptedSubscription;
  bool _isRefreshingFromLocal = false;
  bool _initialized = false;

  /// Returns true if the service has finished its initial room discovery.
  bool get isInitialized => _initialized;

  /// Returns the number of rooms currently tracked.
  int get roomCount => _substitutionRoomIds.length;

  /// Read-only view of tracked substitution room IDs.
  Set<String> get substitutionRoomIds => Set.unmodifiable(_substitutionRoomIds);

  SubstitutionService(this._client) {
    // Listen for sync completion to trigger UI updates (e.g. new messages)
    try {
      _syncSubscription = _client.onSyncStatus.stream.listen((status) {
        if (status.status == SyncStatus.finished) {
          unawaited(_refreshFromLocalRooms());
          _notifyThrottled();
        }
      });
    } catch (e) {
      // In tests, MockClient.onSyncStatus might be null if not stubbed.
    }

    // A room key can arrive after the event it unlocks, and the SDK hands the
    // decrypted event to onDecryptedTimelineEvent (matrix 17.1+). A post that
    // came in as "Unable to decrypt" would otherwise keep showing that until an
    // unrelated sync woke the feed. Its own try/catch, because the sync listener
    // above being unavailable is no reason to lose this one.
    try {
      _decryptedSubscription = _client.onDecryptedTimelineEvent.stream.listen((
        Event event,
      ) {
        if (_substitutionRoomIds.contains(event.roomId.toString())) {
          _notifyThrottled();
        }
      });
    } catch (e) {
      // Same story as above: an unstubbed mock hands back null here.
    }
  }

  DateTime? _lastSyncNotify;

  /// Notifies at most every two seconds, so a burst of events cannot turn the
  /// feed into a refresh loop.
  void _notifyThrottled() {
    final now = DateTime.now();
    if (_lastSyncNotify == null ||
        now.difference(_lastSyncNotify!) > const Duration(seconds: 2)) {
      _lastSyncNotify = now;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _syncSubscription?.cancel();
    _decryptedSubscription?.cancel();
    super.dispose();
  }

  /// Call once (e.g. in HomePage.initState) to pre-populate the local cache
  /// from the Matrix server's account data.
  Future<void> init() {
    _initFuture ??= _initialize();
    return _initFuture!;
  }

  Future<void> _initialize() async {
    try {
      await _ensureInitialized();
      _initialized = true;
    } catch (_) {
      // Allow a later sync or caller retry to run initialization again.
      _initFuture = null;
      rethrow;
    }
  }

  Future<void> _ensureInitialized() async {
    // In a real app, we might want to fetch all rooms and their account data.
    // For now, we trust the join/leave flow and maybe a sync.
    // To be really robust, we'd iterate joined rooms once.

    // Wait for initial sync if not yet synced to ensure local roomAccountData is populated
    if (_client.prevBatch == null) {
      try {
        await _client.onSync.stream
            .firstWhere((_) => _client.prevBatch != null)
            .timeout(const Duration(seconds: 30));
      } catch (e) {
        if (e is TimeoutException) {
          throw TimeoutException(
            'Timed out waiting for the initial Matrix sync',
          );
        }
        rethrow;
      }
    }

    final joined = await _client.getJoinedRooms();
    final seeded = <String>{};

    final results = await Future.wait(
      joined.map((roomId) => _client.isRoomInSubstitution(roomId)),
    );

    for (int i = 0; i < joined.length; i++) {
      if (results[i]) {
        seeded.add(joined[i]);
      }
    }

    _substitutionRoomIds
      ..clear()
      ..addAll(seeded);

    notifyListeners();
  }

  Future<void> _refreshFromLocalRooms() async {
    if (_isRefreshingFromLocal) return;
    _isRefreshingFromLocal = true;

    try {
      final localSubstitutionRooms =
          _client.rooms
              .where((r) => r.membership == Membership.join)
              .where((r) {
                final data = r.roomAccountData['substitution'];
                return data?.content['joined'] == true;
              })
              .map((r) => r.id)
              .toSet();

      final changed =
          localSubstitutionRooms.length != _substitutionRoomIds.length ||
          !localSubstitutionRooms.containsAll(_substitutionRoomIds);

      if (!changed) return;

      _substitutionRoomIds
        ..clear()
        ..addAll(localSubstitutionRooms);
      notifyListeners();
    } finally {
      _isRefreshingFromLocal = false;
    }
  }

  @visibleForTesting
  Future<void> debugRefreshFromLocalRooms() => _refreshFromLocalRooms();

  bool isSubstitutionRoom(String roomId) {
    return _substitutionRoomIds.contains(roomId);
  }

  /// Joins a room and marks it as a 'substitution' room in account data.
  Future<void> joinRoom(String roomId, {List<String>? serverNames}) async {
    await _client.joinRoom(roomId, via: serverNames);

    // Mark room in substitution app context
    if (_client.userID != null) {
      await _client.setAccountDataPerRoom(
        _client.userID!,
        roomId,
        "substitution",
        {"joined": true},
      );
    }

    _substitutionRoomIds.add(roomId);
    notifyListeners();
  }

  /// Leaves a room and removes its 'substitution' status in account data.
  Future<void> leaveRoom(String roomId) async {
    // Remove from substitution app context first
    if (_client.userID != null) {
      await _client.setAccountDataPerRoom(
        _client.userID!,
        roomId,
        "substitution",
        {},
      );
    }

    await _client.leaveRoom(roomId);

    _substitutionRoomIds.remove(roomId);
    notifyListeners();
  }

  /// Directly add a room ID to the in-memory set without touching Matrix
  /// account data. Useful in tests to bypass async init and directly mark a
  /// room as a substitution room so the feed picks it up.
  void addRoomId(String roomId) {
    _substitutionRoomIds.add(roomId);
  }

  /// Directly remove a room ID from the in-memory set without touching Matrix
  /// account data. Counterpart to [addRoomId].
  void removeRoomId(String roomId) {
    _substitutionRoomIds.remove(roomId);
  }

  /// External trigger to notify about changes if needed (e.g. after sync)
  void triggerRefresh() {
    notifyListeners();
  }
}
