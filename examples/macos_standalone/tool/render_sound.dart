import 'dart:io';
import 'dart:math' as math;

import 'package:scene_audio/scene_audio.dart';
import 'package:scene_metal/scene_metal.dart';

import '../bin/downtown_sound.dart';
import '../bin/park_dash.dart';
import '../bin/park_sound.dart';

/// Renders a demo's sound to a WAV file without an audio device.
Future<void> main(List<String> args) async {
  double? number(String key) {
    final value = args.where((a) => a.startsWith('--$key=')).firstOrNull;
    return value == null ? null : double.parse(value.split('=').last);
  }

  final output = args.where((a) => !a.startsWith('--')).singleOrNull;
  final downtown = args.contains('--downtown');
  if (output == null || downtown == args.contains('--park')) {
    stderr.writeln(
      'Usage: dart run tool/render_sound.dart --park|--downtown '
      '[--dash|--no-puppy] [--time=0] [--seconds=40] out.wav',
    );
    exitCode = 64;
    return;
  }
  ParkDash? dash;
  if (args.contains('--dash')) {
    dash = await ParkDash.load(
      installMetal(
        root: Directory.current,
        engine: Directory('../../packages/scene_3d'),
        optimizations: MetalOptimization.values,
      ),
    );
  }
  final clock = Stopwatch()..start();
  final scape = downtown
      ? downtownSoundscape()
      : parkSound(puppy: !args.contains('--no-puppy'), dash: dash)();
  final mix = await renderSoundscape(
    scape,
    start: number('time') ?? 0,
    duration: number('seconds'),
  );
  final samples = mix.expand((c) => c);
  final peak = samples.fold(0.0, (a, b) => math.max(a, b.abs()));
  final power = samples.fold(0.0, (a, b) => a + b * b) / (2 * mix.first.length);
  String db(double v) =>
      '${(20 * math.log(v) / math.ln10).toStringAsFixed(1)} dB';
  await File(output).writeAsBytes(encodeWav(mix));
  print(
    'Wrote $output. Peak ${db(peak)}, average ${db(math.sqrt(power))}, '
    'mixed in ${clock.elapsedMilliseconds} ms.',
  );
}
