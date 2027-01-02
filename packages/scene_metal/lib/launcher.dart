/// Builds and launches the standalone macOS example from the Dart CLI.
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import 'src/launcher/hot_reload.dart';
import 'src/launcher/runtime.dart';

Future<void> launchMetalExample(List<String> arguments) async {
  if (Abi.current() != Abi.macosArm64) {
    throw UnsupportedError('Expected Apple Silicon macOS');
  }
  final library = await Isolate.resolvePackageUri(
    Uri.parse('package:scene_metal/launcher.dart'),
  );
  final metal = File.fromUri(library!).parent.parent.path;
  Directory.current = File.fromUri(Platform.script).parent.parent;
  final args = [...arguments];
  final hot = args.remove('--hot');
  final cache = prepareRuntime(hot: hot);
  final parent = Directory(hot ? p.dirname(cache) : 'build').absolute
    ..createSync(recursive: true);
  final work = parent.createTempSync('scene-');
  const appName = 'Orrery.app';
  final app = Directory('${work.path}/$appName');
  final native = '${work.path}/native.json';
  final target = Directory('${parent.path}/$appName');
  try {
    final contents = '${app.path}/Contents';
    final resources = '$contents/Resources';
    final frameworks = '$contents/Frameworks';
    final binary = '$contents/MacOS/Orrery';
    File(binary).parent.createSync(recursive: true);
    Directory('$resources/flutter_assets').createSync(recursive: true);
    Directory('$resources/Licenses').createSync();
    Directory(frameworks).createSync();
    File('tool/Info.plist').copySync('$contents/Info.plist');
    // Keep symlinks inside the versioned macOS framework intact.
    runTool('cp', ['-R', '$cache/FlutterMacOS.framework', frameworks]);
    for (final package in [metal, p.normalize('$metal/../scene_3d')]) {
      final folder = Directory('$resources/${p.basename(package)}')
        ..createSync();
      runTool('cp', ['-R', '$package/assets', folder.path]);
    }
    if (Directory('assets').existsSync()) {
      // Assets may link to models in the Scene submodule.
      runTool('cp', ['-RL', 'assets', resources]);
    }
    File(
      '$cache/sky_engine/LICENSE',
    ).copySync('$resources/Licenses/Engine.txt');
    File('$metal/../../LICENSE').copySync('$resources/Licenses/Scene.txt');
    File('$metal/LICENSE.metal').copySync('$resources/Licenses/Metal.txt');
    final cleanup = _bundleNativeAssets(frameworks, native);
    final assembly = '${work.path}/app.S';
    if (!hot) {
      print('Compiling the Scene app for Flutter Zero…');
      final kernel = '${work.path}/main.dill';
      runTool('$cache/dartaotruntime', [
        '$cache/gen_kernel_aot.dart.snapshot',
        '--platform=$cache/flutter_patched_sdk_product/platform_strong.dill',
        '--target=flutter',
        '--target-os=macos',
        '--aot',
        '-Ddart.vm.product=true',
        '--packages=.dart_tool/package_config.json',
        '--native-assets=$native',
        '-o',
        kernel,
        'bin/main.dart',
      ]);
      runTool('$cache/gen_snapshot', [
        '--snapshot_kind=app-aot-assembly',
        '--assembly=$assembly',
        kernel,
      ]);
    }
    runTool('xcrun', [
      'clang++',
      '-std=c++20',
      '-fobjc-arc',
      '-mmacosx-version-min=14.0',
      '-O2',
      '-F$frameworks',
      '$metal/native/launcher.mm',
      if (!hot) ...[assembly, '-Wl,-exported_symbol,_kDart*'],
      '-Wl,-exported_symbol,_SceneMetal*',
      '-Wl,-rpath,@executable_path/../Frameworks',
      '-framework',
      'AppKit',
      '-framework',
      'QuartzCore',
      '-framework',
      'Metal',
      '-framework',
      'FlutterMacOS',
      '-o',
      binary,
    ]);
    if (hot) {
      exitCode = await runHot(cache, native, binary, args);
      return;
    }
    final previous = '${work.path}/previous.app';
    if (target.existsSync()) target.renameSync(previous);
    try {
      app.renameSync(target.path);
    } catch (_) {
      if (Directory(previous).existsSync()) {
        Directory(previous).renameSync(target.path);
      }
      rethrow;
    }
    cleanup();
  } finally {
    work.deleteSync(recursive: true);
  }
  _exec(['${target.path}/Contents/MacOS/Orrery', ...args]);
}

// Prefer the current VM's assets when two dart run invocations overlap.
// The generated manifest contains JSON below a YAML comment header.
void Function() _bundleNativeAssets(String frameworks, String output) {
  const flag = '--delete_temp_dir_on_shutdown=';
  final arg = Platform.executableArguments
      .where((a) => a.startsWith(flag))
      .firstOrNull;
  final dir = arg == null
      ? null
      : Directory(arg.substring(flag.length)).resolveSymbolicLinksSync();
  final temporary =
      dir != null &&
      p.dirname(dir) == Directory.systemTemp.resolveSymbolicLinksSync() &&
      p.basename(dir).startsWith('dart_native_assets_') &&
      File('$dir/native_assets.yaml').existsSync();
  final manifest = File('${temporary ? dir : '.dart_tool'}/native_assets.yaml');
  final data = jsonDecode(
    manifest
        .readAsLinesSync()
        .where((line) => !line.startsWith('#'))
        .join('\n'),
  );
  final assets = data['native-assets']['macos_arm64'] as Map<String, dynamic>;
  final disposable = <File>[];
  for (final entry in assets.entries) {
    final location = entry.value as List;
    if (location.first != 'absolute') {
      throw StateError('Unsupported native asset ${entry.key}');
    }
    final source = File(location[1]);
    final name = p.basename(source.path);
    final destination = '$frameworks/$name';
    if (File(destination).existsSync()) {
      throw StateError('Duplicate native library $name');
    }
    source.copySync(destination);
    location[1] = '@executable_path/../Frameworks/$name';
    if (temporary && source.parent.path == '$dir/lib') disposable.add(source);
  }
  File(output).writeAsStringSync(jsonEncode(data));
  // execv skips Dart's normal shutdown. Only remove known per-run files.
  return () {
    if (!temporary) return;
    for (final file in disposable) {
      file.deleteSync();
    }
    manifest.deleteSync();
    for (final folder in [Directory('$dir/lib'), Directory(dir)]) {
      if (folder.existsSync() && folder.listSync().isEmpty) folder.deleteSync();
    }
  };
}

Never _exec(List<String> args) {
  final exec = DynamicLibrary.process()
      .lookupFunction<
        Int Function(Pointer<Utf8>, Pointer<Pointer<Utf8>>),
        int Function(Pointer<Utf8>, Pointer<Pointer<Utf8>>)
      >('execv');
  using((arena) {
    final argv = arena<Pointer<Utf8>>(args.length + 1);
    for (final (i, value) in args.indexed) {
      argv[i] = value.toNativeUtf8(allocator: arena);
    }
    argv[args.length] = nullptr;
    exec(argv[0], argv);
  });
  throw StateError('Could not launch ${args.first}');
}
