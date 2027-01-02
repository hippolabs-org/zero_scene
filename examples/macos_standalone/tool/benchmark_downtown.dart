// AOT, fixed camera poses and a single target. Serial submissions separate
// encode cost from GPU execution. This does not measure display cadence.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:scene_metal/scene_metal.dart';
import 'package:zero_scene_gpu/gpu_backend.dart' as gpu;
import '../bin/downtown.dart';

typedef Opt = DowntownOptimization;
const modes = <String, List<Opt>>{
  'baseline': [],
  'gpuLod': [Opt.gpuLod],
  'narrowFade': [Opt.narrowFade],
  'simpleGeometry': [Opt.simpleGeometry],
  'materialLod': [Opt.materialLod],
  'hiZ': [Opt.hiZ],
  'all': Opt.values,
  'withoutHiZ': [
    Opt.gpuLod,
    Opt.narrowFade,
    Opt.simpleGeometry,
    Opt.materialLod,
  ],
  'balanced': [Opt.gpuLod, Opt.narrowFade, Opt.materialLod],
};

double mean(Iterable<num> values) =>
    values.fold<num>(0, (a, b) => a + b) / values.length;

Map<String, num> differences(Uint8List a, Uint8List b) {
  int total = 0, large = 0;
  for (var i = 0; i < a.length; i += 4) {
    var error = 0;
    for (int k = 0; k < 3; k++) {
      final d = (a[i + k] - b[i + k]).abs();
      if (d > error) error = d;
      total += d;
    }
    if (error > 8) large++;
  }
  return {
    'meanAbsoluteChannel': total / (a.length * .75),
    'fractionOver8': large / (a.length / 4),
  };
}

Future<void> main(List<String> args) async {
  final quick = args.contains('--quick');
  final poses = quick ? 40 : 400, trials = quick ? 1 : 3;
  final out = Directory(
    args.where((s) => !s.startsWith('--')).firstOrNull ??
        'build/downtown-bench',
  )..createSync(recursive: true);
  final backend = installMetal(
    root: Directory.current,
    engine: Directory('../../packages/scene_3d'),
    optimizations: MetalOptimization.values,
  );
  await gpu.initializeGpuBackend();
  final comparePlants = args.contains('--vegetation');
  final names = comparePlants ? ['bare', 'planted'] : modes.keys.toList();
  final cities = <String, Downtown>{};
  final target = backend.context.createTexture(
    .devicePrivate,
    downtownWidth,
    downtownHeight,
  );
  final timings = <String, List<List<int>>>{for (final name in names) name: []};
  final counts = <String, List<int>>{for (final name in names) name: []};
  final clock = Stopwatch()..start();
  final checks = <String, Object>{};
  try {
    for (final name in names) {
      final c = await Downtown.load(
        backend,
        options: comparePlants ? downtownDefaults : modes[name]!,
        vegetation: name != 'bare',
      );
      cities[name] = c;
      await c.warmUp(target, downtownCamera(0));
      for (int j = 0; j < 12; j++) {
        await c.renderer.draw(target, downtownCamera(j * 3.0));
      }
      print('Ready: $name');
    }
    // Readback is outside timed sections. Exercise both foreground and skyline.
    for (final second in [1, 7, 8, 9, 10, 15, 21, 22, 27, 33, 38]) {
      final images = <String, Uint8List>{};
      for (final name in names) {
        final renderer = cities[name]!.renderer;
        await renderer.draw(target, downtownCamera(second.toDouble()));
        final pixels = await backend.readTextureAsync(target);
        images[name] = pixels;
        if (args.contains('--images') &&
            const {
              'bare',
              'planted',
              'baseline',
              'all',
              'balanced',
              'withoutHiZ',
            }.contains(name)) {
          final image = img.Image.fromBytes(
            width: downtownWidth,
            height: downtownHeight,
            bytes: pixels.buffer,
            bytesOffset: pixels.offsetInBytes,
            numChannels: 4,
          );
          File(
            '${out.path}/$name-$second.jpg',
          ).writeAsBytesSync(img.encodeJpg(image, quality: 94));
        }
      }
      checks['$second'] = {
        for (final name in names.skip(1))
          name: differences(images[names.first]!, images[name]!),
        if (!comparePlants)
          'allVsWithoutHiZ': differences(images['withoutHiZ']!, images['all']!),
      };
    }
    File('${out.path}/pixels.json').writeAsStringSync(jsonEncode(checks));
    for (int trial = 0; trial < trials; trial++) {
      for (int j = 0; j < poses; j++) {
        final i = trial.isEven ? j : poses - 1 - j;
        final camera = downtownCamera(i * flightSeconds / poses);
        for (int k = 0; k < names.length; k++) {
          final name =
              names[(i + trial * 4 + (trial.isEven ? k : -k)) % names.length];
          final renderer = cities[name]!.renderer;
          final start = clock.elapsedMicroseconds;
          final task = backend.timeGpuWork(() => renderer.draw(target, camera));
          final encoded = clock.elapsedMicroseconds;
          await task.result;
          final end = clock.elapsedMicroseconds;
          timings[name]!.add([
            trial,
            i,
            task.timing.elapsed!.inMicroseconds,
            encoded - start,
            end - start,
          ]);
        }
      }
      print('Completed sweep ${trial + 1} / $trials');
    }
    for (int i = 0; i < poses; i++) {
      final camera = downtownCamera(i * flightSeconds / poses);
      for (final name in names) {
        await cities[name]!.renderer.draw(
          target,
          camera,
          inspect: (groups) => counts[name]!.add(groups.single.length),
        );
      }
    }
    final report = <String, Object>{};
    for (final name in names) {
      final rows = timings[name]!;
      final sorted = rows.map((r) => r[2]).toList()..sort();
      final stats = {
        'meanGpuMs': mean(sorted) / 1000,
        if (comparePlants)
          'parkGpuMs':
              mean(
                rows
                    .where((r) {
                      final second = r[1] * flightSeconds / poses;
                      return second >= 7 && second < 13;
                    })
                    .map((r) => r[2]),
              ) /
              1000,
        'p95GpuMs': sorted[(sorted.length * .95).ceil() - 1] / 1000,
        'encodeMs': mean(rows.map((r) => r[3])) / 1000,
        'serialMs': mean(rows.map((r) => r[4])) / 1000,
        'mainClusters': mean(counts[name]!),
        'sweepsMs': [
          for (var t = 0; t < trials; t++)
            mean(rows.where((r) => r[0] == t).map((r) => r[2])) / 1000,
        ],
      };
      report[name] = stats;
      print('$name $stats');
    }
    File('${out.path}/results.json').writeAsStringSync(
      jsonEncode({
        'device': backend.deviceName,
        'width': downtownWidth,
        'height': downtownHeight,
        'poses': poses,
        'trials': trials,
        'summary': report,
        'imageComparison': checks,
        'columns': ['trial', 'pose', 'gpuUs', 'encodeUs', 'serialUs'],
        'frames': timings,
        'mainClusters': counts,
      }),
    );
  } finally {
    for (final c in cities.values) {
      c.dispose();
    }
    backend.host.releaseTexture(target);
  }
}
