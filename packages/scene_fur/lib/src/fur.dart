import 'package:vector_math/vector_math.dart';

import 'fur_map.dart';

/// How a coat looks. Every value has a default that suits a short, soft coat,
/// and the lengths adapt to the size of the model.
final class Fur {
  Fur({
    this.length,
    this.width,
    this.strands = 24000,
    this.segments = 3,
    this.loft = .45,
    this.clump = .35,
    this.variation = .35,
    this.rootShade = .35,
    this.roughness = .72,
    Vector3? comb,
    Vector4? tint,
    this.furMap,
    this.combMap,
    this.seed = 1,
  }) : comb = comb ?? Vector3(0, -.6, -1),
       tint = tint ?? Vector4(1, 1, 1, 1) {
    RangeError.checkValueInInterval(strands, 1, 1 << 20, 'strands');
    RangeError.checkValueInInterval(segments, 1, 8, 'segments');
    for (final (name, value) in [
      ('loft', loft),
      ('clump', clump),
      ('variation', variation),
      ('rootShade', rootShade),
      ('roughness', roughness),
    ]) {
      if (!(value >= 0 && value <= 1)) {
        throw ArgumentError.value(value, name, 'Expected 0 to 1');
      }
    }
    for (final (name, value) in [('length', length), ('width', width)]) {
      if (value != null && !(value > 0 && value.isFinite)) {
        throw ArgumentError.value(value, name, 'Expected a positive number');
      }
    }
  }

  /// Length of the longest hair in the units of the mesh. By default 3% of
  /// the diagonal of the model.
  final double? length;

  /// Width of a hair at its root in the units of the mesh. By default wide
  /// enough for the hairs to cover the skin.
  final double? width;

  /// Number of hairs on each mesh part, before the map removes any.
  final int strands;

  /// Straight pieces in each hair.
  final int segments;

  /// 0 lays the hair flat on the skin, 1 lets it stand up.
  final double loft;

  /// How far the tips of neighboring hairs are drawn together.
  final double clump;

  /// Random differences in length, direction and brightness.
  final double variation;

  /// How much darker the hair is at the root.
  final double rootShade;

  /// Roughness of the hair for lighting.
  final double roughness;

  /// The direction the hair is combed where there is no [combMap], in the
  /// space of the mesh. By default towards the back and down.
  final Vector3 comb;

  /// Multiplies the color, which comes from the skin below each hair.
  final Vector4 tint;

  /// Red scales the length, green the density and blue the clumping. Skin with
  /// no length or density stays bare. It uses the first texture coordinates.
  final FurMap? furMap;

  /// The direction the hair is combed in the image, with red to the right and
  /// green up. Middle grey makes it stand up straight.
  final FurMap? combMap;

  /// Selects a different arrangement of the same coat.
  final int seed;
}
