// Makes the fur and comb maps in assets/ and gives the puppy a texture layout.
// Artists would paint these images instead.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:vector_math/vector_math.dart';

const models = '../macos_standalone/assets';
const size = 512;

void main() {
  _dash();
  _puppy();
}

/// Dash keeps its layout. Only the blue islands of its texture get hair.
void _dash() {
  final glb = Glb(File('$models/dash.glb').readAsBytesSync());
  final skin = img.decodePng(glb.image(0))!;
  final uv = glb.read('TEXCOORD_0'), ids = glb.indices;
  final parent = List.generate(uv.length ~/ 2, (i) => i);
  int find(int i) {
    while (parent[i] != i) {
      i = parent[i] = parent[parent[i]];
    }
    return i;
  }

  for (var i = 0; i < ids.length; i += 3) {
    parent[find(ids[i])] = find(ids[i + 1]);
    parent[find(ids[i + 1])] = find(ids[i + 2]);
  }
  final sums = <int, List<double>>{};
  final boxes = <int, Aabb2>{};
  for (var i = 0; i < ids.length; i += 3) {
    final corners = [
      for (var k = 0; k < 3; k++)
        Vector2(uv[2 * ids[i + k]], uv[2 * ids[i + k] + 1]),
    ];
    final center = (corners[0] + corners[1] + corners[2]) / 3.0;
    final color = skin.getPixelClamped(
      (center.x * skin.width).floor(),
      (center.y * skin.height).floor(),
    );
    final area = (corners[1] - corners[0]).cross(corners[2] - corners[0]).abs();
    final island = find(ids[i]);
    final sum = sums[island] ??= [0, 0, 0];
    sum[0] += area * color.r;
    sum[1] += area * color.g;
    sum[2] += area * color.b;
    final box = boxes[island] ??= Aabb2.minMax(corners[0], corners[0]);
    corners.forEach(box.hullPoint);
  }
  bool hairy(int island) {
    final [r, g, b] = sums[island]!;
    final box = boxes[island]!;
    return b > 1.5 * r && b > 1.2 * g && (box.max - box.min).length > .15;
  }

  // Hair gets shorter towards the eyes and the beak, and ends before them.
  final position = glb.read('POSITION');
  Vector3 at(int i) =>
      Vector3(position[3 * i], position[3 * i + 1], position[3 * i + 2]);
  final bare = [
    for (final i in ids.toSet())
      if (!hairy(find(i))) at(i),
  ];
  final near = <int, double>{
    for (final i in ids.toSet())
      i: math.sqrt(bare.map(at(i).distanceToSquared).reduce(math.min)),
  };
  final map = Canvas(size);
  for (var i = 0; i < ids.length; i += 3) {
    final island = find(ids[i]);
    final box = boxes[island]!;
    // Short fur on the face patches, long fur on the crest and the wings.
    final long = hairy(island) ? (box.min.x < .1 ? .75 : 1.0) : .0;
    map.triangle([
      for (var k = 0; k < 3; k++)
        (
          uv[2 * ids[i + k]],
          uv[2 * ids[i + k] + 1],
          [
            long * ((near[ids[i + k]]! - .05) / .3).clamp(0, 1),
            long > 0 ? 1 : 0,
            .8,
          ],
        ),
    ]);
  }
  map.save('assets/dash_fur.png');
  File('$models/dash.glb').copySync('assets/dash.glb');
}

