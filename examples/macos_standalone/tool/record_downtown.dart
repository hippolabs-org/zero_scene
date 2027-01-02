import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:scene_metal/scene_metal.dart';
import 'package:zero_scene_gpu/gpu_backend.dart' as gpu;
import '../bin/downtown.dart';
import '../bin/downtown_stats.dart';

// Offline capture of the same renderer, with a fixed clock for playback.
Future<void> main(List<String> args) async {
  final uhd = args.contains('--4k');
  final master = args.contains('--master');
  final smooth = args.contains('--smooth');
  final offset = args.where((arg) => arg.startsWith('--start=')).firstOrNull;
  final start = offset == null ? 0.0 : double.parse(offset.substring(8));
  final profile = args
      .where((a) => a.startsWith('--replay='))
      .firstOrNull
      ?.substring(9);
  args = args
      .where(
        (arg) =>
            arg != '--4k' &&
            arg != '--master' &&
            arg != '--smooth' &&
            !arg.startsWith('--start=') &&
            !arg.startsWith('--replay='),
      )
      .toList();
  if (!start.isFinite ||
      start < 0 ||
      start >= flightSeconds ||
      (offset != null && profile != null)) {
    throw ArgumentError(
      'Use --start with an unprofiled flight and a time in [0, $flightSeconds)',
    );
  }
  if (args.isEmpty || args.length > 3 || (smooth && profile == null)) {
    throw ArgumentError(
      'Expected [--4k] [--master] [--start=seconds | --replay=stats.json [--smooth]] output.mp4 [frames] [seconds per frame]',
    );
  }
  final width = uhd ? 3840 : downtownWidth,
      height = uhd ? 2160 : downtownHeight;
  final count = args.length > 1 ? int.parse(args[1]) : flightSeconds * 60;
  final step = args.length > 2 ? double.parse(args[2]) : 1 / 60;
  if (count < 1 || step <= 0) {
    throw ArgumentError('Expected positive frame count and timestep');
  }
  final backend = installMetal(
    root: Directory.current,
    engine: Directory('../../packages/scene_3d'),
    optimizations: MetalOptimization.values,
  );
  await gpu.initializeGpuBackend();
  final samples = <List<num>>[];
  final frames = <List<num?>>[];
  bool stream = false, park = true, vegetation = true;
  var options = downtownDefaults;
  if (profile != null) {
    final data = jsonDecode(await File(profile).readAsString());
    stream = data['stream'] == true;
    park = data.containsKey('vegetation');
    vegetation = data['vegetation'] == true;
    // Older profiles predate these switches and used the CPU baseline.
    options = [
      for (final name in (data['optimizations'] as List? ?? const []))
        DowntownOptimization.values.byName(name as String),
    ];
    if (data['width'] != width ||
        data['height'] != height ||
        data['durationUs'] != flightSeconds * 1000000 ||
        data['device'] != backend.deviceName) {
      throw ArgumentError('The recording needs a matching live profile');
    }
    for (final row in data['samples'] as List) {
      samples.add((row as List).cast<num>());
    }
    if (samples.isEmpty) throw FormatException('No live presentation samples');
    if (!smooth) {
      for (final row in data['frames'] as List) {
        if (row[0] >= 0 && row[0] < flightSeconds * 1000000) {
          frames.add((row as List).cast<num?>());
        }
      }
      frames.sort((a, b) => a[1]!.compareTo(b[1]!));
      if (frames.length < 2) throw FormatException('No presented frames');
    }
  }
  final hud = profile == null
      ? null
      : FlightOverlay(
          backend,
          width,
          height,
          mode: smooth ? .profile : .replay,
        );
  final city = await Downtown.load(
    backend,
    width: width,
    height: height,
    stream: stream,
    vegetation: vegetation,
    options: options,
  );
  final renderer = city.renderer;
  final color = backend.context.createTexture(.devicePrivate, width, height);
  try {
    final enc = await Process.start('ffmpeg', [
      '-hide_banner',
      '-loglevel',
      'error',
      '-n',
      '-f',
      'rawvideo',
      '-pix_fmt',
      'rgba',
      '-s',
      '${width}x$height',
      '-r',
      '60',
      '-i',
      'pipe:0',
      '-an',
      '-vf',
      'scale=out_color_matrix=bt709:out_range=tv,format=yuv420p',
      '-colorspace',
      'bt709',
      '-color_trc',
      'bt709',
      '-color_primaries',
      'bt709',
      '-c:v',
      if (uhd || master) ...[
        'h264_videotoolbox',
        '-b:v',
        uhd ? '55M' : '28M',
      ] else ...[
        'libx264',
        '-preset',
        'faster',
        '-threads',
        '6',
        '-b:v',
        '3600k',
        '-maxrate',
        '3780k',
        '-bufsize',
        '7500k',
      ],
      '-g',
      '120',
      '-movflags',
      '+faststart',
      '-metadata',
      'comment=CC BY-SA 4.0. Photography by Epiphinot, Pierre Selim Huard, Mavencostseg, Beyond My Ken and Choinowski. Full credits at https://github.com/flowhorn/zero_scene/blob/main/examples/macos_standalone/assets/SOURCES.md',
      args.first,
    ]);
    enc.stderr.listen(stderr.add);
    try {
      await city.warmUp(color, downtownCamera(start));
      int cursor = 0, last = -1;
      late Uint8List pixels;
      for (int i = 0; i < count; i++) {
        final time = start + i * step;
        if (frames.isNotEmpty) {
          // Sample the measured display timeline on the MP4's 60 Hz clock.
          // Hold a slow frame for its actual duration, including stalls.
          while (cursor + 1 < frames.length &&
              frames[cursor + 1][1]! - frames.first[1]! <= time) {
            cursor++;
          }
          if (cursor == last) {
            enc.stdin.add(pixels);
            await enc.stdin.flush();
            continue;
          }
          last = cursor;
        }
        final sceneTime = frames.isEmpty ? time : frames[cursor][0]! / 1e6;
        final camera = downtownCamera(sceneTime, park: park);
        if (step > .25) await city.warmUp(color, camera);
        if (hud != null) {
          hud.update(
            samples
                .takeWhile((sample) => sample.first <= sceneTime * 1e6)
                .toList(),
          );
        }
        await renderer.draw(color, camera, overlay: hud?.texture);
        pixels = await backend.readTextureAsync(color);
        enc.stdin.add(pixels);
        await enc.stdin.flush();
        if (i % 120 == 0) print('Frame $i on ${backend.deviceName}');
      }
    } finally {
      await enc.stdin.close();
      final result = await enc.exitCode;
      if (result != 0) throw StateError('ffmpeg $result');
    }
    print(
      '${renderer.residentPages} tiles resident, ${renderer.pageUploads} uploads, ${renderer.pageEvictions} evictions',
    );
  } finally {
    city.dispose();
    hud?.dispose();
    backend.host.releaseTexture(color);
  }
}
