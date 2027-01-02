import 'dart:math' as math;

import 'package:scene_3d/scene.dart';
import 'package:vector_math/vector_math.dart';

/// A looping animation and the ground speed it was made for.
typedef Gait = ({Animation animation, double speed});

/// How much each gait contributes at one speed, and how fast to play them.
typedef GaitMix = ({double idle, List<double> gaits, double rate});

/// Mixes the two gaits around [speed] so the blended feet cover the ground at
/// that speed. [speeds] holds the speed of each gait, slowest first.
///
/// Below the slowest gait, the steps get both smaller and slower. Above the
/// fastest, they only get faster.
GaitMix mixGaits(double speed, List<double> speeds) {
  final gaits = List<double>.filled(speeds.length, 0);
  if (speed <= 0) return (idle: 1, gaits: gaits, rate: 0);
  if (speed < speeds.first) {
    final step = math.sqrt(speed / speeds.first);
    gaits[0] = step;
    return (idle: 1 - step, gaits: gaits, rate: step);
  }
  if (speed >= speeds.last) {
    gaits.last = 1;
    return (idle: 0, gaits: gaits, rate: speed / speeds.last);
  }
  final upper = speeds.indexWhere((s) => s > speed);
  final t = (speed - speeds[upper - 1]) / (speeds[upper] - speeds[upper - 1]);
  gaits[upper - 1] = 1 - t;
  gaits[upper] = t;
  return (idle: 0, gaits: gaits, rate: 1);
}

/// Plays an idle animation and a set of gaits as one movement driven by speed.
///
/// The gaits share one phase, so they must start on the same foot.
final class GaitBlend {
  /// Binds the animations to the rig below [model].
  GaitBlend(Node model, {required Animation idle, required this.gaits})
    : _idleDuration = idle.endTime {
    if (gaits.isEmpty || gaits.first.speed <= 0) {
      throw ArgumentError('Gaits need at least one positive speed');
    }
    for (var i = 1; i < gaits.length; i++) {
      if (gaits[i].speed <= gaits[i - 1].speed) {
        throw ArgumentError('Order the gaits from slowest to fastest');
      }
    }
    _idle = _player.createAnimationClip(idle, model);
    _clips = [
      for (final gait in gaits)
        _player.createAnimationClip(gait.animation, model),
    ];
  }

  final List<Gait> gaits;
  final double _idleDuration;
  final _player = AnimationPlayer();
  late final AnimationClip _idle;
  late final List<AnimationClip> _clips;
  late final _speeds = [for (final gait in gaits) gait.speed];
  double _phase = 0, _idleTime = 0;

  /// Position in the shared stride, from 0 up to 1.
  double get phase => _phase;

  /// Restarts the stride and the idle animation.
  void reset() => _phase = _idleTime = 0;

  /// Advances by [seconds] at [speed] and writes the pose to the nodes.
  /// [speed] uses the same units as the gaits.
  GaitMix update(double seconds, double speed) {
    final mix = mixGaits(speed, _speeds);
    var duration = 0.0, total = 0.0;
    for (final (i, gait) in gaits.indexed) {
      duration += mix.gaits[i] * gait.animation.endTime;
      total += mix.gaits[i];
    }
    if (total > 0) {
      _phase = (_phase + seconds * mix.rate * total / duration) % 1;
    }
    _idleTime = (_idleTime + seconds) % _idleDuration;
    _idle
      ..weight = mix.idle
      ..seek(_idleTime);
    for (final (i, clip) in _clips.indexed) {
      clip
        ..weight = mix.gaits[i]
        ..seek(_phase * gaits[i].animation.endTime);
    }
    _player.update(0);
    return mix;
  }
}

/// Measures the ground speed [animation] was made for, in units of [model].
///
/// Plays one cycle in place and takes the median speed of [toes] while they
/// are within [contactHeight] of the ground and moving backwards (-Z). Leaves
/// the rig in its rest pose.
double measureGait(
  Node model,
  Animation animation, {
  required List<Node> toes,
  required double contactHeight,
  int samples = 240,
}) {
  final player = AnimationPlayer();
  final clip = player.createAnimationClip(animation, model);
  final toModel = Matrix4.inverted(model.globalTransform);
  List<Vector3> pose(int i) {
    clip.seek(animation.endTime * i / samples);
    player.update(0);
    return [
      for (final toe in toes)
        toModel.transform3(toe.globalTransform.getTranslation()),
    ];
  }

  final step = animation.endTime / samples;
  final speeds = <double>[];
  var before = pose(0);
  for (var i = 1; i < samples; i++) {
    final now = pose(i);
    for (final (j, toe) in now.indexed) {
      final speed = (before[j].z - toe.z) / step;
      if (toe.y < contactHeight && speed > 0) speeds.add(speed);
    }
    before = now;
  }
  player.restoreRestPose();
  if (speeds.isEmpty) throw StateError('No foot touches the ground');
  speeds.sort();
  return speeds[speeds.length ~/ 2];
}
