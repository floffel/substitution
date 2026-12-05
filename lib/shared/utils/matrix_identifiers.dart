import 'package:matrix/matrix.dart';

/// Converts the strings the UI layer carries into the identifiers the SDK asks for.
///
/// Route parameters, database columns and widget fields hold Matrix identifiers
/// as plain strings; matrix 19 types them (`RoomId`, `EventId`, `UserId`) at its
/// own API. An identifier type implements `String`, so it flows back out to the
/// UI without conversion — only the boundary going in needs a view cast, and the
/// nullable helpers below keep that to one expression.
EventId? eventIdOrNull(String? value) => value == null ? null : EventId(value);

RoomId? roomIdOrNull(String? value) => value == null ? null : RoomId(value);
