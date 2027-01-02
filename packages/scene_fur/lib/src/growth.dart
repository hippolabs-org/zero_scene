import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_math/vector_math.dart';

import 'fur.dart';

/// Floats before the joints in Scene's vertex layout: position, normal, two
/// texture coordinates, color and tangent. Skinned vertices add four joint
/// indices and four weights.
const plainFloats = 18, skinnedFloats = 26;

/// A skin to grow hair on, in Scene's interleaved vertex layout.
final class Skin {
  Skin(this.vertices, this.indices, {required this.stride, this.colorUv});

  final Float32List vertices;
  final List<int> indices;
  final int stride;

  /// Places the color texture if it does not use the first coordinates as is.
  final ColorUv? colorUv;
}

/// Turns both texture coordinates of a vertex into those of the color texture.
final class ColorUv {
  ColorUv(this.second, this.offset, this.scale, this.rotation);

  final bool second;
  final Vector2 offset, scale;
  final double rotation;

  Vector2 call(Vector2 uv0, Vector2 uv1) {
    final uv = second ? uv1 : uv0;
    final x = uv.x * scale.x, y = uv.y * scale.y;
    final c = math.cos(rotation), s = math.sin(rotation);
    return Vector2(offset.x + c * x + s * y, offset.y - s * x + c * y);
  }
}

/// Grown hair in the layout of its [Skin]. Any leading run of strands is an
/// even sample of the coat, so drawing fewer of them thins it out.
///
/// Every vertex carries the normal of the skin, the direction of the hair as
/// its tangent with the side and the relative width of the ribbon as the fourth
/// value, the color coordinates of its root, and its position along the hair and rank as the second ones.
final class Hair {
  Hair._(
    this.vertices,
    this.indices,
    this.strands,
    this.indicesPerStrand,
    this.length,
    this.width,
    this.center,
    this.size,
  );

  final Float32List vertices;
  final Uint32List indices;
  final int strands, indicesPerStrand;

  int get vertexCount => strands * (indicesPerStrand ~/ 3 + 2);

  /// The length and root width in use, in the units of the mesh.
  final double length, width;

  /// The middle and the diagonal of the skin.
  final Vector3 center;
  final double size;
}

