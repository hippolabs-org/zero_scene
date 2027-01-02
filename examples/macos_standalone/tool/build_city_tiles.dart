// Offline conversion of NYC's EPSG:2263 LoD2 CityGML (GeoRocket DA12).
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_3d/src/canvas/earcut.dart';
import 'package:scene_vegetation/scene_vegetation.dart';
import 'package:vector_math/vector_math.dart' show Vector3;
import '../bin/downtown_terrain.dart' as terrain;
import '../bin/traffic.dart';

part 'city_detail.dart';
part 'harbor.dart';

const tile = 200, batch = 32, stride = 12;
final root = Directory('assets/downtown');
final heights = Uint8List(2048 * 2048);
final tiles = <(int, int), Sector>{};
final years = <int, int>{};

Vector3 project(double x, double y, double z) {
  final e = (x - 980596.1513) * .30480061, n = (y - 199041.9044) * .30480061;
  return Vector3(-.958 * n - .287 * e, z * .30480061, .287 * n - .958 * e);
}

class Facet {
  Facet(this.points, this.holes, this.roof);
  final List<Vector3> points;
  final List<int> holes;
  final bool roof;
}

class Soup {
  final bytes = BytesBuilder(copy: false);
  final bounds = <double>[];
  final buf = ByteData(batch * 3 * stride);
  var count = 0;
  int route = 0, group = 0;
  final groups = <int>[];
  bool followsGround = false;
  final lo = Vector3.zero(), hi = Vector3.zero();
  void vertex(Vector3 p, Vector3 n, int tag, {int uv = 0}) {
    if (count == 0) {
      lo.setFrom(p);
      hi.setFrom(p);
    }
    if ((tag & 15) > 5) followsGround = true;
    final k = count * stride;
    for (var i = 0; i < 3; i++) {
      lo[i] = math.min(lo[i], p[i]);
      hi[i] = math.max(hi[i], p[i]);
      buf.setInt16(k + 2 * i, (p[i] * 20).round(), Endian.little);
      buf.setInt8(k + 8 + i, (n[i] * 127).round());
    }
    buf.setUint16(k + 6, tag | (route << 4), Endian.little);
    buf.setUint8(k + 11, uv);
    if (++count == batch * 3) flush();
  }

  void flush() {
    if (count == 0) return;
    final out = Uint8List(batch * 3 * stride);
    out.setRange(0, count * stride, buf.buffer.asUint8List());
    // Degenerate padding stays inside the bounds.
    for (var i = count; i < batch * 3; i++) {
      out.setRange(i * stride, (i + 1) * stride, out);
    }
    bytes.add(out);
    if (route > 0) {
      if (route == ferryRoute) {
        lo.y -= .8;
        hi.y += .8;
      }
      final motion = trafficMotion[route - 1];
      lo.x += math.min(0.0, motion.$1);
      hi.x += math.max(0.0, motion.$1);
      lo.z += math.min(0.0, motion.$2);
      hi.z += math.max(0.0, motion.$2);
    }
    groups.add(group);
    if (followsGround) {
      // Bound the complete NAVD88 elevation range in the terrain atlas.
      hi.y += terrain.maxElevation;
      followsGround = false;
    }
    final c = (hi + lo) * .5;
    bounds.addAll([c.x, c.y, c.z, (hi - lo).length * .5 + .06]);
    count = 0;
  }

  void face(Facet face, int tag, {bool map = false}) {
    final pts = face.points;
    final normal = Vector3.zero();
    for (var i = 1; i + 1 < (face.holes.firstOrNull ?? pts.length); i++) {
      normal.add((pts[i] - pts.first).cross(pts[i + 1] - pts.first));
    }
    if (normal.normalize() < .0001) return;
    final axis = normal.x.abs() > normal.z.abs()
        ? (normal.x.abs() > normal.y.abs() ? 0 : 1)
        : (normal.z.abs() > normal.y.abs() ? 2 : 1);
    final flat = Float64List(pts.length * 2);
    for (var i = 0; i < pts.length; i++) {
      flat[i * 2] = pts[i][(axis + 1) % 3];
      flat[i * 2 + 1] = pts[i][(axis + 2) % 3];
    }
    final ix = triangulatePolygonWithHoles(flat, face.holes);
    for (var i = 0; i < ix.length; i += 3) {
      final a = pts[ix[i]], b = pts[ix[i + 1]], c = pts[ix[i + 2]];
      if (map && face.roof) stamp(a, b, c, tag);
      if (map && !face.roof && normal.y.abs() < .3) rememberWall(a, b, c, tag);
      final material = face.roof && normal.y.abs() > .72
          ? (tag & 0xff00) | 5
          : tag;
      vertex(a, normal, material);
      vertex(b, normal, material);
      vertex(c, normal, material);
    }
  }
}