/// The puppy stores the body part of a vertex in place of texture coordinates
/// and the direction of its coat in place of tangents. This cuts each part
/// into six views, packs them into one image and paints both into maps.
void _puppy() {
  final glb = Glb(File('$models/puppy.glb').readAsBytesSync());
  final coat =
      (jsonDecode(File('$models/puppy.groom.json').readAsStringSync())
              as Map)['regions']
          as List;
  final position = glb.read('POSITION'), normal = glb.read('NORMAL');
  final part = glb.read('TEXCOORD_0'), flow = glb.read('TANGENT');
  final ids = glb.indices;
  Vector3 at(List<double> from, int i, [int stride = 3]) =>
      Vector3(from[stride * i], from[stride * i + 1], from[stride * i + 2]);

  // One chart for each part and view. Its triangles share its vertices.
  final charts = <(int, int), List<int>>{};
  for (var i = 0; i < ids.length; i += 3) {
    final n = at(normal, ids[i]) + at(normal, ids[i + 1]);
    n.add(at(normal, ids[i + 2]));
    final axis = [0, 1, 2].reduce((a, b) => n[a].abs() >= n[b].abs() ? a : b);
    final owners = [for (var k = 0; k < 3; k++) part[2 * ids[i + k]].round()]
      ..sort();
    (charts[(owners[1], 2 * axis + (n[axis] > 0 ? 1 : 0))] ??= []).addAll(
      ids.sublist(i, i + 3),
    );
  }
  final columns = math.sqrt(charts.length).ceil();
  final source = <int>[], uv = <double>[], newIds = <int>[];
  final fur = Canvas(2 * size), comb = Canvas(2 * size);
  for (final (tile, MapEntry(key: (region, view), value: corners))
      in charts.entries.indexed) {
    final axis = view ~/ 2;
    final across = axis == 0 ? 2 : 0, down = axis == 1 ? 2 : 1;
    var low = Vector2.all(double.infinity), high = Vector2.all(-1e9);
    for (final i in corners) {
      final p = Vector2(at(position, i)[across], -at(position, i)[down]);
      Vector2.min(low, p, low);
      Vector2.max(high, p, high);
    }
    final extent = math.max(high.x - low.x, high.y - low.y);
    final local = <int, int>{};
    for (final i in corners) {
      newIds.add(
        local.putIfAbsent(i, () {
          final p = at(position, i);
          final x = (p[across] - low.x) / extent,
              y = (-p[down] - low.y) / extent;
          source.add(i);
          uv
            ..add((tile % columns + .06 + .88 * x) / columns)
            ..add((tile ~/ columns + .06 + .88 * y) / columns);
          return source.length - 1;
        }),
      );
    }
    final style = region < coat.length ? coat[region] as Map : null;
    for (var k = newIds.length - corners.length; k < newIds.length; k += 3) {
      fur.triangle([
        for (var j = 0; j < 3; j++)
          (
            uv[2 * newIds[k + j]],
            uv[2 * newIds[k + j] + 1],
            [
              style == null ? 0 : math.max(.2, (style['length'] as num) / .035),
              style == null ? 0 : 1,
              style == null ? 0 : (style['clump'] as num).toDouble(),
            ],
          ),
      ]);
      comb.triangle([
        for (var j = 0; j < 3; j++)
          () {
            final i = source[newIds[k + j]];
            final d = at(flow, i, 4) * math.min(1.0, part[2 * i + 1]);
            return (
              uv[2 * newIds[k + j]],
              uv[2 * newIds[k + j] + 1],
              [.5 + .5 * d[across], .5 + .5 * d[down], .5],
            );
          }(),
      ]);
    }
  }
  fur
    ..blur(3)
    ..save('assets/puppy_fur.png');
  comb
    ..blur(2)
    ..save('assets/puppy_comb.png');
  File('assets/puppy.glb').writeAsBytesSync(
    glb.rewrite(source, newIds, {'TEXCOORD_0': uv}, drop: {'TANGENT'}),
  );
}

/// An image painted with triangles of colors from 0 to 1.
final class Canvas {
  Canvas(this.size)
    : pixels = Float32List(size * size * 3),
      painted = Uint8List(size * size);

  final int size;
  Float32List pixels;
  Uint8List painted;

