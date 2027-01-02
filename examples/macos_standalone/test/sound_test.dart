@TestOn('mac-os')
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_audio/scene_audio.dart';
import 'package:scene_audio_soloud/scene_audio_soloud.dart';
import 'package:scene_metal/scene_metal.dart';
import 'package:test/test.dart';

import '../bin/downtown.dart';
import '../bin/downtown_sound.dart';
import '../bin/park_dash.dart';
import '../bin/park_puppy.dart';
import '../bin/park_sound.dart';
import '../bin/scene_sound.dart';
import '../bin/traffic.dart';

double _peak(List<Float64List> mix) =>
    mix.expand((c) => c).fold(0, (a, b) => math.max(a, b.abs()));

double _level(List<Float64List> mix, double from, double to) {
  final a = (from * sampleRate).round(), b = (to * sampleRate).round();
  var power = 0.0;
  for (final c in mix) {
    for (var i = a; i < b; i++) {
      power += c[i] * c[i];
    }
  }
  return math.sqrt(power / (2 * (b - a)));
}

/// The share of the power above [hz], from 0 to 1.
double _above(List<Float64List> mix, double hz) {
  var high = 0.0, all = 0.0;
  for (final c in mix) {
    final a = Filter.highPass(hz, q: .54), b = Filter.highPass(hz, q: 1.31);
    for (final v in c) {
      final h = b(a(v));
      high += h * h;
      all += v * v;
    }
  }
  return high / all;
}

/// The same scene with only some of its sounds.
Soundscape _only(Soundscape s, bool Function(String sound) keep) => Soundscape(
  seconds: s.seconds,
  recipes: {
    for (final e in s.recipes.entries)
      if (keep(e.key)) e.key: e.value,
  },
  ears: s.ears,
  ambience: s.ambience.where((a) => keep(a.sound)).toList(),
  cues: s.cues.where((c) => keep(c.sound)).toList(),
);