/// Grows the coat. The result depends only on the arguments.
Hair growHair(Skin skin, Fur fur) {
  final v = skin.vertices, ids = skin.indices, n = skin.stride;
  Vector3 at(int vertex, int offset) => Vector3(
    v[vertex * n + offset],
    v[vertex * n + offset + 1],
    v[vertex * n + offset + 2],
  );

  final triangles = ids.length ~/ 3;
  final areas = Float64List(triangles);
  final low = Vector3.all(double.infinity), high = -low;
  var area = .0;
  for (var t = 0; t < triangles; t++) {
    final a = at(ids[3 * t], 0);
    final b = at(ids[3 * t + 1], 0), c = at(ids[3 * t + 2], 0);
    for (final p in [a, b, c]) {
      Vector3.min(low, p, low);
      Vector3.max(high, p, high);
    }
    final size = (b - a).cross(c - a).length / 2;
    areas[t] = area += size.isFinite ? size : 0;
  }
  if (area <= 0) throw ArgumentError('The mesh has no surface to grow hair on');
  final length = fur.length ?? .03 * (high - low).length;

  final random = math.Random(fur.seed);
  final map = fur.furMap, comb = fur.combMap;
  // More places than needed, so that the evenly spaced ones can be picked.
  final count = 4 * fur.strands;
  final places = Float32List(6 * count), density = Float32List(count);
  final faces = Int32List(count), inside = Float32List(3 * count);
  var found = 0, wanted = .0;
  for (var i = 0; i < count; i++) {
    final t = _find(areas, random.nextDouble() * area);
    var s = random.nextDouble(), w = random.nextDouble();
    if (s + w > 1) (s, w) = (1 - s, 1 - w);
    final a = ids[3 * t] * n, b = ids[3 * t + 1] * n, c = ids[3 * t + 2] * n;
    double mix(int k) => (1 - s - w) * v[a + k] + s * v[b + k] + w * v[c + k];
    if (map != null) {
      final (long, dense, _) = map.sample(mix(6), mix(7));
      if (long < .02 || dense < .02) continue;
      density[found] = dense;
      wanted += dense / 4;
    } else {
      density[found] = 1;
      wanted += 1 / 4;
    }
    for (var k = 0; k < 6; k++) {
      places[6 * found + k] = mix(k);
    }
    faces[found] = t;
    inside
      ..[3 * found] = 1 - s - w
      ..[3 * found + 1] = s
      ..[3 * found + 2] = w;
    found++;
  }
  if (found == 0) throw ArgumentError('The fur map leaves all skin bare');
  final chosen = _spread(
    places,
    density,
    found,
    math.max(1, wanted.round()),
    math.sqrt(area / fur.strands),
  );

  final roots = <_Root>[];
  for (final place in chosen) {
    final t = faces[place];
    final weights = [for (var k = 0; k < 3; k++) inside[3 * place + k]];
    final corner = [ids[3 * t], ids[3 * t + 1], ids[3 * t + 2]];
    double mix(int offset) =>
        weights[0] * v[corner[0] * n + offset] +
        weights[1] * v[corner[1] * n + offset] +
        weights[2] * v[corner[2] * n + offset];
    Vector3 mix3(int offset) =>
        Vector3(mix(offset), mix(offset + 1), mix(offset + 2));

    final uv = Vector2(mix(6), mix(7));
    final (long, _, clump) = map?.sample(uv.x, uv.y) ?? (1.0, 1.0, 1.0);

    final edge1 = at(corner[1], 0) - at(corner[0], 0);
    final edge2 = at(corner[2], 0) - at(corner[0], 0);
    var normal = mix3(3);
    if (normal.length2 < 1e-12) normal = edge1.cross(edge2);
    if (normal.length2 < 1e-24) continue;
    normal.normalize();

    var flow = fur.comb.clone();
    if (comb != null) {
      final (r, g, _) = comb.sample(uv.x, uv.y);
      flow = _inImage(
        edge1,
        edge2,
        v[corner[1] * n + 6] - v[corner[0] * n + 6],
        v[corner[1] * n + 7] - v[corner[0] * n + 7],
        v[corner[2] * n + 6] - v[corner[0] * n + 6],
        v[corner[2] * n + 7] - v[corner[0] * n + 7],
        2 * r - 1,
        2 * g - 1,
      );
    }
    // Lay the direction onto the skin, but keep it short where it points into
    // or out of the surface. The hair stands up there instead of swirling.
    final strength = math.min(1.0, flow.length);
    if (flow.length2 > 1e-12) flow.normalize();
    flow = (flow - normal * flow.dot(normal)) * strength;
    final side = normal.cross(flow);
    if (side.length2 > 1e-12) side.normalize();
    final spread = fur.variation * (random.nextDouble() - .5);
    flow += side * (spread * 1.1);

    roots.add(
      _Root(
        mix3(0),
        normal,
        flow,
        skin.colorUv?.call(uv, Vector2(mix(8), mix(9))) ?? uv,
        [for (var i = 10; i < 14; i++) mix(i)],
        n == skinnedFloats ? _joints(v, n, corner, weights) : const [],
        length * long * (1 - fur.variation * random.nextDouble() * .7),
        clump * fur.clump,
        // Short hair is finer, so it does not turn into wide stubs.
        (2.5 * long).clamp(.45, 1).toDouble(),
      ),
    );
  }
  if (roots.isEmpty) throw ArgumentError('The mesh has no usable normals');

  // Hairs lie at an angle and overlap, so this covers the skin.
  final spacing = math.sqrt(area / fur.strands);
  final width = fur.width ?? math.min(1.9 * spacing, .4 * length);
  _gather(roots, spacing * 4.5, fur.loft);

  final rings = fur.segments;
  final perStrand = 2 * rings + 2, perIndex = 6 * rings;
  final out = Float32List(roots.length * perStrand * n);
  final indices = Uint32List(roots.length * perIndex);
  var o = 0, k = 0;
  for (final (i, root) in roots.indexed) {
    final first = i * perStrand;
    for (var ring = 0; ring <= rings; ring++) {
      final t = ring / rings;
      final p = root.point(t, fur.loft);
      final d = root.point(t + .01, fur.loft) - root.point(t - .01, fur.loft)
        ..normalize();
      for (final sign in const [-1.0, 1.0]) {
        out
          ..setAll(o, p.storage)
          ..setAll(o + 3, root.normal.storage)
          ..[o + 6] = root.uv.x
          ..[o + 7] = root.uv.y
          ..[o + 8] = t
          ..[o + 9] = i / roots.length
          ..setAll(o + 10, root.color)
          ..setAll(o + 14, d.storage)
          ..[o + 17] = sign * root.width
          ..setAll(o + 18, root.joints);
        o += n;
      }
      if (ring == rings) break;
      final a = first + 2 * ring;
      indices
        ..[k++] = a
        ..[k++] = a + 1
        ..[k++] = a + 2
        ..[k++] = a + 2
        ..[k++] = a + 1
        ..[k++] = a + 3;
    }
  }
  return Hair._(
    out,
    indices,
    roots.length,
    perIndex,
    length,
    width,
    (low + high) * .5,
    (high - low).length,
  );
}