void stamp(Vector3 a, Vector3 b, Vector3 c, int tag) {
  final dx = b.x - a.x, dz = b.z - a.z, ex = c.x - a.x, ez = c.z - a.z;
  final det = dx * ez - ex * dz;
  if (det.abs() < .0001) return;
  final left = math.min(a.x, math.min(b.x, c.x)).floor().clamp(-1024, 1023);
  final right = math.max(a.x, math.max(b.x, c.x)).ceil().clamp(-1024, 1023);
  final low = math.min(a.z, math.min(b.z, c.z)).floor().clamp(-1024, 1023);
  final high = math.max(a.z, math.max(b.z, c.z)).ceil().clamp(-1024, 1023);
  for (var z = low; z <= high; z++) {
    for (var x = left; x <= right; x++) {
      final u = ((x + .5 - a.x) * ez - (z + .5 - a.z) * ex) / det;
      final v = (dx * (z + .5 - a.z) - dz * (x + .5 - a.x)) / det;
      if (u < 0 || v < 0 || u + v > 1) continue;
      final at = (z + 1024) * 2048 + x + 1024;
      final h = ((a.y + u * (b.y - a.y) + v * (c.y - a.y)) / 2).ceil().clamp(
        0,
        255,
      );
      if (h >= heights[at]) {
        heights[at] = h;
        surfaces[at * 4] = tag & 255;
        surfaces[at * 4 + 1] = tag >> 8;
      }
    }
  }
}

class Sector {
  final fine = Soup(), coarse = Soup();
  int buildings = 0;
}

// Subsets of the support polygon stay within the original cluster bounds.
// Both variants keep the same page offsets, including the 32-triangle padding.
final simpleBlocks = <int, Uint8List>{};
void _prism(Soup soup, List<Vector3> tops, int tag) {
  soup.face(Facet(tops, [], true), tag);
  for (var i = 0; i < tops.length; i++) {
    final a = tops[i], b = tops[(i + 1) % tops.length];
    soup.face(
      Facet([a, b, Vector3(b.x, 0, b.z), Vector3(a.x, 0, a.z)], [], false),
      tag,
    );
  }
}

// Remove the corners that change projected roof area least, retaining
// substantial setbacks instead of forcing an axis-aligned box.
List<Vector3> _reduceRoof(List<Vector3> roof) {
  final pts = List<Vector3>.of(roof);
  double wedge(Vector3 a, Vector3 b) => a.x * b.z - a.z * b.x;
  double area = 0;
  for (var i = 0; i < pts.length; i++) {
    area += wedge(pts[i], pts[(i + 1) % pts.length]);
  }
  var budget = area.abs() * .10;
  while (pts.length > 4) {
    int best = -1;
    double cost = double.infinity;
    for (var i = 0; i < pts.length; i++) {
      final a = pts[(i + pts.length - 1) % pts.length],
          b = pts[i],
          c = pts[(i + 1) % pts.length];
      final loss = (wedge(a, b) + wedge(b, c) - wedge(a, c)).abs();
      if (loss < cost) {
        best = i;
        cost = loss;
      }
    }
    if (cost > budget) break;
    budget -= cost;
    pts.removeAt(best);
  }
  return pts;
}