void main() {
  for (final (name, build) in [
    ('park', parkSoundscape),
    ('Manhattan', downtownSoundscape),
  ]) {
    test('$name is quiet, goes on and repeats', () async {
      // Run past the loop end, where the first cues return.
      final mix = await renderSoundscape(build(), duration: 44);
      expect(_peak(mix), inInclusiveRange(.1, .45));
      for (var i = 0; i < 44; i++) {
        expect(_level(mix, i + 0.0, i + 1.0), inInclusiveRange(.003, .08));
      }
      // The second pass repeats the first one, since every loop fits.
      expect(_level(mix, 41, 44), closeTo(_level(mix, 1, 4), 2e-3));
    });

    test('$name has no hiss', () async {
      final scape = build();
      final mix = await renderSoundscape(scape);
      expect(_level(mix, 0, 40), lessThan(.045));
      // Above the birds. A mix full of steady noise had 8 to 16 % here.
      expect(_above(mix, 5000), lessThan(.01));
      // The backgrounds alone are darker still and fade between gusts.
      final beds = await renderSoundscape(
        Soundscape(
          seconds: scape.seconds,
          recipes: scape.recipes,
          ears: scape.ears,
          ambience: scape.ambience,
          cues: const [],
        ),
      );
      expect(_above(beds, 1000), lessThan(.25));
      final levels = [
        for (var i = 0; i < 80; i++) _level(beds, i / 2, (i + 1) / 2),
      ]..sort();
      // Steady noise stays below 2.
      expect(levels[72], greaterThan(2.3 * levels[8]));
    });
  }

  test('paws land on the ground while the puppy moves', () {
    final (:paws, :jumps) = puppyFootfalls();
    final block = Float32List(48);
    expect(paws.length, inInclusiveRange(100, 260));
    for (final f in paws) {
      writePuppyPose(block, f.time);
      // One of the drawn feet is at this point, at ground height.
      final c = math.cos(block[22]), s = math.sin(block[22]);
      final gaps = [
        for (var i = 32; i < 48; i += 4)
          if (block[i + 1] < .055)
            math.sqrt(
              math.pow(block[20] + block[i] * c + block[i + 2] * s - f.x, 2) +
                  math.pow(
                    block[21] + block[i + 2] * c - block[i] * s - f.z,
                    2,
                  ),
            ),
      ];
      expect(gaps.reduce(math.min), lessThan(1e-5), reason: 'at ${f.time}');
    }
    // No steps during the long rests.
    expect(paws.where((f) => f.time > .7 && f.time < 1.6), isEmpty);
    expect(paws.where((f) => f.time > 13.3 && f.time < 14.8), isEmpty);
    // The four leaps in park_puppy.dart last .205 s from their highest point.
    expect(jumps, hasLength(4));
    for (final (i, apex) in [2.12, 6.67, 20.46, 29.92].indexed) {
      expect(jumps[i].time, closeTo(apex + .205, .02));
    }
  });

  test('Dash is heard only when a foot comes down', () async {
    final dash = await ParkDash.load(
      installMetal(
        root: Directory.current,
        engine: Directory('../../packages/scene_3d'),
        optimizations: MetalOptimization.values,
      ),
    );
    final steps = dashFootfalls(dash);
    expect(steps.length, inInclusiveRange(60, 250));
    for (final f in steps) {
      final at = dashRoute(f.time);
      expect(
        math.Point(at.x, at.z).distanceTo(math.Point(f.x, f.z)),
        lessThan(.5),
      );
    }
    expect(steps.where((f) => f.time > 23.2 && f.time < 25.2), isEmpty);
    // Left and right alternate, so steps never fall together.
    for (var i = 1; i < steps.length; i++) {
      expect(steps[i].time - steps[i - 1].time, greaterThan(.05));
    }
  });

  test('the wind in the leaves follows the gusts in the grass', () async {
    final scape = parkSoundscape();
    final gusts = [for (var i = 0; i < 400; i++) parkGust(-5.6, -7.5, i / 10)];
    expect(gusts.reduce(math.max) - gusts.reduce(math.min), greaterThan(.3));
    expect(parkGust(1, 2, 40), closeTo(parkGust(1, 2, 0), 1e-9));
    final leaves = scape.ambience.firstWhere((a) => a.sound == 'leaves');
    final order = [for (var i = 0; i < 400; i++) i]
      ..sort((a, b) => gusts[a].compareTo(gusts[b]));
    final ears = scape.ears(0);
    expect(
      leaves.level(order.last / 10, ears),
      greaterThan(2 * leaves.level(order.first / 10, ears)),
    );
  });

  test('water, street and ferry follow the flight', () async {
    final scape = downtownSoundscape();
    Future<List<Float64List>> layer(Set<String> names) =>
        renderSoundscape(_only(scape, names.contains), fps: 30);
    final [water, street, leaves] = await Future.wait([
      layer({'water'}),
      layer({'street', 'car'}),
      layer({'leaves'}),
    ]);
    // Over the Hudson, then between the towers.
    expect(_level(water, 0, 3), greaterThan(20 * _level(water, 18, 26)));
    expect(_level(street, 21, 26), greaterThan(3 * _level(street, 0, 3)));
    expect(_level(leaves, 9, 12), greaterThan(8 * _level(leaves, 18, 26)));
  });

  test('vehicles sound where the shader draws them', () {
    // The ferry leaves from its mooring and stops at the end of its route.
    expect(trafficProgress(ferryRoute, -30), 0);
    expect(trafficProgress(ferryRoute, -10), closeTo(.5, 1e-9));
    expect(trafficProgress(ferryRoute, 9.9), closeTo(.9975, 1e-9));
    expect(trafficProgress(1, 14), closeTo(.5, 1e-9));
    expect(trafficProgress(1, 14 + flightSeconds * 3), closeTo(.5, 1e-9));
    // A route starts again at the loop end, out of earshot.
    for (var route = 1; route <= ferryRoute; route++) {
      final a = vehicleAt(route, 0), b = vehicleAt(route, flightSeconds - 1e-6);
      expect(
        a.distanceTo(b) < .001 || a.distanceTo(downtownCamera(0).eye) > 800,
        isTrue,
        reason: 'route $route',
      );
    }
  });

  test('sound stays off when asked, or headless', () async {
    Never build() => fail('Nothing should be generated');
    for (final flag in ['--no-sound', '--headless']) {
      expect(await SceneSound.open([flag], build), isNull);
    }
  });

  test('both scenes run through SoLoud', () async {
    final SoloudVmEngine engine;
    try {
      engine = await SoloudVmEngine.open();
    } on Exception catch (error) {
      markTestSkipped('No audio output: $error');
      return;
    }
    addTearDown(engine.close);
    for (final scape in [parkSoundscape(), downtownSoundscape()]) {
      final player = await SoundscapePlayer.load(scape, engine);
      player.volume = 1e-3;
      // Faster than real time, so single sounds pile up as well.
      for (var i = 0; i < 60 * flightSeconds; i++) {
        player.advance(i / 60);
        expect(
          engine.activeVoices,
          lessThanOrEqualTo(SoloudVmEngine.maxVoices),
        );
        if (i % 40 == 0) await Future<void>.delayed(Duration.zero);
      }
      player.dispose();
      engine.onFrameCommit(0);
    }
  });

  test('live sound runs beside the demo and closes', () async {
    final errors = <String>[];
    await runZoned(
      () async {
        final sound = await SceneSound.open([
          '--volume=0.001',
        ], parkSound(puppy: true));
        for (var i = 0; i < 20; i++) {
          sound?.advance(6 + i / 60);
          await Future<void>.delayed(const Duration(milliseconds: 16));
        }
        await sound?.close();
        // A failure while starting must leave the demo running.
        expect(await SceneSound.open(const [], _broken), isNull);
      },
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) => errors.add(line),
      ),
    );
    expect(errors.last, startsWith('Continuing without sound'));
  }, timeout: const Timeout(Duration(minutes: 1)));
}

Soundscape _broken() => throw StateError('broken');