final class _Root {
  _Root(
    this.position,
    this.normal,
    this.flow,
    this.uv,
    this.color,
    this.joints,
    this.length,
    this.clump,
    this.width,
  );

  final Vector3 position, normal, flow;
  final Vector2 uv;
  final List<double> color, joints;
  final double length, clump, width;

  /// How far the clump moves the tip.
  Vector3 pull = Vector3.zero();

  /// The hair leaves the skin steeply and then bends over in its direction.
  Vector3 point(double t, double loft) {
    final up = length * (loft * t * (1.25 - .25 * t) + .12 * t * (1 - t));
    final along = length * (1 - .55 * loft) * t * (.45 + .55 * t);
    return position + normal * up + flow * along + pull * (t * t);
  }
}

/// Draws the tips towards the nearest of a few leading hairs.
void _gather(List<_Root> roots, double size, double loft) {
  if (roots.every((root) => root.clump == 0)) return;
  (int, int, int) cell(Vector3 p) =>
      ((p.x / size).floor(), (p.y / size).floor(), (p.z / size).floor());
  final leaders = <(int, int, int), List<_Root>>{};
  for (final root in roots.take(math.max(1, roots.length ~/ 18))) {
    (leaders[cell(root.position)] ??= []).add(root);
  }
  for (final root in roots) {
    final (x, y, z) = cell(root.position);
    _Root? nearest;
    var best = size * size;
    for (var i = 0; i < 27; i++) {
      final key = (x + i % 3 - 1, y + i ~/ 3 % 3 - 1, z + i ~/ 9 - 1);
      for (final leader in leaders[key] ?? const <_Root>[]) {
        final distance = leader.position.distanceToSquared(root.position);
        // Hair on the other side of an ear or a fold does not belong here.
        if (distance < best && leader.normal.dot(root.normal) > .5) {
          best = distance;
          nearest = leader;
        }
      }
    }
    if (nearest == null || identical(nearest, root)) continue;
    final gap = nearest.point(1, loft) - nearest.pull - root.point(1, loft);
    final reach = math.min(1.0, .7 * root.length / math.max(gap.length, 1e-9));
    root.pull = gap * (root.clump * reach);
  }
}

