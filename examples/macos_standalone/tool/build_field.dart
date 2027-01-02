/// Regenerate the field's Metal shaders with Scene's shader compiler.
///
/// `--control` builds the bundle of the Flutter control app instead. Flutter
/// only loads the bundle format of its own version, so this one comes from
/// the `impellerc` of the Flutter SDK that builds the app.
library;

import 'dart:convert';
import 'dart:io';

import 'package:scene_3d/src/fmat/target_shader_bundle.dart';

import 'src/scenec.dart';

Future<void> main(List<String> args) async {
  final field =
      jsonDecode(File('shaders/field.json').readAsStringSync())
          as Map<String, Object?>;
  await (args.contains('--control') ? _control(field) : _field(field));
}

Future<void> _field(Map<String, Object?> shaders) async {
  final temp = await Directory.systemTemp.createTemp('scene_field');
  try {
    final bundle = temp.uri.resolve('field.shaderbundle');
    await compileShaderBundleWithScenec(
      scenec: await useScenec(),
      format: 2,
      manifest: shaders,
      entryRoot: Directory.current.uri,
      outputFile: bundle,
      includeDirectories: [Directory.current.uri.resolve('shaders/')],
      // A bundle holds every target, and only GLSL ES 3.1 has the storage
      // buffers of the field.
      glesLanguageVersion: 310,
    );
    File.fromUri(bundle).copySync('assets/field.shaderbundle');
  } finally {
    await temp.delete(recursive: true);
  }
}

// The control uses an ordinary instance vertex stream, which the stock
// Flutter GPU shader bundle compiler can handle.
Future<void> _control(Map<String, Object?> field) async {
  final shaders = {
    'DrawVertex': {'type': 'vertex', 'file': 'shaders/draw.vert'},
    'DrawFragment': {'type': 'fragment', 'file': 'shaders/draw.frag'},
    'Skyline': {'type': 'vertex', 'file': 'shaders/skyline.vert'},
    'Facade': {'type': 'fragment', 'file': 'shaders/skyline.frag'},
    'Column': {'type': 'vertex', 'file': 'shaders/instanced.vert'},
    'Shade': field['Shade'],
    'City': {'type': 'vertex', 'file': 'shaders/blocks.vert'},
    'Lights': field['Lights'],
  };
  final result =
      await Process.run(Platform.environment['IMPELLERC'] ?? 'impellerc', [
        '--metal-desktop',
        '--include=shaders',
        '--shader-bundle=${jsonEncode(shaders)}',
        '--sl=../stress_bench/assets/instanced.shaderbundle',
      ]);
  if (result.exitCode != 0) {
    throw StateError('${result.stderr}\n${result.stdout}');
  }
}
