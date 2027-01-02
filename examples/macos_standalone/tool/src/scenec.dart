import 'dart:io';

import 'package:scene_3d/src/generated_assets/scenec_binary.dart';

/// Selects Scene's own shader compiler for this process and returns its path.
///
/// The first run downloads the release Scene pins and checks its checksum.
/// Set `FLUTTER_SCENE_SCENEC` to the path of another build to use that.
Future<String> useScenec() async {
  if (scenecSelection == null) selectScenec();
  final path = await resolveScenecBinary(
    Directory('.dart_tool/scenec').absolute.uri,
  );
  selectScenec(binary: path);
  return path;
}
