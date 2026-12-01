// Image helper - native (io) implementation
import 'dart:io';
import 'package:material_ui/material_ui.dart';

/// Creates an Image widget from a file path. Native version uses Image.file.
///
/// Any homeserver can hand over bytes that no decoder accepts, so an unreadable file
/// renders nothing instead of throwing out of the image resource service.
Widget imageFromPath(String path, {BoxFit? fit}) {
  return Image.file(
    File(path),
    fit: fit,
    errorBuilder: (_, _, _) => const SizedBox.shrink(),
  );
}
