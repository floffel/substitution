import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart';

/// MSC4140 delayed sends: put a post on the wire, and take it back before the
/// homeserver lets it out.
///
/// The SDK ships the control half of the MSC — cancelling, restarting and
/// listing what a server has scheduled — but its sending half only covers
/// *state* events. A message is delayed by putting it on the ordinary send
/// endpoint with a delay query parameter, which is the one request that lives
/// here.
///
/// Everything about this is optional: a homeserver that has not switched the
/// feature on answers `false` to the capability probe, and [schedule] then
/// reports that it could not delay anything so the caller sends normally.
class DelayedSend {
  const DelayedSend(this._client);

  /// What `/versions` says about the MSC. Synapse ships the feature switched
  /// off, so the absence of this flag is the normal case, not a broken server.
  static const String capability = 'org.matrix.msc4140';

  /// The delay parameter, which the spec keeps under the same prefix.
  static const String _delayParam = 'org.matrix.msc4140.delay';

  final Client _client;

  /// Whether a server has agreed to hold messages back. Pure, so the decision
  /// is testable without a homeserver.
  static bool advertised(GetVersionsResponse versions) =>
      versions.unstableFeatures?[capability] == true;

  /// True when this client's homeserver will accept a delayed message. The
  /// `/versions` answer is cached by the SDK, so asking per post is cheap.
  Future<bool> supported() async {
    try {
      return advertised(await _client.getVersions());
    } catch (e) {
      debugPrint('[DelayedSend] capability probe failed: $e');
      return false;
    }
  }

  /// Holds [content] back in [room] for [delay] and returns the id that cancels
  /// it, or null when the message has to go out the normal way.
  ///
  /// An end-to-end encrypted room is never delayed: the payload has to be
  /// encrypted by this device at send time, and a body handed to the server
  /// early is either plaintext or a key the recipient cannot wait for.
  Future<String?> schedule(
    Room room,
    Map<String, Object?> content, {
    required Duration delay,
  }) async {
    if (room.encrypted) return null;
    if (!await supported()) return null;

    final baseUri = _client.baseUri;
    if (baseUri == null) return null;

    final txnId = _client.generateUniqueTransactionId();
    final requestUri = Uri(
      path:
          '_matrix/client/v3/rooms/${Uri.encodeComponent(room.id)}'
          '/send/${Uri.encodeComponent(EventTypes.Message)}'
          '/${Uri.encodeComponent(txnId)}',
      queryParameters: {_delayParam: delay.inMilliseconds.toString()},
    );
    final request = http.Request('PUT', baseUri.resolveUri(requestUri))
      ..headers['authorization'] = 'Bearer ${_client.bearerToken}'
      ..headers['content-type'] = 'application/json'
      ..bodyBytes = utf8.encode(jsonEncode(content));

    http.Response response;
    try {
      response = await http.Response.fromStream(
        await _client.httpClient.send(request),
      );
    } catch (e) {
      debugPrint('[DelayedSend] request failed: $e');
      return null;
    }

    if (response.statusCode != 200) {
      debugPrint(
        '[DelayedSend] server refused the delay: '
        '${MatrixException(response)}',
      );
      return null;
    }

    try {
      final body = jsonDecode(utf8.decode(response.bodyBytes));
      final delayId = body is Map ? body['delay_id'] : null;
      if (delayId is! String || delayId.isEmpty) {
        debugPrint('[DelayedSend] response carried no delay_id');
        return null;
      }
      return delayId;
    } on FormatException catch (e) {
      debugPrint('[DelayedSend] unreadable response: $e');
      return null;
    }
  }

  /// Lets a scheduled message out early — which is what "undo send" asks for,
  /// since the post is gone before anyone can read it.
  Future<void> cancel(String delayId) =>
      _client.manageDelayedEvent(delayId, DelayedEventAction.cancel);
}
