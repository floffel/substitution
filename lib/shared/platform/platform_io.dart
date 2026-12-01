// Native (io) implementations for platforms that support dart:io.

export 'dart:io' show File;
import 'dart:io' show File, Platform;
import 'package:material_ui/material_ui.dart';

/// Check if the current platform is Linux.
bool get isLinuxPlatform => Platform.isLinux;

/// Check if the current platform is Windows.
bool get isWindowsPlatform => Platform.isWindows;

/// Check if the current platform is macOS.
bool get isMacOSPlatform => Platform.isMacOS;

/// Create an Image widget from a File. Native version uses Image.file.
///
/// Bytes served by a homeserver are not trustworthy: an undecodable file renders
/// nothing here rather than throwing out of the image resource service.
Widget imageFromFile(File file, {BoxFit? fit}) {
  return Image.file(
    file,
    fit: fit,
    errorBuilder: (_, _, _) => const SizedBox.shrink(),
  );
}
