import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_3d/audio.dart' show AudioAttenuation;
import 'package:scene_audio/scene_audio.dart';
import 'package:scene_vegetation/scene_vegetation.dart';
import 'package:vector_math/vector_math.dart';

import 'downtown.dart' show flightSeconds;
import 'park.dart';
import 'park_dash.dart';
import 'park_puppy.dart';
import 'scene_sound.dart';

/// A foot touching the ground at [x] and [z]. [force] is at most 1.
typedef Footfall = ({double time, double x, double z, double force});

const _rate = 240;

/// Finds the landings of the puppy's paws from the pose that is drawn.
({List<Footfall> paws, List<Footfall> jumps}) puppyFootfalls() {
  final paws = <Footfall>[], jumps = <Footfall>[];
  final block = Float32List(48);
  final highest = List.filled(4, 0.0), before = List.filled(4, 0.0);
  var air = 0.0;
  // The first second runs twice, so a swing across the loop end counts once.
  for (var i = -_rate; i < flightSeconds * _rate; i++) {
    final time = i / _rate;
    writePuppyPose(block, time % flightSeconds);
    final x = block[20], z = block[21], jump = block[27];
    if (jump < .02 && air >= .02 && i >= 0) {
      jumps.add((time: time, x: x, z: z, force: 1));
    }
    final c = math.cos(block[22]), s = math.sin(block[22]);
    for (var leg = 0; leg < 4; leg++) {
      final foot = 32 + 4 * leg, lift = (block[foot + 1] - .041) / .135;
      if (lift < .06 && before[leg] >= .06) {
        // The landing of a jump covers the paws that come down with it.
        if (i >= 0 && jump < .02 && highest[leg] > .2) {
          paws.add((
            time: time,
            x: x + block[foot] * c + block[foot + 2] * s,
            z: z + block[foot + 2] * c - block[foot] * s,
            force: math.min(1, highest[leg]),
          ));
        }
        highest[leg] = 0;
      }
      highest[leg] = math.max(highest[leg], lift);
      before[leg] = lift;
    }
    air = jump;
  }
  return (paws: paws, jumps: jumps);
}

/// Plays the walk once and notes where each of Dash's feet is planted.
List<Footfall> dashFootfalls(ParkDash dash) {
  final steps = <Footfall>[];
  // Seconds off the ground. Setting off shifts both feet for a moment, which
  // is not a step.
  final air = [for (final _ in dash.legs) 0.0];
  for (var i = 0; i < flightSeconds * 60; i++) {
    final time = i / 60;
    dash.advance(time);
    for (final (l, leg) in dash.legs.indexed) {
      if (leg.planted && air[l] > .09) {
        final at = leg.toe.globalTransform.getTranslation();
        steps.add((
          time: time,
          x: at.x,
          z: at.z,
          force: (.35 + .36 * dashRoute(time).speed).clamp(0, 1),
        ));
      }
      air[l] = leg.planted ? 0 : air[l] + 1 / 60;
    }
  }
  return steps;
}

final _wind = MeadowWind();

/// The strength of the gust at a point, from 0 to 1. It is the gust that
/// bends the grass there.
double parkGust(double x, double z, double seconds) {
  final (push, _) = meadowGust(
    _wind,
    x,
    z,
    2 * math.pi * seconds / flightSeconds,
  );
  return ((push - .05) / .36).clamp(0, 1);
}

double _square(double x) => x * x;

Sound _paw0() => Sounds.paw(0);
Sound _paw1() => Sounds.paw(1);
Sound _paw2() => Sounds.paw(2);
Sound _paw3() => Sounds.paw(3);
Sound _foot0() => Sounds.foot(0);
Sound _foot1() => Sounds.foot(1);
Sound _foot2() => Sounds.foot(2);
Sound _foot3() => Sounds.foot(3);

// The crown of the elm in park.metal.
final _elm = Vector3(-5.6, 3.6, -7.5);

/// Builds [parkSoundscape] on another isolate. The rig stays behind, so its
/// steps are found first.
Soundscape Function() parkSound({bool puppy = true, ParkDash? dash}) {
  final steps = dash == null ? null : dashFootfalls(dash);
  return () => parkSoundscape(puppy: puppy, dash: steps);
}

