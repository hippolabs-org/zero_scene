import 'dart:math' as math;

import 'package:scene_3d/scene.dart';
import 'package:vector_math/vector_math.dart';

import 'two_bone.dart';

/// Height of the ground at a world X and Z.
typedef GroundHeight = double Function(double x, double z);

/// The joints of one leg, each below the previous one in the hierarchy.
final class Leg {
  Leg({
    required this.hip,
    required this.knee,
    required this.ankle,
    required this.toe,
  });

  final Node hip, knee, ankle, toe;

  Vector3? _previous, _lock;
  final _drift = Vector3.zero();

  // Set when a standing foot had to let go. It won't hold again until the
  // animation has lifted it.
  bool _released = false;

  /// Whether the foot is held at a fixed point on the ground.
  bool get planted => _lock != null;
}

/// Places animated feet on uneven ground and stops them from sliding.
///
/// Call [update] after the clips wrote their pose. The clips must be animated
/// in place on flat ground at the height of [root]. Up is +Y.
///
/// Distances are in the units of [root], so they don't depend on its scale.
final class FootPlanter {
  FootPlanter({
    required this.root,
    required this.pelvis,
    required this.legs,
    required this.ground,
    required this.toeHeight,
    required this.contactHeight,
    required this.maxDrift,
  });

  final Node root;

  /// The joint that carries the body and every hip.
  final Node pelvis;
  final List<Leg> legs;
  final GroundHeight ground;

  /// Height of the toe joint when the foot stands flat. Feet never go lower,
  /// even where mixing two clips would push them into the ground.
  final double toeHeight;

  /// A toe joint below this height may be standing on the ground.
  final double contactHeight;

  /// How far a planted foot may trail its animation before it lets go.
  final double maxDrift;
  double _lift = 0;

  /// Forgets where the feet stand, for example after a teleport.
  void reset() {
    for (final leg in legs) {
      leg
        .._previous = null
        .._lock = null
        .._released = false
        .._drift.setZero();
    }
    _lift = 0;
  }

  /// Corrects the pose. [speed] is the world speed of [root].
  void update(double seconds, double speed) {
    final base = root.globalTransform;
    final floor = base.getTranslation().y;
    final scale = base.getColumn(0).xyz.length;
    final feet = [
      for (final leg in legs) _place(leg, seconds, speed, floor, scale),
    ];
    _liftBody(feet, seconds);
    for (final (i, leg) in legs.indexed) {
      final foot = feet[i];
      final hip = _position(leg.hip);
      final knee = _position(leg.knee), ankle = _position(leg.ankle);
      final solved = solveTwoBone(
        root: hip,
        middle: knee,
        end: ankle,
        target: foot.ankle,
      );
      // Peel the foot off rather than stretch the leg.
      if (leg.planted && solved.end.distanceTo(foot.ankle) > .04 * scale) {
        leg
          .._lock = null
          .._released = true;
      }
      _turn(leg.hip, hip, swing(knee - hip, solved.middle - hip));
      _turn(
        leg.knee,
        solved.middle,
        swing(_position(leg.ankle) - solved.middle, solved.end - solved.middle),
      );
      // The ankle follows the slope, not the corrected shin.
      leg.ankle.globalTransform = Matrix4.copy(foot.rotation)
        ..setTranslation(solved.end);
    }
  }

  ({Vector3 ankle, Matrix4 rotation}) _place(
    Leg leg,
    double seconds,
    double speed,
    double floor,
    double scale,
  ) {
    final toe = _position(leg.toe);
    final height = math.max(toe.y - floor, toeHeight * scale);
    final flat = Vector3(toe.x, 0, toe.z);
    final previous = leg._previous;
    leg._previous = flat;
    // A standing foot is low and its animation cancels the body's movement.
    // A swinging foot can be just as low, but moves faster than the body.
    final standing =
        height < contactHeight * scale &&
        previous != null &&
        seconds > 0 &&
        flat.distanceTo(previous) / seconds < .5 * speed + .5 * scale;
    if (!standing) leg._released = false;
    final drift = leg._drift;
    if (standing && !leg._released) {
      final lock = leg._lock ??= flat + drift;
      drift
        ..setFrom(lock)
        ..sub(flat);
      if (drift.length > maxDrift * scale) {
        leg
          .._lock = null
          .._released = true;
      }
    } else {
      leg._lock = null;
      drift.scale(math.exp(-14 * seconds));
    }

    final x = flat.x + drift.x, z = flat.z + drift.z;
    final target = Vector3(x, ground(x, z) + height, z);
    final tilt = _slope(
      x,
      z,
      .1 * scale,
      (2 - height / (contactHeight * scale)).clamp(0.0, 1.0),
    );
    final ankle = leg.ankle.globalTransform;
    return (
      ankle: target + tilt.transform3(ankle.getTranslation() - toe),
      rotation: tilt * ankle,
    );
  }

  /// Rotation from flat ground to the slope at a point, scaled by [amount].
  Matrix4 _slope(double x, double z, double reach, double amount) {
    final normal = Vector3(
      (ground(x - reach, z) - ground(x + reach, z)) * amount,
      2 * reach,
      (ground(x, z - reach) - ground(x, z + reach)) * amount,
    );
    return swing(Vector3(0, 1, 0), normal);
  }

  /// Eases the body towards the smallest lift that lets every foot reach.
  void _liftBody(
    List<({Vector3 ankle, Matrix4 rotation})> feet,
    double seconds,
  ) {
    var low = double.negativeInfinity, high = double.infinity;
    for (final (i, leg) in legs.indexed) {
      final hip = _position(leg.hip), knee = _position(leg.knee);
      final upper = knee.distanceTo(hip);
      final lower = _position(leg.ankle).distanceTo(knee);
      final foot = feet[i].ankle;
      final dx = foot.x - hip.x, dz = foot.z - hip.z;
      // The height of a hip that is [length] away from the foot.
      double above(double length) =>
          foot.y -
          hip.y +
          math.sqrt(math.max(0, length * length - dx * dx - dz * dz));
      high = math.min(high, above((upper + lower) * .9995));
      low = math.max(low, above((upper - lower).abs() * 1.0005));
    }
    // Overstretching shows more than bending too far, so prefer [high].
    final lift = math.min(math.max(0.0, low), high);
    _lift += (lift - _lift) * (1 - math.exp(-16 * seconds));
    final body = Matrix4.copy(pelvis.globalTransform);
    pelvis.globalTransform = body
      ..setTranslation(body.getTranslation()..y += _lift);
  }

  static Vector3 _position(Node node) => node.globalTransform.getTranslation();

  static void _turn(Node node, Vector3 pivot, Matrix4 rotation) {
    node.globalTransform = Matrix4.translation(pivot)
      ..multiply(rotation)
      ..translateByVector3(-pivot)
      ..multiply(node.globalTransform);
  }
}
