// Image helper - web implementation
import 'package:material_ui/material_ui.dart';

/// Creates an Image widget from a file path. Web version uses Image.network.
///
/// Mirrors the native helper: a URL that fails to load or decode renders nothing
/// instead of throwing out of the image resource service.
Widget imageFromPath(String path, {BoxFit? fit}) {
  return Image.network(
    path,
    fit: fit,
    errorBuilder: (_, _, _) => const SizedBox.shrink(),
  );
}