/// The sounds of the park in its local frame, in metres. With the steps of
/// [dash], Dash takes the place of the puppy.
Soundscape parkSoundscape({bool puppy = true, List<Footfall>? dash}) {
  if (dash != null) puppy = false;
  final steps = dash ?? const <Footfall>[];
  final prints = puppy
      ? puppyFootfalls()
      : (paws: const <Footfall>[], jumps: const <Footfall>[]);
  final near = AudioAttenuation(minDistance: 1.3, dopplerFactor: 0);
  final tree = AudioAttenuation(minDistance: 5, dopplerFactor: 0);
  final far = AudioAttenuation(minDistance: 12, dopplerFactor: 0);

  ({Vector3 at, double speed, double rest}) animal(double t) {
    if (dash != null) {
      final d = dashRoute(t);
      return (at: Vector3(d.x, .1, d.z), speed: d.speed, rest: 0);
    }
    final p = puppyPose(t), q = puppyPose(t + .02);
    final dx = q.x - p.x, dz = q.z - p.z;
    return (
      at: Vector3(p.x + .2 * math.sin(p.yaw), .3, p.z + .2 * math.cos(p.yaw)),
      speed: math.sqrt(dx * dx + dz * dz) / .02,
      rest: p.attention,
    );
  }

  // The pose block marks when the nose is in the grass.
  final block = Float32List(48);
  double sniffing(double t) {
    writePuppyPose(block, t);
    return block[29];
  }

  Cue step(Footfall f, int i, String sound, double level) => (
    time: f.time,
    sound: '$sound${i * 7 % 4}',
    gain: level * f.force * (.8 + .2 * (i * 5 % 7) / 6),
    pitch: .94 + .12 * (i * 3 % 8) / 7,
    position: Vector3(f.x, .03, f.z),
    attenuation: near,
  );
  Cue bird(
    double time,
    String sound,
    Vector3 position,
    double gain, [
    double pitch = 1,
  ]) => (
    time: time,
    sound: sound,
    gain: gain,
    pitch: pitch,
    position: position,
    attenuation: far,
  );
  final hedge = Vector3(9, 3, -6), shore = Vector3(4, 2, -14);
  final behind = Vector3(-4, 5, 9);

  return Soundscape(
    seconds: flightSeconds.toDouble(),
    recipes: {
      'wind': Sounds.wind,
      'leaves': Sounds.leaves,
      'lapping': Sounds.lapping,
      'city': Sounds.city,
      'robin': Sounds.robin,
      'chickadee': Sounds.chickadee,
      'sparrow': Sounds.sparrow,
      'gull': Sounds.gull,
      if (puppy) ...{
        'pant': Sounds.pant,
        'sniff': Sounds.sniff,
        'landing': Sounds.landing,
        'paw0': _paw0,
        'paw1': _paw1,
        'paw2': _paw2,
        'paw3': _paw3,
      },
      if (dash != null) ...{
        'foot0': _foot0,
        'foot1': _foot1,
        'foot2': _foot2,
        'foot3': _foot3,
      },
    },
    ears: (t) {
      final lawn = parkCamera(t, puppy: false).lawn;
      return cameraEars(
        Matrix4.fromFloat32List(Float32List.sublistView(lawn, 0, 16)),
        Vector3(lawn[16], lawn[17], lawn[18]),
      );
    },
    ambience: [
      // Squared, so the air rests between gusts.
      Ambience(
        'wind',
        level: (t, e) =>
            .03 + .4 * _square(parkGust(e.position.x, e.position.z, t)),
        pitch: (t, e) => .92 + .16 * parkGust(e.position.x, e.position.z, t),
      ),
      Ambience(
        'leaves',
        level: (t, _) => 1.1 * _square(parkGust(_elm.x, _elm.z, t)),
        position: (_, _) => _elm,
        attenuation: tree,
      ),
      Ambience(
        'lapping',
        level: (_, _) => .3,
        position: (_, _) => Vector3(3, -3, -16),
        attenuation: tree,
      ),
      Ambience('city', level: (_, _) => .05),
      if (puppy)
        Ambience(
          'pant',
          // Heard at rest. Steps take over on the move, and the nose is busy
          // when sniffing.
          level: (t, _) => .14 * animal(t).rest * (1 - sniffing(t).clamp(0, 1)),
          position: (t, _) => animal(t).at,
          attenuation: near,
        ),
    ],
    cues: [
      for (final (i, f) in prints.paws.indexed) step(f, i, 'paw', .21),
      for (final (i, f) in steps.indexed) step(f, i, 'foot', .38),
      for (final f in prints.jumps)
        (
          time: f.time,
          sound: 'landing',
          gain: .26,
          pitch: 1.0,
          position: Vector3(f.x, .03, f.z),
          attenuation: near,
        ),
      if (puppy)
        for (final t in [12.5, 27.05])
          (
            time: t,
            sound: 'sniff',
            gain: .15,
            pitch: 1.0,
            position: animal(t).at,
            attenuation: near,
          ),
      // Few enough to leave room between them.
      bird(1.4, 'robin', _elm, .09),
      bird(6.2, 'chickadee', hedge, .06),
      bird(10.9, 'robin', behind, .07, .95),
      bird(16.4, 'sparrow', hedge, .06),
      bird(21.7, 'robin', _elm, .08, 1.04),
      bird(26.2, 'gull', shore, .07, .94),
      bird(30.6, 'chickadee', _elm, .06, .98),
      bird(35.4, 'robin', _elm, .08),
    ],
  );
}