final lodSpheres = <double>[];
int imported = 0;
void building(int id, List<Facet> faces) {
  if (faces.isEmpty) return;
  final all = faces.expand((f) => f.points).toList();
  final lo = all.first.clone(), hi = lo.clone();
  for (final p in all) {
    for (var i = 0; i < 3; i++) {
      lo[i] = math.min(lo[i], p[i]);
      hi[i] = math.max(hi[i], p[i]);
    }
  }
  final center = (lo + hi) * .5;
  if (center.x.abs() > 1180 ||
      center.z < -1160 ||
      center.z > 500 ||
      hi.y < 4 ||
      lo.y < -100 ||
      hi.y > 620 ||
      all.any((p) => p.x.abs() > 1620 || p.z.abs() > 1620)) {
    return;
  }
  final key = ((center.x / tile).floor(), (center.z / tile).floor());
  final page = tiles.putIfAbsent(key, Sector.new);
  page.buildings++;
  imported++;
  final year = years[id] ?? 0;
  final kind = id == 1088469
      ? 0
      : id == 1001068
      ? 4
      : id == 1000059 || id == 1000058 || id == 1000057 || id == 1000060
      ? 1
      : (year > 1998 && hi.y > 90)
      ? [0, 4, 0][id % 3]
      : hi.y > 128
      ? [1, 4, 0, 1][id % 4]
      : year < 1942 && year > 0
      ? [1, 2, 3][id % 3]
      : [1, 2, 3, 4][id % 4];
  final tag = kind | ((id * 137 & 255) << 8);
  final simplify = hi.y <= 180 && faces.length > 8;
  // Never mix two independently fading buildings in one cluster.
  if (simplify) {
    lodSpheres.addAll([center.x, center.y, center.z, (hi - lo).length * .5]);
    for (final soup in [page.fine, page.coarse]) {
      soup
        ..flush()
        ..group = lodSpheres.length ~/ 4;
    }
  }
  for (final face in faces) {
    for (final p in face.points) {
      if (p.y <= lo.y + .08 && lo.y < 25 && !face.roof) p.y = 0;
    }
    page.fine.face(face, tag, map: true);
  }
  // Keep the skyline's most prominent landmarks at survey resolution.
  if (!simplify) {
    for (final f in faces) {
      page.coarse.face(f, tag);
    }
    return;
  }
  // Approximate the silhouette with eight support points.
  final tops = <Vector3>[];
  for (var i = 0; i < 8; i++) {
    final ax = math.cos((i + .25) * math.pi / 4),
        az = math.sin((i + .25) * math.pi / 4);
    double dot(Vector3 p) => p.x * ax + p.z * az;
    final p = all.reduce((a, b) => dot(a) > dot(b) ? a : b);
    if (!tops.any((q) => p.x == q.x && p.z == q.z)) {
      tops.add(Vector3(p.x, hi.y, p.z));
    }
  }
  if (tops.length < 3) {
    for (final f in faces) {
      page.coarse.face(f, tag);
    }
  } else {
    _prism(page.coarse, tops, tag);
    final reduced = _reduceRoof(tops);
    if (reduced.length < tops.length) {
      final proxy = Soup();
      _prism(proxy, reduced, tag);
      proxy.flush();
      simpleBlocks[page.coarse.group] = proxy.bytes.takeBytes();
    }
  }
  for (final soup in [page.fine, page.coarse]) {
    soup
      ..flush()
      ..group = 0;
  }
}

// A few towers were still construction sites in the survey. Use their
// newer oriented footprint bounds and approximate the upper setbacks.
void infill(List<int> row) {
  final id = row.first;
  final x = row[2] / 10, z = row[3] / 10, h = row[6] / 10, yaw = row[7] / 10000;
  final c = math.cos(yaw), s = math.sin(yaw);
  final faces = <Facet>[];
  void box(double bottom, double top, double width, double depth) {
    final a = Vector3(c, 0, s) * (row[4] * width / 20);
    final b = Vector3(-s, 0, c) * (row[5] * depth / 20);
    final center = Vector3(x, top, z);
    final ring = [
      center - a - b,
      center + a - b,
      center + a + b,
      center - a + b,
    ];
    faces.add(Facet(ring, [], true));
    for (int i = 0; i < 4; i++) {
      final p = ring[i], q = ring[(i + 1) % 4];
      faces.add(
        Facet(
          [p, q, Vector3(q.x, bottom, q.z), Vector3(p.x, bottom, p.z)],
          [],
          false,
        ),
      );
    }
  }

  box(0, h * .22, 1, 1);
  box(h * .22, h * .76, .91, .74);
  box(h * .76, h * .965, .81, .65);
  box(h * .965, h, .7, .53);
  building(id, faces);
}

