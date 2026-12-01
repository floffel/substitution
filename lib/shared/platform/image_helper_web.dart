// Image helper - web implementation
import 'package:material_ui/material_ui.dart';

/// Creates an Image widget from a file path. Web version uses Image.network.
Widget imageFromPath(String path, {BoxFit? fit}) {
  return Image.network(path, fit: fit);
}
