import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:scene_metal/scene_metal.dart';
import 'package:zero_scene_gpu/gpu_backend.dart' as gpu;

import 'meshlet_city.dart';

const width = 1600, height = 900, warmup = 18, samples = 120, depth = 3;

enum Mode { direct, objects, meshlets }

Future<void> main() async {
  final backend = installMetal(
    root: Directory.current,
    engine: Directory('../../packages/scene_3d'),
    optimizations: MetalOptimization.values,
  );
  await gpu.initializeGpuBackend();
  final targets = List.generate(
    depth,
    (_) => backend.context.createTexture(.devicePrivate, width, height),
  );
  final city = await Manhattan.load(backend);
  final split = city.district();
  final scenes = {
    for (final mode in Mode.values)
      mode: mode == Mode.objects ? city.district(whole: true) : split,
  };
  final renderers = {
    for (final mode in Mode.values)
      mode: MetalMeshletRenderer(
        backend,
        scenes[mode]!,
        width: width,
        height: height,
        framesInFlight: depth,
        direct: mode == Mode.direct,
        materialSource: cityMaterial,
        planarReflection: true,
        materialTextures: city.textures,
      ),
  };
  final cameras = List.generate(
    samples,
    (i) => flight(width, height, 16 * i / samples),
  );
  final checks = <Mode, List<Map<String, int>>>{
    for (final mode in Mode.values) mode: [],
  };
  try {
    for (final frame in [0, 45, 98]) {
      Uint32List? reference;
      for (final mode in Mode.values) {
        final renderer = renderers[mode]!;
        final scene = scenes[mode]!;
        var triangles = scene.geometry.indices.length ~/ 3 * scene.count;
        await renderer.draw(
          targets.first,
          cameras[frame],
          inspect: renderer.direct
              ? null
              : (lists) {
                  triangles = 0;
                  for (final (i, ids) in lists.indexed) {
                    if (ids.toSet().length != ids.length ||
                        ids.any((id) => id >= scene.count)) {
                      throw StateError('Invalid visible IDs in cluster $i');
                    }
                    triangles +=
                        ids.length *
                        (scene.geometry.clusters[i].indexCount ~/ 3);
                  }
                },
        );
        final pixels = Uint32List.sublistView(
          await backend.readTextureAsync(targets.first),
        );
        reference ??= pixels;
        var differences = 0, maxDelta = 0, total = 0, large = 0;
        for (var i = 0; i < pixels.length; i++) {
          if (pixels[i] == reference[i]) continue;
          differences++;
          var delta = 0;
          for (var shift = 0; shift < 32; shift += 8) {
            final d =
                (((pixels[i] >> shift) & 255) - ((reference[i] >> shift) & 255))
                    .abs();
            if (d > delta) delta = d;
            total += d;
          }
          if (delta > maxDelta) maxDelta = delta;
          if (delta > 5) large++;
        }
        print(
          '${mode.name} frame $frame, $triangles triangles, $differences changed pixels (max $maxDelta, >5 $large, total $total)',
        );
        // Coplanar facade edges can resolve in a different order. Bound both
        // the size of the affected area and its aggregate channel error.
        if (triangles <= 0 ||
            differences > pixels.length * .001 ||
            total > pixels.length * .01) {
          throw StateError('Waterfront output diverged from direct drawing');
        }
        checks[mode]!.add({
          'frame': frame,
          'triangles': triangles,
          'changedPixels': differences,
          'maxDelta': maxDelta,
          'totalDelta': total,
          'overFive': large,
        });
      }
    }
    for (var trial = 0; trial < 3; trial++) {
      for (var j = 0; j < 3; j++) {
        final mode = Mode.values[(j + trial) % 3];
        final renderer = renderers[mode]!;
        await measure(renderer, targets, cameras, warmup);
        final row = {
          'mode': mode.name,
          'trial': trial + 1,
          'device': backend.deviceName,
          'width': width,
          'height': height,
          'samples': samples,
          'warmup': warmup,
          'depth': depth,
          'parts': split.count,
          'checks': checks[mode],
          'scratchBytes': renderer.scratchBytesPerFrame,
          'uploadBytes': MetalMeshletRenderer.frameBytes,
          ...await measure(renderer, targets, cameras, samples),
        };
        print('MESHLET ${jsonEncode(row)}');
      }
    }
  } finally {
    for (final renderer in renderers.values) {
      renderer.dispose();
    }
    targets.forEach(backend.host.releaseTexture);
    city.dispose();
  }
}

Future<Map<String, Object>> measure(
  MetalMeshletRenderer renderer,
  List<gpu.Texture> targets,
  List<MeshletCamera> cameras,
  int count,
) async {
  final cpu = List<int>.filled(count, 0), gpuTimes = List<int>.filled(count, 0);
  final slots = List<Future<void>?>.filled(targets.length, null);
  final wall = Stopwatch()..start();
  Future<void> submit(int i, int slot) async {
    final start = wall.elapsedMicroseconds;
    final job = renderer.backend.timeGpuWork(
      () => renderer.draw(targets[slot], cameras[i]),
    );
    cpu[i] = wall.elapsedMicroseconds - start;
    await job.result;
    if (job.timing.submissionCount != 1 ||
        job.timing.metrics['uploadBytes'] != MetalMeshletRenderer.frameBytes) {
      throw StateError('Unexpected submissions or frame uploads');
    }
    gpuTimes[i] = job.timing.elapsed!.inMicroseconds;
  }

  try {
    for (var i = 0; i < count; i++) {
      final slot = i % slots.length;
      final previous = slots[slot];
      if (previous != null) await previous;
      slots[slot] = submit(i, slot);
    }
  } finally {
    await Future.wait(slots.nonNulls);
  }
  wall.stop();
  Map<String, int> stats(List<int> values) {
    values.sort();
    return {
      for (final p in [50, 95])
        'p$p': values[(values.length * p / 100).ceil() - 1],
    };
  }

  return {
    'cpuUs': stats(cpu),
    'gpuUs': stats(gpuTimes),
    'wallUs': wall.elapsedMicroseconds,
  };
}