Future<void> main(List<String> args) async {
  final footprints =
      jsonDecode(File('assets/manhattan.json').readAsStringSync()) as List;
  for (final row in footprints) {
    years[row[0]] = row[1];
  }
  final f = File(args.single);
  final process = f.path.endsWith('.zip')
      ? await Process.start('unzip', ['-p', f.absolute.path])
      : null;
  process?.stderr.listen(stderr.add);
  final lines = (process?.stdout ?? f.openRead())
      .transform(utf8.decoder)
      .transform(const LineSplitter());
  var faces = <Facet>[], pts = <Vector3>[], holes = <int>[];
  int? id;
  bool skip = true, roof = false, ground = false;
  await for (final line in lines) {
    if (line.startsWith('<bldg:Building ')) {
      if (id != null) building(id, faces);
      faces = [];
      id = null;
      skip = false;
    } else if (id == null && line.startsWith('<gen:value>')) {
      id = int.tryParse(line.split('>')[1].split('<').first);
    } else if (skip || id == null) {
      continue;
    } else if (line.startsWith('<bldg:') && line.contains('Surface gml:')) {
      roof = line.startsWith('<bldg:Roof');
      ground = line.startsWith('<bldg:Ground');
    } else if (line == '<gml:Polygon>') {
      pts = [];
      holes = [];
    } else if (line.startsWith('<gml:posList>')) {
      final words = line.substring(13, line.indexOf('</gml:')).split(' ');
      if (words.length < 12) continue;
      final first = project(double.parse(words[0]), double.parse(words[1]), 0);
      if (first.x.abs() > 1480 || first.z.abs() > 1480) {
        skip = true;
        continue;
      }
      if (ground) continue;
      if (pts.isNotEmpty) holes.add(pts.length);
      for (var i = 0; i + 3 < words.length; i += 3) {
        final p = project(
          double.parse(words[i]),
          double.parse(words[i + 1]),
          double.parse(words[i + 2]),
        );
        if (!p.y.isFinite) {
          skip = true;
          break;
        }
        pts.add(p);
      }
    } else if (line == '</gml:Polygon>' && pts.length >= 3 && !ground) {
      faces.add(Facet(pts, holes, roof));
    }
  }
  if (id != null) building(id, faces);
  if (process != null && await process.exitCode != 0) {
    throw StateError('Cannot unpack CityGML');
  }
  if (imported == 0) throw StateError('No downtown buildings found');
  for (final row in footprints) {
    if (const {
      1088795,
      1088797,
      1089428,
      1089698,
      1090115,
      1090192,
      1090475,
      1090562,
      1090860,
    }.contains(row[0])) {
      infill((row as List).cast<int>());
    }
  }
  root.createSync(recursive: true);
  buildDetail();
  buildHarbor();
  final manifest = <List<int>>[], bounds = <double>[];
  final groups = <int>[];
  final base = BytesBuilder(copy: false);
  var maxPage = 0;
  for (final entry in tiles.entries) {
    final page = entry.value,
        x = entry.key.$1 * tile + tile ~/ 2,
        z = entry.key.$2 * tile + tile ~/ 2;
    final id = manifest.length;
    for (final soup in [page.coarse, page.fine]) {
      soup.flush();
      groups.addAll(soup.groups);
      final fine = soup == page.fine;
      for (var k = 0; k < soup.bounds.length; k += 4) {
        bounds.addAll(soup.bounds.sublist(k, k + 4));
        bounds.addAll([
          x.toDouble(),
          z.toDouble(),
          (fine ? id + 1 : -id - 1).toDouble(),
          ((fine ? 0 : base.length ~/ stride) + k ~/ 4 * batch * 3).toDouble(),
        ]);
      }
    }
    base.add(page.coarse.bytes.takeBytes());
    final bytes = page.fine.bytes.takeBytes();
    maxPage = math.max(bytes.length, maxPage);
    File('${root.path}/$id.bin.gz').writeAsBytesSync(gzip.encode(bytes));
    manifest.add([x, z, page.buildings, bytes.length]);
  }
  File('${root.path}/index.json').writeAsStringSync(
    jsonEncode({
      'buildings': imported,
      'pageBytes': maxPage,
      'tiles': manifest,
      'batch': batch,
    }),
  );
  File('${root.path}/groups.bin.gz').writeAsBytesSync(
    gzip.encode(Uint32List.fromList(groups).buffer.asUint8List()),
  );
  File('${root.path}/spheres.bin.gz').writeAsBytesSync(
    gzip.encode(Float32List.fromList(lodSpheres).buffer.asUint8List()),
  );
  File('${root.path}/bounds.bin.gz').writeAsBytesSync(
    gzip.encode(Float32List.fromList(bounds).buffer.asUint8List()),
  );
  final blocks = base.takeBytes();
  File('${root.path}/base.bin.gz').writeAsBytesSync(gzip.encode(blocks));
  for (var i = 0; i < groups.length; i++) {
    if (bounds[i * 8 + 6] > 0) continue;
    final proxy = simpleBlocks[groups[i]];
    if (proxy == null) continue;
    if (proxy.length != stride * batch * 3) {
      throw StateError('Expected a single coarse cluster');
    }
    blocks.setAll(bounds[i * 8 + 7].toInt() * stride, proxy);
  }
  File('${root.path}/simple.bin.gz').writeAsBytesSync(gzip.encode(blocks));
  print('${simpleBlocks.length} simplified proxies');
  File('${root.path}/roofs.bin.gz').writeAsBytesSync(gzip.encode(heights));
  print(
    '$imported buildings, ${tiles.length} tiles, ${bounds.length ~/ 8} clusters, largest page $maxPage',
  );
}