/// The direction on a triangle that points [right] and [up] in its texture.
Vector3 _inImage(
  Vector3 edge1,
  Vector3 edge2,
  double u1,
  double v1,
  double u2,
  double v2,
  double right,
  double up,
) {
  final det = u1 * v2 - u2 * v1;
  final size = math.min(1.0, math.sqrt(right * right + up * up));
  if (det.abs() < 1e-14 || size < .02) return Vector3.zero();
  final du = (edge1 * v2 - edge2 * v1) / det;
  final dv = (edge2 * u1 - edge1 * u2) / det;
  if (du.length2 < 1e-24 || dv.length2 < 1e-24) return Vector3.zero();
  // Texture coordinates grow downwards.
  final flow = du.normalized() * right - dv.normalized() * up;
  if (flow.length2 < 1e-12) return Vector3.zero();
  return flow.normalized() * size;
}

/// The four strongest joints of a point on a triangle.
List<double> _joints(
  Float32List v,
  int stride,
  List<int> corner,
  List<double> weights,
) {
  final sums = <double, double>{};
  for (var c = 0; c < 3; c++) {
    final base = corner[c] * stride + plainFloats;
    for (var j = 0; j < 4; j++) {
      final weight = weights[c] * v[base + 4 + j];
      if (weight > 0) {
        sums.update(v[base + j], (w) => w + weight, ifAbsent: () => weight);
      }
    }
  }
  final top = sums.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
  final kept = top.take(4).toList();
  final total = kept.fold(.0, (sum, entry) => sum + entry.value);
  return [
    for (var i = 0; i < 4; i++) i < kept.length ? kept[i].key : 0,
    for (var i = 0; i < 4; i++) i < kept.length ? kept[i].value / total : 0,
  ];
}

/// Picks [target] of the first [count] places in an order where every leading
/// run is spread evenly. Each pass fills the gaps the wider one before left.
List<int> _spread(
  Float32List places,
  Float32List density,
  int count,
  int target,
  double spacing,
) {
  const slots = 1 << 16;
  final chosen = <int>[];
  final taken = Uint8List(count), next = Int32List(count);
  final heads = Int32List(slots);
  int slot(int x, int y, int z) =>
      ((x * 73856093) ^ (y * 19349663) ^ (z * 83492791)) & (slots - 1);
  // The widest spacing leaves about a hundred hairs.
  var gap = spacing * math.sqrt(math.max(1, target / 100));
  for (; chosen.length < target; gap *= .8) {
    final last = gap < .35 * spacing;
    heads.fillRange(0, slots, -1);
    int cell(int place, int axis) => (places[6 * place + axis] / gap).floor();
    void add(int place) {
      final s = slot(cell(place, 0), cell(place, 1), cell(place, 2));
      next[place] = heads[s];
      heads[s] = place;
    }

    bool free(int place) {
      final own = gap / math.sqrt(math.max(density[place], .1));
      final reach = (own / gap).ceil();
      final x = cell(place, 0), y = cell(place, 1), z = cell(place, 2);
      final p = 6 * place;
      for (var i = x - reach; i <= x + reach; i++) {
        for (var j = y - reach; j <= y + reach; j++) {
          for (var k = z - reach; k <= z + reach; k++) {
            for (var q = heads[slot(i, j, k)]; q >= 0; q = next[q]) {
              final o = 6 * q;
              final dx = places[o] - places[p];
              final dy = places[o + 1] - places[p + 1];
              final dz = places[o + 2] - places[p + 2];
              if (dx * dx + dy * dy + dz * dz >= own * own) continue;
              // The other side of an ear has its own hair.
              if (places[o + 3] * places[p + 3] +
                      places[o + 4] * places[p + 4] +
                      places[o + 5] * places[p + 5] >
                  0) {
                return false;
              }
            }
          }
        }
      }
      return true;
    }

    chosen.forEach(add);
    for (var i = 0; i < count && chosen.length < target; i++) {
      if (taken[i] != 0 || !(last || free(i))) continue;
      taken[i] = 1;
      chosen.add(i);
      add(i);
    }
    if (last) break;
  }
  return chosen;
}

int _find(Float64List sums, double value) {
  var low = 0, high = sums.length - 1;
  while (low < high) {
    final middle = (low + high) >> 1;
    if (sums[middle] > value) {
      high = middle;
    } else {
      low = middle + 1;
    }
  }
  return low;
}
