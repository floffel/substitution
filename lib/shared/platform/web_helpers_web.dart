// Web implementation of browser-specific helpers.
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'dart:js_interop';

/// Creates a blob object URL from raw bytes.
String createBlobUrl(Uint8List bytes) {
  final blob = web.Blob([bytes.toJS].toJS);
  return web.URL.createObjectURL(blob);
}

/// Revokes a previously created blob object URL.
void revokeBlobUrl(String url) {
  web.URL.revokeObjectURL(url);
}

/// Returns the current window's origin (e.g. "https://example.com").
String getWindowLocationOrigin() {
  return web.window.location.origin;
}

/// Resolves [relative] against the path the app is deployed under and returns an absolute URL.
///
/// The path comes from the `<base href>` that `--base-href` bakes into `index.html`, which a
/// GitHub Pages project page needs (`/substitution/`). Building app paths from the origin
/// instead drops that prefix and lands outside the app, where the Pages `404.html` rewrite
/// never runs — an SSO `loginToken` returned to `/login-callback` is then simply lost.
String resolveAppUrl(String relative) {
  final base = web.document.baseURI;
  final normalized = base.endsWith('/') ? base : '$base/';
  return Uri.parse(normalized).resolve(relative).toString();
}

/// The page the browser is on, expressed as a router location relative to the deployed base
/// path — `/login-callback?loginToken=…` for an SSO callback on a project page.
///
/// A statically hosted build reports an empty default route name, so a router that pins its
/// own initial location starts at the app root and the deep link (or SSO token) is dropped
/// before any route can see it. Reading the browser URL keeps deep links working when the app
/// is served from files instead of a Flutter dev server.
String getInitialLocation() {
  final location = web.window.location;
  final base = web.document.baseURI;
  final basePath = Uri.parse(base.endsWith('/') ? base : '$base/').path;

  var path = location.pathname;
  if (basePath != '/' && path.startsWith(basePath)) {
    path = path.substring(basePath.length);
  }
  if (!path.startsWith('/')) path = '/$path';
  return '$path${location.search}';
}

/// Navigates the current window to the given URL.
void windowLocationAssign(String url) {
  web.window.location.assign(url);
}