  void triangle(List<(double, double, List<num>)> corners) {
    final [(ax, ay, a), (bx, by, b), (cx, cy, c)] = corners;
    final det = (bx - ax) * (cy - ay) - (cx - ax) * (by - ay);
    if (det.abs() < 1e-12) return;
    final xs = [ax, bx, cx], ys = [ay, by, cy];
    int from(List<double> v) => (v.reduce(math.min) * size - 1).floor();
    int to(List<double> v) => (v.reduce(math.max) * size + 1).ceil();
    for (var y = math.max(0, from(ys)); y < math.min(size, to(ys)); y++) {
      for (var x = math.max(0, from(xs)); x < math.min(size, to(xs)); x++) {
        final px = (x + .5) / size - ax, py = (y + .5) / size - ay;
        final s = (px * (cy - ay) - (cx - ax) * py) / det;
        final t = ((bx - ax) * py - px * (by - ay)) / det;
        if (s < -.02 || t < -.02 || s + t > 1.02) continue;
        final i = y * size + x;
        painted[i] = 1;
        for (var k = 0; k < 3; k++) {
          pixels[3 * i + k] = (a[k] + s * (b[k] - a[k]) + t * (c[k] - a[k]))
              .toDouble();
        }
      }
    }
  }

  /// Fills [passes] pixels around every island, so filtering stays clean.
  void _grow(int passes) {
    for (var pass = 0; pass < passes; pass++) {
      final before = Uint8List.fromList(painted);
      for (var i = 0; i < painted.length; i++) {
        if (before[i] != 0) continue;
        final x = i % size, y = i ~/ size;
        for (final (dx, dy) in const [(1, 0), (-1, 0), (0, 1), (0, -1)]) {
          final u = x + dx, v = y + dy;
          if (u < 0 || v < 0 || u >= size || v >= size) continue;
          final j = v * size + u;
          if (before[j] == 0) continue;
          painted[i] = 1;
          pixels.setRange(3 * i, 3 * i + 3, pixels, 3 * j);
          break;
        }
      }
    }
  }

  void blur(int passes) {
    for (var pass = 0; pass < passes; pass++) {
      final out = Float32List.fromList(pixels);
      for (var y = 1; y < size - 1; y++) {
        for (var x = 1; x < size - 1; x++) {
          final i = y * size + x;
          if (painted[i] == 0) continue;
          for (var k = 0; k < 3; k++) {
            var sum = .0, count = 0;
            for (final j in [i, i - 1, i + 1, i - size, i + size]) {
              if (painted[j] == 0) continue;
              sum += pixels[3 * j + k];
              count++;
            }
            out[3 * i + k] = sum / count;
          }
        }
      }
      pixels = out;
    }
  }

  void save(String path) {
    _grow(4);
    final image = img.Image(width: size, height: size);
    for (var i = 0; i < painted.length; i++) {
      final c = [
        for (var k = 0; k < 3; k++)
          (pixels[3 * i + k] * 255).round().clamp(0, 255),
      ];
      image.setPixelRgb(i % size, i ~/ size, c[0], c[1], c[2]);
    }
    File(path).writeAsBytesSync(img.encodePng(image, level: 9));
  }
}

/// A binary glTF file with a single mesh part.
final class Glb {
  Glb(Uint8List bytes) {
    final length = ByteData.sublistView(bytes).getUint32(12, Endian.little);
    json = jsonDecode(utf8.decode(bytes.sublist(20, 20 + length))) as Map;
    data = bytes.sublist(28 + length);
  }

  late final Map json;
  late final Uint8List data;

  Map get _part => json['meshes'][0]['primitives'][0] as Map;
  List<int> get indices =>
      _numbers(_part['indices'] as int).map((v) => v.toInt()).toList();

  Uint8List image(int index) =>
      _view(json['images'][index]['bufferView'] as int);

  /// The values of an attribute, with normalized integers from 0 to 1.
  List<double> read(String name) =>
      _numbers(_part['attributes'][name] as int).toList();

  Uint8List _view(int index) {
    final view = json['bufferViews'][index] as Map;
    final start = (view['byteOffset'] ?? 0) as int;
    return data.sublist(start, start + (view['byteLength'] as int));
  }

  static const _widths = {'SCALAR': 1, 'VEC2': 2, 'VEC3': 3, 'VEC4': 4};
  static const _bytes = {5121: 1, 5123: 2, 5125: 4, 5126: 4};

