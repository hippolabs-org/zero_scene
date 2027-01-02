import 'dart:io';
import 'dart:isolate';

import 'package:scene_metal/launcher.dart';
import 'package:image/image.dart' as img;
import 'package:zero_scene_gpu/gpu_backend.dart' as gpu;
import 'package:scene_3d/scene.dart';
import 'package:scene_metal/scene_metal.dart';
import 'package:stress_scenes/column_field.dart' show fieldSide;
import 'package:stress_scenes/orrery.dart';
import 'package:stress_scenes/instanced_city.dart';

import 'downtown.dart';
import 'field.dart';
import 'meshlet_city.dart';
import 'park.dart';

const width = 1152, height = 768;

Future<void> main(List<String> args) async {
  if (isMetalWindowHost) {
    await runMetalApplication(() => _render(args));
  } else if (args.contains('--headless')) {
    await _render(args);
  } else {
    await launchMetalExample(args);
  }
}

Future<void> _render(List<String> args) async {
  final resources = File(
    Platform.resolvedExecutable,
  ).uri.resolve('../Resources/');
  final engine = isMetalWindowHost
      ? resources.resolve('scene_3d/')
      : (await Isolate.resolvePackageUri(
          Uri.parse('package:scene_3d/scene.dart'),
        ))!.resolve('../');
  final backend = installMetal(
    optimizations: MetalOptimization.values,
    root: isMetalWindowHost ? Directory.fromUri(resources) : Directory.current,
    engine: Directory.fromUri(engine),
  );
  print('Metal: ${backend.deviceName}');
  if (args.contains('--park')) {
    await gpu.initializeGpuBackend();
    return runPark(backend, args);
  }
  if (args.contains('--downtown')) {
    await gpu.initializeGpuBackend();
    return runDowntown(backend, args);
  }
  if (args.contains('--meshlets') || args.contains('--waterfront')) {
    await gpu.initializeGpuBackend();
    return _meshlets(backend, args);
  }
  final city = args.contains('--city');
  final gpuDriven = city || args.contains('--gpu-driven');
  final instanced = city && args.contains('--instanced');
  final useGpu = !args.contains('--cpu');
  final name = instanced
      ? 'InstancedCity'
      : city
      ? 'City'
      : gpuDriven
      ? 'Field'
      : 'Orrery';
  final GpuField? field;
  final Orrery? model;
  final InstancedCity? towers;
  if (instanced) {
    await Scene.preload(compute: useGpu);
    final visibility = cityVisibility(args);
    towers = InstancedCity(gpuCulling: useGpu, visibility: visibility);
    if (visibility != null) print('City visibility: ${visibility.name}');
    print('${towers.count} lots, ${useGpu ? "GPU" : "CPU"} culling');
    field = null;
    model = null;
  } else if (gpuDriven) {
    towers = null;
    await gpu.initializeGpuBackend();
    field = await GpuField.create(
      backend,
      width,
      height,
      side: city || args.contains('--stress') ? fieldSide : 256,
      city: city,
    );
    field.fly = args.contains('--fly');
    model = null;
  } else {
    await Scene.preload();
    towers = null;
    model = Orrery();
    field = null;
  }
  var last = Duration.zero;
  Future<void> draw(gpu.Texture color, Duration elapsed) async {
    if (field != null) return field.draw(color, elapsed);
    final scene = towers?.scene ?? model!.scene;
    final dt = (elapsed - last).inMicroseconds / 1e6;
    last = elapsed;
    scene.update(dt.clamp(0, .1));
    (towers?.animate ?? model!.animate)(elapsed.inMicroseconds / 1e6);
    final group = RenderViewGroup([
      RenderView(
        camera: towers?.camera ?? model!.camera,
        externalTarget: ExternalRenderTarget.texture(color),
      ),
    ]);
    final frame = scene.renderViewsToTargets([group]);
    await frame.whenGpuDone;
    towers?.checkDraw();
    if (frame.skipped) throw StateError('Engine was not ready for the frame');
  }

  try {
    if (args.contains('--headless')) {
      final target = ExternalRenderTarget.allocate(
        width: width,
        height: height,
      );
      try {
        await backend.runFrame(() => draw(target.color, Duration.zero));
        if (field != null) {
          print('${await field.readCount()} / ${field.count} visible');
        }
        final bytes = await backend.readTextureAsync(target.color);
        final image = img.Image.fromBytes(
          width: width,
          height: height,
          bytes: bytes.buffer,
          numChannels: 4,
        );
        final file = File('.dart_tool/${name.toLowerCase()}.png');
        await file.writeAsBytes(img.encodePng(image));
        print('Rendered ${file.path}');
      } finally {
        backend.host.releaseTexture(target.color);
      }
    } else {
      final limit = args.where((a) => a.startsWith('--frames=')).firstOrNull;
      await runMetalWindow(
        backend: backend,
        title: '$name  ·  Scene on Metal',
        width: width,
        height: height,
        frameLimit: limit == null ? null : int.parse(limit.split('=').last),
        draw: draw,
      );
    }
  } finally {
    field?.dispose();
    model?.scene.dispose();
    towers?.scene.dispose();
  }
}

Future<void> _meshlets(MetalBackend backend, List<String> args) async {
  const width = 1600, height = 900;
  final whole = args.contains('--objects');
  if (whole && args.contains('--direct')) {
    throw ArgumentError('Choose either --objects or --direct');
  }
  final city = await Manhattan.load(backend);
  final scene = city.district(whole: whole, stress: args.contains('--stress'));
  final renderer = MetalMeshletRenderer(
    backend,
    scene,
    width: width,
    height: height,
    direct: args.contains('--direct'),
    materialSource: cityMaterial,
    planarReflection: true,
    materialTextures: city.textures,
  );
  print('${scene.count} building parts, ${scene.candidates} meshlet instances');
  print(renderer.passes.join(' → '));
  try {
    if (args.contains('--headless')) {
      final color = backend.context.createTexture(
        .devicePrivate,
        width,
        height,
      );
      try {
        await renderer.draw(
          color,
          flight(
            width,
            height,
            double.parse(
              args
                      .where((a) => a.startsWith('--time='))
                      .firstOrNull
                      ?.split('=')
                      .last ??
                  '0',
            ),
          ),
          inspect: renderer.direct
              ? null
              : (ids) {
                  final count = ids.fold<int>(0, (n, list) => n + list.length);
                  print(
                    '$count / ${scene.candidates} meshlet instances visible',
                  );
                },
        );
        final bytes = await backend.readTextureAsync(color);
        final image = img.Image.fromBytes(
          width: width,
          height: height,
          bytes: bytes.buffer,
          numChannels: 4,
        );
        final output = File(
          '.dart_tool/meshlets${renderer.direct
              ? '-direct'
              : whole
              ? '-objects'
              : ''}.png',
        );
        await output.writeAsBytes(img.encodePng(image));
        print('Rendered ${output.path}');
      } finally {
        backend.host.releaseTexture(color);
      }
    } else {
      final limit = args.where((a) => a.startsWith('--frames=')).firstOrNull;
      await runMetalWindow(
        backend: backend,
        title: 'Hudson  ·  New York Waterfront',
        width: width,
        height: height,
        frameLimit: limit == null ? null : int.parse(limit.split('=').last),
        draw: (color, elapsed) => renderer.draw(
          color,
          flight(width, height, elapsed.inMicroseconds / 1e6),
        ),
      );
    }
  } finally {
    renderer.dispose();
    city.dispose();
  }
}