  Iterable<double> _numbers(int index) {
    final a = json['accessors'][index] as Map;
    final type = a['componentType'] as int, width = _widths[a['type']]!;
    final bytes = ByteData.sublistView(_view(a['bufferView'] as int));
    final start = (a['byteOffset'] ?? 0) as int;
    final stride =
        (json['bufferViews'][a['bufferView']]['byteStride'] ??
                width * _bytes[type]!)
            as int;
    return [
      for (var i = 0; i < (a['count'] as int); i++)
        for (var k = 0; k < width; k++)
          switch ((type, start + i * stride + k * _bytes[type]!)) {
            (5126, final o) => bytes.getFloat32(o, Endian.little),
            (5125, final o) => bytes.getUint32(o, Endian.little).toDouble(),
            (5123, final o) => bytes.getUint16(o, Endian.little).toDouble(),
            (_, final o) => bytes.getUint8(o).toDouble(),
          },
    ];
  }

  /// The file with its vertices taken from [source] and new [indices].
  Uint8List rewrite(
    List<int> source,
    List<int> indices,
    Map<String, List<double>> replaced, {
    Set<String> drop = const {},
  }) {
    final chunks = BytesBuilder();
    final out = jsonDecode(jsonEncode(json)) as Map;
    final views = out['bufferViews'] = <Map>[];
    int store(Uint8List bytes, int? target) {
      views.add({
        'buffer': 0,
        'byteOffset': chunks.length,
        'byteLength': bytes.length,
        'target': ?target,
      });
      chunks.add(bytes);
      while (chunks.length % 4 != 0) {
        chunks.addByte(0);
      }
      return views.length - 1;
    }

    final part = out['meshes'][0]['primitives'][0] as Map;
    final attributes = part['attributes'] as Map
      ..removeWhere((k, _) => drop.contains(k));
    final accessors = <Map>[];
    int keep(Map accessor) {
      accessors.add(accessor);
      return accessors.length - 1;
    }

    attributes.updateAll((name, index) {
      final a = Map.of(out['accessors'][index] as Map);
      final width = _widths[a['type']]! * _bytes[a['componentType']]!;
      final old = _view(json['accessors'][index]['bufferView'] as int);
      final start = (a.remove('byteOffset') ?? 0) as int;
      final bytes = BytesBuilder();
      if (replaced[name] case final values?) {
        bytes.add(Uint8List.sublistView(Float32List.fromList(values)));
      } else {
        for (final i in source) {
          bytes.add(
            Uint8List.sublistView(
              old,
              start + i * width,
              start + (i + 1) * width,
            ),
          );
        }
      }
      a['count'] = source.length;
      a['bufferView'] = store(bytes.takeBytes(), 34962);
      return keep(a);
    });
    part['indices'] = keep({
      'componentType': 5125,
      'type': 'SCALAR',
      'count': indices.length,
      'bufferView': store(
        Uint8List.sublistView(Uint32List.fromList(indices)),
        34963,
      ),
    });
    for (final skin in (out['skins'] ?? const []) as List) {
      final a = Map.of(out['accessors'][skin['inverseBindMatrices']] as Map);
      a['bufferView'] = store(_view(a['bufferView'] as int), null);
      skin['inverseBindMatrices'] = keep(a);
    }
    out['accessors'] = accessors;
    out['buffers'] = [
      {'byteLength': chunks.length},
    ];
    final text = [...utf8.encode(jsonEncode(out))];
    while (text.length % 4 != 0) {
      text.add(32);
    }
    final body = chunks.takeBytes();
    Uint8List words(List<int> v) =>
        Uint8List.sublistView(Uint32List.fromList(v));
    return Uint8List.fromList([
      ...words([0x46546c67, 2, 28 + text.length + body.length]),
      ...words([text.length, 0x4e4f534a]),
      ...text,
      ...words([body.length, 0x004e4942]),
      ...body,
    ]);
  }
}
